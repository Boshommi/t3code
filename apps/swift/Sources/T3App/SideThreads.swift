import AppKit
import SwiftUI
import T3Core
import T3Net

/// What a thread has open beside it (rightPanelStore.ts `subagents` and `thread` surfaces).
enum SideSurface: Equatable {
  case agents
  case thread(String, fromAgents: Bool)

  /// The surface each thread was left with, until the app quits.
  @MainActor static var remembered: [String: SideSurface] = [:]
}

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
  func closeSide() {
    if case .thread(let id, _)? = side, let shell = app?.threadShell(id), shell["lineage"]?["sideChat"]?.bool == true,
      (shell["latestUserMessageAt"] ?? .null).isNull
    {
      Task { await dispatch(ThreadCommands.deleteThread(id, onlyIfUnused: true)) }
    }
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

/// Shows a thread's open side surface beside it. The surface and the browser panel share the
/// room, so opening one closes the other.
struct SideThreadHost: ViewModifier {
  let thread: ThreadModel
  let context: ThreadContext
  @Binding var previewShown: Bool
  @Environment(\.inSidePane) private var inSidePane
  @State private var anchor = WindowAnchor()
  @State private var movingThread = false

  static let width: CGFloat = 420

  func body(content: Content) -> some View {
    HStack(spacing: 0) {
      content.background(anchor)
      if !inSidePane, let side = thread.side, let app = thread.app {
        Divider()
        SidePane(thread: thread, app: app, context: context, side: side)
          .frame(width: Self.width)
          .clipped()
          .shortcutAnchor("sideThread")
      }
    }
    .shortcutHandlers(inSidePane ? [:] : handlers)
    .onChange(of: ThreadOrganiser.shared.handingOff == thread.threadId && thread.canHandOff, initial: true) { _, asked in
      guard asked, !inSidePane else { return }
      ThreadOrganiser.shared.handingOff = nil
      movingThread = true
    }
    .sheet(isPresented: $movingThread) { HandoffSheet(thread: thread) { movingThread = false } }
    // Restored after the first layout, so the pane's keys mount over the browser panel's.
    .onAppear {
      guard !inSidePane, thread.side == nil else { return }
      thread.side = remembered ?? Self.scripted(thread)
    }
    .onChange(of: thread.side) { _, side in
      guard !inSidePane else { return }
      SideSurface.remembered[key] = side
      guard side != nil else { return }
      previewShown = false
      widen()
    }
    .onChange(of: previewShown) { _, shown in if shown, !inSidePane { thread.closeSide() } }
  }

  private var key: String { "\(thread.app?.key ?? "")|\(thread.threadId)" }

  /// A side thread deleted since leaves nothing to restore.
  private var remembered: SideSurface? {
    guard let side = SideSurface.remembered[key] else { return nil }
    if case .thread(let id, _) = side, let app = thread.app, app.phase == .live, app.threadShell(id) == nil { return nil }
    return side
  }

  /// `T3_OPEN_SIDE=subagents|<thread id>` opens the pane at launch, for scripted checks.
  private static func scripted(_ thread: ThreadModel) -> SideSurface? {
    Debug.environment["T3_OPEN_SIDE"].map { $0 == "subagents" ? .agents : .thread($0, fromAgents: false) }
  }

  private var handlers: [String: () -> Bool] {
    [
      SideCommand.subagents: {
        if thread.side == .agents { thread.closeSide() } else { thread.side = .agents }
        return true
      },
      SideCommand.sideChat: {
        guard thread.canSideChat else { return false }
        Task { await thread.openSideChat() }
        return true
      },
      SideCommand.handoff: {
        guard thread.canHandOff else { return false }
        movingThread = true
        return true
      },
    ]
  }

  /// As the browser panel does: a narrow window grows instead of clipping the sidebar.
  private func widen() {
    guard let window = anchor.window, let screen = window.screen?.visibleFrame, window.frame.width < 1300 else { return }
    var frame = window.frame
    frame.size.width = min(1300, screen.width)
    frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
    window.setFrame(frame, display: true)
  }
}

/// Menu and palette commands the web has no keybinding for.
enum SideCommand {
  static let subagents = "side.subagents"
  static let sideChat = "side.newChat"
  static let handoff = "side.handoff"
}

private struct SidePane: View {
  let thread: ThreadModel
  let app: AppModel
  let context: ThreadContext
  let side: SideSurface

  var body: some View {
    Group {
      switch side {
      case .agents: SubagentsPanel(thread: thread, app: app)
      case .thread(let id, let fromAgents):
        SideThreadPane(parent: thread, app: app, threadId: id, fromAgents: fromAgents, context: context).id(id)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .shortcutHandlers([
      "rightPanel.close": {
        thread.closeSide()
        return true
      },
      "rightPanel.toggle": {
        thread.closeSide()
        return true
      },
    ])
  }
}

/// SideThreadPane.tsx: a whole thread beside another, with its own subscription while shown.
private struct SideThreadPane: View {
  let parent: ThreadModel
  let app: AppModel
  let threadId: String
  let fromAgents: Bool
  let context: ThreadContext
  @Environment(\.rpcConnection) private var connection
  @State private var model: ThreadModel?
  @State private var confirmingDelete = false

  private var shell: JSON? { app.threadShell(threadId) }
  private var isSideChat: Bool { model?.details.isSideChat ?? (shell?["lineage"]?["sideChat"]?.bool == true) }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let model, model.deleted {
        ContentUnavailableView(
          isSideChat ? "This side chat was deleted." : "This thread is no longer available.", icon: .messagesSquare)
          .frame(maxHeight: .infinity)
      } else if let model {
        ThreadView(
          model: model, providers: app.providers, context: context(for: model),
          openThread: { id in if id == parent.threadId { parent.closeSide() } else { parent.follow(id, fromAgents: fromAgents) } },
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
        ProgressView().controlSize(.small).frame(maxHeight: .infinity)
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
    .confirmationDialog("Delete side chat “\(title)”?", isPresented: $confirmingDelete) {
      Button("Delete", role: .destructive) {
        Task {
          if await parent.dispatch(ThreadCommands.deleteThread(threadId)) { parent.side = nil }
        }
      }
    } message: {
      Text("This permanently clears its conversation history.")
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
    return HStack(spacing: Zoom.px(4)) {
      if fromAgents {
        PanelToggle(icon: .chevronLeft, on: false) { parent.side = .agents }
          .help("Back to subagents").accessibilityLabel("Back to subagents")
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.scaled(13, weight: .medium)).lineLimit(1)
        if let row {
          HStack(spacing: Zoom.px(4)) {
            Text(SubagentRowLabel.status(row)).foregroundStyle(row.status == "failed" ? Theme.error : Theme.mutedForeground)
            SubagentElapsed(status: row.status, startedAt: row.startedAt, completedAt: row.completedAt)
          }
          .font(.scaled(11)).foregroundStyle(Theme.mutedForeground)
        }
      }
      .padding(.leading, fromAgents ? 0 : Zoom.px(8))
      Spacer(minLength: Zoom.px(4))
      if let stop = row?.stop {
        PanelToggle(icon: .circleStop, on: false) { Task { await parent.stop(stop) } }
          .help("Stop subagent").accessibilityLabel("Stop subagent")
      }
      if isSideChat {
        let used = shell.map { !($0["latestUserMessageAt"] ?? .null).isNull } ?? false
        Button("Add to chat") { if let shell { parent.attach(shell) } }
          .controlSize(.small).disabled(!used)
          .help(used ? "Adds this side chat to the main thread's next message." : "Available after the first message.")
      }
      PanelToggle(icon: .maximize2, on: false) { app.open(threadId: threadId) }
        .help("Open in main view").accessibilityLabel("Open in main view")
      if let model { menu(model) }
      PanelToggle(icon: .x, on: false) { parent.closeSide() }.help("Close").accessibilityLabel("Close side panel")
    }
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(44))
  }

  private func menu(_ model: ThreadModel) -> some View {
    Menu {
      if let target = model.details.mergeTarget {
        Button("Merge Back to \(app.threadShell(target)?["title"]?.string ?? "Parent Thread")") { Task { await model.mergeBack() } }
          .disabled(model.details.mergeRunId == nil)
      }
      if !model.details.sessionIds.isEmpty {
        Button("Disconnect Agent Session") { Task { await model.disconnectSessions() } }
      }
      Button("Copy Thread ID") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(threadId, forType: .string)
      }
      if isSideChat {
        Divider()
        Button("Delete Side Chat…", role: .destructive) { confirmingDelete = true }
      }
    } label: {
      Image(lucide: .ellipsis, size: 16).foregroundStyle(Theme.mutedForeground)
        .frame(width: Zoom.px(28), height: Zoom.px(28)).contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("More actions")
  }
}

/// The thread header's way into the subagents panel, once there is a subagent.
struct SideSurfaceToggles: View {
  let thread: ThreadModel

  var body: some View {
    if thread.details.hasSubagents || thread.side == .agents {
      PanelToggle(icon: .users, on: thread.side == .agents) {
        if thread.side == .agents { thread.closeSide() } else { thread.side = .agents }
      }
      .help("Toggle subagents panel").accessibilityLabel("Subagents")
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
