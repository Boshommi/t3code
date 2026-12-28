import Foundation
import SwiftUI
import T3Core

// Ports of packages/shared/src/usageLimits.ts and usageLimitsCopy.ts.

enum LimitPace {
  case ahead, on, under

  init(used: Double, elapsed: Double) {
    let gap = used - elapsed * 100
    self = gap > 5 ? .ahead : gap < -5 ? .under : .on
  }

  var label: String {
    switch self {
    case .ahead: "Ahead of pace: spending faster than the window elapses"
    case .on: "On pace with the window"
    case .under: "Under pace: headroom left for the rest of the window"
    }
  }

  var icon: Lucide {
    switch self {
    case .ahead: .trendingUp
    case .on: .gauge
    case .under: .trendingDown
    }
  }
}

struct LimitWindow: Equatable {
  let id: String
  let kind: String
  let label: String
  var used: Double
  var resetsAt: Date?
  var minutes: Double?

  init(_ json: JSON) {
    id = json["id"]?.string ?? ""
    kind = json["kind"]?.string ?? "other"
    label = json["label"]?.string ?? ""
    used = json["usedPercent"]?.number ?? 0
    resetsAt = UsageFormat.date(json["resetsAt"]?.string)
    minutes = json["windowDurationMins"]?.number
  }

  var remaining: Int { Int((100 - min(max(used, 0), 100)).rounded()) }

  func elapsedShare(_ now: Date) -> Double? {
    guard let resetsAt, let minutes, minutes > 0 else { return nil }
    let length = minutes * 60
    return min(1, max(0, (length - resetsAt.timeIntervalSince(now)) / length))
  }

  /// Bars show quota remaining, so even pace tracks time remaining.
  func paceRemaining(_ now: Date) -> Int? { elapsedShare(now).map { Int(((1 - $0) * 100).rounded()) } }

  /// "resets in 2h 5m"; other leads give "in 2h 5m" and "↻ 2h 5m".
  func resetsIn(_ now: Date, lead: String = "resets in ") -> String? {
    guard let resetsAt else { return nil }
    let seconds = resetsAt.timeIntervalSince(now)
    if seconds <= 0 { return "resets now" }
    if seconds < 60 { return "Resets momentarily" }
    return lead + UsageFormat.duration(seconds)
  }

  static let kindOrder = ["session": 0, "weekly": 1, "monthly": 2, "other": 3]
  var kindRank: Int { Self.kindOrder[kind] ?? 3 }
}

struct LimitAccount: Equatable {
  let key: String
  let driver: String
  var displayName: String?
  /// The instance `displayName` came from.
  var namedBy: (environment: String, instance: String)?
  var email: String?
  var plan: String?
  var accentColor: String?
  var environments: [String]
  var sourceLabel: String?
  var checkedAt: Date
  var windows: [LimitWindow]
  /// `ServerProviderResetCredits`, and where to spend one.
  var resetCredits: JSON?
  var redeem: (environment: String, input: JSON)?
  var zeroSpendCap = false

  var credits: Int { resetCredits?["availableCount"]?.int ?? 0 }

  var name: String {
    displayName ?? email.map(Self.initials) ?? ProviderDriver.label(driver) ?? driver
  }

  static func initials(_ email: String) -> String {
    let parts = email.split(separator: "@", omittingEmptySubsequences: false)
    let text = "\(parts.first?.first.map(String.init) ?? "")\(parts.count > 1 ? parts[1].first.map(String.init) ?? "" : "")"
    return text.isEmpty ? "?" : text.uppercased()
  }

  static func == (left: Self, right: Self) -> Bool {
    left.key == right.key && left.checkedAt == right.checkedAt && left.windows == right.windows && left.displayName == right.displayName
      && left.plan == right.plan && left.environments == right.environments && left.resetCredits == right.resetCredits
  }
}

