import Foundation

/// SourceControlAccountSettings.logic.ts: the logins a host has on the server, and which one acts where.
public struct HostAccounts: Identifiable, Sendable {
  public struct Broken: Identifiable, Sendable {
    public let account: String
    public let error: String?
    public var id: String { account }
  }

  /// A saved rule: an owner's or a repository's own login.
  public struct Override: Identifiable, Sendable {
    public let isOwner: Bool
    public let name: String
    public let account: String
    public var id: String { "\(isOwner ? "owner" : "repository"):\(name)" }
  }

  /// A project's repository on a host, as its remote spells it.
  public struct Repository: Sendable {
    public let host: String
    public let owner: String
    public let name: String

    /// `projectRepositoryOn`.
    public init?(_ project: JSON?, kind: String) {
      let identity = project?["repositoryIdentity"]
      guard identity?["provider"]?.string == kind, let owner = identity?["owner"]?.string.map(SettingsPatch.trimmed), !owner.isEmpty,
        let name = identity?["name"]?.string.map(SettingsPatch.trimmed), !name.isEmpty
      else { return nil }
      let host = identity?["canonicalKey"]?.string?.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
      self.host = host.isEmpty ? kind : host.lowercased()
      (self.owner, self.name) = (owner, "\(owner)/\(name)")
    }
  }

  public let host: String
  public var activeAccount: String?
  public var selectable: [String] = []
  public var broken: [Broken] = []
  public var environmentVariable: String?
  public var id: String { host }

  public init(host: String) { self.host = host }

  /// The hosts with a login, then those that only have saved rules, so the rules can be cleared.
  public static func groups(_ accounts: [JSON], saved hosts: JSON?) -> [HostAccounts] {
    var names: [String] = []
    for host in accounts.compactMap({ $0["host"]?.string }) where !names.contains(host) { names.append(host) }
    let found = names.map { name in
      var group = HostAccounts(host: name)
      let entries = accounts.filter { $0["host"]?.string == name }
      let stored = entries.filter { $0["environmentVariable"]?.string == nil }
      let usable = stored.filter { $0["authenticated"]?.bool == true }
      group.activeAccount = (usable.first { $0["active"]?.bool == true } ?? usable.first)?["account"]?.string
      group.selectable = usable.compactMap { $0["account"]?.string }
      group.broken = stored.filter { $0["authenticated"]?.bool != true }.compactMap { entry in
        entry["account"]?.string.map { Broken(account: $0, error: entry["error"]?.string) }
      }
      group.environmentVariable = entries.lazy.compactMap { $0["environmentVariable"]?.string }.first
      return group
    }
    let ruled = (hosts?.object ?? [:]).filter { name, choice in
      !names.contains(name) && (choice["owners"]?.object?.isEmpty == false || choice["repositories"]?.object?.isEmpty == false)
    }
    return found + ruled.keys.sorted().map(HostAccounts.init)
  }

  /// The login a repository or owner reads as: its rules, the host's pin, then the CLI's.
  public func account(for repository: String, choice: JSON?) -> String? {
    let key = SettingsPatch.trimmed(repository).lowercased()
    let owner = key.split(separator: "/").first.map(String.init) ?? ""
    let chosen = [key.contains("/") ? choice?["repositories"]?[key]?.string : nil, choice?["owners"]?[owner]?.string, choice?["account"]?.string]
    return chosen.lazy.compactMap { $0 }.first(where: selectable.contains) ?? activeAccount
  }

  /// The login a new override starts on: the first that differs from what it reads as now.
  public func newOverride(_ name: String, isOwner: Bool, choice: JSON?) -> String? {
    let current = account(for: isOwner ? "" : name, choice: choice)
    return selectable.first { $0 != current } ?? selectable.first
  }

  /// Remotes can differ only by case; the lowest spelling wins, so project order cannot change it.
  private func names(_ repositories: [Repository], isOwner: Bool) -> [String: String] {
    repositories.filter { $0.host == host }.map { isOwner ? $0.owner : $0.name }.reduce(into: [:]) { names, name in
      let key = name.lowercased()
      if names[key].map({ name < $0 }) ?? true { names[key] = name }
    }
  }

