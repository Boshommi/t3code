import AppKit
import SwiftUI
import T3Core
import T3Net

/// ThreadRelationshipIcon.tsx: the agent's logo with a status dot at its corner.
struct RelationshipIcon: View {
  var driver: String?
  var fallback = Lucide.bot
  let status: String?

  var body: some View {
    Group {
      if let driver {
        ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16))
      } else {
        Icon(fallback, size: 16)
      }
    }
    .foregroundStyle(Theme.mutedForeground)
    .overlay(alignment: .bottomLeading) {
      Circle().fill(dot).frame(width: Zoom.px(4), height: Zoom.px(4))
        .padding(Zoom.px(2)).background(Theme.card, in: Circle())
        .offset(x: Zoom.px(12), y: Zoom.px(4))
    }
    .accessibilityHidden(true)
  }

  private var dot: Color {
    switch status {
    case "running", "in_progress", "pending", "waiting": Theme.info
    case "failed", "error": Theme.destructive
    case "completed": Theme.success
    default: Theme.mutedForeground.opacity(0.45)
    }
  }
}

/// A thread's row in the lineage and side chat lists.
private struct RelationshipRow: View {
  let title: String
  var driver: String?
  var fallback = Lucide.bot
  let status: String?
  /// Text at the end; an active agent shows its running time instead.
  var note: String?
  var elapsed: (status: String, startedAt: Double?, completedAt: Double?)?
  var arrow = false
  var part = DetailsControlStyle.Part.row
  var stop: (() async -> Void)?
  let open: () -> Void
  @State private var hovering = false
  @State private var stopping = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: Zoom.px(10)) {
        RelationshipIcon(driver: driver, fallback: fallback, status: status)
        Text(title).textStyle(.sm.leading(16), .medium).foregroundStyle(Theme.foreground.opacity(0.85)).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if arrow { Icon(.arrowRight, size: 12).foregroundStyle(Theme.mutedForeground).opacity(hovering ? 1 : 0) }
        Group {
          if let elapsed {
            SubagentElapsed(status: elapsed.status, startedAt: elapsed.startedAt, completedAt: elapsed.completedAt)
          } else if let note {
            Text(note).foregroundStyle(status == "failed" ? Theme.destructive : Theme.mutedForeground)
          }
        }
        .textStyle(.xs2).lineLimit(1).fixedSize()
        .opacity(stop != nil && hovering ? 0 : 1)
      }
    }
    .buttonStyle(.details(part))
    .overlay(alignment: .trailing) {
      if let stop, hovering || stopping {
        Button {
          stopping = true
          Task {
            await stop()
            stopping = false
          }
        } label: {
          Group {
            if stopping { WebSpinner(size: 12) } else { Icon(.square, size: 12, filled: true) }
          }
          .frame(maxWidth: .infinity)
        }
        .buttonStyle(.details(.icon, .destructive)).disabled(stopping)
        .webTooltip("Stop subagent", side: .leading).accessibilityLabel("Stop subagent \(title)")
        .padding(.trailing, Zoom.px(4))
      }
    }
    .onHover { hovering = $0 }
  }
}

/// ThreadRelationshipsControl.tsx: the parent, the agents at work, the finished ones folded away.
struct LineageSection: View {
  let thread: ThreadModel
  let app: AppModel
  @State private var showingPrevious = false
  @State private var limit = 6
  @State private var merging = false