struct LimitPoolMember: Equatable {
  let account: LimitAccount
  let window: LimitWindow
  let refillPercent: Double
}

struct LimitPoolWindow: Equatable {
  let id: String
  let kind: String
  let label: String
  let members: [LimitPoolMember]
  /// One per pool account; `nil` where the account lacks this window.
  let columns: [(account: LimitAccount, member: LimitPoolMember?)]
  let remainingPercent: Int
  let pace: LimitPace?
  let resets: [(member: LimitPoolMember, at: Date, restoresPercent: Int)]

  static func == (left: Self, right: Self) -> Bool {
    left.id == right.id && left.kind == right.kind && left.members == right.members
  }
}

struct LimitPool: Equatable {
  let driver: String
  let windows: [LimitPoolWindow]
}

/// One environment's server config, as `LimitPresentations` gives it.
struct LimitPresentation {
  let id: String
  let label: String
  let config: JSON
}

/// One redeemable reset (`ResetCreditChoice`).
struct ResetCreditChoice: Identifiable, Equatable {
  let id: String
  let summary: String
  let action: String
  let confirmation: String
  let available: Int
  let input: JSON
}

struct ExternalUsageLink: Identifiable {
  let driver: String
  let label: String
  let url: String
  let message: String?
  var accounts: [String]

  var id: String { "\(driver) \(url)" }
}

enum UsageLimits {
  private static let cursorOrder = ["totalPercentUsed", "autoPercentUsed", "apiPercentUsed"]

  /// Cursor's own names for its windows; a plan with a single allowance needs no name.
  static func details(_ window: LimitPoolWindow, in pool: LimitPool) -> (label: String?, description: String?) {
    guard pool.driver == "cursor" else { return (window.label, nil) }
    let single = (pool.windows.count == 1 && window.id == "totalPercentUsed") || hasDuplicateCursorTotal(pool)
    return switch window.id {
    case _ where single && cursorOrder.contains(window.id): (nil, nil)
    case "totalPercentUsed": ("Overall", "All usage on your plan this billing cycle.")
    case "autoPercentUsed": ("Cursor Models", "Grok, Composer, and Auto use this allowance.")
    case "apiPercentUsed": ("Other Models", "Usage allowance for third-party models such as Claude, GPT, and Gemini.")
    default: (window.label, nil)
    }
  }

  static func providersWithLimits(_ config: JSON) -> [JSON] {
    (config["providers"]?.array ?? []).filter {
      $0["enabled"]?.bool == true && $0["installed"]?.bool == true && $0["availability"]?.string != "unavailable"
        && $0["usageLimits"] != nil
    }
  }

  static func notice(_ limits: JSON) -> String? {
    if limits["needsUsageAccess"]?.bool == true { return "Allow usage access to show this agent's limits." }
    switch limits["unavailable"]?["reason"]?.string {
    case "unsupported": return limits["unavailable"]?["message"]?.string ?? "This account has no subscription limits."
    case "probeFailed": return limits["unavailable"]?["message"]?.string ?? "Could not read limits."
    default: return (limits["windows"]?.array ?? []).isEmpty ? "No limits reported." : nil
    }
  }

  private static func accountKey(driver: String, email: String?, limits: JSON?) -> String? {
    if let email = email?.trimmingCharacters(in: .whitespaces).lowercased(), !email.isEmpty { return "\(driver):\(email)" }
    return limits?["credentialFingerprint"]?.string.map { "\(driver):credential:\($0)" }
  }

  /// Every enabled login, read or not, so an unreadable workspace still counts as one.
  private struct AccountReport {
    let driver: String
    let email: String?
    let workspace: String?
    let limits: JSON?
  }

