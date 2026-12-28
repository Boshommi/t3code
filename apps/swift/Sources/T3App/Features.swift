import AppKit
import Foundation
import T3Core
import T3Net
import UniformTypeIdentifiers

/// One provider instance and its models, from `server.getConfig` → `providers`.
struct ProviderOption: Identifiable, Equatable {
  struct Model: Identifiable, Equatable {
    let id: String
    let name: String
    let options: [OptionDescriptor]
    var isDefault = false
    /// The name in tight places, without its family or vendor.
    var shortName = ""
    var isCustom = false
    var isLegacy = false
  }

  /// A model option from `capabilities.optionDescriptors` (select or boolean).
  struct OptionDescriptor: Identifiable, Equatable {
    let id: String
    let label: String
    let choices: [(id: String, label: String)]?
    let defaultValue: JSON
    /// modelTraits.ts `isReasoningControl`.
    let isReasoning: Bool
    /// The choice marked as the default.
    var defaultChoice: String?
    var descriptions: [String: String] = [:]
    /// Choices typed into the prompt instead of sent as a value, such as Ultrathink.
    let promptInjected: Set<String>
    var pickable: [(id: String, label: String)] { (choices ?? []).filter { !promptInjected.contains($0.id) } }

    static let reasoningIds: Set<String> = [
      "reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort", "thinking_level", "thought_level", "thinking",
    ]

    static func == (left: Self, right: Self) -> Bool {
      left.id == right.id && left.label == right.label && left.defaultValue == right.defaultValue
        && left.choices?.map(\.id) == right.choices?.map(\.id)
    }

    init?(_ descriptor: JSON) {
      guard let id = descriptor["id"]?.string else { return nil }
      self.id = id
      label = descriptor["label"]?.string ?? id
      isReasoning = Self.reasoningIds.contains(id) || descriptor["role"]?.string == "reasoning"
      promptInjected = Set((descriptor["promptInjectedValues"]?.array ?? []).compactMap(\.string))
      switch descriptor["type"]?.string {
      case "select":
        let options = descriptor["options"]?.array ?? []
        choices = options.compactMap { option in
          option["id"]?.string.map { ($0, option["label"]?.string ?? $0) }
        }
        let fallback = options.first { $0["isDefault"]?.bool == true }?["id"] ?? options.first?["id"]
        defaultValue = descriptor["currentValue"] ?? fallback ?? .null
        defaultChoice = options.first { $0["isDefault"]?.bool == true }?["id"]?.string
        for option in options { if let id = option["id"]?.string { descriptions[id] = option["description"]?.string } }
      case "boolean":
        choices = nil
        defaultValue = descriptor["currentValue"] ?? .bool(false)
      default:
        return nil
      }
    }
  }

  let id: String
  let name: String
  let ready: Bool
  let models: [Model]
  /// Provider skills (`$name`) and slash commands (`/name`) for the composer.
  var skills: [(name: String, detail: String)] = []
  var commands: [(name: String, detail: String)] = []
  /// `codex`, `claudeAgent`, …; picks the provider mark.
  var driver = ""
  /// `isProviderAvailable`: a provider still probing is selectable, one marked unavailable is not.
  var available = true
  var status = ""
  /// Instances sharing a group continue each other's provider threads without a handoff.
  var continuationGroup: String?
  /// The account's `usageLimits`, for the low-quota notices.
  var limits: JSON?

  /// providerModels.ts `getDefaultServerModel`.
  var defaultModel: Model? { models.first(where: \.isDefault) ?? models.first }

  static func == (left: ProviderOption, right: ProviderOption) -> Bool {
    left.id == right.id && left.name == right.name && left.ready == right.ready && left.models == right.models
      && left.available == right.available && left.limits == right.limits && left.status == right.status
      && left.skills.map(\.name) == right.skills.map(\.name) && left.commands.map(\.name) == right.commands.map(\.name)
  }