  var body: some View {
    let rows = thread.overview.rows
    let parent = thread.parentThreadId ?? thread.details.mergeTarget
    let canDetach = !thread.details.sessionIds.isEmpty
    let active = rows.filter(\.active)
    let previous = rows.filter { !$0.active }
    if parent != nil || !rows.isEmpty || (canDetach && !app.sideChats(of: thread.threadId).isEmpty) {
      DetailsSection(title: active.isEmpty ? "Lineage" : "Lineage · \(active.count) running") {
        HStack(spacing: Zoom.px(2)) {
          if !rows.isEmpty {
            let open = thread.side == .agents
            Button { if open { thread.closeSide() } else { thread.side = .agents } } label: {
              Icon(.panelRight, size: 14).frame(maxWidth: .infinity)
            }
            .buttonStyle(.details(.icon))
            .webTooltip(open ? "Close right panel" : "Open subagents in panel", side: .leading, describes: false)
            .accessibilityLabel(open ? "Close right panel" : "Open subagents in panel")
          }
          if canDetach {
            WebMenu(align: .end, minWidth: 240) {
              WebMenuItem("Disconnect agent session", icon: .unplug) { Task { await thread.disconnectSessions() } }
            } label: {
              Icon(.ellipsis, size: 14).frame(maxWidth: .infinity)
            }
            .buttonStyle(.details(.icon)).accessibilityLabel("More thread actions")
          }
        }
      } content: {
        if let parent { parentRow(parent) }
        if !active.isEmpty { list(active) }
        if !previous.isEmpty {
          let failed = previous.filter { $0.status == "failed" }.count
          Button { showingPrevious.toggle() } label: {
            HStack(spacing: Zoom.px(10)) {
              Icon(.bot, size: 16).foregroundStyle(Theme.mutedForeground)
              Text("Previous agents").frame(maxWidth: .infinity, alignment: .leading)
              if failed > 0 { Text("\(failed) failed").textStyle(.xs).foregroundStyle(Theme.destructive) }
              if !showingPrevious {
                Text("\(previous.count)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
              }
              Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(showingPrevious ? 0 : -90))
            }
          }
          .buttonStyle(.details())
          if showingPrevious { list(previous) }
        }
      }
    }
  }

  @ViewBuilder private func list(_ rows: [SubagentOverview.Row]) -> some View {
    DetailsList { ForEach(rows.prefix(limit)) { agentRow($0) } }
    if rows.count > limit {
      DetailsRow(icon: .plus, title: "Show \(min(12, rows.count - limit)) more", tone: .muted) { limit += 12 }
    }
  }

  @ViewBuilder private func parentRow(_ parent: String) -> some View {
    let shell = app.threadShell(parent)
    let title = shell?["title"]?.string ?? "Parent thread"
    let status = SubagentOverview.normalize(shell?["activityRunStatus"]?.string ?? shell?["status"]?.string)
    if thread.details.mergeTarget == parent {
      let ready = thread.details.mergeRunId != nil
      HStack(spacing: 0) {
        DetailsSplit {
          RelationshipRow(title: title, fallback: .cornerLeftUp, status: status, arrow: true, part: .primary) { app.open(threadId: parent) }
        } secondary: {
          Button {
            merging = true
            Task {
              await thread.mergeBack()
              merging = false
            }
          } label: {
            if merging { WebSpinner(size: 12) } else { Icon(.gitMerge, size: 12).foregroundStyle(Theme.mutedForeground) }
          }
          .buttonStyle(.details(.secondary)).disabled(!ready || merging)
          .webTooltip(
            ready ? "Merge this conversation back into \(title)" : "Complete a run in this fork before merging it back", side: .leading)
          .accessibilityLabel("Merge back to \(title)")
        }
        Text(SubagentRowView.label(status)).textStyle(.xs2, .medium).foregroundStyle(Theme.mutedForeground)
          .padding(.leading, Zoom.px(4)).padding(.trailing, Zoom.px(10))
      }
    } else {
      RelationshipRow(title: title, fallback: .cornerLeftUp, status: status, note: SubagentRowView.label(status), arrow: true) {
        app.open(threadId: parent)
      }
      .webTooltip(side: .leading) { LineageTooltip(title: title, hint: thread.extras.isSubagent ? "Open parent agent in this chat" : "Open parent thread in this chat") }
    }
  }