  private static func keyResolver(_ reports: [AccountReport])
    -> ((String, String?, String?, JSON?) -> String?)
  {
    var workspaces: [String: Set<String>] = [:]
    for report in reports {
      if let key = accountKey(driver: report.driver, email: report.email, limits: report.limits), let workspace = report.workspace {
        workspaces[key, default: []].insert(workspace)
      }
    }
    return { driver, email, workspace, limits in
      guard let key = accountKey(driver: driver, email: email, limits: limits) else { return nil }
      if let workspace { return "\(key):\(workspace)" }
      guard let known = workspaces[key] else { return key }
      return known.count == 1 ? "\(key):\(known.first!)" : nil
    }
  }

  private static func resolver(_ presentations: [LimitPresentation]) -> ((String, String?, String?, JSON?) -> String?) {
    var reports: [AccountReport] = []
    for presentation in presentations {
      for provider in presentation.config["providers"]?.array ?? [] where provider["enabled"]?.bool == true {
        let auth = provider["auth"]
        reports.append(
          AccountReport(
            driver: provider["driver"]?.string ?? "", email: auth?["email"]?.string, workspace: auth?["workspaceId"]?.string,
            limits: provider["usageLimits"]))
      }
      for source in presentation.config["usageLimitSources"]?.array ?? [] {
        for account in source["accounts"]?.array ?? [] {
          reports.append(
            AccountReport(
              driver: account["driver"]?.string ?? "", email: account["email"]?.string,
              workspace: account["workspaceId"]?.string, limits: account["usageLimits"]))
        }
      }
    }
    return keyResolver(reports)
  }

  /// Source ids belong to one environment, so only a remote endpoint names the same hub on several.
  private static func hubIdentity(_ environment: String, _ source: JSON) -> String {
    let own = "\(environment):\(source.id ?? "")"
    guard let endpoint = source["endpoint"]?.string, let host = URL(string: endpoint)?.host()?.lowercased() else { return own }
    let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    let local = bare == "localhost" || bare.hasSuffix(".localhost") || bare.hasPrefix("127.") || bare == "0.0.0.0"
      || ["::1", "::", "0:0:0:0:0:0:0:1"].contains(bare) || bare.hasPrefix("::ffff:127.") || bare.hasPrefix("::ffff:7f")
    return local ? own : endpoint
  }

  private static func hubName(_ account: JSON) -> String {
    (account.id ?? "").replacingOccurrences(of: "\\.json$", with: "", options: [.regularExpression, .caseInsensitive])
  }

  private static func hubRowKey(
    _ resolve: (String, String?, String?, JSON?) -> String?, _ environment: String, _ source: JSON, _ account: JSON
  ) -> String {
    let workspace = account["workspaceId"]?.string
    return resolve(account["driver"]?.string ?? "", account["email"]?.string, workspace, account["usageLimits"])
      ?? "\(hubIdentity(environment, source)):\(account.id ?? "")\(workspace.map { ":\($0)" } ?? "")"
  }

  private static func providerRowKey(
    _ resolve: (String, String?, String?, JSON?) -> String?, _ environment: String, _ provider: JSON
  ) -> String {
    let auth = provider["auth"]
    return resolve(provider["driver"]?.string ?? "", auth?["email"]?.string, auth?["workspaceId"]?.string, provider["usageLimits"])
      ?? "\(environment):\(provider["instanceId"]?.string ?? "")"
  }

