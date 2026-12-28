import AppKit
import SwiftUI
import T3Core
import T3Net
import UniformTypeIdentifiers

struct ThreadView: View {
  let model: ThreadModel
  let providers: [ProviderOption]
  var context = ThreadContext()
  var openThread: (String) -> Void = { _ in }
  var sourceControl: () -> SourceControlModel? = { nil }
  var terminal: () -> TerminalModel? = { nil }
  @State private var shell: TerminalModel?
  var assist = ComposerAssist()
  @State private var git: SourceControlModel?
  @State var finding = false
  @State var findQuery = ""
  @State var found = ThreadModel.FindResult()
  /// The query `found` answers.
  @State private var foundQuery = ""
  /// Timeline items rendered from the end. A bottom-anchored LazyVStack
  /// measures every row above the viewport, so long threads open in time
  /// proportional to their length; a window keeps that work constant.
  @State var window = ThreadView.page
  @State var reveal: TranscriptDocument.Reveal?
  @State private var positioned = false
  @Environment(\.rpcConnection) private var connection
  @Environment(\.inSidePane) private var inSidePane
  /// The window keeps the main thread's title while this one shows beside it.
  var windowTitle: String? = nil
  /// Folded turns the reader opened. Closed folds never build their rows.
  @State var expanded: Set<String> = []
  /// Opened steps in full, where the thread carries only a preview.
  @State var details: [String: JSON] = [:]
  /// At the latest message; reading back rests the composer, as on the web.
  @State private var following = true
  @State private var composerHeight: CGFloat = 0
  @State private var awayFromEnd = false
  /// Scrolls to the end each time it changes.
  @State private var endSerial = 0
  @State private var canvasSize = CGSize.zero
  /// The prompt "Edit from here" is confirming.
  @State var rewinding: TranscriptRow?
  /// The MCP server being signed in to, and those signed in since the thread opened.
  @State var signingIn: McpSignInTarget?
  @State var signedIn: Set<String> = []
  @FocusState private var findFocused: Bool

  static let page = Int(ProcessInfo.processInfo.environment["T3_WINDOW"] ?? "") ?? 60

  static func hash(_ values: AnyHashable?...) -> Int { values.hashValue }

  /// The details card floats over the canvas's top-right corner, as on the
  /// web, and the lane moves left of it; see `ChatCanvasMetrics`.
  private var canvas: ChatCanvasMetrics {
    ChatCanvasMetrics(
      detailsOpen: !inSidePane && ThreadPanelVisibility.shared.inline(detailsKey), height: canvasSize.height,
      maxContentWidth: ThemeStore.shared.chatContentMaxWidth, zoom: Zoom.shared.factor)
  }

  private var detailsInline: Bool { canvas.detailsCardInline(width: canvasSize.width) }

  /// Puts a view that centers itself, at most the lane's max width, inside
  /// `inset` side padding (the composer and its drawers) onto the lane.
  private func onLane(_ inset: CGFloat) -> EdgeInsets {
    let lane = canvas.lane(width: canvasSize.width)
    return EdgeInsets(
      top: 0, leading: max(0, lane.x - inset), bottom: 0,
      trailing: max(0, canvasSize.width - lane.x - lane.width - inset))
  }

  /// timelineMinimapItems.ts `deriveTimelineMinimapItems`: each prompt with
  /// the last reply of its turn.
  private var prompts: [PromptRailView.Item] {
    var prompts: [PromptRailView.Item] = []
    for row in model.rows {
      if row.kind == .user {
        prompts.append(.init(id: row.id, userText: row.body))
      } else if row.kind == .assistant, !prompts.isEmpty {
        prompts[prompts.count - 1].assistantText = row.body
      }
    }
    return prompts
  }

  /// MessagesTimeline's minimap `onSelect`: the prompt's top 24px below the
  /// viewport's, paging it into the window first if needed.
  /// A citation chip's target: the quoted message, unfolded if a finished turn hides it.
  func jump(toMessage messageId: String) {
    guard let row = model.rows.first(where: { $0.messageId == messageId && $0.kind == .assistant }) else {
      return page(to: messageId)
    }
    jump(to: row.id)
  }