  static func catalog(_ config: JSON) -> [ProviderOption] {
    (config["providers"]?.array ?? []).compactMap { provider in
      guard provider["enabled"]?.bool != false, let id = provider["instanceId"]?.string else { return nil }
      let models = (provider["models"]?.array ?? []).compactMap { model -> Model? in
        guard let slug = model["slug"]?.string else { return nil }
        let options = (model["capabilities"]?["optionDescriptors"]?.array ?? []).compactMap(OptionDescriptor.init)
        let name = model["name"]?.string ?? slug
        return Model(
          id: slug, name: name, options: options,
          isDefault: model["isDefault"]?.bool == true && model["isCustom"]?.bool != true,
          shortName: model["shortName"]?.string ?? ModelNames.short(name, driver: provider["driver"]?.string ?? ""),
          isCustom: model["isCustom"]?.bool == true, isLegacy: model["isLegacy"]?.bool == true)
      }
      var option = ProviderOption(
        id: id, name: provider["displayName"]?.string ?? id,
        ready: provider["status"]?.string == "ready" && provider["installed"]?.bool != false,
        models: models)
      option.driver = provider["driver"]?.string ?? ""
      option.limits = provider["usageLimits"]
      if AppModel.scriptedComposer == "limit" {
        let reset = JSON.string(Date(timeIntervalSinceNow: 7500).ISO8601Format())
        option.limits = ["windows": [["id": "w", "kind": "weekly", "label": "Weekly", "usedPercent": 88, "resetsAt": reset]]]
      }
      option.available = provider["availability"]?.string != "unavailable"
      option.status = provider["status"]?.string ?? ""
      option.continuationGroup = provider["continuation"]?["groupKey"]?.string
      option.skills = (provider["skills"]?.array ?? []).compactMap { skill in
        guard skill["enabled"]?.bool != false, let name = skill["name"]?.string else { return nil }
        return (name, skill["shortDescription"]?.string ?? skill["description"]?.string ?? "")
      }
      option.commands = (provider["slashCommands"]?.array ?? []).compactMap { command in
        command["name"]?.string.map { ($0, command["description"]?.string ?? "") }
      }
      return option
    }
  }
}

/// Model, runtime mode and interaction mode for the next turn.
struct ComposerSettings: Equatable {
  var modelSelection: JSON
  var runtimeMode: String
  var interactionMode: String

  static let runtimeModes: [(id: String, label: String)] = [
    ("approval-required", "Ask for approval"),
    ("auto-accept-edits", "Auto-accept edits"),
    ("auto", "Auto"),
    ("full-access", "Full access"),
  ]

  var instanceId: String { modelSelection["instanceId"]?.string ?? "" }
  var model: String { modelSelection["model"]?.string ?? "" }

  func descriptors(in providers: [ProviderOption]) -> [ProviderOption.OptionDescriptor] {
    providers.first { $0.id == instanceId }?.models.first { $0.id == model }?.options ?? []
  }

  func value(of descriptor: ProviderOption.OptionDescriptor) -> JSON {
    modelSelection["options"]?.array?.first { $0["id"]?.string == descriptor.id }?["value"]
      ?? descriptor.defaultValue
  }

  /// The model selection with one option replaced (`options: [{id, value}]`).
  func setting(option id: String, to value: JSON) -> JSON {
    var options = (modelSelection["options"]?.array ?? []).filter { $0["id"]?.string != id }
    options.append(["id": .string(id), "value": value])
    return modelSelection.setting("options", .array(options))
  }

  func label(in providers: [ProviderOption]) -> String {
    let provider = providers.first { $0.id == instanceId }
    let model = provider?.models.first { $0.id == self.model }?.name ?? self.model
    return model.isEmpty ? "Choose model" : model
  }

  /// The resolved default model while its provider is selectable, else the
  /// first ready provider's default model (ChatView.logic.ts
  /// `resolveComposerProviderSelection` + providerModels.ts `getDefaultServerModel`).
  static func defaults(_ defaults: NewThreadDefaults, providers: [ProviderOption]) -> ComposerSettings {
    ComposerSettings(
      modelSelection: defaultModel(defaults.modelSelection, providers: providers) ?? .object([:]),
      runtimeMode: defaults.runtimeMode, interactionMode: "default")
  }

  static func defaultModel(_ configured: JSON?, providers: [ProviderOption]) -> JSON? {
    if let configured, let provider = providers.first(where: { $0.id == configured["instanceId"]?.string }),
      provider.available
    {
      let model = configured["model"]?.string ?? ""
      if provider.models.isEmpty || provider.models.contains(where: { $0.id == model }) { return configured }
      return provider.defaultModel.map { ["instanceId": .string(provider.id), "model": .string($0.id)] }
    }
    let provider =
      providers.first { $0.ready && $0.available && $0.defaultModel != nil }
      ?? providers.first { $0.available && $0.status != "error" && $0.defaultModel != nil }
    return provider.flatMap { provider in
      provider.defaultModel.map { ["instanceId": .string(provider.id), "model": .string($0.id)] }
    }
  }