  static func accounts(_ presentations: [LimitPresentation]) -> [LimitAccount] {
    var order: [String] = []
    var accounts: [String: LimitAccount] = [:]
    var creditSources: [String: LimitAccount] = [:]
    var hubRedeems: [String: LimitAccount] = [:]
    var planSources: [String: LimitAccount] = [:]
    func merge(_ key: String, _ next: LimitAccount) {
      let newer = { (known: [String: LimitAccount]) in known[key].map { next.checkedAt > $0.checkedAt } ?? true }
      // A hub's redemption also clears its routing cooldown.
      if next.redeem?.input["sourceId"] != nil, newer(hubRedeems) { hubRedeems[key] = next }
      if next.resetCredits != nil, newer(creditSources) { creditSources[key] = next }
      if next.plan != nil, newer(planSources) { planSources[key] = next }
      guard let previous = accounts[key] else {
        order.append(key)
        accounts[key] = next
        return
      }
      let winner = next.checkedAt > previous.checkedAt ? next : previous
      let environments = previous.environments + next.environments.filter { !previous.environments.contains($0) }
      // A hub's e-mail names the account better than the driver's default instance name.
      let hubEmail = [previous, next].contains { $0.environments.isEmpty && $0.email != nil }
      let isDriverName = { (name: String?) in name?.lowercased() == ProviderDriver.label(previous.driver)?.lowercased() }
      let named = [previous, next].first { $0.displayName != nil && !isDriverName($0.displayName) }
        ?? (previous.displayName == nil ? next : previous)
      let credits = creditSources[key]
      var merged = previous
      merged.displayName = hubEmail && isDriverName(named.displayName) ? nil : named.displayName
      merged.namedBy = named.namedBy
      merged.plan = planSources[key]?.plan ?? previous.plan ?? next.plan
      merged.accentColor = previous.accentColor ?? next.accentColor
      merged.environments = environments
      merged.sourceLabel = environments.isEmpty ? previous.sourceLabel ?? next.sourceLabel : nil
      merged.checkedAt = winner.checkedAt
      merged.windows = winner.windows
      merged.zeroSpendCap = winner.zeroSpendCap
      merged.resetCredits = credits?.resetCredits
      merged.redeem = hubRedeems[key]?.redeem ?? (credits != nil ? credits?.redeem : winner.redeem ?? previous.redeem ?? next.redeem)
      accounts[key] = merged
    }
    let resolve = resolver(presentations)
    let account = { (key: String, driver: String, limits: JSON) in
      LimitAccount(
        key: key, driver: driver, environments: [], checkedAt: UsageFormat.date(limits["checkedAt"]?.string) ?? .distantPast,
        windows: (limits["windows"]?.array ?? []).map(LimitWindow.init), resetCredits: limits["resetCredits"],
        zeroSpendCap: limits["zeroSpendCap"]?.bool == true)
    }
    for presentation in presentations {
      for provider in providersWithLimits(presentation.config) {
        guard let limits = provider["usageLimits"], notice(limits) == nil else { continue }
        let instance = provider["instanceId"]?.string ?? ""
        var entry = account("\(presentation.id):\(instance)", provider["driver"]?.string ?? "", limits)
        entry.displayName = name(provider)
        entry.namedBy = (presentation.id, instance)
        entry.email = provider["auth"]?["email"]?.string
        entry.plan = provider["auth"]?["label"]?.string
        entry.accentColor = provider["accentColor"]?.string
        entry.environments = [presentation.label]
        entry.redeem = (presentation.id, ["instanceId": .string(instance)])
        merge(providerRowKey(resolve, presentation.id, provider), entry)
      }
    }
    for presentation in presentations {
      for source in presentation.config["usageLimitSources"]?.array ?? [] {
        let label = source["label"]?.string ?? ""
        for hubAccount in source["accounts"]?.array ?? [] {
          guard let limits = hubAccount["usageLimits"], notice(limits) == nil else { continue }
          let row = hubRowKey(resolve, presentation.id, source, hubAccount)
          var entry = account("\(presentation.id):\(source.id ?? ""):\(row)", hubAccount["driver"]?.string ?? "", limits)
          entry.email = hubAccount["email"]?.string
          entry.displayName = entry.email == nil ? hubName(hubAccount) : nil
          entry.plan = hubAccount["plan"]?.string
          entry.sourceLabel = presentations.count > 1 ? "\(presentation.label) · \(label)" : label
          if let credit = limits["resetCredits"]?["nextCreditId"]?.string {
            entry.redeem = (
              presentation.id,
              ["sourceId": .string(source.id ?? ""), "accountId": .string(hubAccount.id ?? ""), "creditId": .string(credit)]
            )
          }
          merge(row, entry)
        }
      }
    }
    return order.compactMap { accounts[$0] }
  }

