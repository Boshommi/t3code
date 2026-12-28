import SwiftUI
import T3Core

/// ThreadNow.tsx: what a thread waits on or leaves running, above its composer.
struct ThreadNow: View {
  let thread: ThreadModel

  var body: some View {
    if let handoff = thread.details.handoff { HandoffNotice(thread: thread, handoff: handoff) }
    if thread.details.stop?.unresponsive == true { UnresponsiveNotice(thread: thread) }
    let tasks = BackgroundWork.tasks(thread.app?.threadShell(thread.threadId))
    let (waiting, running) = (tasks.filter(\.needsUser), tasks.filter { !$0.needsUser })
    // One Stop ends all of a thread's work, so it goes on one line only.
    if !waiting.isEmpty { BackgroundWorkNotice(thread: thread, tasks: waiting, stops: running.isEmpty) }
    if !running.isEmpty { BackgroundWorkNotice(thread: thread, tasks: running, stops: true) }
    if !thread.attachedThreads.isEmpty { AttachedThreads(thread: thread) }
  }
}

/// One line with an icon and actions, in the composer banners' shape.
struct ThreadNotice<Actions: View>: View {
  let icon: String
  let title: String
  var detail: String?
  var tint: Color = Theme.mutedForeground
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
        if let detail, !detail.isEmpty { Text(detail).foregroundStyle(Theme.mutedForeground).lineLimit(3) }
      }
      Spacer(minLength: Zoom.px(8))
      actions.buttonStyle(.borderless)
    }
    .font(.scaled(12))
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius))
    .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border))
  }
}

private struct UnresponsiveNotice: View {
  let thread: ThreadModel
  @State private var stopping = false

  var body: some View {
    ThreadNotice(
      icon: "exclamationmark.triangle", title: "Agent not responding to Stop",
      detail: "It may be short on memory. Force stop kills its processes.", tint: Theme.warning
    ) {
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

/// BackgroundWorkDetails.tsx: commands, monitors and agents a finished turn left running.
private struct BackgroundWorkNotice: View {
  let thread: ThreadModel
  let tasks: [BackgroundWork]
  let stops: Bool
  @State private var expanded = false
  @State private var stopping = false

  private var title: String {
    guard !tasks.contains(where: \.needsUser) else { return "Waiting on you" }
    let what = tasks.count == 1 ? tasks[0].label.replacingOccurrences(of: "\n", with: " ") : "\(tasks.count) background tasks"
    return "Running · \(what)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      ThreadNotice(
        icon: tasks[0].needsUser ? "person.crop.circle.badge.exclamationmark"
          : tasks.allSatisfy { $0.kind != "subagent" } ? "terminal" : "circle.dotted",
        title: title, detail: tasks[0].needsUser ? tasks.map(\.label).joined(separator: "\n") : nil,
        tint: tasks[0].needsUser ? Theme.info : Theme.mutedForeground
      ) {
        Button(expanded ? "Hide" : "Details") { expanded.toggle() }
        if stops, thread.running || thread.can("threadStop") {
          Button("Stop") {
            stopping = true
            Task {
              await thread.interrupt()
              stopping = false
            }
          }
          .disabled(stopping)
        }
      }
      if expanded {
        ScrollView {
          VStack(alignment: .leading, spacing: Zoom.px(8)) { ForEach(tasks, content: detail) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(12))
        }
        .frame(maxHeight: Zoom.px(260)).fixedSize(horizontal: false, vertical: true)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border))
      }
    }
  }

  @ViewBuilder private func detail(_ task: BackgroundWork) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack {
        Text(task.label == task.command ? "Command" : task.label).font(.scaled(12, weight: .medium)).lineLimit(3)
        Spacer(minLength: 0)
        if let child = task.childThreadId {
          Button("Open") { thread.follow(child) }.buttonStyle(.borderless).font(.scaled(12))
        }
      }
      if let command = task.command { Text(command).font(Theme.Text.mono).textSelection(.enabled) }
      if let item = task.itemId, task.kind != "subagent" { LiveCommandOutput(thread: thread, itemId: item) }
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
          Text(output).font(.scaled(11, design: .monospaced)).textSelection(.enabled)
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
            Image(systemName: "bubble.left.and.bubble.right").font(.scaled(10)).accessibilityHidden(true)
            Text(reference.title).lineLimit(1)
            Button { thread.attachedThreads.removeAll { $0.id == reference.id } } label: {
              Image(systemName: "xmark").font(.scaled(9, weight: .semibold))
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