  private func agentRow(_ row: SubagentOverview.Row) -> some View {
    let timed = !row.parked && row.request == nil && row.status != "failed" && row.startedAt != nil
    return RelationshipRow(
      title: row.title, driver: app.providers.first { $0.id == row.instanceId }?.driver, status: row.request == nil ? row.status : "waiting",
      note: SubagentRowLabel.status(row), elapsed: timed ? (row.status, row.startedAt, row.completedAt) : nil,
      stop: row.stop.map { stop in { await thread.stop(stop) } }
    ) {
      if let child = row.childThreadId { thread.follow(child) } else { thread.side = .agents }
    }
    .webTooltip(side: .leading) { LineageTooltip(title: row.title, hint: row.preview ?? SubagentRowLabel.status(row)) }
    .webContextMenu {
      if let child = row.childThreadId {
        WebMenuItem("Open in side panel", icon: .panelRight) { thread.side = .thread(child, fromAgents: false) }
        WebMenuItem("Open in main view", icon: .maximize2) { app.open(threadId: child) }
      }
    }
  }
}

private struct LineageTooltip: View {
  let title: String
  let hint: String

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).fontWeight(.medium).lineLimit(3)
      Text(hint).foregroundStyle(Theme.mutedForeground).lineLimit(4)
    }
    .frame(maxWidth: Zoom.px(288), alignment: .leading).fixedSize()
  }
}

/// Side chats of this thread.
struct SideChatsSection: View {
  let thread: ThreadModel
  let app: AppModel
  @State private var limit = 6

  var body: some View {
    let chats = app.sideChats(of: thread.threadId)
    if !chats.isEmpty {
      let running = chats.filter { SubagentOverview.active(status($0)) }.count
      DetailsSection(running > 0 ? "Side chats · \(running) running" : "Side chats") {
        DetailsList { ForEach(chats.prefix(limit), id: \.id) { row($0) } }
        if chats.count > limit {
          DetailsRow(icon: .plus, title: "Show \(min(12, chats.count - limit)) more", tone: .muted) { limit += 12 }
        }
      }
    }
  }

  private func status(_ chat: JSON) -> String {
    SubagentOverview.normalize(chat["activityRunStatus"]?.string ?? chat["status"]?.string)
  }

  private func row(_ chat: JSON) -> some View {
    let status = status(chat)
    let title = chat["title"]?.string ?? "Side chat"
    let used = !(chat["latestUserMessageAt"] ?? .null).isNull
    return RelationshipRow(
      title: title, fallback: .messagesSquare, status: status, note: Self.label(status), arrow: true
    ) {
      if let id = chat.id { thread.follow(id) }
    }
    .webTooltip(side: .leading) { LineageTooltip(title: title, hint: "Open side chat") }
    .webContextMenu {
      if let id = chat.id {
        WebMenuItem("Open in side panel", icon: .panelRight) { thread.side = .thread(id, fromAgents: false) }
        WebMenuItem("Open in main view", icon: .maximize2) { app.open(threadId: id) }
      }
      WebMenuItem("Add to chat", icon: .messageSquarePlus, disabled: !used) { thread.attach(chat) }
      WebMenuDivider()
      WebMenuItem("Delete side chat", icon: .trash2, role: .destructive) { delete(chat, title: title) }
    }
  }

  private func delete(_ chat: JSON, title: String) {
    Task {
      guard let id = chat.id,
        await WebConfirm.ask(
          "Delete side chat “\(title)”?\nThis permanently clears its conversation history.", variant: .destructive, confirm: "Delete"),
        await thread.dispatch(ThreadCommands.deleteThread(id))
      else { return }
      if case .thread(id, _)? = thread.side { thread.side = nil }
    }
  }

  /// `threadRelationshipStatusLabel`.
  static func label(_ status: String) -> String { status == "completed" ? "Done" : SubagentRowView.label(status) }
}

/// ThreadServersPanel.tsx: servers this thread's agent or terminals started, followed while shown.
struct ServersSection: View {
  let thread: ThreadModel
  @Environment(\.rpcConnection) private var connection
  @State private var servers: [JSON] = []
  @State private var expanded = false

