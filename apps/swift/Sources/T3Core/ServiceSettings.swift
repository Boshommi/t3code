import Foundation

/// The secret to send when an entry is saved with `url` (secretRequest.ts `secretForUrl`). The server sends a saved
/// secret only to the address it was saved for, so the form asks again when that changes.
public struct SecretForURL {
  public let value: JSON
  public let stored: Bool
  public let leftBehind: Bool
  public let refused: Bool
  public var isEmpty: Bool { value.string == "" }

  /// `entered` is the text typed, or a `{provider, reference}`.
  public init(savedURL: String?, saved: JSON?, url: String, entered: JSON) {
    let moved = savedURL != nil && savedURL != url
    // A stored value arrives as a marker, and sending the marker back keeps it.
    let kept = savedURL != nil && !moved ? saved?.string ?? "" : ""
    value = entered.string == "" ? .string(kept) : entered
    stored = !kept.isEmpty
    leftBehind = moved && saved != nil && saved?.string != ""
    refused = moved && entered["reference"] != nil && entered["reference"] == saved?["reference"] && entered["provider"] == saved?["provider"]
  }
}

public func urlHost(_ url: String) -> String? {
  guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty else { return nil }
  let usual = ["http": 80, "https": 443][components.scheme?.lowercased() ?? ""]
  return host.lowercased() + (components.port.flatMap { $0 == usual ? nil : ":\($0)" } ?? "")
}

private func isWebURL(_ url: String) -> Bool {
  guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
  return urlHost(url) != nil && parts.user == nil && parts.password == nil
}

private func freeId(_ base: String, _ taken: (String) -> Bool) -> String {
  guard taken(base) else { return base }
  var suffix = 2
  while taken("\(base)-\(suffix)") { suffix += 1 }
  return "\(base)-\(suffix)"
}

/// usageSources.ts: the hubs and endpoints usage limits are read from.
public enum UsageSource {
  public static func kindLabel(_ kind: String) -> String { kind == "http" ? "HTTP quota source" : "CLIProxyAPI hub" }

  public static func name(label: String?, url: String) -> String {
    let label = SettingsPatch.trimmed(label ?? "")
    return label.isEmpty ? urlHost(url) ?? url : label
  }

  /// The ID of the same source, or one no other uses.
  public static func id(url: String, kind: String, sources: [String: JSON]) -> String {
    if let saved = sources.first(where: { $1["kind"]?.string == kind && $1["url"]?.string == url }) { return saved.key }
    let slug = (urlHost(url) ?? url).lowercased().replacing(/[^a-z0-9.-]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return freeId("\(kind)-\(slug.isEmpty ? "source" : slug)") { sources[$0] != nil }
  }

  public static func urlProblem(_ url: String) -> String? {
    if url.isEmpty { return "Enter the address." }
    return isWebURL(url) ? nil : "Enter an http:// or https:// URL without a user name or password."
  }

  /// Another source already reads this address.
  public static func duplicate(url: String, kind: String, sources: [String: JSON], except: String?) -> String? {
    let taken = sources.first { $0 != except && $1["kind"]?.string == kind && $1["url"]?.string == url }?.value
    return taken.map { "\(name(label: $0["label"]?.string, url: url)) already uses this URL." }
  }

  public static func keyProblem(kind: String, _ key: SecretForURL) -> String? {
    if key.refused { return "This secret was saved for the old URL. Pick another one, or remove this source and add it again." }
    if kind == "http" || !key.isEmpty { return nil }
    return key.leftBehind ? keyNote(kind) : "Enter the management key."
  }

  public static func keyNote(_ kind: String) -> String {
    kind == "http" ? "The saved token isn't sent to a new URL. Enter it again if the new URL needs it."
      : "The saved key isn't sent to a new URL. Enter it again."
  }

  public static func config(kind: String, label: String, url: String, key: JSON, enabled: Bool) -> JSON {
    let source: JSON = ["kind": .string(kind), "url": .string(url), "managementKey": key, "enabled": .bool(enabled)]
    let label = SettingsPatch.trimmed(label)
    return label.isEmpty ? source : source.setting("label", .string(label))
  }
}

/// textGenerators.ts: model APIs that only write text.
public enum TextGenerator {
  public struct Preset: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let kind: String
    public let baseURL: String
  }