  /// Picking `model` of `provider`. Options of the same instance that the new
  /// model also offers carry over, as the web's draft store keeps them per instance.
  func switching(to model: ProviderOption.Model, of provider: ProviderOption) -> JSON {
    let selection: JSON = ["instanceId": .string(provider.id), "model": .string(model.id)]
    guard provider.id == instanceId else { return selection }
    let kept = (modelSelection["options"]?.array ?? []).filter { option in
      guard let descriptor = model.options.first(where: { $0.id == option["id"]?.string }) else { return false }
      guard let choices = descriptor.choices else { return option["value"]?.bool != nil }
      return choices.contains { $0.id == option["value"]?.string }
    }
    return kept.isEmpty ? selection : selection.setting("options", .array(kept))
  }

  init(modelSelection: JSON, runtimeMode: String, interactionMode: String) {
    self.modelSelection = modelSelection
    self.runtimeMode = runtimeMode
    self.interactionMode = interactionMode
  }

  init?(thread: JSON?) {
    guard let thread, let selection = thread["modelSelection"] else { return nil }
    self.init(
      modelSelection: selection,
      runtimeMode: thread["runtimeMode"]?.string ?? "full-access",
      interactionMode: thread["interactionMode"]?.string ?? "default")
  }
}

/// packages/client-runtime/src/operations/threadTitle.ts `deriveThreadTitleSeed`
/// for plain-text prompts.
func threadTitleSeed(_ text: String, images: Int = 0) -> String {
  let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  if normalized.isEmpty, images > 0 { return images == 1 ? "Attached image" : "Attached images" }
  guard !normalized.isEmpty else { return "New thread" }
  let utf16 = Array(normalized.utf16)
  return utf16.count <= 50 ? normalized : String(decoding: utf16[..<50], as: UTF16.self) + "..."
}

/// A checkpoint the diff and restore actions can target.
struct CheckpointSummary: Equatable {
  let scopeId: String
  let runId: String?
  let turnCount: Int
  let status: String
  let capturedAt: String?

  static func byId(_ projection: JSON) -> [String: CheckpointSummary] {
    var result: [String: CheckpointSummary] = [:]
    for checkpoint in projection["checkpoints"]?.array ?? [] {
      guard let id = checkpoint.id, let ordinal = checkpoint["appRunOrdinal"]?.number,
        !(checkpoint["runId"] ?? .null).isNull
      else { continue }
      result[id] = CheckpointSummary(
        scopeId: checkpoint["scopeId"]?.string ?? "", runId: checkpoint["runId"]?.string, turnCount: Int(ordinal),
        status: checkpoint["status"]?.string ?? "ready", capturedAt: checkpoint["capturedAt"]?.string)
    }
    return result
  }
}

/// A file or image picked, dropped or pasted into the composer, before upload.
struct ImageDraft: Identifiable, Equatable {
  let id = UUID()
  let name: String
  let mimeType: String
  let data: Data
  /// A window capture's `SnapShotSource` (app, window title, accessible text).
  var source: JSON?
  /// The attachment record of a file already on the server (a restored saved prompt); `data` is empty.
  var uploaded: JSON?
  var byteCount: Int { uploaded?["sizeBytes"]?.int ?? data.count }

  static let maxImageBytes = 10 * 1024 * 1024
  static let maxFileBytes = 50 * 1024 * 1024
  /// PROVIDER_SEND_TURN_SUPPORTED_IMAGE_MIME_TYPES; other images go as files.
  static let imageTypes: Set<String> = ["image/gif", "image/jpeg", "image/png", "image/webp"]

  var isImage: Bool { Self.imageTypes.contains(mimeType) }

  init?(url: URL) {
    let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let limit = Self.imageTypes.contains(mimeType) ? Self.maxImageBytes : Self.maxFileBytes
    // Checked before reading, so a huge file is never loaded into memory.
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit,
      let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= limit
    else { return nil }
    self.init(name: url.lastPathComponent, mimeType: mimeType, data: data)
  }

  init(name: String, mimeType: String, data: Data) {
    self.name = String(name.prefix(255))
    self.mimeType = mimeType
    self.data = data
  }
}

/// attachmentUploadQueue.ts: mint a signed upload URL, POST the bytes, and
/// return the attachment record the message carries.
func uploadAttachments(_ drafts: [ImageDraft], connection: RpcConnection) async throws -> [JSON] {
  var records: [JSON] = []
  for draft in drafts {
    if let uploaded = draft.uploaded {
      records.append(uploaded)
      continue
    }
    var input: [String: JSON] = [
      "name": .string(draft.name), "mimeType": .string(draft.mimeType), "sizeBytes": .number(Double(draft.data.count)),
    ]
    if !draft.isImage { input["type"] = "file" }
    let minted = try await connection.call("attachments.createUploadUrl", payload: .object(input))
    guard let id = minted["attachmentId"]?.string, let relative = minted["relativeUrl"]?.string,
      let url = connection.resolve(relative)
    else { throw RpcError.failure(minted) }
    try await connection.upload(draft.data, to: url, contentType: draft.mimeType)
    var record: [String: JSON] = [
      "type": .string(draft.isImage ? "image" : "file"), "id": .string(id), "name": .string(draft.name),
      "mimeType": .string(draft.mimeType), "sizeBytes": .number(Double(draft.data.count)),
    ]
    if let source = draft.source { record["source"] = source }
    records.append(.object(record))
  }
  return records
}