  private static func name(_ provider: JSON) -> String? {
    provider["displayName"]?.string?.trimmingCharacters(in: .whitespaces).nonEmpty
  }

  static func notices(_ presentations: [LimitPresentation]) -> [String] {
    let label = { (environment: String, subject: String) in presentations.count > 1 ? "\(environment) · \(subject)" : subject }
    // A failed hub read needs no notice when another report already shows the account.
    let resolve = resolver(presentations)
    var shown = Set<String>()
    let hubAccounts = { (visit: (LimitPresentation, JSON, JSON) -> Void) in
      for presentation in presentations {
        for source in presentation.config["usageLimitSources"]?.array ?? [] {
          for account in source["accounts"]?.array ?? [] { visit(presentation, source, account) }
        }
      }
    }
    for presentation in presentations {
      for provider in providersWithLimits(presentation.config) where notice(provider["usageLimits"] ?? .null) == nil {
        shown.insert(providerRowKey(resolve, presentation.id, provider))
      }
    }
    hubAccounts { presentation, source, account in
      if notice(account["usageLimits"] ?? .null) == nil { shown.insert(hubRowKey(resolve, presentation.id, source, account)) }
    }
    var notices: [String] = []
    func add(_ notice: String) { if !notices.contains(notice) { notices.append(notice) } }
    for presentation in presentations {
      for provider in providersWithLimits(presentation.config) {
        guard let limits = provider["usageLimits"] else { continue }
        // A bare "unsupported" means there are no limits; an external usage link shows its message itself.
        if limits["unavailable"]?["reason"]?.string == "unsupported",
          limits["unavailable"]?["message"]?.string?.nonEmpty == nil
            || (limits["externalUsage"] != nil && provider["auth"]?["status"]?.string != "unauthenticated")
        { continue }
        if let notice = notice(limits) { add("\(label(presentation.label, name(provider) ?? provider["driver"]?.string ?? "")): \(notice)") }
      }
      for source in presentation.config["usageLimitSources"]?.array ?? [] {
        let subject = label(presentation.label, source["label"]?.string ?? "")
        let accounts = source["accounts"]?.array ?? []
        let unread = (source["unreadProviders"]?.array ?? []).compactMap(\.string)
        if let error = source["error"]?.string {
          add("\(subject): \(error)")
        } else if accounts.isEmpty, !unread.isEmpty {
          add("\(subject): No Codex, Claude, or Grok accounts. Skipped \(unread.joined(separator: ", ")).")
        } else if (source["kind"]?.string == "http" ? source["quotaAccounts"]?.array ?? [] : accounts).isEmpty {
          add("\(subject): No accounts reported.")
        }
        for account in accounts where account["usageLimits"]?["unavailable"]?["reason"]?.string == "probeFailed" {
          guard shown.insert(hubRowKey(resolve, presentation.id, source, account)).inserted,
            let notice = notice(account["usageLimits"] ?? .null)
          else { continue }
          add("\(subject) · \(account["email"]?.string ?? hubName(account)): \(notice)")
        }
      }
    }
    return notices
  }

  static func externalLinks(_ presentations: [LimitPresentation]) -> [ExternalUsageLink] {
    var links: [ExternalUsageLink] = []
    for presentation in presentations {
      for provider in providersWithLimits(presentation.config) {
        guard let external = provider["usageLimits"]?["externalUsage"], provider["auth"]?["status"]?.string != "unauthenticated",
          let url = external["url"]?.string
        else { continue }
        let driver = provider["driver"]?.string ?? ""
        let account = "\(provider["displayName"]?.string ?? provider["instanceId"]?.string ?? "") on \(presentation.label)"
        if let index = links.firstIndex(where: { $0.driver == driver && $0.url == url }) {
          if !links[index].accounts.contains(account) { links[index].accounts.append(account) }
        } else {
          links.append(
            ExternalUsageLink(
              driver: driver, label: external["label"]?.string ?? url, url: url,
              message: provider["usageLimits"]?["unavailable"]?["message"]?.string, accounts: [account]))
        }
      }
    }
    return links
  }

