import SwiftUI
import T3Core

/// The driver facts Settings shows, from the generated `ProviderDefinition`s.
enum ProviderDriver {
  typealias Field = ProviderDefinition.Field

  static let order = ProviderDefinition.all.map(\.driver)

  static func label(_ driver: String) -> String? { ProviderDefinition.find(driver)?.label }
  static func badge(_ driver: String) -> String? { ProviderDefinition.find(driver)?.badge }

  /// `DEFAULT_DISABLED_PROVIDER_DRIVERS`; the retired Grok CLI is off too.
  static func enabledByDefault(_ driver: String) -> Bool {
    ProviderDefinition.find(driver)?.enabledByDefault ?? (driver != "grok")
  }

  static func fields(_ driver: String, config: JSON?) -> [Field] {
    ProviderDefinition.find(driver)?.visibleFields(config) ?? []
  }

  /// ProviderSettingsForm.tsx `nextProviderConfigWithFieldValue`.
  static func config(_ config: JSON?, setting field: Field, to value: String) -> JSON? {
    var base = config?.object ?? [:]
    let empty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    base[field.key] = empty && !field.persistEmpty ? nil : .string(value)
    return base.isEmpty ? nil : .object(base)
  }
}

/// One instance in the list: a driver's default slot or an added instance
/// (ProviderSettingsPanel.tsx `rows`).
struct ProviderInstanceRow: Identifiable {
  let id: String
  let driver: String
  /// `nil` for a default slot never configured.
  let explicit: JSON?
  let isDefault: Bool
  let live: JSON?