/// Signed preview URLs for attachments (`assets.createUrl`), cached per id.
@MainActor
enum AttachmentImages {
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 64
    return cache
  }()

  static func image(id: String, name: String, mimeType: String, connection: RpcConnection) async -> NSImage? {
    if let hit = cache.object(forKey: id as NSString) { return hit }
    guard let data = try? await data(id: id, name: name, mimeType: mimeType, connection: connection), let image = NSImage(data: data)
    else { return nil }
    cache.setObject(image, forKey: id as NSString)
    return image
  }

  /// The attachment's bytes.
  static func data(id: String, name: String, mimeType: String, connection: RpcConnection) async throws -> Data {
    let result = try await connection.call(
      "assets.createUrl",
      payload: [
        "resource": [
          "_tag": "attachment", "attachmentId": .string(id), "fileName": .string(name),
          "mimeType": .string(mimeType), "disposition": "inline",
        ]
      ])
    guard let relative = result["relativeUrl"]?.string, let url = connection.resolve(relative) else { throw URLError(.badServerResponse) }
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 300 else { throw URLError(.badServerResponse) }
    return data
  }
}

/// What the composer needs from the app to complete `@`, `$`, `/` and past prompts.
@MainActor
struct ComposerAssist {
  /// The environment, for mentions, commands and saved keys.
  var app: AppModel?
  var searchFiles: (String) async -> [String] = { _ in [] }
  var recentPrompts: () async -> [String] = { [] }
}

/// A completion the composer offers for the token being typed.
struct ComposerSuggestion: Identifiable, Equatable {
  let id: String
  let label: String
  let detail: String
  /// Replaces the token being typed.
  let insert: String
  var mark: Mark?
  /// What the message carries for `insert`, which the draft shows instead.
  var serialized: String?
  /// Runs instead of inserting.
  var command: String?

  enum Mark: Equatable {
    case file(String), project(String), provider(String), lucide(Lucide)
  }
}

enum ComposerTokens {
  /// The word being typed at the end of the draft, if it starts a token.
  static func activeToken(_ draft: String) -> (sigil: Character, query: String, range: Range<String.Index>)? {
    guard let last = draft.last, !last.isWhitespace else { return nil }
    let start = draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) } ?? draft.startIndex
    let word = draft[start...]
    guard let sigil = word.first, "@$/".contains(sigil) else { return nil }
    // Slash commands only open a message.
    if sigil == "/", draft[..<start].contains(where: { !$0.isWhitespace }) { return nil }
    return (sigil, String(word.dropFirst()), start..<draft.endIndex)
  }

  /// composerInlineTokens.ts MENTION_TOKEN_REGEX: quote paths with spaces.
  static func mention(_ path: String) -> String {
    guard path.contains(where: { $0.isWhitespace || $0 == "@" || $0 == "\"" }) else { return "@\(path) " }
    let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "@\"\(escaped)\" "
  }

  /// composerPromptSuggestions.ts `findPromptCompletion`.
  static func completion(_ corpus: [String], typed: String) -> String? {
    guard typed.trimmingCharacters(in: .whitespaces).count >= 3 else { return nil }
    let lower = typed.lowercased()
    guard let match = corpus.first(where: { $0.count > typed.count && $0.lowercased().hasPrefix(lower) }) else { return nil }
    return String(match.dropFirst(typed.count))
  }

  /// Every term must appear; earlier matches rank higher; ties keep recency.
  static func search(_ corpus: [String], query: String, limit: Int) -> [String] {
    let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else { return Array(corpus.prefix(limit)) }
    let scored = corpus.enumerated().compactMap { index, prompt -> (Int, Int, String)? in
      let lower = prompt.lowercased()
      var score = 0
      for term in terms {
        guard let range = lower.range(of: term) else { return nil }
        score += lower.distance(from: lower.startIndex, to: range.lowerBound)
      }
      return (score, index, prompt)
    }
    return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(limit).map(\.2)
  }
}
