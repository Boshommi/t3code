import Foundation

/// What a thread's row and menu ask about it, beside the shelves in Sidebar.swift.
extension Sidebar {
  /// `canSnooze`: a thread that needs the user now would wake at once.
  public static func canSnooze(_ thread: JSON, now: Date) -> Bool {
    let request = thread["pendingRuntimeRequest"] ?? .null
    if !request.isNull, request["kind"]?.string != "user_input" { return false }
    if hasGuestMessages(thread) { return false }
    // `hasQueuedTurnStart`: a message sent moments ago whose run has not started.
    guard let sent = ms(thread["latestUserMessageAt"]), abs(now.timeIntervalSince1970 * 1000 - sent) <= 120_000 else {
      return true
    }
    guard present(thread["latestRunId"]) else { return false }
    return [
      ms(thread["latestRunRequestedAt"]), ms(thread["latestRunStartedAt"]), latestRunCompletedAt(thread).flatMap(parse),
    ].contains { ($0 ?? -.infinity) >= sent }
  }

  /// threadListLayout.ts `resolveThreadListWokeAt`: a snooze ended and the user has not opened the thread since.
  public static func woke(_ thread: JSON, now: Date) -> Bool {
    guard let visited = thread["lastVisitedAt"], thread["settledOverride"]?.string != "settled",
      let wake = ms(thread["snoozedUntil"])
    else { return false }
    var wokeAt: Double?
    if raisedHandWhileSnoozed(thread) {
      let snoozedAt = ms(thread["snoozedAt"])
      let failed = failureEdge(thread).flatMap { $0 }.flatMap(parse).flatMap { at in
        snoozedAt.map { at > $0 } ?? true ? at : nil
      }
      let asked = pendingUserInputAt(thread).flatMap { at in snoozedAt.map { at > $0 } == true ? at : nil }
      wokeAt = [failed, asked].compactMap(\.self).max()
        ?? (runtimeStatus(thread) != nil ? ms(thread["updatedAt"]) : nil) ?? snoozedAt
    } else if wake <= now.timeIntervalSince1970 * 1000 {
      wokeAt = wake
    }
    guard let wokeAt else { return false }
    return (ms(visited) ?? -.infinity) < wokeAt
  }

  /// The shelf a thread belongs to by itself, before its group is placed.
  public static func section(_ thread: JSON, now: Date) -> ThreadListSection {
    if effectiveSnoozed(thread, nowMs: now.timeIntervalSince1970 * 1000) { return .snoozed }
    if thread["settledOverride"]?.string == "settled" { return .settled }
    return present(thread["pinnedAt"]) ? .pinned : .active
  }

  /// models.ts `resolveThreadProviderStack`: up to two earlier provider instances, then the current one.
  public static func providerStack(_ thread: JSON) -> [String] {
    let running = runtimeStatus(thread) == nil ? nil : thread["providerInstanceId"]?.string
    guard let current = running ?? thread["modelSelection"]?["instanceId"]?.string else { return [] }
    let earlier = (thread["providerInstanceHistory"]?.array ?? []).compactMap(\.string).filter { $0 != current }
    return earlier.suffix(2) + [current]
  }

  /// models.ts `resolveWorkingStartedAt`, or for a waiting thread when its run ended.
  public static func busySince(_ thread: JSON) -> Double? {
    switch status(thread) {
    case "preparing", "working":
      if let at = thread["activityRunStartedAt"], runtimeStatus(thread) != nil { return ms(at) }
      guard latestRunCompletedAt(thread) == nil, present(thread["latestRunId"]),
        thread["latestRunId"]?.string == thread["activeRunId"]?.string
      else { return nil }
      return ms(thread["latestRunStartedAt"]) ?? ms(thread["latestRunRequestedAt"])
    case "waiting": return latestRunCompletedAt(thread).flatMap(parse)
    default: return nil
    }
  }

  /// When the first snoozed thread wakes, so the list can move it then.
  public static func nextWake(_ snapshot: JSON, now: Date) -> Date? {
    let nowMs = now.timeIntervalSince1970 * 1000
    return (snapshot["threads"]?.array ?? []).lazy.filter { isVisible($0) }.compactMap { ms($0["snoozedUntil"]) }
      .filter { $0 > nowMs && !SnoozePreset.isIndefinite($0) }.min().map { Date(timeIntervalSince1970: $0 / 1000) }
  }

  /// `canMarkLatestRunUnread`: there is a finished result to come back to.
  public static func canMarkUnread(_ thread: JSON) -> Bool {
    latestRunCompletedAt(thread) != nil && !["interrupted", "cancelled"].contains(latestRunStatus(thread))
      && thread["latestRunQuiet"]?.bool != true && !isRunning(thread)
  }

  /// The reverse of `threadRuntimeCanArchive`.
  public static func isRunning(_ thread: JSON) -> Bool {
    let runtime = runtimeStatus(thread)
    if runtime == "queued" { return present(thread["activeRunId"]) }
    return ["preparing", "starting", "running"].contains(runtime)
  }
}