  /// Quotas an HTTP source reports for accounts that aren't a provider's.
  static func quotaSources(_ presentations: [LimitPresentation]) -> [(id: String, label: String, accounts: [JSON])] {
    var keys: [String] = []
    var found: [String: (source: JSON, environments: [String])] = [:]
    for presentation in presentations {
      for source in presentation.config["usageLimitSources"]?.array ?? [] {
        guard source["kind"]?.string == "http", source["quotaAccounts"]?.array?.isEmpty == false else { continue }
        let key = hubIdentity(presentation.id, source)
        let checked = { (source: JSON) in UsageFormat.date(source["checkedAt"]?.string) ?? .distantPast }
        if let seen = found[key] {
          found[key] = (checked(seen.source) >= checked(source) ? seen.source : source, seen.environments + [presentation.label])
        } else {
          keys.append(key)
          found[key] = (source, [presentation.label])
        }
      }
    }
    return keys.compactMap { key in
      found[key].map { entry in
        let label = entry.source["label"]?.string ?? ""
        let environments = Set(entry.environments)
        let prefix = presentations.count > 1 && environments.count == 1 ? "\(environments.first!) · " : ""
        return (key, prefix + label, entry.source["quotaAccounts"]?.array ?? [])
      }
    }
  }

  static func creditChoices(_ account: LimitAccount, now: Date) -> [ResetCreditChoice] {
    guard let credits = account.resetCredits, account.credits > 0, let redeem = account.redeem else { return [] }
    let expires = { (iso: String?) in UsageFormat.date(iso).map { " · expires in \(UsageFormat.duration($0.timeIntervalSince(now)))" } ?? "" }
    if let options = credits["options"]?.array, redeem.input["instanceId"] != nil {
      return options.map { option in
        let (label, count) = (option["label"]?.string ?? "", option["availableCount"]?.int ?? 0)
        let id = option["creditId"]?.string ?? ""
        return ResetCreditChoice(
          id: id, summary: "\(label) · \(count) left\(expires(option["expiresAt"]?.string))", action: "Use",
          confirmation: "\(label): \(option["description"]?.string ?? "") This cannot be undone.", available: count,
          input: redeem.input.setting("creditId", .string(id)))
      }
    }
    return [
      ResetCreditChoice(
        id: "next", summary: "\(account.credits) banked\(expires(credits["nextExpiresAt"]?.string))", action: "Use reset",
        confirmation: "This redeems one credit on your account and clears the current rate-limit windows. It cannot be undone.",
        available: account.credits, input: redeem.input)
    ]
  }

  static func pools(_ accounts: [LimitAccount], now: Date) -> [LimitPool] {
    var drivers: [String] = []
    var byDriver: [String: [LimitAccount]] = [:]
    for account in accounts {
      if byDriver[account.driver] == nil { drivers.append(account.driver) }
      byDriver[account.driver, default: []].append(account)
    }
    return drivers.map { driver in
      let members = byDriver[driver] ?? []
      let orderWindow = members.flatMap(\.windows).enumerated()
        .min { ($0.element.kindRank, $0.offset) < ($1.element.kindRank, $1.offset) }?.element
      let orderReset = { (account: LimitAccount) -> Double in
        guard let orderWindow, let window = account.windows.first(where: { poolKey(driver, $0) == poolKey(driver, orderWindow) })
        else { return .infinity }
        return member(account, window, now).window.resetsAt?.timeIntervalSince1970 ?? .infinity
      }
      let sortName = { (account: LimitAccount) in (account.displayName ?? account.email ?? account.key).lowercased() }
      let sorted = members.sorted {
        let (left, right) = (orderReset($0), orderReset($1))
        if left != right { return left < right }
        if sortName($0) != sortName($1) { return sortName($0) < sortName($1) }
        return $0.key < $1.key
      }
      return LimitPool(driver: driver, windows: windows(sorted, now: now))
    }
  }

