import SwiftUI
import T3Core
import T3Net

extension AppModel {
  /// `permissionAtom`: whether this session may use `scope`. True while unknown; the server decides.
  func allows(_ scope: String) -> Bool { sessionScopes?.contains(scope) ?? true }

  func refreshLimitStop() {
    var row = selectedThreadId.flatMap { id in snapshot?["threads"]?.array?.first { $0.id == id } }
    if Self.scriptedComposer == "limit" {
      row = row?.setting("status", "failed").setting("lastErrorClass", "usage_limit")
        .setting("usageLimitResetAt", .string(Date(timeIntervalSinceNow: 7500).ISO8601Format()))
    }
    let next = row.flatMap { LimitStop(thread: $0, now: Date()) }
    if next != limitStop { limitStop = next }
  }

  /// `T3_OPEN_COMPOSER=addSecret|addProvider|pasteKey|limit`, for surfaces a scripted run cannot
  /// reach. `limit` shows the open thread and its account as out of usage without changing either.
  nonisolated static let scriptedComposer = Debug.environment["T3_OPEN_COMPOSER"]
}

extension ThreadModel {
  enum Redirect { case proceed, answered, refused }

  /// useComposerSend.ts: a message sent while approvals wait redirects the
  /// agent. The approvals on screen when it was sent are declined, after the
  /// uploads, so a send that fails leaves them alone.
  func redirect(_ approvals: [ThreadComposerState.Approval], text: String, plain: Bool) async -> Redirect {
    let waiting = Set(composer.approvals.map(\.id))
    let shown = approvals.filter { waiting.contains($0.id) }
    guard let first = shown.first else { return .proceed }
    if first.live, first.supportsFeedback {
      guard plain else {
        error = "Send approval feedback without attachments or added context."
        return .refused
      }
      return await dispatch(ThreadCommands.decline(threadId: threadId, requestId: first.id, feedback: text))
        ? .answered : .refused
    }
    for approval in shown where approval.live {
      guard await dispatch(ThreadCommands.decline(threadId: threadId, requestId: approval.id, feedback: nil)) else {
        return .refused
      }
    }
    if composer.approvals.contains(where: { !waiting.contains($0.id) }) {
      error = "Another approval arrived, so your message wasn't sent. Send again when it's ready."
      return .refused
    }
    return .proceed
  }

  /// Starts a turn with one queued message while nothing runs.
  func startQueued(_ runId: String) async {
    await dispatch(ThreadCommands.startQueued(threadId: threadId, runId: runId))
  }

  /// `/fork`: a new thread from the last response.
  func forkLastResponse() async {
    guard let run = composer.forkRunId, let target = await fork(runId: run, sourceThreadId: composer.forkThreadId) else {
      if composer.forkRunId == nil { error = "Cannot fork from the last response." }
      return
    }
    app?.open(threadId: target)
  }

  var canSideChat: Bool { app?.capabilities["sideChats"]?.bool == true && composer.hasMessages }

  /// `/side`, `/btw`: asks in a new side chat and shows it. False when nothing was sent.
  func openSideChat(_ prompt: String) async -> Bool {
    guard let target = await startSideChat(prompt) else { return false }
    app?.open(threadId: target)
    return true
  }
}

/// The drawers above the composer that belong to the next message.
struct ComposerNotices: View {
  let thread: ThreadModel

  var body: some View {
    if let app = thread.app, let stop = app.limitStop, stop.threadId == thread.threadId {
      LimitStopBanner(stop: stop, thread: thread, app: app)
    }
    if thread.freshSession {
      ComposerNotice(
        icon: "sparkles", title: "Your next message starts a fresh session",
        detail: "The agent won't see earlier messages in this thread."
      ) {
        Button("Keep the current session") { thread.freshSession = false }
      }
    }
    // While idle the "Working" row already shows the send.
    if thread.uploading > 0, thread.running {
      ComposerNotice(icon: "arrow.up.circle", title: "Uploading attachments, then sending…", detail: nil) { EmptyView() }
    }
  }
}

struct ComposerNotice<Actions: View>: View {
  let icon: String
  let title: String
  let detail: String?
  var tint: Color?
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Image(systemName: icon).foregroundStyle(tint ?? Theme.mutedForeground)
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(title).font(Theme.Text.sm.weight(.medium)).foregroundStyle(Theme.foreground)
        if let detail { Text(detail).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground) }
      }
      Spacer(minLength: Zoom.px(8))
      actions.buttonStyle(.borderless).font(Theme.Text.xs)
    }
    .padding(.horizontal, Zoom.px(12))
    .padding(.vertical, Zoom.px(8))
    .composerDrawer(tint: tint)
  }
}

extension QueueState {
  /// QueuedRunsControl.tsx `canSendRun`, while a run is active.
  func canPromote(_ entry: Queued) -> Bool {
    canPromoteToSteer && !entry.stopBlocksPromotion && (!entry.startsOwnTurn || promoteSkipsCompaction)
  }
}
