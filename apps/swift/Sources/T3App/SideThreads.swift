import AppKit
import SwiftUI
import T3Core
import T3Net

extension EnvironmentValues {
  /// Set inside the side pane: its thread leaves the window's header, panels and keys to the main one.
  @Entry var inSidePane = false
}

@MainActor @Observable final class SideComposerFocus {
  static let shared = SideComposerFocus()
  var focused = false
}

extension ClientSettings {
  /// `sideThreadOpenTarget`: a click opens the side pane, or the main view.
  static var sideThreadsOpenInMain: Bool { UserDefaults.standard.string(forKey: "sideThreadOpenTarget") == "main" }
}

extension AppState {
  /// The app's one state, for jumps to a thread on another machine.
  static weak var shown: AppState?

  func machine(id: String) -> AppModel? {
    environments.first { $0.config["environment"]?["environmentId"]?.string == id }
  }
}

extension AppModel {
  /// The environment's threads; a view that reads them follows shell changes.
  var threadShells: [JSON] {
    _ = shellRevision
    return snapshot?["threads"]?.array ?? []
  }

  func threadShell(_ id: String) -> JSON? { threadShells.first { $0.id == id } }

  /// Newest first.
  func sideChats(of threadId: String) -> [JSON] {
    _ = shellRevision
    return (Sidebar.sideChats(snapshot, of: threadId) ?? []).reversed()
  }

  func modelName(_ model: String?, instanceId: String?) -> String? {
    model.map { id in providers.first { $0.id == instanceId }?.models.first { $0.id == id }?.name ?? id }
  }
}

extension ThreadModel {
  func can(_ capability: String) -> Bool { app?.capabilities[capability]?.bool == true }

  var overview: SubagentOverview {
    guard let app else { return SubagentOverview() }
    return .derive(
      threadId: threadId, projection: details.subagentSource, shells: app.threadShells, shellsComplete: app.phase == .live)
  }

  /// Subagents, side chats and linked threads open the same way: beside this one, or in the main
  /// view when that is the setting; ⌘-click does the other.
  func follow(_ id: String, fromAgents: Bool = false) {
    guard let app else { return }
    let commandClick =
      NSApp.currentEvent?.type != .keyDown && NSApp.currentEvent?.modifierFlags.contains(.command) == true
    if id == parentThreadId || ClientSettings.sideThreadsOpenInMain != commandClick {
      app.open(threadId: id)
    } else {
      side = .thread(id, fromAgents: fromAgents)
    }
  }

  /// Side chats do not nest or start from subagents, and a fork needs a first message.
  var canSideChat: Bool { app?.allows("orchestration:operate") != false && can("sideChats") && !details.isSideChat && !extras.isSubagent && details.started }

  /// useSideChat.ts: a hidden fork beside this thread, asked `text` or left empty for its composer.
  @discardableResult func openSideChat(asking text: String? = nil) async -> Bool {
    let target = UUID().uuidString.lowercased()
    guard await dispatch(ThreadCommands.startSideChat(sourceThreadId: threadId, targetThreadId: target)) else { return false }
    if let text, !text.isEmpty {
      let sent = await dispatch(
        ThreadCommands.extending(
          ThreadCommands.send(
            threadId: target, messageId: UUID().uuidString.lowercased(), text: text, attachments: [],
            serverResolved: can("serverResolvedCommandContext"), activeRunId: nil),
          freshContext: false, records: ComposerMentions.records(in: text)))
      guard sent else {
        let reason = error
        await dispatch(ThreadCommands.deleteThread(target, onlyIfUnused: true))
        error = reason
        return false
      }
    }
    side = .thread(target, fromAgents: false)
    return true
  }

  /// A side chat closed before its first message is deleted; the server keeps a used one.
  func discardUnusedSideChat(_ id: String) {
    guard let shell = app?.threadShell(id), shell["lineage"]?["sideChat"]?.bool == true,
      (shell["latestUserMessageAt"] ?? .null).isNull
    else { return }
    Task { await dispatch(ThreadCommands.deleteThread(id, onlyIfUnused: true)) }
  }

  func closeSide() {
    if case .thread(let id, _)? = side { discardUnusedSideChat(id) }
    side = nil
  }

  func attach(_ shell: JSON) {
    guard let id = shell.id, let environmentId = app?.config["environment"]?["environmentId"]?.string else { return }
    let reference = ThreadReference(environmentId: environmentId, threadId: id, title: shell["title"]?.string ?? "Side chat")
    if !attachedThreads.contains(where: { $0.id == reference.id }) { attachedThreads.append(reference) }
  }

  func mergeBack() async {
    guard let target = details.mergeTarget, let run = details.mergeRunId else { return }
    guard await dispatch(ThreadCommands.mergeBack(sourceThreadId: threadId, targetThreadId: target, runId: run)) else { return }
    if app?.selectedThreadId != target { app?.open(threadId: target) }
  }