  public static let presets = [
    Preset(id: "openai", label: "OpenAI", kind: "openaiCompatible", baseURL: "https://api.openai.com/v1"),
    Preset(id: "openrouter", label: "OpenRouter", kind: "openaiCompatible", baseURL: "https://openrouter.ai/api/v1"),
    Preset(id: "anthropic", label: "Anthropic", kind: "anthropic", baseURL: "https://api.anthropic.com/v1"),
    Preset(id: "custom", label: "Custom (OpenAI-compatible)", kind: "openaiCompatible", baseURL: ""),
  ]

  public static func name(_ config: JSON) -> String {
    if let label = config["label"]?.string, !label.isEmpty { return label }
    let url = config["baseUrl"]?.string ?? ""
    return presets.first { $0.baseURL == url && $0.kind == config["kind"]?.string }?.label ?? urlHost(url) ?? url
  }

  /// The service it reaches: "anthropic", "openrouter", "openai", "ollama" or "openaiCompatible".
  public static func brand(kind: String, baseURL: String) -> String {
    if kind == "anthropic" { return "anthropic" }
    let parts = URLComponents(string: baseURL)
    let host = parts?.host?.lowercased() ?? ""
    if host == "openrouter.ai" || host.hasSuffix(".openrouter.ai") { return "openrouter" }
    if host == "api.openai.com" { return "openai" }
    return parts?.port == 11434 || host.contains("ollama") ? "ollama" : "openaiCompatible"
  }

  /// Selections name a generator like a provider instance, so its id must differ from all of those.
  public static func newId(_ base: String, settings: JSON, live: [JSON]) -> String {
    let taken = Set((settings["providerInstances"]?.object ?? [:]).keys).union((settings["textGenerators"]?.object ?? [:]).keys)
      .union(live.compactMap { $0["instanceId"]?.string }).union(ProviderDefinition.all.map(\.driver))
    return freeId(base, taken.contains)
  }

  public static func isBaseURL(_ url: String) -> Bool {
    guard isWebURL(url), let parts = URLComponents(string: url) else { return false }
    return parts.query == nil && parts.fragment == nil
  }

  public static func keyProblem(_ key: SecretForURL, required: Bool) -> String? {
    if key.refused { return "This secret was saved for the old URL. Pick another one, or remove this generator and add it again." }
    return required && key.isEmpty ? "Enter the API key." : nil
  }

  public static let keyNote = "The saved key isn't sent to a new URL. Enter it again if the new URL needs it."

  public static func config(kind: String, label: String, baseURL: String, key: JSON, enabled: Bool) -> JSON {
    let config: JSON = ["kind": .string(kind), "baseUrl": .string(baseURL), "apiKey": key, "enabled": .bool(enabled)]
    let label = SettingsPatch.trimmed(label)
    return label.isEmpty ? config : config.setting("label", .string(label))
  }
}

extension SettingsPatch {
  /// `update` changes a generator only while it exists; older servers take the plain entry.
  public static func textGenerator(id: String, _ config: JSON?, update: Bool = false) -> JSON {
    set("textGenerators", [id: config.map { update ? ["update": $0] : $0 } ?? .null])
  }

  static var serviceCatalog: [JSON] {
    let config = TextGenerator.config(kind: "openaiCompatible", label: " Local ", baseURL: "http://localhost:11434/v1", key: "", enabled: true)
    let reference: JSON = ["provider": "work", "reference": "op://Private/OpenAI/key"]
    return [
      textGenerator(id: "custom", config), textGenerator(id: "custom", config, update: true), textGenerator(id: "custom", nil),
      textGenerator(id: "openai", TextGenerator.config(kind: "openaiCompatible", label: "", baseURL: "https://api.openai.com/v1", key: reference, enabled: false)),
      usageLimitSource(
        id: UsageSource.id(url: "https://hub.example.ts.net:8318", kind: "cliproxy", sources: [:]),
        UsageSource.config(kind: "cliproxy", label: "Team hub", url: "https://hub.example.ts.net:8318", key: "secret", enabled: true)),
      usageLimitSource(
        id: "http-example.com", UsageSource.config(kind: "http", label: "", url: "https://example.com/quota.json", key: "", enabled: false)),
      removeUsageLimitSource("cliproxy-hub.example.ts.net-8318"),
    ]
  }
}