  var body: some View {
    Group {
      if servers.isEmpty {
        // Keeps the subscription alive while there is nothing to list.
        Color.clear.frame(height: 0)
      } else {
        DetailsSection("Servers") {
          ForEach(servers.prefix(4), id: \.self) { ServerRow(server: $0, thread: thread) }
          if servers.count > 4 {
            if expanded {
              VStack(spacing: 0) { ForEach(servers.dropFirst(4), id: \.self) { ServerRow(server: $0, thread: thread) } }.detailsGrows()
            }
            DetailsMoreButton(expanded: expanded, remaining: servers.count - 4) { expanded.toggle() }
          }
        }
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection else { return }
      do {
        for try await lists in connection.stream("subscribeDiscoveredLocalServers", payload: [:]) {
          guard let list = lists.last?["servers"]?.array else { continue }
          let next = list.filter { $0["agent"]?["threadId"]?.string == thread.threadId || $0["terminal"]?["threadId"]?.string == thread.threadId }
          if next != servers { servers = next }
        }
      } catch {}
      servers = []
    }
  }
}

private struct ServerRow: View {
  let server: JSON
  let thread: ThreadModel
  @State private var hovering = false
  @State private var stopping = false

  var body: some View {
    let port = server["port"]?.int ?? 0
    let url = server["url"]?.string ?? "http://localhost:\(port)"
    let source = [server["agent"]?["threadId"]?.string == thread.threadId ? "Agent" : "Terminal", server["processName"]?.string]
      .compactMap { $0 }.joined(separator: " · ")
    let pid = thread.can("localServerStop") ? server["pid"]?.int : nil
    DetailsRow(icon: .globe, title: "\(server["host"]?.string ?? "localhost"):\(String(port))") {
      if NSEvent.modifierFlags.contains(.command), let url = URL(string: url) {
        NSWorkspace.shared.open(url)
      } else {
        NotificationCenter.default.post(name: .openInPreview, object: nil, userInfo: ["threadId": thread.threadId, "url": url])
      }
    } trailing: {
      Text(source).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).lineLimit(1).fixedSize()
        .opacity(hovering && pid != nil ? 0 : 1)
    }
    .webTooltip("Open in the browser panel. ⌘-click for your browser.", side: .leading)
    .overlay(alignment: .trailing) {
      if let pid, hovering || stopping {
        Button {
          stopping = true
          Task {
            await thread.rpc("preview.stopLocalServer", ThreadDetailsPayloads.stopLocalServer(pid: pid, port: port))
            stopping = false
          }
        } label: {
          Group { if stopping { WebSpinner(size: 12) } else { Icon(.square, size: 12, filled: true) } }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.details(.icon, .destructive)).disabled(stopping)
        .webTooltip("Stop server", side: .leading).accessibilityLabel("Stop server on port \(String(port))")
        .padding(.trailing, Zoom.px(4))
      }
    }
    .onHover { hovering = $0 }
  }
}

/// ThreadPinnedMessagesPanel.tsx.
struct PinnedSection: View {
  let thread: ThreadModel
  let environmentId: String
  let jump: (String) -> Void

  var body: some View {
    let key = PinnedResponses.key(environmentId: environmentId, threadId: thread.threadId)
    let pins = PinnedResponses.shared.pins(key)
    if !pins.isEmpty {
      DetailsSection("Pinned") {
        DetailsList { ForEach(pins) { pin in PinnedRow(pin: pin, jump: jump) { PinnedResponses.shared.unpin(pin.messageId, in: key) } } }
      }
    }
  }
}

private struct PinnedRow: View {
  let pin: PinnedResponses.Pin
  let jump: (String) -> Void
  let unpin: () -> Void
  @State private var hovering = false

