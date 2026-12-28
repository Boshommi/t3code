import AppKit
import SwiftUI
import T3Core
import T3Net

struct DetailsHeading: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).font(.scaled(11, weight: .medium)).foregroundStyle(Theme.mutedForeground)
      .frame(minHeight: Zoom.px(32), alignment: .leading).padding(.horizontal, Zoom.px(6))
  }
}

/// One of the card's blocks, under a hairline unless it is the first.
struct DetailsSection<Content: View>: View {
  var separated = true
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) { content }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Zoom.px(8)).padding(.top, Zoom.px(8)).padding(.bottom, Zoom.px(10))
      .overlay(alignment: .top) { if separated { Rectangle().fill(Theme.border.opacity(0.65)).frame(height: 1) } }
  }
}

/// A heading that folds what is under it, remembering the choice.
private struct DetailsDisclosure<Content: View>: View {
  let title: String
  let value: String
  @AppStorage private var open: Bool
  @ViewBuilder let content: Content

  init(_ title: String, value: String, key: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.value = value
    _open = AppStorage(wrappedValue: false, "threadDetails.\(key).open")
    self.content = content()
  }

  var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: Zoom.px(6)) {
        Text(title)
        Spacer(minLength: Zoom.px(8))
        Text(value).foregroundStyle(Theme.mutedForeground).monospacedDigit().lineLimit(1)
        Image(systemName: open ? "chevron.up" : "chevron.down").font(.scaled(10)).foregroundStyle(Theme.mutedForeground)
      }
      .font(.scaled(13, weight: .medium)).foregroundStyle(Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(10)).frame(height: Zoom.px(32)).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    if open { content }
  }
}

/// ThreadRelationshipsControl.tsx: the parent, the agents at work, the finished ones folded away.
struct LineageSection: View {
  let thread: ThreadModel
  let app: AppModel
  @State private var showingPrevious = false
  @State private var limit = 6