  /// Codex's primary and secondary ids are slots, so its windows pool by kind; other ids name allowances.
  private static func poolKey(_ driver: String, _ window: LimitWindow) -> String {
    driver == "codex" && window.id != "individual" ? window.kind : "\(window.kind):\(window.id)"
  }

  /// How much one plan holds next to another of the same agent; nil when that isn't published.
  private static func capacity(_ account: LimitAccount, _ kind: String) -> Double? {
    guard let plan = account.plan else { return nil }
    if account.driver == "codex", kind == "session" || kind == "weekly" {
      return ["ChatGPT Plus Subscription": 1, "ChatGPT Pro 100 Subscription": 5, "ChatGPT Pro 200 Subscription": 20][plan]
    }
    return account.driver == "claudeAgent" && kind == "session" ? ["Pro": 1, "Max": 5, "Ultra": 20][plan] : nil
  }

  /// A spent weekly window blocks the session window too: show the session as
  /// spent, refilling when the weekly one resets.
  private static func member(_ account: LimitAccount, _ reported: LimitWindow, _ now: Date) -> LimitPoolMember {
    let spentWeekly = reported.kind == "session"
      ? account.windows.first {
        $0.used >= 100 && (account.driver == "claudeAgent" ? $0.id == "seven_day" : account.driver == "codex" && $0.kind == "weekly")
      } : nil
    guard let spentWeekly else { return LimitPoolMember(account: account, window: reported, refillPercent: reported.used) }
    let cutoff = max(now, account.checkedAt)
    var window = reported
    window.used = 100
    window.resetsAt = nil
    // Suppression is not session spending, so it has no session pace clock.
    window.minutes = nil
    var refill = 0.0
    // A stale or missing clock cannot tell when blocked quota becomes usable.
    if let weeklyReset = spentWeekly.resetsAt, let sessionReset = reported.resetsAt, weeklyReset > cutoff, sessionReset > cutoff {
      if sessionReset <= weeklyReset {
        window.resetsAt = weeklyReset
        refill = 100
      } else if reported.used >= 100 {
        window.resetsAt = sessionReset
        refill = 100
      } else {
        window.resetsAt = weeklyReset
        refill = 100 - min(max(reported.used, 0), 100)
      }
    }
    return LimitPoolMember(account: account, window: window, refillPercent: refill)
  }