  func disconnectSessions() async {
    for id in details.sessionIds { await dispatch(ThreadCommands.detachSession(threadId: threadId, sessionId: id)) }
  }

  /// Nil after a failure, which `error` then describes.
  @discardableResult func rpc(_ method: String, _ payload: JSON) async -> JSON? {
    do {
      let result = try await connection.call(method, payload: payload)
      error = nil
      return result
    } catch {
      self.error = SendFailure.describe(error)
      return nil
    }
  }

  func stop(_ target: SubagentOverview.StopTarget) async {
    let serverStops = can("threadStop")
    switch target {
    case .workflow(let thread, let agent):
      await rpc("orchestration.stopWorkflow", ThreadDetailsPayloads.stopWorkflow(threadId: thread, subagentId: agent))
    case .subagent(let thread, let run, let agent, let child):
      // An app-owned agent's thread is stopped either way, so its task ending first is no failure.
      if let run {
        let command = ThreadCommands.stopSubagent(threadId: thread, runId: run, subagentId: agent)
        if child == nil { await dispatch(command) } else { try? await call(command) }
      }
      if let child, let command = ThreadCommands.stop(threadId: child, serverStops: serverStops, activeRunId: nil) {
        await dispatch(command)
      }
    case .thread(let id):
      if let command = ThreadCommands.stop(threadId: id, serverStops: serverStops, activeRunId: nil) { await dispatch(command) }
    }
  }
}

/// Menu and palette commands the web has no keybinding for.
enum SideCommand {
  static let subagents = "side.subagents"
  static let sideChat = "side.newChat"
  static let handoff = "side.handoff"
}

/// SideThreadPane.tsx: a whole thread beside another, with its own subscription while shown.
struct SideThreadPane: View {
  let parent: ThreadModel
  let app: AppModel
  let threadId: String
  let fromAgents: Bool
  let context: ThreadContext
  let close: () -> Void
  @Environment(\.rpcConnection) private var connection
  @State private var model: ThreadModel?

  private var shell: JSON? { app.threadShell(threadId) }
  private var isSideChat: Bool { model?.details.isSideChat ?? (shell?["lineage"]?["sideChat"]?.bool == true) }