  var body: some View {
    let rows = thread.overview.rows
    let parent = thread.parentThreadId ?? thread.details.mergeTarget
    if parent != nil || !rows.isEmpty {
      let active = rows.filter(\.active)
      let previous = rows.filter { !$0.active }
      let failed = previous.filter { $0.status == "failed" }.count
      let shown = showingPrevious ? active + previous : active
      DetailsSection {
        HStack(spacing: 0) {
          DetailsHeading(active.isEmpty ? "Lineage" : "Lineage · \(active.count) running")
          Spacer()
          if !rows.isEmpty {
            Button { thread.side = .agents } label: { Image(systemName: "sidebar.right").font(.scaled(12)) }
              .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(10))
              .help("Open subagents in panel").accessibilityLabel("Open subagents in panel")
          }
        }
        if let parent { parentRow(parent) }
        ForEach(shown.prefix(limit)) { agentRow($0) }
        if shown.count > limit {
          DetailsRow(icon: "ellipsis", title: "Show \(min(12, shown.count - limit)) more") { limit += 12 }
        }
        if !previous.isEmpty {
          Button { showingPrevious.toggle() } label: {
            HStack(spacing: Zoom.px(8)) {
              Text("Previous agents (\(previous.count))")
              Rectangle().fill(Theme.border).frame(height: 1)
              if failed > 0 { Text("\(failed) failed").foregroundStyle(Theme.error) }
              Image(systemName: showingPrevious ? "chevron.up" : "chevron.down").font(.scaled(10))
            }
            .font(.scaled(12)).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(6)).frame(height: Zoom.px(28)).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  private func parentRow(_ parent: String) -> some View {
    let title = app.threadShell(parent)?["title"]?.string ?? "Parent thread"
    let merges = thread.details.mergeTarget == parent
    let ready = thread.details.mergeRunId != nil
    return HStack(spacing: 0) {
      DetailsRow(icon: "arrow.turn.left.up", title: title) { app.open(threadId: parent) }
      if merges {
        PanelToggle(icon: "arrow.triangle.merge", on: false) { Task { await thread.mergeBack() } }
          .disabled(!ready)
          .help(ready ? "Merge back to \(title)" : "Complete a run in this fork before merging it back")
          .accessibilityLabel("Merge back to \(title)")
      }
    }
  }

  private func agentRow(_ row: SubagentOverview.Row) -> some View {
    DetailsRow(icon: SubagentRowLabel.icon(row.status), title: row.title) {
      if let child = row.childThreadId { thread.follow(child) } else { thread.side = .agents }
    } trailing: {
      if row.request != nil {
        Text(SubagentRowLabel.status(row)).font(.scaled(11)).foregroundStyle(Theme.warning)
      }
    }
    .padding(.leading, CGFloat(min(row.depth, 4)) * Zoom.px(12))
    .help(row.preview ?? SubagentRowLabel.status(row))
    .contextMenu {
      if let child = row.childThreadId {
        Button("Open in Side Panel") { thread.side = .thread(child, fromAgents: false) }
        Button("Open in Main View") { app.open(threadId: child) }
      }
      if let stop = row.stop { Button("Stop Subagent") { Task { await thread.stop(stop) } } }
    }
  }
}

/// Side chats of this thread, and the way to start one.
struct SideChatsSection: View {
  let thread: ThreadModel
  let app: AppModel
  @State private var starting = false
  @State private var limit = 6
  @State private var deleting: JSON?

  var body: some View {
    let chats = app.sideChats(of: thread.threadId)
    if !chats.isEmpty || thread.canSideChat {
      DetailsSection {
        ForEach(chats.prefix(limit), id: \.id) { row($0) }
        if chats.count > limit { DetailsRow(icon: "ellipsis", title: "Show \(min(12, chats.count - limit)) more") { limit += 12 } }
        if thread.canSideChat {
          DetailsRow(icon: "plus.bubble", title: "New side chat") {
            starting = true
            Task {
              await thread.openSideChat()
              starting = false
            }
          }
          .disabled(starting)
          .help("Ask something about this thread without interrupting it.")
        }
      }
      .confirmationDialog(
        "Delete side chat “\(deleting?["title"]?.string ?? "Side chat")”?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
      ) { chat in
        Button("Delete", role: .destructive) {
          Task {
            guard let id = chat.id, await thread.dispatch(ThreadCommands.deleteThread(id)) else { return }
            if case .thread(id, _)? = thread.side { thread.side = nil }
          }
        }
      } message: { _ in
        Text("This permanently clears its conversation history.")
      }
    }
  }

  private func row(_ chat: JSON) -> some View {
    let status = SubagentOverview.normalize(chat["activityRunStatus"]?.string ?? chat["status"]?.string)
    let used = !(chat["latestUserMessageAt"] ?? .null).isNull
    return DetailsRow(icon: "bubble.left.and.bubble.right", title: chat["title"]?.string ?? "Side chat") {
      if let id = chat.id { thread.follow(id) }
    } trailing: {
      if SubagentOverview.active(status) {
        Image(systemName: "circle.dotted").font(.scaled(11)).foregroundStyle(Theme.info).accessibilityLabel("Running")
      }
    }
    .contextMenu {
      if let id = chat.id {
        Button("Open in Side Panel") { thread.side = .thread(id, fromAgents: false) }
        Button("Open in Main View") { app.open(threadId: id) }
      }
      Button("Add to Chat") { thread.attach(chat) }.disabled(!used)
      Divider()
      Button("Delete Side Chat…", role: .destructive) { deleting = chat }
    }
  }
}

/// PreviewServerRow.tsx: servers this thread's agent or terminals started, followed while shown.
struct ServersSection: View {
  let thread: ThreadModel
  @Environment(\.rpcConnection) private var connection
  @State private var servers: [JSON] = []
  @State private var limit = 4
  @State private var stopping: Int?

  var body: some View {
    Group {
      if !servers.isEmpty {
        DetailsSection {
          ForEach(servers.prefix(limit), id: \.self) { row($0) }
          if servers.count > limit { DetailsRow(icon: "ellipsis", title: "Show \(servers.count - limit) more") { limit += 4 } }
        }
      } else {
        // Keeps the subscription alive while there is nothing to list.
        Color.clear.frame(height: 0)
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

  private func row(_ server: JSON) -> some View {
    let port = server["port"]?.int ?? 0
    let url = server["url"]?.string ?? "http://localhost:\(port)"
    let source = [server["agent"]?["threadId"]?.string == thread.threadId ? "Agent" : "Terminal", server["processName"]?.string]
      .compactMap { $0 }.joined(separator: " · ")
    return HStack(spacing: 0) {
      DetailsRow(icon: "network", title: "\(server["host"]?.string ?? "localhost"):\(String(port))") {
        if NSEvent.modifierFlags.contains(.command), let url = URL(string: url) {
          NSWorkspace.shared.open(url)
        } else {
          NotificationCenter.default.post(name: .openInPreview, object: nil, userInfo: ["threadId": thread.threadId, "url": url])
        }
      } trailing: {
        Text(source).font(.scaled(11)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      }
      .help("Open \(url). ⌘-click opens your browser.")
      if let pid = server["pid"]?.int, thread.can("localServerStop") {
        PanelToggle(icon: "stop.circle", on: false) {
          stopping = pid
          Task {
            await thread.rpc("preview.stopLocalServer", ThreadDetailsPayloads.stopLocalServer(pid: pid, port: port))
            stopping = nil
          }
        }
        .disabled(stopping == pid).help("Stop server").accessibilityLabel("Stop server on port \(String(port))")
      }
    }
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
      DetailsSection {
        DetailsHeading("Pinned responses")
        ForEach(pins) { pin in
          DetailsRow(icon: "pin", title: pin.text) { jump(pin.messageId) }
            .contextMenu { Button("Unpin") { PinnedResponses.shared.unpin(pin.messageId, in: key) } }
        }
      }
    }
  }
}

/// The agent's to-do list: the current step while folded, every step when open.
struct TasksSection: View {
  let steps: [ThreadDetailsState.Step]

  var body: some View {
    if !steps.isEmpty {
      let done = steps.filter { $0.status == "completed" }.count
      let current = steps.first { $0.status == "running" } ?? steps.first { $0.status != "completed" }
      DetailsSection {
        DetailsDisclosure(current?.text ?? "All done", value: "\(done)/\(steps.count)", key: "tasks") {
          ForEach(steps) { step in
            HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
              Image(systemName: step.status == "completed" ? "checkmark.circle" : step.status == "running" ? "circle.dotted" : "circle")
                .foregroundStyle(SubagentRowLabel.color(step.status == "pending" ? "idle" : step.status)).accessibilityLabel(step.status)
              Text(step.text).foregroundStyle(step.status == "running" ? Theme.foreground : Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
              if let ms = step.durationMs { Text(SubagentElapsed.format(ms)).foregroundStyle(Theme.mutedForeground).monospacedDigit() }
            }
            .font(.scaled(12)).padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(3))
          }
        }
      }
    }
  }
}

/// The thread's provider account: its tightest window while folded, all of them when open.
struct ThreadUsageSection: View {
  let thread: ThreadModel
  let app: AppModel

  var body: some View {
    let provider = app.config["providers"]?.array?.first { $0["instanceId"]?.string == thread.settings?.instanceId }
    let windows = (provider?["usageLimits"]?["windows"]?.array ?? []).map(LimitWindow.init).sorted { $0.kindRank < $1.kindRank }
    if let tightest = windows.map(\.remaining).min() {
      let now = Date()
      DetailsSection {
        DetailsDisclosure("Usage limits", value: "\(tightest)% left", key: "usage") {
          ForEach(windows, id: \.id) { window in
            UsageMeter(
              title: window.label, value: "\(window.remaining)% left", share: Double(window.remaining) / 100,
              tint: window.remaining <= 10 ? Theme.error : window.remaining <= 25 ? Theme.warning : Theme.primary
            )
            .help(window.resetsIn(now) ?? "")
          }
        }
      }
    }
  }
}

/// ContextWindowMeter.tsx.
struct ContextSection: View {
  let usage: ThreadDetailsState.ContextUsage

  var body: some View {
    let used = UsageFormat.tokens(usage.used)
    DetailsSection {
      DetailsDisclosure(
        "Context window", value: usage.percent.map { "\(Int($0.rounded()))%" } ?? "\(used) tokens", key: "context"
      ) {
        if let max = usage.max, let percent = usage.percent {
          UsageMeter(
            title: "Used", value: "\(used) / \(UsageFormat.tokens(max))", share: percent / 100,
            tint: percent >= 90 ? Theme.error : percent >= 75 ? Theme.warning : Theme.primary)
        }
        ForEach(parts, id: \.0) { part in
          HStack {
            Text(part.0)
            Spacer()
            Text(UsageFormat.tokens(part.1)).monospacedDigit()
          }
          .font(.scaled(12)).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(3))
        }
      }
    }
  }

  private var parts: [(String, Double)] {
    [
      ("Input", usage.input), ("Cached input", usage.cached), ("Output", usage.output), ("Reasoning", usage.reasoning),
      ("Compacts at", usage.autoCompactAt),
    ].compactMap { part in part.1.map { (part.0, $0) } }
  }
}
