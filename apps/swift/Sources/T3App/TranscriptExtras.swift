import AppKit
import SwiftUI
import T3Core

/// ProviderSubagentBar.tsx: a provider's own subagent takes no messages, so
/// this status bar stands where the composer would.
struct SubagentFooterBar: View {
  let driver: String?
  let model: String
  let effort: String?
  let run: ThreadExtras.RunTiming?
  let openParent: (() -> Void)?

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        if let driver { ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16)) }
        Text(model).fontWeight(.medium).foregroundStyle(Theme.foreground).lineLimit(1)
        if let effort { Text(effort).foregroundStyle(Theme.mutedForeground) }
      }
      // Ticks once a second only while the subagent works.
      Group {
        if let run, Self.live(run.status) {
          TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.status(run, now: context.date.timeIntervalSince1970 * 1000))
          }
        } else {
          Text(Self.status(run, now: 0))
        }
      }
      .foregroundStyle(Theme.mutedForeground).monospacedDigit().lineLimit(1)
      Spacer(minLength: 0)
      Text("Runs on its own").foregroundStyle(Theme.mutedForeground)
      if let openParent {
        WebButton("Open parent", icon: .arrowUpLeft, variant: .ghost, size: .sm, action: openParent)
      }
    }
    .textStyle(.sm)
    .padding(.leading, Zoom.px(20)).padding(.trailing, Zoom.px(8)).padding(.vertical, Zoom.px(8))
    .frame(minHeight: Zoom.px(48))
    .glass(.composer, radius: Theme.Radius.xl2)
  }

  /// threadExecution.ts `formatProviderSubagentStatus`.
  static func live(_ status: String) -> Bool { ["preparing", "queued", "starting", "running", "waiting"].contains(status) }

  static func status(_ run: ThreadExtras.RunTiming?, now: Double) -> String {
    guard let run else { return "Starting" }
    let isLive = Self.live(run.status)
    let label =
      switch run.status {
      case "waiting": "Waiting"
      case "completed": "Completed"
      case "interrupted": "Interrupted"
      case "failed": "Failed"
      case "cancelled", "rolled_back": "Cancelled"
      default: isLive ? "Working" : "Idle"
      }
    guard isLive || run.status == "completed", let start = run.startedAt, let end = isLive ? now : run.completedAt
    else { return label }
    let elapsed = TimelineItem.duration(max(1_000, ((end - start) / 1_000).rounded(.down) * 1_000))
    return isLive ? "\(label) \(elapsed)" : "\(label) in \(elapsed)"
  }
}

/// Find-in-thread state for one row: whether it holds matches, and the query
/// to mark in text the row draws itself.
struct FindMark: Hashable {
  var query = ""
  var active = false

  /// `text` with every case-insensitive occurrence of `query` tinted, as the
  /// web's find highlights do.
  func highlighting(_ text: String) -> AttributedString { highlighting(AttributedString(text)) }

  /// Keeps the text's own styling (Markdown links, code colors) under the marks.
  func highlighting(_ text: AttributedString) -> AttributedString {
    var attributed = text
    guard !query.isEmpty else { return attributed }
    var searchStart = attributed.startIndex
    while searchStart < attributed.endIndex,
      let range = attributed[searchStart...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
    {
      attributed[range].backgroundColor = active ? Theme.searchMatchActive : Theme.searchMatch
      searchStart = range.upperBound
    }
    return attributed
  }
}

private struct FindMarkKey: EnvironmentKey {
  static let defaultValue: FindMark? = nil
}

extension EnvironmentValues {
  var findMark: FindMark? {
    get { self[FindMarkKey.self] }
    set { self[FindMarkKey.self] = newValue }
  }
}

extension View {
  /// Marks a row with find matches that does not mark the matching words itself.
  func findTint(_ mark: FindMark?) -> some View {
    background {
      if let mark {
        rounded(Theme.Radius.lg).fill(mark.active ? Theme.searchMatchActive : Theme.searchMatch).opacity(0.35).padding(Zoom.px(-6))
      }
    }
  }
}
