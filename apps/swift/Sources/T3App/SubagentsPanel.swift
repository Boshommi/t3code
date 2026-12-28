import SwiftUI
import T3Core

@MainActor enum SubagentRowLabel {
  static func status(_ row: SubagentOverview.Row) -> String {
    switch row.request {
    case "approval"?: "Needs approval"
    case "input"?: "Needs input"
    default: row.parked ? "Waiting" : status(row.status)
    }
  }

  /// ThreadRelationshipIcon.tsx `threadRelationshipStatusLabel`.
  static func status(_ status: String) -> String {
    switch status {
    case "pending": "Queued"
    case "running": "Running"
    case "waiting": "Waiting"
    case "idle": "Idle"
    case "completed": "Done"
    case "failed": "Failed"
    case "cancelled", "interrupted": "Stopped"
    default: "Unknown"
    }
  }

  static func icon(_ status: String) -> Lucide {
    switch status {
    case "completed": .circleCheck
    case "failed": .circleAlert
    case "cancelled", "interrupted": .circleStop
    case "idle": .circle
    default: .circleDashed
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
  /// What the user opened and closed; rows are dropped as they scroll out of view.
  @State private var workflows: [String: Bool] = [:]
  @State private var phases: [String: Bool] = [:]
  @State private var stopping: String?

  var body: some View {
    let overview = thread.overview
    if overview.rows.isEmpty {
      empty
    } else {
      VStack(spacing: 0) {
        WebScrollArea(fade: true) {
          LazyVStack(spacing: 0) {
            ForEach(overview.rows) { row in item(row) }
          }
          .padding(Zoom.px(6))
        }
        Text("\(overview.summary) · \(overview.rows.count) subagent\(overview.rows.count == 1 ? "" : "s")")
          .textStyle(.xs2).monospacedDigit().foregroundStyle(Theme.mutedForeground).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(6))
          .divider(.top, Theme.border.opacity(0.6))
      }
    }
  }

  private var empty: some View {
    VStack(spacing: Zoom.px(8)) {
      if app.phase == .live {
        Icon(.bot, size: 24).foregroundStyle(Theme.mutedForeground.opacity(0.6)).accessibilityHidden(true)
        Text("No subagents yet").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      } else {
        WebSpinner(size: 14)
        Text("Loading…").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .padding(Zoom.px(24))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: Rows

  @ViewBuilder private func item(_ row: SubagentOverview.Row) -> some View {
    let expanded = workflows[row.key] ?? row.live
    let open = opener(row)
    SubagentRow(
      depth: row.depth, driver: driver(row), status: row.status, title: row.title,
      isOpen: isOpen(row.childThreadId), childCount: row.childCount, remote: row.remote?.label,
      trailing: SubagentTrailing(row: row), model: app.modelName(row.model, instanceId: row.instanceId),
      branch: row.branch == app.threadShell(thread.threadId)?["branch"]?.string ? nil : row.branch,
      preview: row.preview, updatedAt: row.active ? nil : row.updatedAt, open: open,
      expanded: row.members.isEmpty ? nil : expanded, expand: { workflows[row.key] = !expanded }
    ) {
      actions(row)
    }
    .webContextMenu { menu(row) }
    if !row.members.isEmpty, expanded {
      ForEach(row.phases) { phase in
        let key = "\(row.key)|\(phase.index)"
        let shown = phases[key] ?? phase.running
        SubagentPhaseHeader(phase: phase, depth: row.depth + 1, open: shown) { phases[key] = !shown }
        if shown { ForEach(phase.members) { member($0, of: row) } }
      }
      ForEach(row.members.filter { $0.phaseIndex == nil }) { member($0, of: row) }
    }
  }

  private func member(_ member: SubagentOverview.Member, of row: SubagentOverview.Row) -> some View {
    SubagentRow(
      depth: row.depth + 1, rail: true, driver: driver(row), status: member.status, title: member.label,
      isOpen: isOpen(member.childThreadId), trailing: SubagentTrailing(member: member), preview: member.result,
      open: member.childThreadId.map { id in { thread.follow(id, fromAgents: true) } }
    ) {
      EmptyView()
    }
  }

  @ViewBuilder private func actions(_ row: SubagentOverview.Row) -> some View {
    if let stop = row.stop {
      let label = isWorkflow(stop) ? "Stop entire workflow" : "Stop subagent"
      Button { run(stop, row) } label: {
        if stopping == row.key {
          WebSpinner(size: 12)
        } else {
          RoundedRectangle(cornerRadius: Zoom.px(1.5)).fill(Theme.destructive).frame(width: Zoom.px(10), height: Zoom.px(10))
        }
      }
      .buttonStyle(.web(.ghost, size: .iconMicro)).disabled(stopping != nil)
      .accessibilityLabel(isWorkflow(stop) ? label : "Stop subagent \(row.title)").webTooltip(label, describes: false)
    }
    if let child = row.childThreadId {
      WebButton(icon: .arrowUpRight, label: "Open in main view", size: .iconMicro, iconSize: 14) { app.open(threadId: child) }
        .webTooltip("Open in main view", describes: false)
    }
  }

  @WebMenuBuilder private func menu(_ row: SubagentOverview.Row) -> [WebMenuEntry] {
    if let child = row.childThreadId {
      WebMenuItem("Open in side panel") { thread.side = .thread(child, fromAgents: true) }
      WebMenuItem("Open in main view") { app.open(threadId: child) }
    }
    if let stop = row.stop {
      WebMenuItem(isWorkflow(stop) ? "Stop entire workflow" : "Stop subagent") { run(stop, row) }
    }
  }

  private func isWorkflow(_ stop: SubagentOverview.StopTarget) -> Bool {
    if case .workflow = stop { true } else { false }
  }

  private func isOpen(_ child: String?) -> Bool { child.map { thread.panel.tabs.contains(.thread($0)) } ?? false }

  private func machine(_ row: SubagentOverview.Row) -> AppModel? {
    row.remote.flatMap { AppState.shown?.machine(id: $0.environmentId) }
  }

  private func driver(_ row: SubagentOverview.Row) -> String? {
    (row.remote == nil ? app : machine(row))?.providers.first { $0.id == row.instanceId }?.driver
  }

  private func opener(_ row: SubagentOverview.Row) -> (() -> Void)? {
    if let child = row.childThreadId { return { thread.follow(child, fromAgents: true) } }
    if let there = row.remote, let machine = machine(row) { return { machine.open(threadId: there.threadId) } }
    return nil
  }

  private func run(_ stop: SubagentOverview.StopTarget, _ row: SubagentOverview.Row) {
    guard stopping == nil else { return }
    stopping = row.key
    Task {
      await thread.stop(stop)
      stopping = nil
    }
  }
}

/// `SubagentRowLayout`.
private struct SubagentRow<Actions: View>: View {
  let depth: Int
  var rail = false
  let driver: String?
  let status: String
  let title: String
  var isOpen = false
  var childCount = 0
  var remote: String?
  let trailing: SubagentTrailing
  var model: String?
  var branch: String?
  var preview: String?
  var updatedAt: Double?
  let open: (() -> Void)?
  var expanded: Bool?
  var expand: () -> Void = {}
  @ViewBuilder let actions: Actions
  @State private var hovering = false

  var body: some View {
    let depth = CGFloat(min(depth, 3))
    let hides = hovering && Actions.self != EmptyView.self
    HStack(spacing: Zoom.px(10)) {
      if rail {
        Rectangle().fill(Theme.border.opacity(0.7)).frame(width: Theme.borderWidth, height: Zoom.px(28)).padding(.leading, -Zoom.px(8))
      }
      Button { open?() } label: { summary(hides: hides) }
        .buttonStyle(.plain).allowsHitTesting(open != nil).pointerStyle(open == nil ? nil : .link)
        .webTooltip(side: .leading) {
          VStack(alignment: .leading, spacing: 0) {
            Text(title).fontWeight(.medium)
            Text([remote.map { "Open on \($0)" } ?? SubagentRowLabel.status(status), model].compactMap { $0 }.joined(separator: " · "))
              .foregroundStyle(Theme.mutedForeground)
            if let preview { Text(preview).foregroundStyle(Theme.mutedForeground).lineLimit(6) }
          }
          .frame(maxWidth: Zoom.px(320), alignment: .leading)
        }
      if let expanded {
        Button(action: expand) { Icon(.chevronDown, size: 14).rotationEffect(.degrees(expanded ? 180 : 0)) }
          .buttonStyle(.web(.ghost, size: .iconMicro))
          .accessibilityLabel("\(expanded ? "Collapse" : "Expand") \(title)")
      }
    }
    .padding(.leading, Zoom.px(8 + depth * 20)).padding(.trailing, Zoom.px(6)).padding(.vertical, Zoom.px(6))
    .overlay(alignment: .topLeading) {
      if !rail, depth > 0 {
        SubagentElbow().stroke(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth)
          .frame(width: Zoom.px(8)).padding(.leading, Zoom.px(20 + (depth - 1) * 20))
      }
    }
    .overlay(alignment: .trailing) {
      if hides {
        HStack(spacing: Zoom.px(2)) { actions }.padding(.trailing, Zoom.px(expanded == nil ? 6 : 38))
      }
    }
    .background(hovering ? Theme.accent.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(6)))
    .contentShape(.rect)
    .onHover { hovering = $0 }
  }

  private func summary(hides: Bool) -> some View {
    HStack(spacing: Zoom.px(10)) {
      SubagentAvatar(driver: driver, status: status)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(6)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          if let remote { Text("on \(remote)").textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize() }
          if isOpen { Circle().fill(Theme.primary.opacity(0.7)).frame(width: Zoom.px(6), height: Zoom.px(6)) }
          if childCount > 0 {
            HStack(spacing: Zoom.px(2)) {
              Icon(.gitFork, size: 12)
              Text("\(childCount)").textStyle(.xs2).monospacedDigit()
            }
            .foregroundStyle(Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          trailing.opacity(hides ? 0 : 1).fixedSize()
        }
        if model != nil || branch != nil || preview != nil || updatedAt != nil {
          HStack(spacing: Zoom.px(6)) {
            if let model { Text(model).fixedSize() }
            if let branch {
              HStack(spacing: Zoom.px(2)) {
                Icon(.gitBranch, size: 10)
                Text(branch).textStyle(.xs2, mono: true).truncationMode(.middle)
              }
              .frame(maxWidth: Zoom.px(112)).fixedSize()
            }
            if let preview {
              Text(model == nil && branch == nil ? preview : "· \(preview)")
                .foregroundStyle(status == "failed" ? Theme.destructive.opacity(0.9) : Theme.mutedForeground.opacity(0.85))
            }
            Spacer(minLength: 0)
            if let updatedAt {
              TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(PaletteSearch.relativeTime(updatedAt, now: context.date) ?? "")
              }
              .monospacedDigit().opacity(hides ? 0 : 1).fixedSize()
            }
          }
          .textStyle(.xs2).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
      }
    }
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
  }
}

/// The line from a row's parent, down to the middle of its avatar.
private struct SubagentElbow: Shape {
  func path(in row: CGRect) -> Path {
    let rect = CGRect(x: row.minX, y: row.minY, width: row.width, height: row.height / 2)
    let radius = min(Zoom.px(4), rect.width, rect.height)
    return Path { path in
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
      path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    }
  }
}

/// V2LifecycleRow.tsx `SubagentAvatar`.
private struct SubagentAvatar: View {
  let driver: String?
  let status: String

  var body: some View {
    Group {
      if let driver {
        ProviderMarkView(driver: driver).frame(width: Zoom.px(14), height: Zoom.px(14))
      } else {
        Icon(.bot, size: 14).foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(width: Zoom.px(24), height: Zoom.px(24))
    .background(Theme.muted, in: .circle)
    .overlay { Circle().strokeBorder(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth) }
    .overlay(alignment: .bottomTrailing) {
      Circle().fill(dot).frame(width: Zoom.px(8), height: Zoom.px(8))
        .background { Circle().fill(Theme.background).padding(-Zoom.px(2)) }
        .offset(x: 1, y: 1)
    }
    .accessibilityHidden(true)
  }

  private var dot: Color {
    switch status {
    case "pending", "running", "waiting": Theme.info
    case "completed": Theme.success
    case "failed": Theme.destructive
    case "idle": Theme.mutedForeground.opacity(0.5)
    default: Theme.mutedForeground.opacity(0.6)
    }
  }
}

/// `SubagentRowTrailing`: "Running · 12s".
private struct SubagentTrailing: View {
  let label: String?
  let color: Color
  var strong = false
  let status: String
  let startedAt: Double?
  let completedAt: Double?

  init(row: SubagentOverview.Row) {
    let failed = row.status == "failed"
    let timed = SubagentElapsedCompact.isTimed(row.status, row.startedAt, row.completedAt)
    let asks = row.request != nil
    label = row.active || failed || row.parked || asks || !timed ? SubagentRowLabel.status(row) : nil
    color = asks || row.active ? Theme.info : failed ? Theme.destructive : Theme.mutedForeground
    strong = asks
    (status, startedAt, completedAt) = (row.status, row.startedAt, row.completedAt)
  }

  init(member: SubagentOverview.Member) {
    label = member.cached ? "Cached" : member.startedAt == nil ? SubagentRowLabel.status(member.status) : nil
    color = member.status == "failed" ? Theme.destructive : Theme.mutedForeground
    status = member.status
    (startedAt, completedAt) = member.cached ? (nil, nil) : (member.startedAt, member.completedAt)
  }

  var body: some View {
    let timed = SubagentElapsedCompact.isTimed(status, startedAt, completedAt)
    HStack(spacing: Zoom.px(4)) {
      if let label {
        Text(label).fontWeight(strong ? .medium : .regular)
        if timed { Text("·") }
      }
      if timed {
        SubagentElapsedCompact(status: status, startedAt: startedAt, completedAt: completedAt)
          .foregroundStyle(label == nil ? color : Theme.mutedForeground)
      }
    }
    .textStyle(.xs2).monospacedDigit().foregroundStyle(color)
  }
}

private struct SubagentPhaseHeader: View {
  let phase: SubagentOverview.Phase
  let depth: Int
  let open: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: Zoom.px(6)) {
        Rectangle().fill(Theme.border.opacity(0.7)).frame(width: Theme.borderWidth, height: Zoom.px(20)).padding(.leading, -Zoom.px(8))
        Icon(.chevronDown, size: 12).rotationEffect(.degrees(open ? 0 : -90))
        Text(phase.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        Text("\(phase.settled)/\(phase.members.count)")
        SubagentElapsedCompact(status: phase.running ? "running" : "completed", startedAt: phase.startedAt, completedAt: phase.completedAt)
      }
      .textStyle(.xs2, .medium).monospacedDigit()
      .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
      .padding(.leading, Zoom.px(8 + CGFloat(min(depth, 3)) * 20)).padding(.trailing, Zoom.px(8))
      .frame(height: Zoom.px(28))
      .background(hovering ? Theme.accent.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(6)))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityValue(open ? "expanded" : "collapsed")
  }
}

/// AgentElapsed.tsx with `compact`.
private struct SubagentElapsedCompact: View {
  let status: String
  let startedAt: Double?
  let completedAt: Double?

  static func isTimed(_ status: String, _ start: Double?, _ end: Double?) -> Bool {
    start != nil && (TranscriptRow.Agent.live(status) || end != nil)
  }

  var body: some View {
    if let startedAt, TranscriptRow.Agent.live(status) {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Text(Self.format(context.date.timeIntervalSince1970 * 1000 - startedAt))
      }
    } else if let startedAt, let completedAt {
      Text(Self.format(completedAt - startedAt))
    }
  }

  private static func format(_ ms: Double) -> String {
    let minutes = max(0, Int(ms / 60_000))
    if minutes == 0 { return "\(max(0, Int(ms / 1000)))s" }
    if minutes < 60 { return "\(minutes)m" }
    return minutes >= 600 ? "\(minutes / 60)h" : SubagentElapsed.format(ms)
  }
}
