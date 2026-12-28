import Foundation

/// customModelEditor.ts: a custom model's name and composer options while they are edited.
public struct CustomModelDraft: Sendable, Equatable {
  public struct Choice: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public var value = ""
    public var label = ""
    public var isDefault = false
    var description: JSON?

    public init() {}
    init(_ value: String, _ label: String, isDefault: Bool = false, description: JSON? = nil) {
      (self.value, self.label, self.isDefault, self.description) = (value, label, isDefault, description)
    }
  }

  public struct Option: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public var isToggle = false
    public var key = ""
    public var label = ""
    public var choices: [Choice] = []
    var isOn: JSON?
    var description: JSON?

    public init() {}

    public init(_ preset: Preset) { apply(preset) }

    init(_ descriptor: JSON) {
      isToggle = descriptor["type"]?.string == "boolean"
      key = descriptor["id"]?.string ?? ""
      label = descriptor["label"]?.string ?? ""
      description = descriptor["description"]
      if isToggle {
        isOn = descriptor["currentValue"]
        return
      }
      // Custom entries lack the runtime profiles that prompt-injected choices need.
      let injected = Set((descriptor["promptInjectedValues"]?.array ?? []).compactMap(\.string))
      let options = (descriptor["options"]?.array ?? []).filter { !injected.contains($0["id"]?.string ?? "") }
      let current = options.first { $0["id"] != nil && $0["id"] == descriptor["currentValue"] } ?? options.first { $0["isDefault"]?.bool == true }
      choices = options.map {
        Choice($0["id"]?.string ?? "", $0["label"]?.string ?? "", isDefault: $0["id"] == current?["id"], description: $0["description"])
      }
    }

    /// nil leaves the ID for the user to type.
    public mutating func apply(_ preset: Preset?) {
      guard let preset else {
        key = ""
        return
      }
      (key, label, isToggle, isOn, description) = (preset.id, preset.label, preset.choices.isEmpty, nil, nil)
      choices = preset.choices.map { Choice($0.0, $0.1, isDefault: $0.0 == preset.standard) }
    }

    /// Only one choice is the default.
    public mutating func setDefault(_ choice: UUID, _ on: Bool) {
      for index in choices.indices { choices[index].isDefault = choices[index].id == choice ? on : on ? false : choices[index].isDefault }
    }

    private var setting: JSON {
      let (id, name) = (SettingsPatch.trimmed(key), SettingsPatch.trimmed(label))
      var result: [String: JSON] = ["id": .string(id), "label": .string(name), "type": isToggle ? "boolean" : "select"]
      result["description"] = description
      if isToggle {
        result["currentValue"] = isOn
        return .object(result)
      }
      result["options"] = .array(choices.map { choice in
        let value = SettingsPatch.trimmed(choice.value)
        let label = SettingsPatch.trimmed(choice.label)
        var option: [String: JSON] = ["id": .string(value), "label": .string(label.isEmpty ? value : label)]
        option["description"] = choice.description
        if choice.isDefault { option["isDefault"] = true }
        return .object(option)
      })
      result["currentValue"] = choices.first(where: \.isDefault).map { .string(SettingsPatch.trimmed($0.value)) }
      return .object(result)
    }

    fileprivate static func settings(_ options: [Option]) -> JSON { .array(options.map(\.setting)) }
  }

  public struct Preset: Sendable, Identifiable {
    public let id: String
    public let label: String
    let choices: [(String, String)]
    let standard: String

    init(_ id: String, _ label: String, _ choices: [(String, String)] = [], standard: String = "medium") {
      (self.id, self.label, self.choices, self.standard) = (id, label, choices, standard)
    }
  }

  public let slug: String
  public var name: String
  public var options: [Option]

  public init(entry: JSON) {
    slug = entry.string ?? entry["slug"]?.string ?? ""
    let name = entry["name"]?.string ?? slug
    self.name = name == slug ? "" : name
    options = (entry["capabilities"]?["optionDescriptors"]?.array ?? []).map(Option.init)
  }

  public mutating func copyOptions(_ capabilities: JSON, driver: String) {
    // Claude's context choices need runtime mappings a custom entry doesn't carry.
    options = (capabilities["optionDescriptors"]?.array ?? [])
      .filter { driver != "claudeAgent" || $0["id"]?.string != "contextWindow" }.map(Option.init)
  }

  public var problem: String? {
    var ids: Set<String> = []
    for (index, option) in options.enumerated() {
      let position = index + 1
      let id = SettingsPatch.trimmed(option.key)
      if id.isEmpty { return "Option \(position) needs an id." }
      guard ids.insert(id).inserted else { return "Option \(position): id \"\(id)\" is used twice." }
      if SettingsPatch.trimmed(option.label).isEmpty { return "Option \(position) needs a label." }
      if option.isToggle { continue }
      if option.choices.isEmpty { return "Option \(position) needs at least one choice." }
      var values: Set<String> = []
      for choice in option.choices {
        let value = SettingsPatch.trimmed(choice.value)
        if value.isEmpty { return "Option \(position) has a choice without a value." }
        guard values.insert(value).inserted else { return "Option \(position): choice \"\(value)\" is used twice." }
      }
    }
    return nil
  }

  /// The saved entry: a bare slug while there is nothing else to keep.
  public var entry: JSON {
    let name = SettingsPatch.trimmed(name)
    let named = !name.isEmpty && name != slug
    if options.isEmpty, !named { return .string(slug) }
    var entry: [String: JSON] = ["slug": .string(slug)]
    if named { entry["name"] = .string(name) }
    if !options.isEmpty { entry["capabilities"] = ["optionDescriptors": Option.settings(options)] }
    return .object(entry)
  }

  /// Why a model can't be added under this ID.
  public static func slugProblem(_ slug: String, models: [ProviderModelList.Model]) -> String? {
    let slug = SettingsPatch.trimmed(slug)
    if slug.isEmpty { return "Enter a model ID." }
    if let known = models.first(where: { $0.slug == slug }) {
      return known.isCustom ? "That custom model is already saved." : "That model is already built in."
    }
    return slug.count > 256 ? "Model IDs must be 256 characters or fewer." : nil
  }

  public static func placeholder(_ driver: String) -> String {
    ["codex": "gpt-6.7-codex-ultra-preview", "claudeAgent": "claude-sonnet-5", "cursor": "claude-sonnet-4-6", "opencode": "openai/gpt-5",
      "githubCopilot": "claude-sonnet-5.6", "pi": "anthropic/claude-sonnet-5"][driver] ?? "model-slug"
  }

  /// The options T3 Code knows how to pass to a driver.
  public static func presets(_ driver: String) -> [Preset] {
    let effort = [("low", "Low"), ("medium", "Medium"), ("high", "High"), ("xhigh", "Extra High")]
    let (fast, thinking) = (Preset("fastMode", "Fast Mode"), Preset("thinking", "Thinking"))
    switch driver {
    case "codex":
      return [Preset("reasoningEffort", "Reasoning", effort), Preset("serviceTier", "Speed", [("default", "Standard"), ("fast", "Fast")], standard: "default")]
    case "claudeAgent": return [Preset("effort", "Reasoning", effort + [("max", "Max")], standard: "high"), fast, thinking]
    case "cursor": return [Preset("reasoning", "Reasoning", effort), fast, thinking]
    case "githubCopilot": return [Preset("reasoningEffort", "Reasoning", effort)]
    case "pi": return [Preset("thinking", "Thinking", [("off", "Off"), ("minimal", "Minimal")] + effort + [("max", "Max")])]
    case "opencode": return [Preset("variant", "Reasoning", effort), Preset("agent", "Agent", [("build", "Build"), ("plan", "Plan")], standard: "build")]
    default: return []
    }
  }
}
