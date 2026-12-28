import Foundation

/// Payload builders added after `SettingsPatches.swift`; `moreCatalog` joins its `catalog`.
public struct SettingsProblem: Error, Equatable {
  public let message: String
  public init(_ message: String) { self.message = message }
}

extension SettingsPatch {
  // MARK: Secret providers (SecretProviderDialog.logic.ts)

  /// 1Password secret reference syntax: `op://vault/item/[section/]field`.
  public static func isOnePasswordReference(_ reference: String) -> Bool {
    let pattern =
      /op:\/\/[A-Za-z0-9._-](?:[A-Za-z0-9 ._-]*[A-Za-z0-9._-])?(?:\/[A-Za-z0-9._-](?:[A-Za-z0-9 ._-]*[A-Za-z0-9._-])?){2,3}(?:\?[a-z-]+=[A-Za-z0-9_-]+)?/
    return reference.wholeMatch(of: pattern) != nil
  }

  /// `secretProviderFromDraft`: the id is a slug of the name, readable in settings.json.
  public static func secretProvider(id: String?, name: String, account: String, taken: Set<String>) -> Result<JSON, SettingsProblem> {
    let name = trimmed(name)
    let account = trimmed(account)
    if name.isEmpty { return .failure(SettingsProblem("Enter a name.")) }
    if account.isEmpty { return .failure(SettingsProblem("Enter the 1Password account.")) }
    if account.count > 253 || account.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) == nil {
      return .failure(SettingsProblem("1Password account must be a shorthand, sign-in address, or ID with no spaces."))
    }
    var key = id ?? String(
      name.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(64)
    ).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    if key.isEmpty {
      key = "one-password"
      var n = 2
      while taken.contains(key) {
        key = "one-password-\(n)"
        n += 1
      }
    }
    if id == nil, taken.contains(key) { return .failure(SettingsProblem("A secret provider with this name exists.")) }
    return .success(set("secretProviders", [key: [
      "kind": "one_password", "label": .string(name), "config": ["account": .string(account)],
    ]]))
  }

  // MARK: Usage access (providerInstance.ts `withProviderUsageAccess`)

  /// The answer on the instance; a default instance with no entry gets one.
  public static func usageAccess(settings: JSON, instanceId: String, driver: String, allowed: Bool) -> JSON {
    let instance = settings["providerInstances"]?[instanceId] ?? ["driver": .string(driver)]
    return providerInstance("upsert", instanceId: instanceId, instance: instance.setting("usageAccess", allowed ? "allowed" : "denied"))
  }

  // MARK: General

  /// `globalIdleCompaction`: older servers have only the legacy switch, or strings in it.
  public static func idleCompactionMode(_ settings: JSON) -> String {
    settings["idleCompaction"]?.string ?? settings["compactIdleThreads"]?.string
      ?? (settings["compactIdleThreads"]?.bool == true ? "beforeCacheExpires" : "onReturn")
  }

  public static func hasIdleCompactionModes(_ settings: JSON) -> Bool {
    settings["idleCompaction"]?.string != nil || settings["compactIdleThreads"]?.string != nil
  }

  public static func idleCompaction(_ mode: String, settings: JSON) -> JSON {
    if settings["idleCompaction"]?.string != nil { return set("idleCompaction", .string(mode)) }
    return set("compactIdleThreads", hasIdleCompactionModes(settings) ? .string(mode) : .bool(mode == "beforeCacheExpires"))
  }

  /// `nil` keeps history for good.
  public static func usageHistoryRetention(days: Int?) -> JSON {
    set("usageHistoryRetentionDays", days.map { .number(Double($0)) } ?? "unlimited")
  }

  public static func storageCleanup(_ key: String, _ value: JSON) -> JSON { set("storageCleanup", [key: value]) }

  public static let defaultSnoozePresets: [JSON] = [
    ["kind": "after", "minutes": 60], ["kind": "after", "minutes": 180], ["kind": "at", "day": "today", "time": "18:00"],
    ["kind": "at", "day": "tomorrow", "time": "09:00"], ["kind": "at", "day": "monday", "time": "09:00"],
  ]
  public static let maxSnoozePresets = 8

  static var moreCatalog: [JSON] {
    [
      usageAccess(settings: [:], instanceId: "codex", driver: "codex", allowed: true),
      (try? secretProvider(id: nil, name: "Work vault", account: "my.1password.com", taken: []).get()) ?? .null,
      set("secretProviders", ["work-vault": .null]),
      providerInstance("create", instanceId: "claudeAgent_2", instance: NewProvider.instance(
        driver: "claudeAgent", id: "claudeAgent_2", label: "Claude 2",
        environment: [
          ProviderEnvironment.variable("ANTHROPIC_BASE_URL", value: "http://proxy", sensitive: false),
          ProviderEnvironment.variable("ANTHROPIC_API_KEY", secret: ["provider": "work-vault", "reference": "op://Private/Claude/key"]),
        ])),
      BackgroundActivity.override([:], "automaticGitFetchInterval", 60_000), BackgroundActivity.override([:], "pauseWhenOnBattery", true),
      BackgroundActivity.policy(["backgroundActivity": ["profile": "custom", "overrides": ["pauseWhenHostLocked": false]]], "performance"),
      idleCompaction("off", settings: ["idleCompaction": "onReturn"]), idleCompaction("off", settings: ["compactIdleThreads": "onReturn"]),
      idleCompaction("beforeCacheExpires", settings: ["compactIdleThreads": false]),
      usageHistoryRetention(days: 365), usageHistoryRetention(days: nil), set("snoozePresets", .array(defaultSnoozePresets)),
      set("agentFeedback", ["mode": "auto"]), set("threadTitleInstructions", "Keep titles short."), set("worktreesDirectory", "~/worktrees"),
      set("keepAwakeWhileAgentsWork", false), set("promptSuggestionsEnabled", true), set("fallbackModelSelection", .null),
      set("threadGroupsEnabled", true), set("hiddenThreadTags", ["later"]), set("hideTaggedThreads", true), set("workflowsEnabled", true),
      set("environmentName", "Studio"), set("requireConnectDeviceApproval", true), set("enablePreviewTunnel", false),
      storageCleanup("worktreeKeepWhen", "tracked-changes"), storageCleanup("worktreeAfterDays", 14), storageCleanup("worktreeSettledAfterDays", 0),
      storageCleanup("logsAfterDays", .null), storageCleanup("worktreeOnMerge", true),
    ] + toolsCatalog
  }
}
