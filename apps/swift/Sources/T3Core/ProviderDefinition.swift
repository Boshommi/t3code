import Foundation

/// What a client knows about a provider driver: its name, mark and settings
/// form (packages/provider-core/src/client.ts). `ProviderDefinitions.swift`
/// holds the generated values.
public struct ProviderDefinition: Sendable {
  public struct Field: Sendable, Identifiable {
    public let key: String
    public let title: String
    public let description: String?
    public let placeholder: String
    /// `clearWhenEmpty: "persist"` keeps an empty string instead of removing the key.
    public let persistEmpty: Bool
    public let short: Bool
    /// Decides how the provider signs in, so it goes with the account.
    public let signIn: Bool
    public let secret: Bool
    public let acceptsSecretReference: Bool
    public let options: [(value: String, label: String)]
    let visibleWhen: (key: String, values: [String])?
    public var id: String { key }

    public init(
      key: String, title: String, description: String? = nil, placeholder: String = "", persistEmpty: Bool = false,
      short: Bool = false, signIn: Bool = false, secret: Bool = false, acceptsSecretReference: Bool = false,
      options: [(String, String)] = [], visibleWhen: (String, [String])? = nil
    ) {
      self.key = key
      self.title = title
      self.description = description
      self.placeholder = placeholder
      self.persistEmpty = persistEmpty
      self.short = short
      self.signIn = signIn
      self.secret = secret
      self.acceptsSecretReference = acceptsSecretReference
      self.options = options.map { (value: $0.0, label: $0.1) }
      self.visibleWhen = visibleWhen.map { (key: $0.0, values: $0.1) }
    }
  }

  /// An environment variable that can stand in for signing in.
  public struct SignInKey: Sendable {
    public let name: String
    public let label: String
    public let description: String?
    public let placeholder: String
    /// The button that switches to the key.
    public let action: String
    /// The account row's text while neither is set.
    public let choice: String

    public init(name: String, label: String, description: String?, placeholder: String, action: String, choice: String) {
      self.name = name
      self.label = label
      self.description = description
      self.placeholder = placeholder
      self.action = action
      self.choice = choice
    }
  }

  public let driver: String
  public let label: String
  public let badge: String?
  public let featured: Bool
  public let enabledByDefault: Bool
  public let registryAgentIds: [String]
  public let installCommand: String?
  public let signInKey: SignInKey?
  let fields: [Field]
  let localFields: [Field]
  public let lightMark: String?
  public let darkMark: String?

  public static func find(_ driver: String) -> ProviderDefinition? { byDriver[driver] }
  private static let byDriver = Dictionary(uniqueKeysWithValues: all.map { ($0.driver, $0) })

  /// The settings a config shows: an ACP agent run from a command has its own,
  /// and some depend on the value of another (`visibleWhen`).
  public func visibleFields(_ config: JSON?) -> [Field] {
    let shown = !localFields.isEmpty && config?["source"]?.string == "local" ? localFields : fields
    return shown.filter { field in
      guard let condition = field.visibleWhen else { return true }
      let stored = config?[condition.key]?.string ?? ""
      let value = stored.isEmpty ? shown.first { $0.key == condition.key }?.options.first?.value ?? "" : stored
      return condition.values.contains(value)
    }
  }
}

/// newProvider.ts and providerInstanceIds.ts: ids, names and the instance Add
/// provider creates.
public enum NewProvider {
  /// Codex and Claude run before anyone configures them, so their ids are always taken.
  public static func takenIds(_ settings: JSON) -> Set<String> {
    Set(["codex", "claudeAgent"]).union((settings["providerInstances"]?.object ?? [:]).keys)
  }

  /// `deriveInstanceId`: the driver and a 48-character slug of the label.
  static func derive(_ driver: String, _ label: String) -> String {
    let slug = label.lowercased().replacing(/[^a-z0-9]+/, with: "_").trimmingCharacters(in: CharacterSet(charactersIn: "_"))
      .prefix(48)
    return slug.isEmpty ? "" : "\(driver)_\(slug)"
  }

