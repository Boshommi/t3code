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