  var body: some View {
    DetailsRow(icon: .pin, title: pin.text) { jump(pin.messageId) } trailing: {
      if let at = Sidebar.parse(pin.createdAt) {
        Text(ClientSettings.formatTime(Date(timeIntervalSince1970: at / 1000))).textStyle(.xs2).monospacedDigit()
          .foregroundStyle(Theme.mutedForeground).fixedSize().opacity(hovering ? 0 : 1)
      }
    }
    .webTooltip(pin.text, side: .leading)
    .overlay(alignment: .trailing) {
      if hovering {
        Button(action: unpin) { Icon(.x, size: 14).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity) }
          .buttonStyle(.details(.icon)).webTooltip("Unpin", side: .leading, describes: false).accessibilityLabel("Unpin")
          .padding(.trailing, Zoom.px(4))
      }
    }
    .onHover { hovering = $0 }
  }
}

/// ThreadDetailsTasks.tsx: the agent's to-do list, the current step while folded.
struct TasksSection: View {
  let steps: [ThreadDetailsState.Step]
  let compact: Bool
  @State private var expanded = false

  var body: some View {
    if !steps.isEmpty {
      let done = steps.filter { $0.status == "completed" }.count
      let current = steps.first { $0.status == "running" } ?? steps.first { $0.status == "pending" }
      let count = Text("\(done)/\(steps.count)").textStyle(.xs2, .medium).monospacedDigit()
        .foregroundStyle(done == steps.count ? Theme.successForeground : Theme.mutedForeground)
      if compact {
        DetailsSection {
          HStack(spacing: Zoom.px(8)) {
            Text("Tasks").foregroundStyle(Theme.mutedForeground)
            Text(current?.text ?? "All done").foregroundStyle(Theme.foreground.opacity(0.8)).lineLimit(1)
              .frame(maxWidth: .infinity, alignment: .leading)
            count
          }
          .textStyle(.xs).padding(.horizontal, Zoom.px(10)).frame(height: Zoom.px(24))
        }
      } else {
        DetailsSection(title: "Tasks") {
          Button { expanded.toggle() } label: {
            HStack(spacing: Zoom.px(4)) {
              count
              Icon(.chevronDown, size: 12).rotationEffect(.degrees(expanded ? 0 : -90))
            }
          }
          .buttonStyle(.web(.ghostMuted, size: .micro))
          .accessibilityLabel("\(expanded ? "Collapse" : "Expand") tasks, \(done) of \(steps.count) completed")
        } content: {
          if !expanded, current == nil {
            Text("All done").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.6))
              .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(4))
          }
          DetailsList(limit: 192) { ForEach(expanded ? steps : current.map { [$0] } ?? []) { row($0) } }
        }
      }
    }
  }

  private func row(_ step: ThreadDetailsState.Step) -> some View {
    let (done, running) = (step.status == "completed", step.status == "running")
    return HStack(alignment: .top, spacing: Zoom.px(8)) {
      Icon(done ? .check : running ? .circleDot : .circle, size: 14).frame(height: Zoom.px(16))
        .foregroundStyle(done ? Theme.success : running ? Theme.primary : Theme.mutedForeground.opacity(0.4))
      Text(step.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(done ? Theme.mutedForeground.opacity(0.6) : running ? Theme.foreground.opacity(0.9) : Theme.mutedForeground)
      if let ms = step.durationMs {
        Text(SubagentElapsed.format(ms)).textStyle(.xs3.leading(16)).monospacedDigit().foregroundStyle(Theme.mutedForeground.opacity(0.5))
      }
    }
    .textStyle(.xs).padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(4))
    .accessibilityElement(children: .combine).accessibilityValue(step.status)
  }
}

/// ThreadDetailsUsage.tsx: the thread's provider account, folded to its weekly limit.
struct ThreadUsageSection: View {
  let thread: ThreadModel
  let app: AppModel
  @AppStorage private var open: Bool