  public func overrides(_ choice: JSON?, repositories: [Repository]) -> [Override] {
    [true, false].flatMap { isOwner in
      let names = names(repositories, isOwner: isOwner)
      return (choice?[isOwner ? "owners" : "repositories"]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { key, account in
        account.string.map { Override(isOwner: isOwner, name: names[key] ?? key, account: $0) }
      }
    }
  }

  /// The owners or repositories of the host's projects without a rule yet.
  public func candidates(_ choice: JSON?, repositories: [Repository], isOwner: Bool) -> [String] {
    let rules = choice?[isOwner ? "owners" : "repositories"]
    return names(repositories, isOwner: isOwner).filter { rules?[$0.key] == nil }.values
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }
}

extension SettingsPatch {
  public static func sourceControlHost(_ kind: String, _ fields: [String: JSON]) -> JSON {
    set("sourceControlHosts", [kind: .object(fields)])
  }

  /// One entry of a host's `tokens` or `signIns`; an empty string removes it. The map travels whole: the other
  /// entries keep their redaction markers, which the server reads as "unchanged".
  public static func sourceControlCredential(_ kind: String, _ field: String, current: JSON?, host: String, value: JSON) -> JSON {
    var entries = current?.object ?? [:]
    entries[trimmed(host).lowercased()] = value
    return sourceControlHost(kind, [field: .object(entries)])
  }

  /// `nextHostAccountChoices`: an enabled host that follows the CLI's login and has no rules needs no entry.
  /// `account: .some(nil)` clears the pin.
  public static func sourceControlAccount(
    _ kind: String, current: JSON?, host: String, enabled: Bool? = nil, account: String?? = nil,
    override: (name: String, isOwner: Bool, account: String?)? = nil
  ) -> JSON {
    var hosts = current?.object ?? [:]
    var entry = hosts[host]?.object ?? [:]
    entry["enabled"] = .bool(enabled ?? entry["enabled"]?.bool ?? true)
    if let account { entry["account"] = account.map(JSON.string) }
    if let override {
      let field = override.isOwner ? "owners" : "repositories"
      var rules = entry[field]?.object ?? [:]
      rules[trimmed(override.name).lowercased()] = override.account.map(JSON.string)
      entry[field] = .object(rules)
    }
    for field in ["owners", "repositories"] where entry[field]?.object?.isEmpty != false { entry[field] = nil }
    hosts[host] = entry.count == 1 && entry["enabled"]?.bool == true ? nil : .object(entry)
    return sourceControlHost(kind, ["hosts": .object(hosts)])
  }

  static var sourceControlCatalog: [JSON] {
    let hosts: JSON = ["github.com": ["enabled": true, "account": "octocat"], "ghe.acme.dev": ["enabled": false]]
    return [
      sourceControlCredential("github", "tokens", current: ["github.com": "••••redacted"], host: " GHE.Acme.dev ", value: "ghp_example"),
      sourceControlCredential("tanstack-source", "tokens", current: nil, host: "source.tanstack.com", value: ["provider": "work-vault", "reference": "op://Private/Source/token"]),
      sourceControlCredential("github", "tokens", current: nil, host: "github.com", value: ""),
      sourceControlCredential("github", "signIns", current: ["github.com": "••••redacted"], host: "github.com", value: ""),
      sourceControlAccount("github", current: hosts, host: "github.com", account: .some(nil)),
      sourceControlAccount("github", current: hosts, host: "ghe.acme.dev", enabled: true),
      sourceControlAccount("github", current: nil, host: "github.com", enabled: false),
      sourceControlAccount("github", current: hosts, host: "github.com", override: ("Acme", true, "work")),
      sourceControlAccount("github", current: hosts, host: "github.com", override: ("Acme/App", false, "work")),
      sourceControlHost("bitbucket", ["email": "you@example.com", "apiToken": ""]),
      set("offeredSourceControlProviders", ["gitlab": true]),
      set("sourceControlWritingStyle", ["mode": "conventional_commits"]),
      set("sourceControlWritingStyle", ["followChangeRequestTemplates": false]),
    ]
  }
}
