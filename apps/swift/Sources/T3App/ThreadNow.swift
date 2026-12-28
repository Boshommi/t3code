import SwiftUI
import T3Core

/// Over the composer: the thread's move to another machine, and the threads added to the next message.
struct ThreadNotices: View {
  let thread: ThreadModel

  var body: some View {
    if let handoff = thread.details.handoff { HandoffNotice(thread: thread, handoff: handoff) }
    if !thread.attachedThreads.isEmpty { AttachedThreads(thread: thread) }
  }
}

/// ComposerBannerStack's row, on a surface of its own.
struct ThreadNotice<Actions: View>: View {
  let icon: Lucide
  let title: String
  var detail: String?
  var tint: Color = Theme.mutedForeground
  @ViewBuilder let actions: Actions

  var body: some View {
    ComposerBannerRow(icon: icon, iconColor: tint) {
      Text(title).fontWeight(.medium).layoutPriority(1)
      if let detail, !detail.isEmpty { Text(detail).foregroundStyle(Theme.mutedForeground).truncationMode(.tail).webTooltip(detail) }
    } actions: {
      actions.buttonStyle(.web(.ghost, size: .xs))
    }
    .textStyle(.xs)
    .padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(5))
    .background { Color.clear.glass(.composer, radius: Theme.Radius.xl2) }
  }
}

/// ThreadNow.tsx and ThreadStatusLine.tsx, at the end of the timeline: what needs the user, what still
/// runs, the goal, then whether the thread is settled or snoozed.
struct ThreadNow: View {
  static let id = "thread-now"
  let thread: ThreadModel
  let open: (String) -> Void

  /// What the lines depend on, nil when there are none.
  static func state(_ thread: ThreadModel) -> Int? {
    let shell = thread.app?.threadShell(thread.threadId)
    let goal = shell?["goal"] ?? .null
    let tasks = BackgroundWork.tasks(shell)
    let section = Self.section(shell)
    let waiting = waiting(thread)
    guard thread.details.stop != nil || !goal.isNull || !tasks.isEmpty || !waiting.isEmpty || section != nil else { return nil }
    var hasher = Hasher()
    hasher.combine(goal.serialized())
    hasher.combine(tasks.map(\.id))
    hasher.combine(waiting.map(\.id))
    hasher.combine(section)
    hasher.combine(thread.details.stop?.unresponsive)
    return hasher.finalize()
  }

  /// Subagents and side chats that wait for the user, unless this thread itself does.
  static func waiting(_ thread: ThreadModel) -> [ChildRequest] {
    guard thread.pendingRequests.isEmpty else { return [] }
    let chats = (thread.app?.sideChats(of: thread.threadId) ?? []).compactMap { ChildRequest($0) }
    return thread.childRequests + chats.filter { chat in !thread.childRequests.contains { $0.id == chat.id } }
  }

  private static func section(_ shell: JSON?) -> String? {
    guard let shell else { return nil }
    switch Sidebar.section(shell, now: Date()) {
    case .settled: return "settled"
    case .snoozed: return "snoozed"
    default: return nil
    }
  }