  init(thread: ThreadModel, app: AppModel) {
    (self.thread, self.app) = (thread, app)
    _open = AppStorage(wrappedValue: false, "threadDetails.limits.\(thread.settings?.instanceId ?? "").open")
  }

  var body: some View {
    let provider = app.config["providers"]?.array?.first { $0["instanceId"]?.string == thread.settings?.instanceId }
    let windows = (provider?["usageLimits"]?["windows"]?.array ?? []).map(LimitWindow.init).sorted { $0.kindRank < $1.kindRank }
    if !windows.isEmpty {
      let weekly = windows.first { $0.kind == "weekly" }
      let summary = weekly.map { [$0] } ?? Array(windows.prefix(windows.count > 3 ? 2 : 3))
      DetailsSection {
        Button { open.toggle() } label: {
          HStack(spacing: Zoom.px(10)) {
            if let driver = provider?["driver"]?.string { ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16)) }
            HStack(alignment: .firstTextBaseline, spacing: Zoom.px(6)) {
              Text(provider?["displayName"]?.string ?? app.providers.first { $0.id == thread.settings?.instanceId }?.name ?? "Usage limits")
              if let weekly, !open { Text(weekly.label).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if !open {
              HStack(spacing: Zoom.px(12)) {
                ForEach(summary, id: \.id) { Text("\($0.remaining)%").foregroundStyle(Self.color(Self.tone($0))) }
                if weekly == nil, windows.count > summary.count { Text("+\(windows.count - summary.count)").foregroundStyle(Theme.mutedForeground) }
              }
              .textStyle(.xs).monospacedDigit()
            }
            Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(open ? 0 : -90))
          }
        }
        .buttonStyle(.details()).accessibilityValue(open ? "expanded" : "collapsed")
        if open {
          LimitTiles { ForEach(windows, id: \.id) { LimitTile(window: $0) } }
            .padding(.horizontal, Zoom.px(11)).padding(.top, Zoom.px(2))
        }
      }
    }
  }

  static func tone(_ window: LimitWindow) -> DetailsUsageRow<Text>.Tone {
    if window.remaining <= 10 { return .error }
    let ahead = window.paceRemaining(Date()).map { window.remaining < $0 && window.remaining > 0 && $0 < 100 } ?? false
    return window.remaining <= 20 || ahead ? .warning : .normal
  }

  static func color(_ tone: DetailsUsageRow<Text>.Tone) -> Color {
    switch tone {
    case .error: Theme.errorForeground
    case .warning: Theme.warningForeground
    case .normal: Theme.foreground
    }
  }
}

/// `flex-wrap` tiles: two per line while both labels are short.
private struct LimitTiles: Layout {
  private func lines(_ subviews: Subviews) -> [[LayoutSubview]] {
    var lines: [[LayoutSubview]] = []
    for view in subviews {
      if !view[LimitTile.Wide.self], let last = lines.last, last.count == 1, !last[0][LimitTile.Wide.self] {
        lines[lines.count - 1].append(view)
      } else {
        lines.append([view])
      }
    }
    return lines
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let count = CGFloat(lines(subviews).count)
    return CGSize(width: proposal.width ?? 240, height: count * Zoom.px(32) + max(0, count - 1) * Zoom.px(4))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, line) in lines(subviews).enumerated() {
      let width = (bounds.width - CGFloat(line.count - 1) * Zoom.px(12)) / CGFloat(line.count)
      for (column, view) in line.enumerated() {
        view.place(
          at: CGPoint(x: bounds.minX + CGFloat(column) * (width + Zoom.px(12)), y: bounds.minY + CGFloat(index) * Zoom.px(36)),
          proposal: .init(width: width, height: Zoom.px(32)))
      }
    }
  }
}

private struct LimitTile: View {
  struct Wide: LayoutValueKey { static let defaultValue = false }