  /// An old answer may not be loaded; `find` pages this far too.
  private func page(to messageId: String) {
    guard model.hasMoreHistory else { return model.error = "That response is no longer in this thread." }
    Task {
      for _ in 0..<20 where model.hasMoreHistory && !model.rows.contains(where: { $0.messageId == messageId }) {
        await model.loadEarlier()
      }
      if model.rows.contains(where: { $0.messageId == messageId && $0.kind == .assistant }) {
        jump(toMessage: messageId)
      } else {
        model.error = "Could not find that response in this thread."
      }
    }
  }

  private var links: ChatLinkActions {
    ChatLinkActions(
      connection: model.connection, cwd: context.cwd, editors: context.editors, environmentId: context.environmentId,
      openThread: openThread, report: { model.error = $0 })
  }

  private func jump(to id: String) {
    guard unfold(id) else { return }
    reveal = TranscriptDocument.Reveal(id: id, serial: (reveal?.serial ?? 0) + 1, top: Zoom.px(24))
  }

  /// The client setting `openThreadsAtLastUserMessage`, off by default. A prompt paged out
  /// leaves the thread at its end, as on the web.
  private func openAtLastPrompt() {
    guard !positioned, !model.rows.isEmpty else { return }
    positioned = true
    if UserDefaults.standard.bool(forKey: "openThreadsAtLastUserMessage"),
      let prompt = model.rows.last(where: { $0.kind == .user })
    {
      jump(to: prompt.id)
    }
  }