  var instance: JSON { explicit ?? ["driver": .string(driver)] }
  var known: Bool { ProviderDriver.label(driver) != nil }
  var name: String {
    instance["displayName"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? ProviderDriver.label(driver) ?? driver
  }

  /// `resolveProviderInstanceEnabled`.
  var enabled: Bool {
    let flag = instance["enabled"]?.bool
    let configFlag = instance["config"]?["enabled"]?.bool
    if flag == false || configFlag == false { return false }
    return flag ?? configFlag ?? ProviderDriver.enabledByDefault(driver)
  }

  /// A non-empty text setting.
  func config(_ key: String) -> String? {
    instance["config"]?[key]?.string.flatMap { SettingsPatch.trimmed($0).isEmpty ? nil : SettingsPatch.trimmed($0) }
  }
  var codexManaged: Bool { driver == "codex" && config("setupMode") == "managed" }

  static func rows(settings: JSON, live: [JSON]) -> [ProviderInstanceRow] {
    let instances = settings["providerInstances"]?.object ?? [:]
    let liveById = Dictionary(live.compactMap { p in p["instanceId"]?.string.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
    // Settings arrive as an unordered map; the server's provider order is stable.
    let rank = Dictionary(live.enumerated().compactMap { i, p in p["instanceId"]?.string.map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
    let sorted = instances.sorted { (rank[$0.key] ?? .max, $0.key) < (rank[$1.key] ?? .max, $1.key) }
    // Older servers may not offer Grok Build; a slot nobody reports has nothing to show.
    let visible = ProviderDriver.order.filter { $0 != "cursor" || liveById["cursor"] != nil }
    var rows: [ProviderInstanceRow] = []
    for driver in visible {
      let explicit = instances[driver]
      let slot = ProviderInstanceRow(id: driver, driver: driver, explicit: explicit, isDefault: true, live: liveById[driver])
      if (driver != "acpRegistry" || explicit != nil)
        && (driver == "codex" || driver == "claudeAgent" || explicit != nil || slot.enabled)
      {
        rows.append(slot)
      }
      for (id, instance) in sorted where id != driver && instance["driver"]?.string == driver {
        rows.append(ProviderInstanceRow(id: id, driver: driver, explicit: instance, isDefault: false, live: liveById[id]))
      }
    }
    for (id, instance) in sorted where !visible.contains(instance["driver"]?.string ?? "") {
      let driver = instance["driver"]?.string ?? ""
      rows.append(ProviderInstanceRow(id: id, driver: driver, explicit: instance, isDefault: id == driver, live: liveById[id]))
    }
    return rows
  }
}

/// providerStatus.ts and providerUpdate.ts: headline, dot, version label and update advisory.
enum ProviderStatus {
  private static func signInUnchecked(_ p: JSON) -> Bool {
    let type = p["auth"]?["type"]?.string
    return p["driver"]?.string == "antigravity" && p["installed"]?.bool == true && p["status"]?.string == "warning"
      && p["auth"]?["status"]?.string == "unknown" && (type == nil || type == "oauth-personal" || type == "oauth-business")
  }

  /// The color of an instance's status dot under its effective switch.
  static func tone(_ p: JSON?, enabled: Bool) -> Color {
    let off = Theme.mutedForeground.opacity(0.5)
    guard enabled, let p, p["driver"]?.string == "acpRegistry" || !checkPending(p) else { return off }
    if p["availability"]?.string == "unavailable" { return Theme.destructive }
    if signInUnchecked(p) { return off }
    switch p["status"]?.string {
    case "ready": return Theme.success
    // Not set up yet is a step to take, not a failure.
    case "error": return p["installed"]?.bool != true || p["auth"]?["status"]?.string == "unauthenticated" ? Theme.warning : Theme.destructive
    case "disabled": return off
    default: return Theme.warning
    }
  }

  /// Still being looked at: nothing found yet, and nothing said about the account.
  static func checkPending(_ p: JSON) -> Bool {
    p["installed"]?.bool != true && p["status"]?.string == "warning" && p["auth"]?["status"]?.string == "unknown"
  }

  /// "ChatGPT Pro 200 Subscription" names a plan without its last word.
  static func authLabel(_ p: JSON) -> String? {
    let auth = p["auth"]
    if auth?["type"]?.string == "customEndpoint" { return "Custom API endpoint" }
    let label = auth?["label"]?.string
    if let label, label == "\(ProviderDriver.label(p["driver"]?.string ?? "") ?? "") account" { return nil }
    return label?.replacing(/^(\S+ \S.*) Subscription$/) { String($0.1) } ?? auth?["type"]?.string
  }

  /// `getProviderInstanceSummary`. `account` is the plan alone.
  static func summary(_ p: JSON?, enabled: Bool) -> (headline: String, detail: String?, account: String?) {
    guard enabled else { return ("Off", nil, nil) }
    guard let p else {
      return ("Checking provider status", "Waiting for the server to report installation and authentication details.", nil)
    }
    let message = p["message"]?.string
    if p["availability"]?.string == "unavailable" { return ("Unavailable", p["unavailableReason"]?.string ?? message, nil) }
    // Off on the device, but on for the selected project: nothing has checked it.
    if p["status"]?.string == "disabled" { return ("Not checked yet", nil, nil) }
    if p["driver"]?.string != "acpRegistry", checkPending(p) { return ("Checking provider status", message, nil) }
    if p["installed"]?.bool != true { return ("Not installed", message ?? "This provider's command-line tool wasn't found.", nil) }
    if p["auth"]?["status"]?.string == "unauthenticated" {
      return (authLabel(p).map { "Not signed in · \($0)" } ?? "Not signed in", message, nil)
    }
    if signInUnchecked(p) { return ("Sign-in not checked", message, nil) }
    if p["status"]?.string == "warning" {
      return ("Needs attention", message ?? "The provider is installed, but the server could not fully verify it.", nil)
    }
    if p["status"]?.string == "error" { return ("Unavailable", message ?? "The provider failed its startup checks.", nil) }
    if p["auth"]?["status"]?.string == "authenticated" {
      let label = authLabel(p)
      return (label.map { "Signed in · \($0)" } ?? "Signed in", message, label)
    }
    return ("Ready", message, nil)
  }

  /// The version a provider runs. One not installed may still name the version T3 Code would install.
  static func installedVersion(_ p: JSON?) -> String? {
    p?["installed"]?.bool == true ? versionLabel(p?["version"]?.string) : nil
  }

  static func versionLabel(_ version: String?) -> String? {
    guard let version, !version.isEmpty else { return nil }
    // Antigravity reports a release tag such as `agy_acp_server_20260818_01_RC01`.
    if let match = version.wholeMatch(of: /agy_acp_server_(\d{4})(\d{2})(\d{2})_\d+(?:_(\w+))?/) {
      return "\(match.1)-\(match.2)-\(match.3)" + (match.4.map { " \($0)" } ?? "")
    }
    return version.first?.isNumber == true ? "v\(version)" : version
  }

  struct Advisory {
    let title: String
    var detail: String?
    /// Updates it by hand, where T3 Code knows the command.
    var command: String?
    /// The version T3 Code recommends when the latest isn't the one to install.
    var target: String?
    /// It says the lookup failed, not that there is an update.
    var checkFailed = false
  }

  /// `providerVersionState`: what a provider's page says about its version, and what it can do about it.
  struct Version {
    var advisory: Advisory?
    var isReinstall = false
    /// "Limited support" and worse.
    var isIncompatible = false
    var progress: String?
    /// Why the last update did not finish.
    var problem: String?
    /// Said after an update that a running server has not picked up.
    var restartNotice: String?
    /// Nil when T3 Code can't change this install itself.
    var run: (label: String, target: String?)?
  }

  static func version(_ p: JSON?, enabled: Bool, dispatching: Bool) -> Version {
    var result = Version()
    let state = p?["updateState"]
    if dispatching || updateActive(p) {
      result.progress = (updateActive(p) ? state?["message"]?.string : nil) ?? "Starting update"
    } else if ["failed", "unchanged"].contains(state?["status"]?.string ?? "") {
      result.problem = state?["message"]?.string
    }
    guard let p else { return result }
    if enabled, result.progress == nil, state?["status"]?.string == "succeeded", let installed = p["installedVersion"]?.string,
      let running = p["version"]?.string, installed != running
    {
      result.restartNotice = state?["message"]?.string
    }
    let version = p["versionAdvisory"]
    let status = p["compatibilityAdvisory"]?["status"]?.string ?? ""
    result.isIncompatible = enabled && compatibilityTitles[status] != nil
    result.advisory = advisory(p, enabled: enabled)
    if result.advisory == nil, enabled, needsReinstall(p) {
      result.isReinstall = true
      result.advisory = Advisory(
        title: "Reinstall needed", detail: "This installation is missing files it needs to start. Reinstall it to fix it.",
        command: version?["updateCommand"]?.string)
    }
    guard let advisory = result.advisory else { return result }
    if let target = advisory.target {
      if p["compatibilityAdvisory"]?["message"]?.string?.isEmpty == false, version?["canInstallVersion"]?.bool == true {
        result.run = ("Install \(versionLabel(target) ?? target)", target)
      }
    } else if result.isReinstall || (updateCandidate(p) && version?["canUpdate"]?.bool == true) {
      result.run = (result.isReinstall ? "Reinstall" : "Update now", nil)
    }
    return result
  }

  private static let compatibilityTitles = [
    "graceful": "Limited support", "unsupported": "Unsupported version", "broken": "Known broken version",
  ]

  private static func latestIncompatible(_ p: JSON) -> Bool {
    ["broken", "unsupported"].contains(p["compatibilityAdvisory"]?["latestVersionStatus"]?.string ?? "")
  }

  /// npm can install a launcher without its platform package; the launcher then reports this.
  private static func needsReinstall(_ p: JSON) -> Bool {
    p["installed"]?.bool == true && p["status"]?.string == "error" && (p["version"]?.string ?? "").isEmpty
      && p["message"]?.string?.contains("Missing optional dependency") == true && !latestIncompatible(p)
      && p["versionAdvisory"]?["canUpdate"]?.bool == true && p["versionAdvisory"]?["updateCommand"]?.string != nil
  }

  /// `getProviderVersionAdvisoryPresentation`.
  private static func advisory(_ p: JSON, enabled: Bool) -> Advisory? {
    let version = p["versionAdvisory"]
    let compatibility = p["compatibilityAdvisory"]
    let status = version?["status"]?.string
    if enabled, let compatibility, let title = compatibilityTitles[compatibility["status"]?.string ?? ""] {
      let target = compatibility["recommendedVersion"]?.string
      let recommendation = versionLabel(target) ?? compatibility["recommendedRange"]?.string
      return Advisory(
        title: title,
        detail: compatibility["message"]?.string
          ?? (recommendation.map { "Use \($0) for full support." } ?? "Update for full support."),
        command: target != nil || latestIncompatible(p) || status == "current" ? nil : version?["updateCommand"]?.string,
        target: target)
    }
    if version?["checkFailed"]?.bool == true, status != "behind_latest" || latestIncompatible(p) {
      return Advisory(
        title: "Could not check for updates", detail: "This machine could not look up the latest version. A newer one may be out.",
        checkFailed: true)
    }
    guard let version, let status, status != "current", status != "unknown", !latestIncompatible(p) else { return nil }
    let latest = versionLabel(version["latestVersion"]?.string)
    let change = versionLabel(version["currentVersion"]?.string).flatMap { current in latest.map { "\(current) → \($0)" } }
    return Advisory(
      title: "Update available", detail: version["message"]?.string ?? change ?? latest, command: version["updateCommand"]?.string)
  }

  /// `missingProviderProgram`: why a provider's program didn't start, when the command field can be the reason.
  static func missingProgram(_ row: ProviderInstanceRow) -> (title: String, detail: String, install: String?)? {
    guard let live = row.live, live["installed"]?.bool != true, row.driver != "antigravity", !row.codexManaged,
      (row.config("serverUrl") ?? "").isEmpty, let definition = ProviderDefinition.find(row.driver),
      let usual = ProviderDriver.fields(row.driver, config: row.instance["config"]).first(where: { $0.key == "binaryPath" })?.placeholder
    else { return nil }
    let configured = row.config("binaryPath") ?? usual
    let isUsual = configured == usual
    return (
      "Can't start `\(configured)`",
      isUsual ? "Install \(definition.label), or enter the full path to it." : "Change the command, or clear it to use `\(usual)`.",
      isUsual ? definition.installCommand : nil
    )
  }

  static func updateActive(_ p: JSON?) -> Bool {
    ["queued", "running"].contains(p?["updateState"]?["status"]?.string ?? "")
  }

  /// `isProviderUpdateCandidate`.
  static func updateCandidate(_ p: JSON) -> Bool {
    let latestStatus = p["compatibilityAdvisory"]?["latestVersionStatus"]?.string
    return p["enabled"]?.bool == true && latestStatus != "broken" && latestStatus != "unsupported"
      && p["versionAdvisory"]?["status"]?.string == "behind_latest" && p["versionAdvisory"]?["latestVersion"]?.string != nil
  }

  /// One per driver, each updatable in one click (ProviderUpdatesAction.tsx).
  static func updateAllCandidates(_ providers: [JSON]) -> [JSON] {
    var byDriver: [String: JSON] = [:]
    for p in providers where updateCandidate(p) {
      let driver = p["driver"]?.string ?? ""
      if let current = byDriver[driver], (current["checkedAt"]?.string ?? "") > (p["checkedAt"]?.string ?? "") { continue }
      byDriver[driver] = p
    }
    return byDriver.values.filter { candidate in
      guard !updateActive(candidate) else { return false }
      var commands: Set<String> = []
      for p in providers where p["driver"] == candidate["driver"] && updateCandidate(p) {
        guard p["versionAdvisory"]?["canUpdate"]?.bool == true, let command = p["versionAdvisory"]?["updateCommand"]?.string
        else { return false }
        commands.insert(command)
      }
      return commands.count == 1
    }
    .sorted { ($0["driver"]?.string ?? "") < ($1["driver"]?.string ?? "") }
  }

  /// `formatRelativeElapsed`.
  static func relative(_ iso: String, now: Date) -> String? {
    guard
      let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso))
        ?? (try? Date.ISO8601FormatStyle().parse(iso))
    else { return nil }
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes)m ago" }
    if minutes < 1440 { return "\(minutes / 60)h ago" }
    return "\(minutes / 1440)d ago"
  }
}