  var body: some View {
    let shell = thread.app?.threadShell(thread.threadId)
    let tasks = BackgroundWork.tasks(shell)
    let (waiting, running) = (tasks.filter(\.needsUser), tasks.filter { !$0.needsUser })
    let stop = thread.details.stop.flatMap { $0.background && tasks.isEmpty ? nil : $0 }
    VStack(alignment: .leading, spacing: 0) {
      if let stop, stop.unresponsive {
        StopLine(thread: thread, since: stop.requestedAt)
      } else if !waiting.isEmpty {
        // One Stop ends all of a thread's work, so it goes on one line only.
        WorkLine(thread: thread, tasks: waiting, stops: running.isEmpty, open: open)
      } else if let first = Self.waiting(thread).first {
        ChildLine(requests: Self.waiting(thread), first: first, open: open)
      }
      if let stop, !stop.unresponsive {
        ThreadNowLine(icon: .circleStop) {
          Text("Stopping")
        } actions: {
          Elapsed(since: stop.requestedAt)
        }
      } else if !running.isEmpty {
        WorkLine(thread: thread, tasks: running, stops: true, open: open)
      }
      if let goal = shell?["goal"], !goal.isNull { GoalLine(thread: thread, goal: goal) }
      if let shell, let app = thread.app, let section = Self.section(shell) { StatusLine(app: app, shell: shell, snoozed: section == "snoozed") }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Icon, title, detail, then actions.
private struct ThreadNowLine<Title: View, Actions: View>: View {
  let icon: Lucide
  var tint = Theme.mutedForeground
  var detail: String?
  var opened = false
  @ViewBuilder let title: Title
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Icon(icon, size: 14).foregroundStyle(tint).accessibilityHidden(true)
      HStack(spacing: Zoom.px(5)) {
        title.layoutPriority(1)
        if let detail, !detail.isEmpty { Text(detail).opacity(0.7) }
      }
      .lineLimit(1).truncationMode(.tail)
      HStack(spacing: Zoom.px(10)) { actions }.buttonStyle(.webInline()).fixedSize().padding(.leading, Zoom.px(6))
      Spacer(minLength: 0)
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(4)).padding(.bottom, Zoom.px(opened ? 2 : 8))
  }
}

private struct Elapsed: View {
  let since: Double?

  var body: some View {
    if let since {
      TimelineView(.periodic(from: .now, by: 1)) { Text(WorkingRow.elapsed(from: since, to: $0.date)).monospacedDigit() }
    }
  }
}

/// `childInputNowItem`.
private struct ChildLine: View {
  let requests: [ChildRequest]
  let first: ChildRequest
  let open: (String) -> Void

  var body: some View {
    ThreadNowLine(icon: first.isApproval ? .shieldQuestion : .messageCircle, tint: Theme.infoForeground) {
      Text(ChildRequest.title(requests))
      ForEach(requests) { request in
        Button(request.title + (request == requests.last ? "" : ",")) { open(request.threadId) }.buttonStyle(.webInline(.muted))
      }
    } actions: {
      Button(first.isApproval ? "Open approval" : "Open question") { open(first.threadId) }
    }
  }
}

private struct StopLine: View {
  let thread: ThreadModel
  let since: Double?
  @State private var stopping = false

  var body: some View {
    ThreadNowLine(
      icon: .triangleAlert, tint: Theme.warningForeground, detail: "It may be short on memory. Force stop kills its processes."
    ) {
      Text("Agent not responding to Stop")
    } actions: {
      Elapsed(since: since)
      if thread.can("threadForceStop") {
        Button(stopping ? "Force stopping..." : "Force stop") {
          stopping = true
          Task {
            await thread.forceStop()
            stopping = false
          }
        }
        .disabled(stopping)
      }
    }
  }
}

/// `goalNowItem`.
private struct GoalLine: View {
  let thread: ThreadModel
  let goal: JSON
  @State private var shown = false

  var body: some View {
    let objective = goal["objective"]?.string ?? ""
    let driver = thread.app?.providers.first { $0.id == thread.settings?.instanceId }?.driver
    ThreadNowLine(icon: Lucide("target"), detail: objective) {
      Button(ProviderGoal.title(goal, working: thread.working)) { shown.toggle() }
        .buttonStyle(.webInline())
        .webPopover(isPresented: $shown, side: .top) {
          Text(objective).textStyle(.sm).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(Zoom.px(12)).frame(width: Zoom.px(320), alignment: .leading)
        }
    } actions: {
      if driver != "antigravity" {
        if ProviderGoal.canResume(goal, driver: driver, busy: thread.working) {
          Button("Resume") { send("/goal resume") }
          Text("·").accessibilityHidden(true)
        }
        Button("Clear") { send("/goal clear") }.buttonStyle(.webInline(.muted))
      }
    }
  }

  private func send(_ command: String) { Task { _ = await thread.send(command) } }
}

private struct StatusLine: View {
  let app: AppModel
  let shell: JSON
  let snoozed: Bool
  @State private var busy = false

