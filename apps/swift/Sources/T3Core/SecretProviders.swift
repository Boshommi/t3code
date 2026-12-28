import Foundation

/// What stops a secret provider from being saved, one message for each field.
public struct SecretProviderProblems: Error, Equatable {
  public var name: String?
  public var account: String?
}

extension SettingsPatch {
  /// `secretProviderFromDraft`: the id is a slug of the name, readable in settings.json.
  public static func secretProvider(id: String?, name: String, account: String, taken: Set<String>) -> Result<JSON, SecretProviderProblems> {
    let name = trimmed(name)
    let account = trimmed(account)
    var problems = SecretProviderProblems()
    if name.isEmpty { problems.name = "Enter a name." }
    if account.isEmpty {
      problems.account = "Enter the 1Password account."
    } else if account.count > 253 || account.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) == nil {
      problems.account = "1Password account must be a shorthand, sign-in address, or ID with no spaces."
    }
    let dashes = CharacterSet(charactersIn: "-")
    var key = id ?? String(
      name.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: dashes).prefix(64)
    ).trimmingCharacters(in: dashes)
    if key.isEmpty {
      // Names with no Latin letter or digit take the first free generic id.
      key = "one-password"
      var n = 2
      while taken.contains(key) {
        key = "one-password-\(n)"
        n += 1
      }
    }
    if id == nil, problems.name == nil, taken.contains(key) { problems.name = "A secret provider with this name exists." }
    guard problems == SecretProviderProblems() else { return .failure(problems) }
    return .success(set("secretProviders", [key: [
      "kind": "one_password", "label": .string(name), "config": ["account": .string(account)],
    ]]))
  }
}

/// SecretsSettings.logic.ts `secretProviderUses`: a readable name for each setting that reads from a secret provider.
public enum SecretProviderUses {
  public static func list(_ settings: JSON, provider: String) -> [String] {
    let reads = { (value: JSON?) in value?["reference"]?.string != nil && value?["provider"]?.string == provider }
    let entries = { (key: String) in (settings[key]?.object ?? [:]).sorted { $0.key < $1.key } }
    let fields = { (owner: String, value: JSON?, titles: [ProviderDefinition.Field]) in
      (value?.object ?? [:]).sorted { $0.key < $1.key }.filter { reads($0.value) }.map { key, _ in
        "\(owner) · \(titles.first { $0.key == key }?.title ?? title(key))"
      }
    }
    // A host's own tokens are keyed by hostname, one level down.
    let nested = { (owner: String, value: JSON?) in
      (value?.object ?? [:]).sorted { $0.key < $1.key }.flatMap { _, map in
        (map.object ?? [:]).sorted { $0.key < $1.key }.filter { reads($0.value) }.map { "\(owner) · \($0.key)" }
      }
    }
    var uses: [String] = []
    for (id, instance) in entries("providerInstances") {
      let definition = ProviderDefinition.find(instance["driver"]?.string ?? "")
      let owner = instance["displayName"]?.string ?? definition?.label ?? id
      uses += fields(owner, instance["config"], definition?.fields ?? [])
      uses += (instance["environment"]?.array ?? []).filter { reads($0["value"]) }.map { "\(owner) · \($0["name"]?.string ?? "")" }
    }
    for definition in SourceControlDefinition.all {
      let host = settings["sourceControlHosts"]?[definition.kind]
      uses += fields(definition.label, host, definition.fields) + nested(definition.label, host)
    }
    for (id, source) in entries("usageLimitSources") { uses += fields(source["label"]?.string ?? source["url"]?.string ?? id, source, []) }
    for (id, generator) in entries("textGenerators") { uses += fields(generator["label"]?.string ?? generator["baseUrl"]?.string ?? id, generator, []) }
    for key in ["easDeviceHosts", "simlockDeviceHosts"] {
      for host in settings[key]?.array ?? [] { uses += fields(host["label"]?.string ?? "", host, []) }
    }
    let voices = [("openai", "OpenAI"), ("xai", "Grok Voice Transcribe"), ("openrouter", "OpenRouter"), ("elevenlabs", "ElevenLabs")]
    return uses + voices.filter { reads(settings["cloudSpeechCredentials"]?[$0.0]) }.map { "Voice · \($0.1)" }
  }

  /// A field's key as words: "agentToken" is "Agent Token".
  private static func title(_ key: String) -> String {
    let words = key.replacing(/([a-z0-9])([A-Z])/) { "\($0.output.1) \($0.output.2)" }
    return words.prefix(1).uppercased() + words.dropFirst()
  }
}