  /// What waits at the end while it is out of view.
  private var endSummary: String? {
    let children = ThreadNow.waiting(model)
    let waiting =
      model.pendingRequests.first.map { "\($0.noun) needed" }
      ?? (children.isEmpty ? nil : children.allSatisfy(\.isSideChat) ? "Side chat waiting" : "Subagent waiting")
    let queued = model.queue.queued.isEmpty ? nil : "\(model.queue.queued.count) queued"
    let parts = [waiting, queued].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var emptyThread: some View {
    WebEmpty("No messages yet", icon: .messageSquare, description: "Send a message to start the conversation.", size: .compact)
      .padding(onLane(0)).padding(.bottom, composerHeight).allowsHitTesting(false)
  }

  private var detailsKey: String { (model.app?.key ?? "") + model.threadId }

  @ViewBuilder private func detailsPanel(_ maxHeight: CGFloat) -> some View {
    if let app = model.app {
      ThreadDetailsPanel(
        app: app, thread: model, projectId: model.projectId, context: context, git: git,
        openChanges: { showDiff(DiffTarget()) }, jump: jump(toMessage:), runScript: run(script:), maxHeight: maxHeight)
    }
  }

  private func run(script: ProjectScript) {
    if shell == nil { shell = terminal() }
    guard let shell else { return model.error = "Open a project folder to run its scripts." }
    shell.run(script)
    if script.autoOpenPreview, !script.previewUrl.isEmpty {
      NotificationCenter.default.post(
        name: .openInPreview, object: nil, userInfo: ["threadId": model.threadId, "url": script.previewUrl])
    }
  }

  /// The composer floats over the transcript, as on the web, so resting it
  /// never resizes the transcript and moves the reader's place.
  private var composerArea: some View {
    VStack(spacing: 0) {
      VStack(spacing: Zoom.px(8)) {
        ThreadNotices(thread: model)
        ForEach(model.childRequests.filter(\.isApproval)) { ChildRequestView(request: $0, parent: model, open: openThread) }
        // The composer itself asks the questions.
        ForEach(model.pendingRequests.filter(\.isApproval)) { request in
          if !model.timeline.contains(where: { $0.rows.contains { $0.id == request.itemId } }) {
            RequestCard(request: request, thread: model)
              .frame(maxWidth: Theme.chatContentMaxWidth)
          }
        }
      }
      .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
      .padding(onLane(16))
      if model.extras.isProviderSubagent {
        subagentFooter.padding(onLane(16))
      } else {
        ComposerView(
          settings: model.settings, providers: providers, running: model.running, handoffFrom: model.handoffFrom,
          assist: assist, thread: model, draftKey: model.app.map { $0.key + model.threadId },
          threadPrompts: model.rows.suffix(40).reversed().filter { $0.user?.author == .user }.map {
            $0.body.trimmingCharacters(in: .whitespacesAndNewlines)
          },
          onSend: { text, images, delivery in await model.send(text, images: images, delivery: delivery) },
          onStop: { Task { await model.interrupt() } },
          onModelSelection: { selection in Task { await model.setModelSelection(selection) } },
          onRuntimeMode: { mode in Task { await model.setRuntimeMode(mode) } },
          onInteractionMode: { mode in Task { await model.setInteractionMode(mode) } },
          threadId: model.threadId, canSubmit: context.connectionIssue == nil && !model.details.movedAway,
          offline: context.connectionIssue.map { (context.environmentLabel, $0) },
          defaultRuntimeMode: model.app.flatMap { app in
            app.threadShell(model.threadId)?["projectId"]?.string.map { app.newThreadDefaults(projectId: $0).runtimeMode }
          })
        .padding(.bottom, Zoom.px(20))
        .padding(onLane(16))
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        TranscriptDocument(
          segments: segments,
          layout: TranscriptDocument.Layout(
            canvas: canvas, verticalPadding: Zoom.px(24), zoom: Zoom.shared.factor,
            bottomInset: composerHeight + Zoom.px(16)),
          reveal: reveal, endSerial: endSerial,
          find: finding
            ? TranscriptDocument.Find(
              query: findQuery.trimmingCharacters(in: .whitespacesAndNewlines), rows: found.rows, active: found.entryId)
            : TranscriptDocument.Find(),
          connection: connection, prompts: prompts, jump: jump(to:), onFollowing: { following = $0 },
          citeSource: context.environmentId.isEmpty ? nil : (context.environmentId, model.threadId),
          onCite: cite, onAsk: askInSideChat,
          openLink: { links.open($0) || BrowserPrefs.open($0, threadId: model.threadId) },
          linkMenu: { href in
            guard let path = DiffLink.path(href, cwd: context.cwd), let turn = model.latestTurn(changing: path) else { return links.menu(href) }
            let diff = TranscriptMenuItem(title: "Open Diff") { showDiff(DiffTarget(scope: .turn(checkpointId: turn.checkpointId), path: turn.path)) }
            return [diff] + links.menu(href)
          }
        ) {
          Task {
            // Everything loaded is already on screen: page in older history.
            if model.timeline.count <= window { await model.loadEarlier() }
            window += ThreadView.page
          }
        }
        .task { await Debug.scriptedScroll() }
        .overlay { if model.isEmpty { emptyThread } }
        .onChange(of: model.rows.isEmpty, initial: true) { openAtLastPrompt() }
        .onChange(of: found.entryId) { _, entry in
          guard let entry, unfold(entry) else { return }
          reveal = TranscriptDocument.Reveal(id: entry, serial: (reveal?.serial ?? 0) + 1)
        }
        .overlay(alignment: .topTrailing) {
          if canvas.detailsOpen, detailsInline { detailsPanel(canvasSize.height - Zoom.px(24)).padding(Zoom.px(12)) }
        }
        .overlay(alignment: .top) {
          if context.connectionIssue == nil, let error = model.error ?? (AppModel.scriptedComposer == "error" ? "The provider stopped: the connection closed before the turn finished." : nil) {
            ThreadErrorBanner(error: error) { model.error = nil }.padding(.top, Zoom.px(12)).padding(onLane(16))
          }
        }
        .modifier(DetailsPopover(isPresented: ThreadPanelVisibility.shared.popoverBinding(detailsKey, inline: detailsInline)) {
          detailsPanel(canvasSize.height - Zoom.px(52))
        })
        .overlay(alignment: .topTrailing) {
          if finding { findBar }
        }
        .overlay(alignment: .top) { TranscriptTopFade() }
        .overlay(alignment: .bottom) {
          VStack(spacing: 0) {
            if awayFromEnd, !finding { ScrollToEndButton(summary: endSummary) { endSerial += 1 }.padding(onLane(0)) }
            composerArea
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
          }
        }
        // Late, so that it doesn't flash while a thread opens.
        .task(id: following) {
          if !following { try? await Task.sleep(for: .milliseconds(150)) }
          if !Task.isCancelled { awayFromEnd = !following }
        }
        // `T3_TERMINAL_INPUT` opens the terminal and types into it, for scripted checks.
        Color.clear.frame(height: 0).task(id: model.rows.count) {
          if shell == nil, Debug.environment["T3_TERMINAL_INPUT"] != nil { shell = terminal() }
        }
      }
      .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
      // The web docks the terminal drawer under the composer, full width.
      if let shell {
        TerminalPanel(model: shell) { self.shell = nil }
      }
    }
    .background(Theme.background)
    .navigationTitle(windowTitle ?? (model.deleted ? "Deleted thread" : model.title))
    .shortcutHandlers(inSidePane ? handlers.filter { ["chat.find", "thread.copyReference"].contains($0.key) } : handlers)
    .workspaceHeader {
      ThreadHeader(thread: model, projectTitle: context.projectTitle, openParent: openThread)
    } trailing: {
      HStack(spacing: Zoom.px(4)) {
        DetailsToggle(key: detailsKey, inline: detailsInline)
        // Over the panel's tabs while it is open beside the chat (RightPanelHost).
        if !(model.panel.shown && model.panel.isBeside) {
          PanelLayoutToggles(panel: model.panel, drawerShown: shell != nil, hasFolder: context.cwd != nil, toggleDrawer: toggleDrawer)
        }
      }
      .padding(.trailing, Theme.borderWidth)
    }
    .modifier(GitFollower(cwd: context.cwd, git: $git) {
      let next = sourceControl()
      let thread = model
      next?.followed = { [weak thread] branch in
        guard let thread, branch != thread.branch else { return }
        Task { _ = await thread.dispatch(ThreadCommands.move(threadId: thread.threadId, branch: branch, worktreePath: thread.worktreePath)) }
      }
      return next
    })
    .modifier(
      RightPanelHost(
        thread: model, context: context, terminal: terminal, drawerShown: shell != nil,
        toggleDrawer: toggleDrawer))
    .onChange(of: model.checkpoints.count) {
      // `T3_OPEN_DIFF=latest` opens the newest checkpoint's diff, for screenshots.
      if Debug.environment["T3_OPEN_DIFF"] == "latest", model.panel.active != .diff,
        let latest = model.checkpoints.max(by: { $0.value.turnCount < $1.value.turnCount })
      {
        showDiff(DiffTarget(scope: .turn(checkpointId: latest.key)))
      }
    }
    .task(id: context.cwd) {
      // `T3_OPEN_DIFF=branch|unstaged` opens those scopes once the thread's folder is known.
      let scopes: [String: DiffScope] = ["branch": .branch, "unstaged": .unstaged]
      if let scope = Debug.environment["T3_OPEN_DIFF"].flatMap({ scopes[$0] }), context.cwd != nil { showDiff(DiffTarget(scope: scope)) }
    }
    .task(id: ObjectIdentifier(model.connection)) { await SessionScopes.shared.load(model.connection) }
    .webDialog(item: $signingIn) { target in
      AgentSignInSheet(target: target, connection: model.connection) { done in
        if done { signedIn.insert(target.server) }
        signingIn = nil
      }
    }
    // ChatOverlayHosts.tsx `RevertConfirmHost`. The server restores files only in an isolated worktree.
    .webAlert(
      "Edit from here?", isPresented: Binding(get: { rewinding != nil }, set: { if !$0 { rewinding = nil } }),
      message: "Rewind chat to before this message. Your prompt and attachments return to the composer. “Revert files too” also undoes your own edits."
    ) {
      WebButton("Revert files too", variant: .destructiveOutline) { rewind(restoreFiles: true) }.disabled(!model.hasWorktree)
      WebButton("Revert and keep changes") { rewind(restoreFiles: false) }.keyboardShortcut(.defaultAction)
    }
  }

  private func rewind(restoreFiles: Bool) {
    guard let row = rewinding else { return }
    rewinding = nil
    Task { await model.rewind(to: row, restoreFiles: restoreFiles) }
  }

  /// ProviderSubagentBar's model, effort and run status.
  private var subagentFooter: some View {
    let settings = model.settings
    let catalog = providers.first { $0.id == settings?.instanceId }?.models.first { $0.id == settings?.model }
    let effort = settings.flatMap { settings in
      settings.descriptors(in: providers).first { ThreadView.effortOptionIds.contains($0.id) }.flatMap { descriptor in
        let value = settings.value(of: descriptor).string
        return descriptor.choices?.first { $0.id == value }?.label
      }
    }
    return SubagentFooterBar(
      driver: providers.first { $0.id == settings?.instanceId }?.driver, model: catalog?.name ?? settings?.model ?? "Subagent", effort: effort, run: model.extras.latestRun,
      openParent: model.parentThreadId.map { parent in { openThread(parent) } }
    )
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(20))
  }