  /// `newProviderInstanceId`: follows the label, with `_2`, `_3`… until it is free.
  public static func id(driver: String, label: String, taken: Set<String>) -> String {
    let fallback = driver == "acpRegistry" ? "acpRegistry_custom" : driver
    let derived = label == ProviderDefinition.find(driver)?.label ? "" : derive(driver, label)
    let base = derived.isEmpty ? fallback : derived
    guard taken.contains(base) else { return base }
    var suffix = 2
    while true {
      let candidate = "\(base.prefix(64 - "_\(suffix)".count))_\(suffix)"
      if !taken.contains(candidate) { return candidate }
      suffix += 1
    }
  }

  /// `defaultNewProviderName`: "Claude 2" while the default account has "Claude".
  public static func defaultName(_ driver: String, taken: Set<String>) -> String {
    let label = ProviderDefinition.find(driver)?.label ?? driver
    let id = id(driver: driver, label: label, taken: taken)
    return label + id.dropFirst(driver.count).replacingOccurrences(of: "_", with: " ")
  }

  public static func idProblem(_ id: String, taken: Set<String>) -> String? {
    if id.isEmpty { return "Enter an ID." }
    if id.count > 64 { return "Use 64 characters or fewer for the ID." }
    if id.wholeMatch(of: /[a-zA-Z][a-zA-Z0-9_-]*/) == nil {
      return "Start the ID with a letter, then use only letters, digits, '-', or '_'."
    }
    return taken.contains(id) ? "Another provider already uses the ID \(id). Choose a different one." : nil
  }

  /// `newProviderInstance` then `withClaudeAccountFolder`: Codex added by name
  /// uses its own CLI, and a Claude account without a folder of its own gets one
  /// that shares conversations with the default folder.
  public static func instance(
    driver: String, id: String, label: String, accentColor: String? = nil, config: [String: JSON] = [:],
    environment: [JSON] = []
  ) -> JSON {
    var config = config
    if driver == "codex" { config["setupMode"] = "existing" }
    let blank = { (key: String) in SettingsPatch.trimmed(config[key]?.string ?? "").isEmpty }
    if driver == "claudeAgent", blank("homePath"), blank("shadowHomePath"),
      !environment.contains(where: { $0["name"]?.string == "CLAUDE_CONFIG_DIR" })
    {
      config["shadowHomePath"] = .string("~/.claude-t3/\(id)")
    }
    var instance: [String: JSON] = ["driver": .string(driver), "enabled": true]
    let name = SettingsPatch.trimmed(label)
    if !name.isEmpty { instance["displayName"] = .string(name) }
    if let accent = SettingsPatch.normalizedAccentColor(accentColor) { instance["accentColor"] = .string(accent) }
    if !config.isEmpty { instance["config"] = .object(config) }
    if !environment.isEmpty { instance["environment"] = .array(environment) }
    return .object(instance)
  }
}

/// `ProviderInstanceEnvironmentVariable` payloads.
public enum ProviderEnvironment {
  /// A new value, or one the server still holds (`redacted`).
  public static func variable(_ name: String, value: String, sensitive: Bool, redacted: Bool? = nil) -> JSON {
    var entry: [String: JSON] = ["name": .string(name), "value": .string(value), "sensitive": .bool(sensitive)]
    entry["valueRedacted"] = redacted.map(JSON.bool)
    return .object(entry)
  }

  /// A variable read from a secret provider: always sensitive, with no value of its own.
  public static func variable(_ name: String, secret: JSON) -> JSON {
    ["name": .string(name), "value": "", "sensitive": true, "secret": secret]
  }

  public static func setting(_ environment: [JSON], _ name: String, to variable: JSON?) -> [JSON] {
    environment.filter { $0["name"]?.string != name } + (variable.map { [$0] } ?? [])
  }

  public static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[a-zA-Z_][a-zA-Z0-9_]*/) != nil }
}