  private static func windows(_ accounts: [LimitAccount], now: Date) -> [LimitPoolWindow] {
    var keys: [String] = []
    var byKey: [String: [LimitPoolMember]] = [:]
    for account in accounts {
      for reported in account.windows {
        let member = member(account, reported, now)
        let pooled = poolKey(account.driver, member.window)
        let key = byKey[pooled]?.contains { $0.account.key == account.key } == true
          ? "\(member.window.kind):\(member.window.id)" : pooled
        if byKey[key] == nil { keys.append(key) }
        byKey[key, default: []].append(member)
      }
    }
    let pools = keys.map { key -> LimitPoolWindow in
      let members = byKey[key] ?? []
      let first = members[0].window
      let known = members.compactMap { capacity($0.account, first.kind) }
      // One unknown plan makes the pool incomparable, so every member then counts once.
      let weights = known.count == members.count ? known : members.map { _ in 1 }
      let total = weights.reduce(0, +)
      let weighed = Array(zip(members, weights))
      let used = min(max(weighed.map { $0.0.window.used * $0.1 }.sorted().reduce(0, +) / total, 0), 100)
      // Pace is judged only over members with a clock: a window without a reset
      // would count as spend with no time elapsed.
      let timed = weighed.compactMap { member, weight in
        member.window.elapsedShare(now).map { (used: member.window.used * weight, elapsed: $0 * weight, weight: weight) }
      }
      let time = timed.map(\.weight).reduce(0, +)
      let pace = timed.isEmpty
        ? nil : LimitPace(used: timed.map(\.used).reduce(0, +) / time, elapsed: timed.map(\.elapsed).reduce(0, +) / time)
      let resets = weighed.compactMap { member, weight in
        member.window.resetsAt.map {
          (member: member, at: $0, restoresPercent: Int((member.refillPercent * weight / total).rounded()))
        }
      }
      .sorted { $0.at < $1.at }
      return LimitPoolWindow(
        id: members[0].account.driver == "codex" ? key : first.id, kind: first.kind, label: first.label, members: members,
        columns: accounts.map { account in (account, members.first { $0.account.key == account.key }) },
        remainingPercent: Int((100 - used).rounded()), pace: pace, resets: resets)
    }
    let driver = accounts.first?.driver
    return pools.enumerated().sorted { left, right in
      if driver == "antigravity" {
        let (first, second) = (antigravityGroup(left.element), antigravityGroup(right.element))
        if first != second { return first < second }
        return (left.element.kindRank, left.element.id) < (right.element.kindRank, right.element.id)
      }
      return (left.element.kindRank, left.offset) < (right.element.kindRank, right.offset)
    }.map(\.element)
  }

  /// Gemini's windows, then the ones for Claude and GPT, then the rest.
  private static func antigravityGroup(_ window: LimitPoolWindow) -> (Int, String) {
    let label = window.label.trimmingCharacters(in: .whitespaces).lowercased()
    let labelGroup = label.firstMatch(of: /^(.+?)(?: · .+| session| weekly)$/).map { String($0.1) }
    let prefix = window.id.firstMatch(of: /^(.+)-[^-]+$/).map { $0.1.lowercased() }
    let key = prefix ?? (labelGroup != "antigravity" ? labelGroup : nil) ?? window.id.lowercased()
    if prefix?.hasPrefix("gemini") == true || ["session", "weekly"].contains(label) || label.hasPrefix("gemini ")
      || labelGroup?.hasPrefix("gemini") == true
    { return (0, prefix ?? "gemini") }
    if prefix == "3p" || prefix?.hasPrefix("3p-") == true || label.hasPrefix("claude and gpt ")
      || labelGroup?.contains("claude") == true || labelGroup?.contains("gpt") == true
    { return (1, prefix ?? "3p") }
    return (2, key)
  }

  static func displayWindows(_ pool: LimitPool) -> [LimitPoolWindow] {
    guard pool.driver == "cursor" else { return pool.windows }
    let ids = Set(pool.windows.map(\.id))
    let hidesTotal = ids.isSuperset(of: ["autoPercentUsed", "apiPercentUsed"]) || hasDuplicateCursorTotal(pool)
    let rank = { (id: String) in cursorOrder.firstIndex(of: id) ?? cursorOrder.count }
    return pool.windows.filter { !hidesTotal || $0.id != "totalPercentUsed" }.sorted { rank($0.id) < rank($1.id) }
  }

  private static func hasDuplicateCursorTotal(_ pool: LimitPool) -> Bool {
    guard pool.windows.count == 2, let total = pool.windows.first(where: { $0.id == "totalPercentUsed" }),
      let auto = pool.windows.first(where: { $0.id == "autoPercentUsed" }), total.members.count == auto.members.count
    else { return false }
    return total.members.allSatisfy { member in
      member.account.windows.contains {
        $0.id == auto.id && $0.kind == auto.kind && $0.used == member.window.used && $0.resetsAt == member.window.resetsAt
      }
    }
  }
}

extension LimitPoolWindow {
  var kindRank: Int { LimitWindow.kindOrder[kind] ?? 3 }
}

extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