  /// threadExecution.ts `REASONING_EFFORT_OPTION_IDS`.
  static let effortOptionIds: Set<String> = ["reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort"]

  private func toggleDrawer() { shell = shell == nil ? terminal() : nil }

  func showDiff(_ target: DiffTarget) {
    model.panel.diffTarget = target
    model.panel.open(.diff)
  }

  /// ChatView.tsx `useChatShortcuts` commands.
  private var handlers: [String: () -> Bool] {
    // terminal.split / new open the drawer first, as on the web.
    let drawer = { (action: (TerminalModel) -> Void) -> Bool in
      if shell == nil { shell = terminal() }
      guard let shell else { return false }
      action(shell)
      return true
    }
    let scripts = model.app.flatMap { app in model.projectId.map { ProjectScriptStore(app: app, projectId: $0).scripts } } ?? []
    var handlers: [String: () -> Bool] = [
      "chat.find": {
        // A focused file or terminal has its own find bar.
        if FocusedFind.show() { return true }
        finding = true
        findFocused = true
        return true
      },
      "terminal.toggle": {
        shell = shell == nil ? terminal() : nil
        return true
      },
      "terminal.split": { drawer { $0.split(stacked: false) } },
      "terminal.splitVertical": { drawer { $0.split(stacked: true) } },
      "terminal.new": { drawer { $0.newTerminal() } },
      "terminal.close": {
        guard let shell, let id = shell.active else { return false }
        shell.close(id)
        return true
      },
      "terminal.previous": { shell?.cycle(-1) ?? false },
      "terminal.next": { shell?.cycle(1) ?? false },
      "threadPanel.toggle": {
        ThreadPanelVisibility.shared.toggle(detailsKey, inline: detailsInline)
        return true
      },
      // threadReference.ts: the pull request's URL, else the thread ID.
      "thread.copyReference": {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.pullRequestLinks.first?.url ?? model.threadId, forType: .string)
        return true
      },
      "thread.copyLink": {
        guard !context.environmentId.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
          ThreadLink.url(environmentId: context.environmentId, threadId: model.threadId), forType: .string)
        return true
      },
      // OpenInPickerShortcut.ts: the thread's folder in the preferred editor.
      "editor.openFavorite": {
        guard let cwd = context.cwd, let editor = Editors.preferred(context.editors) else { return false }
        Editors.open(cwd, in: editor, on: model.connection)
        return true
      },
    ]
    for script in scripts {
      handlers[script.keyCommand] = {
        run(script: script)
        return true
      }
    }
    return handlers
  }

  private var findBar: some View {
    ThreadFindBar(query: $findQuery, found: found, settled: foundQuery == findQuery, focus: $findFocused) { step in
      Task { found = await model.find(findQuery, index: (found.index + step + found.total) % max(found.total, 1)) }
      findFocused = true
    } close: {
      finding = false
      found = ThreadModel.FindResult()
    }
    .frame(width: max(0, min(ThreadDetailsPanel.width, canvasSize.width - Zoom.px(24))))
    .padding(Zoom.px(12))
    .onAppear { findFocused = true }
    .task(id: findQuery) {
      try? await Task.sleep(for: .milliseconds(250))
      if Task.isCancelled { return }
      let query = findQuery
      let result = await model.find(query, index: 0)
      if !Task.isCancelled { (found, foundQuery) = (result, query) }
    }
  }
}