  var body: some View {
    VStack(spacing: 0) {
      header
      if let model, model.deleted {
        Text(isSideChat ? "This side chat was deleted." : "This thread is no longer available.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(20))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let model {
        ThreadView(
          model: model, providers: app.providers, context: context(for: model),
          openThread: { id in if id == parent.threadId { close() } else { parent.follow(id, fromAgents: fromAgents) } },
          assist: app.composerAssist(projectId: model.projectId, cwd: model.worktreePath), windowTitle: parent.title
        )
        .shortcutHandlers([
          "thread.stop": {
            guard model.running else { return false }
            Task { await model.interrupt() }
            return true
          }
        ])
        .environment(\.inSidePane, true)
      } else {
        WebSpinner(size: 18, color: Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection else { return }
      if let model {
        if model.connection !== connection { model.resubscribe(connection) }
        return
      }
      let next = ThreadModel(
        threadId: threadId, environment: app.key, connection: connection, capabilities: app.capabilities,
        resume: ThreadCache.load(environment: app.key, threadId: threadId), beside: true)
      next.app = app
      model = next
      next.start()
    }
    .onDisappear {
      model?.stop()
      model = nil
      SideComposerFocus.shared.focused = false
    }
  }

  private func delete() {
    Task {
      let question = "Delete side chat “\(title)”?\nThis permanently clears its conversation history."
      guard await WebConfirm.ask(question, variant: .destructive, confirm: "Delete") else { return }
      if await parent.dispatch(ThreadCommands.deleteThread(threadId)) { close() }
    }
  }

  private var title: String {
    let title = [model?.title, shell?["title"]?.string].compactMap { $0 }.first { !$0.isEmpty }
    return isSideChat ? title ?? "Side chat" : SubagentOverview.displayTitle(title) ?? "Subagent"
  }

  private func context(for model: ThreadModel) -> ThreadContext {
    var context = context
    context.cwd = model.worktreePath ?? model.projectId.flatMap { app.project($0)?["workspaceRoot"]?.string }
    return context
  }

  private var header: some View {
    let row = parent.overview.rows.first { $0.childThreadId == threadId }
    return HStack(spacing: Zoom.px(isSideChat ? 4 : 6)) {
      if fromAgents {
        action(.arrowLeft, "Back to subagents") {
          close()
          parent.panel.open(.subagents)
        }
      }
      if !isSideChat {
        Icon(row.map { SubagentRowLabel.icon($0.status) } ?? .bot, size: 14)
          .foregroundStyle(row.map { SubagentRowLabel.color($0.status) } ?? Theme.mutedForeground).accessibilityHidden(true)
      }
      Text(title).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        .webTooltip(title, describes: false)
      Spacer(minLength: 0)
      if let row {
        HStack(spacing: Zoom.px(4)) {
          Text(SubagentRowLabel.status(row)).foregroundStyle(row.status == "failed" ? Theme.destructive : Theme.mutedForeground)
          SubagentElapsed(status: row.status, startedAt: row.startedAt, completedAt: row.completedAt)
        }
        .textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize()
      }
      if let stop = row?.stop {
        Button { Task { await parent.stop(stop) } } label: {
          Icon(.square, size: 12).background(Theme.destructive).foregroundStyle(Theme.destructive)
        }
        .buttonStyle(.web(.ghost, size: .iconXs)).accessibilityLabel("Stop subagent").webTooltip("Stop subagent", describes: false)
      }
      if isSideChat {
        let used = shell.map { !($0["latestUserMessageAt"] ?? .null).isNull } ?? false
        WebButton("Add to chat", variant: .ghost, size: .xs) { if let shell { parent.attach(shell) } }
          .disabled(!used)
          .webTooltip(used ? "Adds this side chat to the main thread's next message." : "Available after the first message.")
        action(.trash2, "Delete side chat", run: delete)
      } else {
        action(.arrowUpRight, "Open in main view") { app.open(threadId: threadId) }
      }
      action(.x, isSideChat ? "Close side chat" : "Close", run: close)
    }
    .padding(.leading, Zoom.px(isSideChat ? 12 : 8)).padding(.trailing, Zoom.px(isSideChat ? 4 : 6))
    .frame(height: Zoom.px(36) - Theme.borderWidth)
    .padding(.bottom, Theme.borderWidth)
    .divider(.bottom, isSideChat ? Theme.border : Theme.border.opacity(0.6))
    .background { Color.clear.contentShape(Rectangle()).webContextMenu { menu } }
  }

  private func action(_ icon: Lucide, _ label: String, run: @escaping () -> Void) -> some View {
    WebButton(icon: icon, label: label, size: .iconXs, action: run).webTooltip(label, describes: false)
  }

  @WebMenuBuilder private var menu: [WebMenuEntry] {
    WebMenuItem("Open in main view") { app.open(threadId: threadId) }
    if let model, let target = model.details.mergeTarget {
      WebMenuItem(
        "Merge back to \(app.threadShell(target)?["title"]?.string ?? "parent thread")", disabled: model.details.mergeRunId == nil
      ) { Task { await model.mergeBack() } }
    }
    if let model, !model.details.sessionIds.isEmpty {
      WebMenuItem("Disconnect agent session") { Task { await model.disconnectSessions() } }
    }
    WebMenuItem("Copy thread ID") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(threadId, forType: .string)
    }
    if isSideChat {
      WebMenuDivider()
      WebMenuItem("Delete side chat", role: .destructive, action: delete)
    }
  }
}

struct ThreadSideMenuItems: View {
  let state: AppState

  var body: some View {
    let thread = state.current?.thread
    Divider()
    Button("Subagents") { Shortcuts.shared.menu(SideCommand.subagents) }.disabled(thread?.details.hasSubagents != true)
    Button("New Side Chat") { Shortcuts.shared.menu(SideCommand.sideChat) }.disabled(thread?.canSideChat != true)
    if let thread, let id = thread.details.mergeTarget {
      Button("Merge Back to \(state.current?.threadShell(id)?["title"]?.string ?? "Parent Thread")") {
        Task { await thread.mergeBack() }
      }
      .disabled(thread.details.mergeRunId == nil)
    }
    Button("Continue on Another Machine…") { Shortcuts.shared.menu(SideCommand.handoff) }.disabled(thread?.canHandOff != true)
  }
}

extension PaletteCatalog {
  var sideThreadItems: [PaletteItem] {
    guard let thread = state.current?.thread else { return [] }
    let run = { (command: String) -> PaletteItem.Action in .run { perform { Shortcuts.shared.run(command) } } }
    var items: [PaletteItem] = []
    if thread.details.hasSubagents || !thread.overview.rows.isEmpty {
      items.append(
        PaletteItem(
          id: "action:open-thread-subagents", title: "Show subagents", icon: .symbol(.users),
          searchTerms: ["subagents", "agents", "lineage", "delegated", "children", "panel"], action: run(SideCommand.subagents)))
    }
    if thread.canSideChat {
      items.append(
        PaletteItem(
          id: "action:new-side-chat", title: "New side chat", icon: .symbol(.messagesSquare),
          searchTerms: ["side chat", "side question", "btw", "ask", "fork"], action: run(SideCommand.sideChat)))
    }
    if thread.canHandOff {
      items.append(
        PaletteItem(
          id: "action:hand-off-thread", title: "Continue on another machine", icon: .symbol(.monitorUp),
          searchTerms: ["hand off", "handoff", "move", "machine", "linked", "environment"], action: run(SideCommand.handoff)))
    }
    return items
  }
}
