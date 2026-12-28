import SwiftUI
import T3Core

@MainActor enum SubagentRowLabel {
  static func status(_ row: SubagentOverview.Row) -> String {
    switch row.request {
    case "approval"?: "Needs approval"
    case "input"?: "Needs input"
    default: row.parked ? "Waiting" : SubagentRowView.label(row.status)
    }
  }

  static func icon(_ status: String) -> String {
    switch status {
    case "completed": "checkmark.circle"
    case "failed": "exclamationmark.circle"
    case "cancelled", "interrupted": "stop.circle"
    case "idle": "circle"
    default: "circle.dotted"
    }
  }

  static func color(_ status: String) -> Color {
    switch status {
    case "completed": Theme.success
    case "failed": Theme.error
    case "pending", "running", "waiting": Theme.info
    default: Theme.mutedForeground
    }
  }
}

/// ThreadSubagentsPanel.tsx: every agent this thread started, live ones first, with the
/// agents they started under them.
struct SubagentsPanel: View {
  let thread: ThreadModel
  let app: AppModel

  var body: some View {
    let overview = thread.overview
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(4)) {
        Text("Subagents").font(.scaled(13, weight: .medium)).padding(.leading, Zoom.px(8))
        Spacer()
        PanelToggle(icon: "xmark", on: false) { thread.closeSide() }.help("Close").accessibilityLabel("Close side panel")
      }
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(44))
      Divider()
      if overview.rows.isEmpty {
        ContentUnavailableView("No subagents yet", systemImage: "person.2").frame(maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: Zoom.px(2)) {
            ForEach(overview.rows) { SubagentOverviewRow(row: $0, thread: thread, app: app) }
          }
          .padding(Zoom.px(8))
        }
        Divider()
        Text(overview.summary).font(.scaled(12)).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
      }
    }
  }
}

private struct SubagentOverviewRow: View {
  let row: SubagentOverview.Row
  let thread: ThreadModel
  let app: AppModel
  @State private var hovering = false
  @State private var expanded = false
  @State private var stopping = false

  private var remote: AppModel? { row.remote.flatMap { AppState.shown?.machine(id: $0.environmentId) } }
  private var opens: Bool { row.childThreadId != nil || remote != nil || !row.members.isEmpty || row.preview != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack(alignment: .top, spacing: Zoom.px(4)) {
        Button(action: open) { summary }.buttonStyle(.plain).disabled(!opens)
        if let stop = row.stop, hovering || stopping {
          PanelToggle(icon: "stop.circle", on: false) { run(stop) }
            .disabled(stopping).help("Stop subagent").accessibilityLabel("Stop \(row.title)")
        }
      }
      if expanded { members }
    }
    .padding(Zoom.px(8))
    .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
    .padding(.leading, CGFloat(min(row.depth, 6)) * Zoom.px(14))
    .onHover { hovering = $0 }
    .contextMenu {
      if let child = row.childThreadId {
        Button("Open in Side Panel") { thread.side = .thread(child, fromAgents: true) }
        Button("Open in Main View") { app.open(threadId: child) }
      }
      if let stop = row.stop { Button("Stop Subagent") { run(stop) } }
    }
  }

  private var summary: some View {
    HStack(alignment: .top, spacing: Zoom.px(8)) {
      Image(systemName: SubagentRowLabel.icon(row.status)).font(.scaled(13)).foregroundStyle(SubagentRowLabel.color(row.status))
        .frame(width: Zoom.px(16)).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(spacing: Zoom.px(6)) {
          Text(row.title).font(.scaled(13, weight: .medium)).lineLimit(1)
          Spacer(minLength: 0)
          SubagentElapsed(status: row.status, startedAt: row.startedAt, completedAt: row.completedAt)
        }
        HStack(spacing: Zoom.px(4)) {
          Text(SubagentRowLabel.status(row))
            .foregroundStyle(row.request != nil ? Theme.warning : row.status == "failed" ? Theme.error : Theme.mutedForeground)
          if let model = app.modelName(row.model, instanceId: row.instanceId) { Text("· \(model)") }
          if let remote = row.remote { Text("· on \(remote.label)") }
          if !row.members.isEmpty { Text("· \(row.members.count) agents") }
        }
        .font(.scaled(11)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        if let preview = row.preview {
          Text(preview).font(.scaled(12)).foregroundStyle(Theme.mutedForeground)
            .lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
        }
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  /// A workflow run's agents.
  private var members: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      ForEach(row.members) { member in
        Button { if let child = member.childThreadId { thread.follow(child, fromAgents: true) } } label: {
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: Zoom.px(6)) {
              Image(systemName: SubagentRowLabel.icon(member.status)).foregroundStyle(SubagentRowLabel.color(member.status))
                .accessibilityHidden(true)
              Text(member.label).lineLimit(1)
              Spacer(minLength: 0)
              Text([member.phase, member.model].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                .foregroundStyle(Theme.mutedForeground)
            }
            if let result = member.result, !result.isEmpty {
              Text(result).foregroundStyle(Theme.mutedForeground).lineLimit(3).multilineTextAlignment(.leading)
            }
          }
          .font(.scaled(12)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(member.childThreadId == nil)
      }
    }
    .padding(.leading, Zoom.px(24))
  }

  private func open() {
    if let child = row.childThreadId {
      thread.follow(child, fromAgents: true)
    } else if let there = row.remote, let remote {
      remote.open(threadId: there.threadId)
    } else {
      expanded.toggle()
    }
  }

  private func run(_ stop: SubagentOverview.StopTarget) {
    stopping = true
    Task {
      await thread.stop(stop)
      stopping = false
    }
  }
}