  let window: LimitWindow
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tone = ThreadUsageSection.tone(window)
    let pace = window.paceRemaining(Date())
    Button { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.usage) } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(window.label).lineLimit(1)
        Spacer(minLength: 0)
        Text("\(window.remaining)%").fontWeight(.medium).monospacedDigit().foregroundStyle(ThreadUsageSection.color(tone))
      }
      .textStyle(.xs).foregroundStyle(hovering ? Theme.foreground : Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
      .background {
        GeometryReader { box in
          ZStack(alignment: .leading) {
            Theme.foreground.opacity(scheme == .dark ? 0.055 : 0.035)
            (tone == .error ? Theme.error.opacity(0.15) : tone == .warning ? Theme.warning.opacity(0.15) : Theme.foreground.opacity(0.1))
              .frame(width: box.size.width * CGFloat(window.remaining) / 100)
            if let pace {
              Theme.foreground.opacity(0.5).frame(width: Theme.borderWidth, height: Zoom.px(22))
                .offset(x: min(box.size.width - 4, max(3, box.size.width * CGFloat(pace) / 100)))
            }
          }
        }
        .clipShape(rounded(Theme.Radius.md))
      }
      .detailsHover(hovering, radius: Theme.Radius.md)
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
    .layoutValue(key: Wide.self, value: window.label.count > 9 || window.label.contains("·"))
    .webTooltip(side: .leading, offset: 16) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text("\(window.label): \(window.remaining)% left").foregroundStyle(Theme.foreground)
        if let pace {
          Text("\(window.remaining < pace ? "Ahead of pace" : window.remaining > pace ? "Under pace" : "On pace") · \(pace)% of the window left")
        }
        if let resets = window.resetsIn(Date()) { Text(resets.prefix(1).uppercased() + resets.dropFirst()) }
        Text("Open usage")
      }
      .foregroundStyle(Theme.mutedForeground)
    }
  }
}

/// `ThreadDetailsContext`.
struct ContextSection: View {
  let usage: ThreadDetailsState.ContextUsage

  var body: some View {
    let used = UsageFormat.tokens(usage.used)
    let percent = usage.percent?.rounded()
    DetailsSection {
      DetailsUsageRow(
        label: "Context", fill: percent, tone: percent.map { $0 >= 90 ? .error : $0 >= 80 ? .warning : .normal } ?? .normal,
        tick: usage.max.flatMap { max in usage.autoCompactAt.flatMap { $0 > 0 && $0 < max ? $0 / max * 100 : nil } },
        value: usage.max.map { "\(used) / \(UsageFormat.tokens($0))" } ?? used
      ) {
        Text(percent.map { "Context: \(Int($0))% used" } ?? "Context: \(used) tokens used").foregroundStyle(Theme.foreground)
        Group {
          if let max = usage.max { Text("\(UsageFormat.count(usage.used)) of \(UsageFormat.count(max)) tokens") }
          if let input = usage.input {
            Text("Input: \(UsageFormat.count(input))" + (usage.cached.map { $0 > 0 ? ", \(UsageFormat.count($0)) cached" : "" } ?? ""))
          }
          if let output = usage.output { Text("Output: \(UsageFormat.count(output))") }
          if let at = usage.autoCompactAt, at > 0 { Text("Compacts automatically at \(UsageFormat.tokens(at)) tokens") }
        }
        .foregroundStyle(Theme.mutedForeground)
      }
    }
  }
}

/// ThreadAutomationsPanel.tsx: scheduled tasks bound to this thread.
struct AutomationsSection: View {
  let thread: ThreadModel
  @Environment(\.rpcConnection) private var connection
  @State private var tasks: [JSON] = []
  @State private var timeZone: String?
  @State private var busy: String?

