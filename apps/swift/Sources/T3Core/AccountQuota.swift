import Foundation

/// usageLimits.ts `quotaAlert`: only an account running low or out is worth a glance.
public enum QuotaAlert: Equatable, Sendable {
  case low(remaining: Int)
  /// When every exhausted window has reset; nil when one has no reset time.
  case empty(backAt: Date?)

  public static let lowPercent = 20

  public struct Window: Sendable {
    public let label: String
    public let remaining: Int
    public let resetsAt: Date?
    /// The only window of its account needs no name.
    var alone = true

    /// "96% left · resets in 6d 14h".
    public func summary(now: Date) -> String {
      let name = alone || label.isEmpty ? "" : "\(label) · "
      guard let resetsAt, resetsAt > now else { return "\(name)\(remaining)% left" }
      return "\(name)\(remaining)% left · resets in \(QuotaAlert.span(until: resetsAt, now: now))"
    }

    init(_ json: JSON, now: Date) {
      label = json["label"]?.string ?? ""
      resetsAt = json["resetsAt"]?.string.flatMap(Sidebar.parse).map { Date(timeIntervalSince1970: $0 / 1000) }
      // A reading can be older than its reset, so a passed reset counts as refilled.
      let left = (100 - min(100, max(0, json["usedPercent"]?.number ?? 0)) + 0.5).rounded(.down)
      remaining = resetsAt.map { $0 <= now } == true ? 100 : Int(left)
    }
  }

  static func windows(_ limits: JSON?, now: Date) -> [Window] {
    guard let limits, limits["needsUsageAccess"]?.bool != true,
      !["unsupported", "probeFailed"].contains(limits["unavailable"]?["reason"]?.string ?? "")
    else { return [] }
    return (limits["windows"]?.array ?? []).map { Window($0, now: now) }
  }

  public init?(_ limits: JSON?, now: Date) {
    let windows = Self.windows(limits, now: now)
    guard let remaining = windows.map(\.remaining).min(), remaining <= Self.lowPercent else { return nil }
    guard remaining <= 0 else {
      self = .low(remaining: remaining)
      return
    }
    let resets = windows.filter { $0.remaining <= 0 }.map(\.resetsAt)
    self = .empty(backAt: resets.contains { $0 == nil } ? nil : resets.compactMap { $0 }.max())
  }

  /// usageLimitsCopy.ts: "12% left", "Back in 3h 5m", "Back shortly" or "Limit reached".
  public func label(now: Date) -> String {
    switch self {
    case .low(let remaining): return "\(remaining)% left"
    case .empty(nil): return "Limit reached"
    case .empty(let backAt?):
      return backAt.timeIntervalSince(now) < 60 ? "Back shortly" : "Back in " + Self.span(until: backAt, now: now)
    }
  }

  static func span(until date: Date, now: Date) -> String {
    let minutes = Int(date.timeIntervalSince(now) / 60)
    let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
    return days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h \(minutes % 60)m" : "\(minutes)m"
  }

  /// usageLimits.ts `tightestLimitWindow`.
  public static func tightest(_ limits: JSON?, now: Date) -> Window? {
    let windows = windows(limits, now: now)
    var tightest = windows.min { $0.remaining < $1.remaining }
    tightest?.alone = windows.count < 2
    return tightest
  }

  /// One line per window: "Weekly: 12% left, resets Tue 14:05".
  public static func details(_ limits: JSON?, now: Date) -> [String] {
    windows(limits, now: now).map { window in
      let reset = window.resetsAt.flatMap { $0 > now ? $0 : nil }.map { ", resets \(time($0, now: now))" } ?? ""
      return "\(window.label.isEmpty ? "Limit" : window.label): \(window.remaining)% left\(reset)"
    }
  }

  public static func time(_ date: Date, now: Date) -> String {
    let near = Calendar.current.isDate(date, inSameDayAs: now)
    let week = abs(date.timeIntervalSince(now)) < 6 * 86400
    return near
      ? date.formatted(date: .omitted, time: .shortened)
      : week
        ? date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
  }
}

/// UsageLimitRecoveryBanner.tsx: a thread whose last run hit a usage limit,
/// read from its shell row.
public struct LimitStop: Equatable, Sendable {
  public let threadId: String
  public let runId: String
  public let errorCode: String?
  /// The raw time, which `limitRecovery` must carry back unchanged.
  public let resetAt: String?
  public let resetDate: Date?
  public let canSchedule: Bool
  public let resumes: Bool
  public let snoozed: Bool
  /// The server retries after an earlier reset did not help.
  public let isRetry: Bool

  private static let workspaceCode = "subscription_sharing_workplace_individual_usage_limit_exceeded"
  public var workspaceLimit: Bool { errorCode == Self.workspaceCode }
  public var chatGptLimit: Bool { workspaceLimit || errorCode == "subscription_sharing_usage_limit_exceeded" }

  public init?(thread: JSON, now: Date) {
    guard thread["status"]?.string == "failed", thread["lastErrorClass"]?.string == "usage_limit",
      let threadId = thread.id, let runId = thread["latestRunId"]?.string
    else { return nil }
    let parse = { (key: String) in thread[key]?.string.flatMap(Sidebar.parse) }
    let stopped = parse("latestRunCompletedAt") ?? parse("latestRunRequestedAt") ?? parse("updatedAt") ?? 0
    let recovery = thread["limitRecovery"].flatMap { $0["runId"]?.string == runId ? $0 : nil }
    let snoozedUntil = parse("snoozedUntil")
    let reported = thread["usageLimitResetAt"]?.string
    // orchestrationV2ThreadError.ts `usageLimitNoticeResetAt`.
    var resetAt = reported
    if !(reported.flatMap(Sidebar.parse).map { $0 > stopped } ?? false), let recovery,
      let retry = recovery["resetAt"]?.string, let retryAt = Sidebar.parse(retry), retryAt > stopped
    {
      let snooze = recovery["snooze"]?.bool == true && snoozedUntil == retryAt && retryAt > now.timeIntervalSince1970 * 1000
      if recovery["autoResume"]?.bool == true || snooze { resetAt = retry }
    }
    let reset = resetAt.flatMap(Sidebar.parse)
    self.threadId = threadId
    self.runId = runId
    self.resetAt = resetAt
    errorCode = thread["lastErrorCode"]?.string
    isRetry = resetAt != reported
    resetDate = reset.map { Date(timeIntervalSince1970: $0 / 1000) }
    canSchedule = thread["settledOverride"]?.string != "settled" && reset.map { $0 > stopped } == true
    let own = recovery != nil && recovery?["resetAt"]?.string == resetAt
    resumes = canSchedule && own && recovery?["autoResume"]?.bool == true
    // limitRecoveryOwnsSnooze
    snoozed = own && recovery?["snooze"]?.bool == true && reset != nil && snoozedUntil == reset
  }

  public var title: String { chatGptLimit ? "ChatGPT usage limit reached" : "Usage limit reached" }

  public func detail(now: Date) -> String {
    if workspaceLimit, !(isRetry && resumes) {
      return "You've reached your workspace's limit for using your ChatGPT plan in other apps."
    }
    guard let resetDate else { return "Reset time unavailable; retry manually" }
    let passed = resetDate <= now
    if isRetry, passed { return "Waiting to retry" }
    return "\(passed ? "Reset" : resumes ? "Resumes" : "Resets") \(QuotaAlert.time(resetDate, now: now))"
  }
}
