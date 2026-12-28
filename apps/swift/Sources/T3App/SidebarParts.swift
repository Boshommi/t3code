import SwiftUI
import T3Core

/// Timestamps and labels for the sidebar's right-aligned relative time.
enum RowTime {
  static func activity(_ thread: JSON) -> Double? {
    (thread["latestUserMessageAt"]?.string ?? thread["updatedAt"]?.string).flatMap(Sidebar.parse)
  }

  /// threadSort.ts `resolveSettledThreadTimestamp`.
  static func settled(_ thread: JSON) -> Double? {
    if let settled = thread["settledAt"]?.string.flatMap(Sidebar.parse) { return settled }
    let run = thread["latestRun"]
    return [
      thread["latestUserMessageAt"], run?["requestedAt"], run?["startedAt"], run?["completedAt"],
    ].compactMap { $0?.string.flatMap(Sidebar.parse) }.max()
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

  var icon: String {
    if kind == .stack { return "square.stack.3d.up" }
    return state == "merged" ? "arrow.triangle.merge" : "arrow.triangle.pull"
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

/// The leading status glyph of a compact sidebar row (Sidebar.tsx `topStatus`).
enum RowStatus {
  static func glyph(_ thread: ThreadRow) -> (icon: String, color: Color, label: String)? {
    switch thread.status {
    case "working": ("circle.dashed", Theme.info, "Working")
    case "preparing": ("circle.dashed", Theme.info, "Preparing")
    case "action": ("exclamationmark.bubble", Theme.warning, "Needs your action")
    case "request": ("person.crop.circle.badge.questionmark", Color.tw("indigo-600", dark: "indigo-300"), "Guest message waiting")
    case "waiting": ("circle.dotted", Theme.mutedForeground, "Waiting")
    case "approval": ("exclamationmark.shield", Theme.warning, "Needs approval")
    case "input": ("questionmark.bubble", Color.tw("indigo-600", dark: "indigo-300"), "Needs your answer")
    case "limited": ("exclamationmark.circle", Theme.warning, "Usage limit reached")
    case "failed": ("exclamationmark.circle", Theme.error, "Failed")
    default: thread.unread ? ("checkmark.circle", Theme.success, "Finished — not viewed yet") : nil
    }
  }

  /// Sidebar.logic.ts `shouldRecedeSidebarThread`.
  static func recedes(_ thread: ThreadRow, active: Bool) -> Bool {
    if active || ["input", "action", "request"].contains(thread.status) { return false }
    if thread.running || thread.status == "waiting" { return true }
    if thread.status == "ready" || thread.status == "approval" { return !thread.unread }
    return false
  }
}

/// SidebarProjectGroup.tsx presets; the web keeps project colors and collapsed
/// projects client-side, so they live in UserDefaults here.
enum ProjectTint {
  static let presets: [UInt32] = [
    0xEF4444, 0xF97316, 0xEAB308, 0x22C55E, 0x14B8A6, 0x3B82F6, 0x8B5CF6, 0xEC4899, 0x64748B,
  ]
  static let opacity = 0.14

  /// `key\tRRGGBB` lines.
  static func decode(_ text: String) -> [String: UInt32] {
    var colors: [String: UInt32] = [:]
    for line in text.split(separator: "\n") {
      let parts = line.split(separator: "\t")
      if parts.count == 2, let value = UInt32(parts[1], radix: 16) { colors[String(parts[0])] = value }
    }
    return colors
  }

  static func encode(_ colors: [String: UInt32]) -> String {
    colors.map { "\($0.key)\t\(String($0.value, radix: 16))" }.sorted().joined(separator: "\n")
  }
}

/// Lucide glyphs SF Symbols lacks (git-pull-request, chart-no-axes-column,
/// panel-left, panel-left-close), on lucide's 24-unit grid.
struct LucideGlyph: Shape {
  enum Kind { case pullRequest, usage, panelLeft, panelLeftClose }
  let kind: Kind

  func path(in rect: CGRect) -> Path {
    var path = Path()
    switch kind {
    case .pullRequest:
      path.addEllipse(in: CGRect(x: 15, y: 15, width: 6, height: 6))
      path.addEllipse(in: CGRect(x: 3, y: 3, width: 6, height: 6))
      path.move(to: CGPoint(x: 13, y: 6))
      path.addLine(to: CGPoint(x: 16, y: 6))
      path.addQuadCurve(to: CGPoint(x: 18, y: 8), control: CGPoint(x: 18, y: 6))
      path.addLine(to: CGPoint(x: 18, y: 15))
      path.move(to: CGPoint(x: 6, y: 9))
      path.addLine(to: CGPoint(x: 6, y: 21))
    case .usage:
      for (x, top) in [(18.0, 10.0), (12, 4), (6, 14)] {
        path.move(to: CGPoint(x: x, y: 20))
        path.addLine(to: CGPoint(x: x, y: top))
      }
    case .panelLeft, .panelLeftClose:
      path.addRoundedRect(in: CGRect(x: 3, y: 3, width: 18, height: 18), cornerSize: CGSize(width: 2, height: 2))
      path.move(to: CGPoint(x: 9, y: 3))
      path.addLine(to: CGPoint(x: 9, y: 21))
      if kind == .panelLeftClose {
        path.move(to: CGPoint(x: 16, y: 15))
        path.addLine(to: CGPoint(x: 13, y: 12))
        path.addLine(to: CGPoint(x: 16, y: 9))
      }
    }
    let scale = min(rect.width, rect.height) / 24
    return path.applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(
      CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }

  func icon(size: CGFloat) -> some View {
    stroke(style: StrokeStyle(lineWidth: max(1, size / 12), lineCap: .round, lineJoin: .round))
      .frame(width: size, height: size)
  }
}