struct DraftView: View {
  @Bindable var model: AppModel
  let projectId: String
  /// The server the thread starts on, when there are several.
  var serverLabel: String?
  @State private var choosingBranch = false
  @State private var hasShoulderTab = false
  @State private var canvasSize = CGSize.zero
  @State private var git: SourceControlModel?
  @State private var shell: TerminalModel?

  private var canvas: ChatCanvasMetrics {
    ChatCanvasMetrics(
      detailsOpen: ThreadPanelVisibility.shared.inline(detailsKey), height: canvasSize.height,
      maxContentWidth: ThemeStore.shared.chatContentMaxWidth, zoom: Zoom.shared.factor)
  }
  private var detailsInline: Bool { canvas.detailsCardInline(width: canvasSize.width) }
  private var lane: (x: CGFloat, width: CGFloat) { canvas.lane(width: canvasSize.width) }
  private var detailsKey: String { model.key + model.draftThreadId }

  private var project: JSON? { model.project(projectId) }
  private var projectTitle: String { model.isScratch(project) ? "No project" : project?["title"]?.string ?? "project" }
  private var root: String? { model.draftWorktreePath ?? project?["workspaceRoot"]?.string }

  var body: some View {
    // `project(_:)` reads the unobserved shell; `sections` changes with it, so a
    // project added just before this draft opened shows its title once it lands.
    let _ = model.sections
    VStack(spacing: 0) {
      DraftHeroLayout(gap: hasShoulderTab ? 0 : Zoom.px(16)) {
        DraftHero(app: model, projectId: projectId, wide: (NSApp.mainWindow?.frame.width ?? 1400) / Zoom.shared.factor >= 1024)
        VStack(spacing: 0) {
          composer
          DraftToolbar(model: model, serverLabel: serverLabel, choosingBranch: $choosingBranch)
            .padding(.horizontal, Zoom.px(16))
        }
      }
      .onPreferenceChange(ComposerShoulderTab.self) { hasShoulderTab = $0 }
      // The thread view's lane, clear of the details card; the composer overhangs it by 16.
      .frame(width: lane.width + 2 * Zoom.px(16))
      .padding(.leading, max(0, lane.x - Zoom.px(16)))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
      .overlay(alignment: .topTrailing) {
        if canvas.detailsOpen, detailsInline { details(canvasSize.height - Zoom.px(24)).padding(Zoom.px(12)) }
      }
      .modifier(DetailsPopover(isPresented: ThreadPanelVisibility.shared.popoverBinding(detailsKey, inline: detailsInline)) {
        details(canvasSize.height - Zoom.px(52))
      })
      if let shell {
        Divider()
        TerminalPanel(model: shell) { self.shell = nil }
      }
    }
    .background(Theme.background)
    .navigationTitle("New thread")
    .workspaceHeader {
      HStack(spacing: Zoom.px(12)) {
        ProjectCrumb(app: model, projectId: projectId, title: projectTitle)
        CrumbSlash()
        Text("New thread").foregroundStyle(Theme.foreground)
        Spacer(minLength: 0)
      }
      .textStyle(.sm, .medium).lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        Color.clear.contentShape(Rectangle()).webContextMenu {
          WebMenuItem("Project settings", icon: .settings) {
            NotificationCenter.default.post(name: .showSettings, object: SettingsPage.projects)
          }
        }
      }
    } trailing: {
      HStack(spacing: Zoom.px(4)) {
        DetailsToggle(key: detailsKey, inline: detailsInline)
        HeaderToggle(
          icon: .panelBottom, label: "Toggle terminal drawer", on: shell != nil, command: "terminal.toggle",
          unavailable: root == nil ? "Terminal drawer is unavailable" : nil, action: toggleTerminal)
        HeaderToggle(icon: .panelRight, label: "Toggle right panel", on: false, unavailable: "Right panel is unavailable") {}
      }
      .padding(.trailing, Theme.borderWidth)
    }
    .modifier(GitFollower(cwd: root, git: $git) { model.sourceControl(projectId: projectId, threadId: nil, worktreePath: model.draftWorktreePath) })
    .task(id: model.viewConnection.map(ObjectIdentifier.init)) {
      if let connection = model.viewConnection { await SessionScopes.shared.load(connection) }
    }
    .shortcutHandlers([
      "composer.workspace": {
        guard !model.draftBranches.isEmpty else { return false }
        model.chooseDraftWorkspace(worktree: !model.draftUsesWorktree)
        return true
      },
      "composer.branch": {
        guard !model.draftBranches.isEmpty else { return false }
        choosingBranch = true
        return true
      },
      "threadPanel.toggle": {
        ThreadPanelVisibility.shared.toggle(detailsKey, inline: detailsInline)
        return true
      },
      "terminal.toggle": {
        toggleTerminal()
        return true
      },
    ])
  }

  private func toggleTerminal() { shell = shell == nil ? terminal : nil }

  /// The thread keeps the draft's id, so its shells stay with it.
  private var terminal: TerminalModel? { model.terminal(projectId: projectId, threadId: model.draftThreadId, worktreePath: model.draftWorktreePath) }

  private func details(_ maxHeight: CGFloat) -> some View {
    ThreadDetailsPanel(
      app: model, thread: nil, projectId: projectId,
      context: ThreadContext(
        projectTitle: projectTitle, environmentLabel: serverLabel ?? model.label,
        editors: model.config["availableEditors"]?.array?.compactMap(\.string) ?? [], cwd: root),
      git: git, runScript: { script in
        if shell == nil { shell = terminal }
        shell?.run(script)
      }, maxHeight: maxHeight)
  }

  private var composer: some View {
    ComposerView(
      settings: model.draftSettings, providers: model.providers, running: false,
      assist: model.composerAssist(projectId: projectId, cwd: nil), draftKey: "\(model.key)new:\(projectId)",
      onSend: { text, images, _ in await model.launchDraft(text: text, images: images) },
      onSendBackground: { text, images in
        let (settings, worktree) = (model.draftSettings, model.draftUsesWorktree)
        guard await model.launchDraft(text: text, images: images) else { return false }
        model.startDraft(projectId: projectId)
        model.draftSettings = settings
        model.draftUsesWorktree = worktree
        return true
      },
      onStop: {},
      onModelSelection: { model.draftSettings.modelSelection = $0 },
      onRuntimeMode: { model.draftSettings.runtimeMode = $0 },
      onInteractionMode: { model.draftSettings.interactionMode = $0 })
      .id("\(model.key)new:\(projectId)")
  }
}