  var body: some View {
    Group {
      if tasks.isEmpty {
        Color.clear.frame(height: 0)
      } else {
        DetailsSection(title: "Automations") {
          Button { open() } label: { Icon(.settings2, size: 14).frame(maxWidth: .infinity) }
            .buttonStyle(.details(.icon)).webTooltip("Manage scheduled tasks", describes: false).accessibilityLabel("Manage scheduled tasks")
        } content: {
          DetailsList { ForEach(tasks, id: \.id) { row($0) } }
        }
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection else { return }
      do {
        for try await updates in connection.stream("scheduledTasks.subscribe", payload: [:]) {
          let next = (updates.last?["tasks"]?.array ?? []).filter { $0["threadId"]?.string == thread.threadId }
          if next != tasks { tasks = next }
          if let zone = updates.last?["timeZone"]?.string { timeZone = zone }
        }
      } catch {}
    }
  }

  /// When it runs, then what is keeping it from that or when it is next.
  private func when(_ task: JSON) -> String {
    let next = task["nextRunAt"]?.string.flatMap(Sidebar.parse).map { Date(timeIntervalSince1970: $0 / 1000) }
    let schedule = ScheduledTasksView.scheduleLabel(task["schedule"] ?? .null, timeZone: timeZone, nextRun: next)
    if let policy = task["blockedByPolicy"]?.string { return "\(schedule) · \(policy)" }
    if task["enabled"]?.bool != true { return "\(schedule) · paused" }
    guard let next else { return schedule }
    return "\(schedule) · next \(ScheduledTasks.relativeLabel(minutesAhead: next.timeIntervalSinceNow * 1000))"
  }

  private func open() { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.scheduledTasks) }

  private func row(_ task: JSON) -> some View {
    let title = task["title"]?.string ?? ""
    let enabled = task["enabled"]?.bool == true
    let schedule = when(task)
    return HStack(spacing: Zoom.px(10)) {
      Icon(.calendarClock, size: 16).foregroundStyle(Theme.mutedForeground)
        .overlay(alignment: .topTrailing) {
          Circle().fill(Self.dot(task["lastRunStatus"]?.string)).frame(width: Zoom.px(6), height: Zoom.px(6)).offset(x: Zoom.px(4), y: -Zoom.px(4))
        }
      VStack(alignment: .leading, spacing: 0) {
        Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground.opacity(0.8))
        Text(schedule).textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
      }
      .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      .webTooltip(side: .leading) { LineageTooltip(title: title, hint: schedule) }
      Button(action: open) { Icon(.pencil, size: 14).frame(maxWidth: .infinity) }
        .buttonStyle(.details(.icon)).webTooltip("Edit automation", describes: false).accessibilityLabel("Edit \(title)")
      if task["schedule"]?["type"]?.string != "webhook" {
        Button { call("scheduledTasks.runNow", ["id": .string(task.id ?? "")], task, "Could not run automation") } label: {
          Icon(.play, size: 14).frame(maxWidth: .infinity)
        }
        .buttonStyle(.details(.icon)).disabled(busy != nil || task["lastRunStatus"]?.string == "running")
        .webTooltip("Run now", describes: false).accessibilityLabel("Run \(title) now")
      }
      WebSwitch(
        isOn: Binding(
          get: { enabled },
          set: { call("scheduledTasks.setEnabled", ["id": .string(task.id ?? ""), "enabled": .bool($0)], task, "Could not update automation") }),
        label: "\(enabled ? "Pause" : "Resume") \(title)"
      )
      .disabled(busy != nil)
    }
    .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(6))
  }

  private func call(_ method: String, _ payload: JSON, _ task: JSON, _ failure: String) {
    guard busy == nil, let connection else { return }
    busy = task.id
    Task {
      do { _ = try await connection.call(method, payload: payload) } catch {
        WebToasts.show(.error, failure, description: SendFailure.describe(error), stacked: true)
      }
      busy = nil
    }
  }

  private static func dot(_ status: String?) -> Color {
    switch status {
    case "running": Theme.info
    case "queued": .tw("amber-500")
    case "succeeded": .tw("emerald-500")
    case "failed": Theme.destructive
    default: Theme.mutedForeground.opacity(0.45)
    }
  }
}
