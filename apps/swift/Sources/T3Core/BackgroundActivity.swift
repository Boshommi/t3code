import Foundation

/// backgroundActivitySettings.ts: when background work may run, and how often. Intervals are milliseconds.
public struct BackgroundActivity: Equatable, Sendable {
  public private(set) var profile: String
  public private(set) var values: [String: JSON]

  public static let profiles = ["balanced", "performance", "battery-saver"]

  private static func preset(_ profile: String) -> [String: JSON] {
    switch profile {
    case "performance": values(15, 60, 30, 120, hostLow: false, clientLow: false, battery: false)
    case "battery-saver": values(0, 900, 60, 600, hostLow: true, clientLow: true, battery: true)
    default: values(30, 300, 30, 300, hostLow: true, clientLow: true, battery: false)
    }
  }

  private static func values(
    _ git: Double, _ health: Double, _ active: Double, _ idle: Double, hostLow: Bool, clientLow: Bool, battery: Bool
  ) -> [String: JSON] {
    [
      "automaticGitFetchInterval": .number(git * 1000), "providerHealthRefreshInterval": .number(health * 1000),
      "hostPowerMonitorActiveInterval": .number(active * 1000), "hostPowerMonitorIdleInterval": .number(idle * 1000),
      "pauseWhenHostLocked": true, "pauseWhenHostLowPower": .bool(hostLow), "pauseWhenClientLowPower": .bool(clientLow),
      "pauseWhenOnBattery": .bool(battery),
    ]
  }

  /// `resolveServerBackgroundActivitySettings`. Settings saved before profiles existed keep their top-level values.
  public init(_ settings: JSON) {
    let activity = settings["backgroundActivity"]
    let name = activity?["profile"]?.string ?? "balanced"
    var overrides = name == "custom" ? activity?["overrides"]?.object ?? [:] : [:]
    profile = name == "custom" ? activity?["baseProfile"]?.string ?? "balanced" : name
    if name == "balanced", activity?["baseProfile"]?.string == nil, (activity?["overrides"]?.object ?? [:]).isEmpty {
      profile = settings["backgroundActivityProfile"]?.string ?? "balanced"
      for key in ["automaticGitFetchInterval", "providerHealthRefreshInterval"] { overrides[key] = settings[key] }
    }
    values = Self.preset(profile).merging(overrides) { $1 }
  }

  public func seconds(_ key: String) -> Int { Int(((values[key]?.number ?? 0) / 1000).rounded()) }

  /// `resolveBackgroundActivityProfileOption`.
  public var option: String { values == Self.preset(profile) ? profile : "advanced" }

  /// `backgroundActivityOverrideSettings`: one value changed, the others kept as they are in effect.
  public static func override(_ settings: JSON, _ key: String, _ value: JSON) -> JSON {
    let activity = settings["backgroundActivity"]
    let name = activity?["profile"]?.string ?? "balanced"
    let base = name == "custom" ? activity?["baseProfile"]?.string ?? "balanced" : name
    return custom(base, BackgroundActivity(settings).values.merging([key: value]) { $1 })
  }

  /// `backgroundActivitySharedPolicySettings`: another policy under the same custom values.
  public static func policy(_ settings: JSON, _ profile: String) -> JSON {
    let current = BackgroundActivity(settings)
    let preset = preset(current.profile)
    return custom(profile, current.values.filter { preset[$0.key] != $0.value })
  }

  private static func custom(_ base: String, _ overrides: [String: JSON]) -> JSON {
    SettingsPatch.set("backgroundActivity", [
      "schemaVersion": 1, "profile": "custom", "baseProfile": .string(base), "overrides": .object(overrides),
    ])
  }
}