  var body: some View {
    TimelineView(.everyMinute) { context in
      ThreadNowLine(icon: snoozed ? Lucide("alarm-clock") : .circleCheck) {
        Text(label(context.date) + "  ·")
      } actions: {
        Button(snoozed ? (busy ? "Waking..." : "Wake now") : busy ? "Un-settling..." : "Un-settle") {
          busy = true
          Task {
            await app.perform(snoozed ? .unsnooze : .unsettle, threadId: shell.id ?? "")
            busy = false
          }
        }
        .disabled(busy)
      }
    }
  }

  private func label(_ now: Date) -> String {
    if snoozed {
      guard let until = shell["snoozedUntil"]?.string.flatMap(Sidebar.parse), until > now.timeIntervalSince1970 * 1000 else { return "Snoozed" }
      let left = SnoozePreset.wakeLabel(until, now: now)
      return left == "∞" ? "Snoozed" : "Snoozed, \(left) left"
    }
    guard let settled = shell["settledAt"]?.string.flatMap(Sidebar.parse) else { return "Settled" }
    let ago = RowTime.label(settled, now: now)
    return ago.isEmpty ? "Settled" : ago == "now" ? "Settled just now" : "Settled \(ago) ago"
  }
}

/// BackgroundWorkDetails.tsx: commands, monitors and agents a finished turn left running.
private struct WorkLine: View {
  let thread: ThreadModel
  let tasks: [BackgroundWork]
  let stops: Bool
  let open: (String) -> Void
  @State private var expanded = false
  @State private var stopping = false

  var body: some View {
    let forUser = tasks[0].needsUser
    VStack(alignment: .leading, spacing: 0) {
      ThreadNowLine(
        icon: forUser ? Lucide("user-exclamation") : tasks.allSatisfy { $0.kind != "subagent" } ? .terminal : .circleDashed,
        tint: forUser ? Theme.infoForeground : Theme.mutedForeground,
        detail: forUser || tasks.count > 1 ? tasks.map(\.label).joined(separator: ", ").replacing("\n", with: " ") : nil, opened: expanded
      ) {
        Text(forUser ? "Waiting on you" : BackgroundWork.title(tasks).replacing("\n", with: " "))
      } actions: {
        if tasks.count == 1, let item = tasks[0].itemId {
          Elapsed(since: thread.rows.last { $0.id == item }?.startedAt.flatMap(Sidebar.parse))
        }
        Button(expanded ? "Hide" : "Details") { expanded.toggle() }
        if stops, thread.running || thread.can("threadStop") {
          Button(stopping ? "Stopping..." : "Stop") {
            stopping = true
            Task {
              await thread.interrupt()
              stopping = false
            }
          }
          .disabled(stopping || thread.running)
        }
      }
      if expanded {
        WebScrollList {
          let agents = tasks.filter { $0.kind == "subagent" }
          let others = tasks.filter { $0.kind != "subagent" }
          if !agents.isEmpty, !others.isEmpty {
            Text("Subagents").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground.opacity(0.75))
              .frame(minHeight: Zoom.px(20)).padding(.leading, Zoom.px(24))
          }
          ForEach(agents + others) { task in
            WorkBranch(last: task == (agents + others).last) { detail(task) }
          }
        }
        .padding(.bottom, Zoom.px(6))
      }
    }
  }

  @ViewBuilder private func detail(_ task: BackgroundWork) -> some View {
    if task.kind == "subagent" {
      Button { task.childThreadId.map(open) } label: {
        HStack(spacing: Zoom.px(8)) {
          Text(task.label).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          Text(task.needsUser ? "Open question" : "Working").opacity(0.7)
        }
        .frame(minHeight: Zoom.px(24)).contentShape(Rectangle())
      }
      .buttonStyle(.plain).disabled(task.childThreadId == nil)
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(6))
    } else {
      let titled = task.label != task.command
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        if titled {
          HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
            Text(task.label).textStyle(.xs, .medium).frame(maxWidth: .infinity, alignment: .leading)
            Text(task.awaited ? "Waiting" : "Running").textStyle(.xs)
          }
        }
        if let command = task.command {
          HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
            Text(WorkEntry.unwrapped(command)).textStyle(.xs, mono: true).foregroundStyle(Theme.foreground.opacity(0.85))
              .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if !titled { Text(task.awaited ? "Waiting" : "Running").textStyle(.xs) }
          }
        }
        if let item = task.itemId { LiveCommandOutput(thread: thread, itemId: item) }
      }
      .foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2))
    }
  }
}