/// Settings → Archived in the web client: archived threads by project, with
/// the way back out (unarchive) and permanent removal.
struct ArchivedThreadsView: View {
  let model: AppModel
  let close: () -> Void
  @State private var deleting: ThreadRow?
  @State private var query = ""

  private func shown(_ section: ProjectSection) -> [ThreadRow] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty, !section.title.localizedStandardContains(needle) else { return section.active }
    return section.active.filter { $0.title.localizedStandardContains(needle) }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Archived threads").font(.ui(.headline))
        Spacer()
        if model.archived?.isEmpty == false {
          TextField("", text: $query, prompt: Text("Search archived threads")).textFieldStyle(.roundedBorder)
            .frame(width: Zoom.px(200)).accessibilityLabel("Search archived threads")
        }
        Button("Done", action: close).keyboardShortcut(.cancelAction)
      }
      .padding()
      Divider()
      if let sections = model.archived {
        if sections.isEmpty {
          ContentUnavailableView(
            "No archived threads", icon: .archive,
            description: Text("Threads you archive stay here and can be restored at any time."))
        } else if sections.allSatisfy({ shown($0).isEmpty }) {
          ContentUnavailableView(
            "No matching archived threads", icon: .search, description: Text("Try another title or project."))
        } else {
          List {
            ForEach(sections.filter { !shown($0).isEmpty }) { section in
              Section(section.title) {
                ForEach(shown(section)) { thread in
                  HStack {
                    Text(thread.title).lineLimit(1)
                    Spacer()
                    Button("Open") {
                      model.open(threadId: thread.threadId)
                      close()
                    }
                    Button("Unarchive") { Task { await model.perform(.unarchive, threadId: thread.threadId) } }
                    Button(ClientSettings.confirmThreadDelete ? "Delete…" : "Delete", role: .destructive) {
                      if ClientSettings.confirmThreadDelete {
                        deleting = thread
                      } else {
                        Task { await model.perform(.delete, threadId: thread.threadId) }
                      }
                    }
                  }
                  .buttonStyle(.borderless)
                }
              }
            }
          }
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minWidth: Zoom.px(520), minHeight: Zoom.px(420))
    .task { await model.loadArchived() }
    .confirmationDialog(
      "Delete “\(deleting?.title ?? "")”?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button("Delete", role: .destructive) {
        if let thread = deleting { Task { await model.perform(.delete, threadId: thread.threadId) } }
        deleting = nil
      }
    } message: {
      Text("The thread and its history are removed. This cannot be undone.")
    }
  }
}
