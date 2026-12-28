import SwiftUI
import T3Core

/// V2LifecycleRow.tsx `SubagentTimelineLink`: an agent this thread started, with what it is at.
struct SubagentRowView: View {
  let row: TranscriptRow
  let open: (String) -> Void
  @State private var hovering = false

  var body: some View {
    let status = row.agent?.status ?? ""
    let failed = status == "failed"
    HStack(spacing: Zoom.px(6)) {
      Icon(.bot, size: 16, strokeWidth: 2).foregroundStyle(Theme.iconMuted).opacity(0.7)
        .frame(width: Zoom.px(24), height: Zoom.px(24)).accessibilityHidden(true)
      HStack(spacing: Zoom.px(8)) {
        Text(row.title).fontWeight(.medium).foregroundStyle(Theme.foreground).layoutPriority(1)
        if !row.body.isEmpty, row.body != row.title {
          Text(row.body).foregroundStyle(failed ? Theme.destructiveForeground : hovering ? Theme.foreground : Theme.secondaryLabel)
        }
      }
      .lineLimit(1).truncationMode(.tail)
      Spacer(minLength: Zoom.px(8))
      HStack(spacing: Zoom.px(8)) {
        SubagentElapsed(status: status, startedAt: row.agent?.startedAt, completedAt: row.agent?.completedAt)
        switch status {
        case "failed": Icon(.x, size: 14).foregroundStyle(Theme.destructive)
        case "completed": Icon(.check, size: 14).foregroundStyle(Theme.success)
        case "idle", "cancelled", "interrupted": Icon(.circleStop, size: 14).foregroundStyle(Theme.mutedForeground)
        default: WebSpinner(size: 14, color: Theme.mutedForeground)
        }
      }
    }
    .textStyle(.sm)
    .padding(.leading, Zoom.px(2)).padding(.trailing, Zoom.px(8))
    .frame(height: Zoom.px(28))
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture { row.childThreadId.map(open) }
    .rowHelp(row.childThreadId == nil ? Self.label(status) : "Open \(row.title)")
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(row.childThreadId == nil ? [] : .isButton)
    .accessibilityValue(Self.label(status))
  }

  /// V2LifecycleRow.tsx `STATUS_VISUALS` labels.
  static func label(_ status: String) -> String {
    switch status {
    case "pending": "Queued"
    case "running": "Running"
    case "waiting": "Waiting"
    case "idle": "Idle · resumable"
    case "completed": "Completed"
    case "failed": "Failed"
    case "cancelled", "interrupted": "Stopped"
    default: status.capitalized
    }
  }
}

/// AgentElapsed.tsx: a live agent's time so far, ticking once a second; a
/// settled one's total; nothing before it starts.
struct SubagentElapsed: View {
  let status: String
  let startedAt: Double?
  let completedAt: Double?

  var body: some View {
    Group {
      if let startedAt, TranscriptRow.Agent.live(status) {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(Self.format(context.date.timeIntervalSince1970 * 1000 - startedAt))
        }
      } else if let startedAt, let completedAt {
        Text(Self.format(completedAt - startedAt))
      }
    }
    .font(.scaled(12)).monospacedDigit().foregroundStyle(Theme.mutedForeground)
  }

  /// AgentElapsed.tsx `formatElapsedSeconds`.
  static func format(_ ms: Double) -> String {
    let seconds = max(0, Int(ms / 1000))
    let (minutes, hours) = (seconds / 60, seconds / 3600)
    if minutes == 0 { return "\(seconds)s" }
    if hours == 0 { return "\(minutes)m \(String(format: "%02d", seconds % 60))s" }
    return "\(hours)h \(String(format: "%02d", minutes % 60))m"
  }
}
