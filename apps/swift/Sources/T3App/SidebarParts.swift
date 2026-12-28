import SwiftUI
import T3Core

/// Timestamps and labels for the sidebar's right-aligned relative time.
enum RowTime {
  /// threadSort.ts `resolveThreadActivityTimestamp`.
  static func activity(_ thread: JSON) -> Double? {
    let run = (thread["latestRunId"] ?? .null).isNull ? [] : [thread["latestRunRequestedAt"], thread["latestRunStartedAt"]].map { $0?.string }
    return (run + [thread["latestUserMessageAt"]?.string, Sidebar.latestRunCompletedAt(thread)])
      .compactMap { $0.flatMap(Sidebar.parse) }.max() ?? thread["updatedAt"]?.string.flatMap(Sidebar.parse)
  }

  /// `resolveSettledThreadTimestamp`.
  static func settled(_ thread: JSON) -> Double? {
    thread["settledAt"]?.string.flatMap(Sidebar.parse) ?? activity(thread)
  }

  /// `formatRelativeElapsed` compacted as the sidebar shows it: "now", "49m", "6h", "3d".
  static func label(_ ms: Double?, now: Date) -> String {
    guard let ms else { return "" }
    let minutes = Int(max(0, now.timeIntervalSince1970 * 1000 - ms) / 60_000)
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 24 * 60 { return "\(minutes / 60)h" }
    return "\(minutes / (24 * 60))d"
  }
}

/// threadPullRequests.ts `resolveThreadPullRequestBadge`, from the shell's links only:
/// the web's live VCS status for a lone PR is not in the shell.
struct PullRequestBadge: Equatable {
  enum Kind { case single, several, stack }
  let kind: Kind
  let text: String
  /// open, draft, merged or closed; nil while the snapshot is pending.
  let state: String?

  init?(_ thread: JSON) {
    let visible = (thread["pullRequests"]?.array ?? []).filter { $0["source"]?.string != "stack-dismissed" }
    guard let first = visible.first else { return nil }
    let states = visible.map { $0["snapshot"]?["state"]?.string ?? "open" }
    let allDraft = visible.allSatisfy {
      $0["snapshot"]?["state"]?.string == "open" && $0["snapshot"]?["isDraft"]?.bool == true
    }
    let aggregate =
      allDraft ? "draft"
      : states.contains("open") ? "open" : states.allSatisfy { $0 == "merged" } ? "merged" : "closed"
    if visible.count == 1 {
      kind = .single
      text = "\(first["number"]?.int ?? 0)"
      state = first["snapshot"]?.isNull == false ? (allDraft ? "draft" : states[0]) : nil
      return
    }
    let stacks = Set(visible.map { $0["stack"]?["id"]?.string })
    kind = stacks.count == 1 && stacks.first! != nil ? .stack : .several
    text = kind == .stack ? "\(visible.count)" : "+\(visible.count)"
    state = aggregate
  }

  var color: Color { Self.color(state) }

  /// `PULL_REQUEST_STATE_PRESENTATION` tones.
  static func color(_ state: String?) -> Color {
    switch state {
    case "open": .tw("emerald-600", dark: "emerald-300/90")
    case "merged": .tw("violet-600", dark: "violet-300/90")
    case "closed": .tw("red-600", dark: "red-300/90")
    case "draft": .tw("zinc-500", dark: "zinc-400/80")
    default: Theme.mutedForeground
    }
  }
}

/// A thread's status as an icon, for the palette and the recent-thread switcher; rows draw `ThreadBadge`.
enum RowStatus {
  static func glyph(_ thread: ThreadRow) -> (icon: Lucide, color: Color, label: String)? {
    switch thread.status {
    case "working": (.circleDashed, Theme.info, "Working")
    case "preparing": (.circleDashed, Theme.info, "Preparing")
    case "action": (.messageSquareWarning, Theme.warning, "Needs your action")
    case "request": (.userRound, .tw("indigo-600", dark: "indigo-300"), "Guest message waiting")
    case "waiting": (.circleDotDashed, Theme.mutedForeground, "Waiting")
    case "approval": (.shieldQuestion, Theme.warning, "Needs approval")
    case "input": (.messageCircleQuestion, .tw("indigo-600", dark: "indigo-300"), "Needs your answer")
    case "limited": (.circleAlert, Theme.warning, "Usage limit reached")
    case "failed": (.circleAlert, Theme.error, "Failed")
    default: thread.unread ? (.circleCheck, Theme.success, "Finished — not viewed yet") : nil
    }
  }

  /// threadStatus.ts `shouldRecedeThreadListRow`.
  static func recedes(_ thread: ThreadRow, active: Bool, picked: Bool) -> Bool {
    if active || picked || ["input", "action", "request"].contains(thread.status) { return false }
    if thread.running || thread.status == "waiting" { return true }
    if thread.status == "ready" || thread.status == "approval" { return !thread.unread && !thread.woke }
    return false
  }
}