/// `max-h-96`: as tall as its content, up to 384.
private struct WebScrollList<Content: View>: View {
  @ViewBuilder let content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    .frame(height: min(height, Zoom.px(384)))
  }
}

/// BackgroundWorkBranchRow: the line down from the title, turning into the row.
private struct WorkBranch<Content: View>: View {
  let last: Bool
  @ViewBuilder let content: Content

  var body: some View {
    content.padding(.leading, Zoom.px(24))
      .background(alignment: .topLeading) {
        GeometryReader { geometry in
          let (x, middle, radius) = (Zoom.px(10.5), geometry.size.height / 2, Zoom.px(6))
          Path { path in
            path.move(to: CGPoint(x: x, y: -1))
            path.addLine(to: CGPoint(x: x, y: middle - radius))
            path.addQuadCurve(to: CGPoint(x: x + radius, y: middle), control: CGPoint(x: x, y: middle))
            path.addLine(to: CGPoint(x: Zoom.px(22), y: middle))
            guard !last else { return }
            path.move(to: CGPoint(x: x, y: middle - radius))
            path.addLine(to: CGPoint(x: x, y: geometry.size.height))
          }
          .stroke(Theme.mutedForeground.opacity(0.45), lineWidth: 1)
        }
        .accessibilityHidden(true)
      }
  }
}

extension ThreadModel {
  func forceStop() async {
    await app?.forceStop(threadId: threadId, runId: details.stop?.runId)
  }
}

extension AppModel {
  /// Force stop kills an agent's processes; what it could not free is worth saying.
  func forceStop(threadId: String, runId: String?) async {
    guard let connection = viewConnection else { return }
    do {
      let result = try await connection.call(
        "orchestration.forceStopThread", payload: ThreadDetailsPayloads.forceStop(threadId: threadId, runId: runId))
      switch result["outcome"]?.string {
      case "releasing": actionError = "Turn stopped; the agent is still shutting down"
      case "shared":
        let count = result["sharedWithThreadIds"]?.array?.count ?? 0
        actionError =
          "Turn stopped; the agent process kept running. It is shared with \(count) working \(count == 1 ? "thread" : "threads"). Stop those to free it."
      default: actionError = nil
      }
    } catch {
      actionError = "Could not force stop the agent: \(SendFailure.describe(error))"
    }
  }
}

/// A running command's output, streamed only while shown.
private struct LiveCommandOutput: View {
  let thread: ThreadModel
  let itemId: String
  @State private var output = ""

  var body: some View {
    Group {
      if !output.isEmpty {
        ScrollView {
          Text(output).textStyle(.xs2, mono: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(8))
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: Zoom.px(120))
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
      }
    }
    .task(id: itemId) {
      do { for try await update in thread.commandOutput(itemId: itemId) { output = String(update.text.suffix(20_000)) } } catch {}
    }
  }
}

/// ThreadContextChip.tsx: the threads "Add to chat" put on the next message.
private struct AttachedThreads: View {
  let thread: ThreadModel

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Zoom.px(6)) {
        ForEach(thread.attachedThreads) { reference in
          HStack(spacing: Zoom.px(4)) {
            Icon(.messagesSquare, size: 12).accessibilityHidden(true)
            Text(reference.title).lineLimit(1)
            Button { thread.attachedThreads.removeAll { $0.id == reference.id } } label: {
              Icon(.x, size: 12)
            }
            .buttonStyle(.plain).accessibilityLabel("Remove \(reference.title)")
          }
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
          .background(Theme.mutedForeground.opacity(0.12), in: Capsule())
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
