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
  @State private var showingPreview = false
  var assist = ComposerAssist()
  @State private var git: SourceControlModel?
  @State private var finding = false
  @State private var findQuery = ""
  @State private var found = ThreadModel.FindResult()
  /// Timeline items rendered from the end. A bottom-anchored LazyVStack
  /// measures every row above the viewport, so long threads open in time
  /// proportional to their length; a window keeps that work constant.
  @State private var window = ThreadView.page
  @State private var reveal: TranscriptDocument.Reveal?
  @State private var positioned = false
  @Environment(\.rpcConnection) private var connection
  @Environment(\.inSidePane) private var inSidePane
  /// The window keeps the main thread's title while this one shows beside it.
  var windowTitle: String? = nil
  @State private var diffTarget: DiffTarget?
  @State private var panelSurface = PanelSurface.browser
  /// Folded turns the reader opened. Closed folds never build their rows.
  @State private var expanded: Set<String> = []
  /// At the latest message; reading back rests the composer, as on the web.
  @State private var following = true
  @State private var composerHeight: CGFloat = 0
  @State private var canvasSize = CGSize.zero
  /// The prompt "Edit from here" is confirming.
  @State private var rewinding: TranscriptRow?
  /// The MCP server being signed in to, and those signed in since the thread opened.
  @State private var signingIn: McpSignInTarget?
  @State private var signedIn: Set<String> = []
  @FocusState private var findFocused: Bool

  static let page = Int(ProcessInfo.processInfo.environment["T3_WINDOW"] ?? "") ?? 60

  private var items: [TimelineItem] {
    let window = model.timeline.suffix(window)
    guard !expanded.isEmpty else { return Array(window) }
    return window.flatMap { item -> [TimelineItem] in
      guard let fold = item.fold, expanded.contains(item.id) else { return [item] }
      return [item] + fold.hidden.map { TimelineItem(id: $0.id, row: $0, fold: nil) }
    }
  }

  /// The transcript's segments, each with a version so the document
  /// re-renders only the ones that changed.
  private var segments: [TranscriptDocument.Segment] {
    var segments: [TranscriptDocument.Segment] = []
    if model.timeline.count > window || model.hasMoreHistory {
      segments.append(.init(id: TranscriptDocument.loaderId, version: 0, body: .widget {
        AnyView(ProgressView().controlSize(.small).frame(maxWidth: .infinity))
      }))
    }
    // MessagesTimeline's list header in a subagent's thread.
    if model.extras.isSubagent, let parent = model.parentThreadId {
      let title = context.threadTitle(parent) ?? "Parent thread"
      segments.append(.init(id: "subagent-of", version: Self.hash(title), body: .widget {
        AnyView(
          SystemDividerRow(icon: .bot, label: "Subagent of", detail: title, actionLabel: "Open parent thread") {
            openThread(parent)
          })
      }))
    }
    let (running, hasWorktree, extras) = (model.running, model.hasWorktree, model.extras)
    let settings = context.config["settings"]
    let cardState = Self.hash(
      settings?["dismissedMcpSignIns"], settings?["disabledAgentMcpServers"], settings?["secretProviders"], signedIn)
    for item in items {
      if let fold = item.fold {
        let open = expanded.contains(item.id)
        segments.append(.init(id: item.id, version: Self.hash(fold.label, open), body: .text { text in
          text.fold(fold.label, expanded: open) {
            if expanded.remove(item.id) == nil { expanded.insert(item.id) }
          }
        }))
      } else if let row = item.row {
        let version = Self.hash(
          row.revision, row.kind, row.title, row.streaming, running, hasWorktree, extras.revertTargets[row.id],
          extras.resumableRunId == row.runId, row.handoff == nil && row.user?.modelSwitch == nil ? 0 : providers.count,
          expanded.contains(row.id), model.isPinned(row, environmentId: context.environmentId),
          row.kind == .card || row.kind == .line ? cardState : 0)
        segments += self.segments(for: row, version: version)
      }
    }
    if model.working {
      segments.append(.init(id: WorkingRow.id, version: Self.hash(model.runStartedAt, startingLabel), body: .widget {
        AnyView(WorkingRow(startedAt: model.runStartedAt, starting: startingLabel))
      }))
    }
    if !model.queue.queued.isEmpty {
      segments.append(.init(id: QueueView.id, version: 0, body: .widget {
        AnyView(QueueView(thread: model, threadTitle: context.threadTitle))
      }))
    }
    return segments
  }

  private var startingLabel: String? {
    model.startup.map { startup in
      TimelineNotice.starting(provider: providers.first { $0.id == startup.instanceId }?.name, phase: startup.phase)
    }
  }

  private static func hash(_ values: AnyHashable?...) -> Int { values.hashValue }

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
  private func jump(toMessage messageId: String) {
    guard let row = model.rows.first(where: { $0.messageId == messageId && $0.kind == .assistant }) else {
      return page(to: messageId)
    }
    if let folded = model.timeline.first(where: { $0.fold?.hidden.contains { $0.id == row.id } == true }) {
      expanded.insert(folded.id)
      guard let position = model.timeline.firstIndex(where: { $0.id == folded.id }) else { return }
      window = max(window, model.timeline.count - position)
      reveal = TranscriptDocument.Reveal(id: row.id, serial: (reveal?.serial ?? 0) + 1, top: Zoom.px(24))
      return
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
    guard let position = model.timeline.firstIndex(where: { $0.id == id }) else { return }
    window = max(window, model.timeline.count - position)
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

  private var emptyThread: some View {
    WebEmpty("No messages yet", icon: .messageSquare, description: "Send a message to start the conversation.", size: .compact)
      .padding(onLane(0)).padding(.bottom, composerHeight).allowsHitTesting(false)
  }

  private var detailsKey: String { (model.app?.key ?? "") + model.threadId }

  @ViewBuilder private func detailsPanel(_ maxHeight: CGFloat) -> some View {
    if let app = model.app {
      ThreadDetailsPanel(
        app: app, thread: model, projectId: model.projectId, context: context, git: git,
        openChanges: { diffTarget = DiffTarget() }, jump: jump(toMessage:), runScript: run(script:), maxHeight: maxHeight)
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
        ThreadNow(thread: model)
        ForEach(model.childRequests) { ChildRequestView(request: $0, parent: model, open: openThread) }
        // The composer itself shows the question.
        ForEach(model.pendingRequests.filter { if case .approval = $0.kind { true } else { false } }) { request in
          if let position = model.timeline.lastIndex(where: { $0.id == request.itemId }) {
            // The card sits on its timeline row; this points there while it is out of view.
            if !following || position < model.timeline.count - 4 { RequestAttentionRow(request: request) { jump(to: request.itemId) } }
          } else {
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
      if finding { findBar }
      VStack(spacing: 0) {
        TranscriptDocument(
          segments: segments,
          layout: TranscriptDocument.Layout(
            canvas: canvas, spacing: Zoom.px(16), verticalPadding: Zoom.px(20), zoom: Zoom.shared.factor,
            bottomInset: composerHeight),
          reveal: reveal,
          find: finding
            ? TranscriptDocument.Find(
              query: findQuery.trimmingCharacters(in: .whitespacesAndNewlines), rows: found.rows, active: found.entryId)
            : TranscriptDocument.Find(),
          connection: connection, prompts: prompts, jump: jump(to:), onFollowing: { following = $0 },
          citeSource: context.environmentId.isEmpty ? nil : (context.environmentId, model.threadId),
          onCite: { citation in NotificationCenter.default.post(name: .composerCite, object: nil, userInfo: ["citation": citation, "threadId": model.threadId]) },
          openLink: { links.open($0) },
          linkMenu: { href in
            guard let path = DiffLink.path(href, cwd: context.cwd), let turn = model.latestTurn(changing: path) else { return links.menu(href) }
            let diff = TranscriptMenuItem(title: "Open Diff") { diffTarget = DiffTarget(scope: .turn(checkpointId: turn.checkpointId), path: turn.path) }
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
          guard let entry else { return }
          let folded = model.timeline.first { $0.fold?.hidden.contains { $0.id == entry } == true }
          if let folded { expanded.insert(folded.id) }
          guard let position = model.timeline.firstIndex(where: { $0.id == (folded?.id ?? entry) }) else { return }
          window = max(window, model.timeline.count - position)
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
        .overlay(alignment: .bottom) {
          composerArea
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
        }
        // `T3_TERMINAL_INPUT` opens the terminal and types into it, for scripted checks.
        Color.clear.frame(height: 0).task(id: model.rows.count) {
          if shell == nil, Debug.environment["T3_TERMINAL_INPUT"] != nil { shell = terminal() }
        }
      }
      .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
      // The web docks the terminal drawer under the composer, full width.
      if let shell {
        Divider()
        TerminalPanel(model: shell) { self.shell = nil }
      }
    }
    .background(Theme.background)
    .navigationTitle(windowTitle ?? (model.deleted ? "Deleted thread" : model.title))
    .modifier(PreviewHost(
      threadId: model.threadId, cwd: context.cwd, editors: context.editors, shown: $showingPreview, surface: $panelSurface))
    .modifier(SideThreadHost(thread: model, context: context, previewShown: $showingPreview))
    .shortcutHandlers(inSidePane ? handlers.filter { ["chat.find", "diff.toggle", "thread.copyReference"].contains($0.key) } : handlers)
    .workspaceHeader {
      ThreadHeader(thread: model, projectTitle: context.projectTitle, openParent: openThread)
    } trailing: {
      HStack(spacing: Zoom.px(4)) {
        DetailsToggle(key: detailsKey, inline: detailsInline)
        HeaderToggle(
          icon: .panelBottom, label: "Toggle terminal drawer", on: shell != nil, command: "terminal.toggle",
          unavailable: context.cwd == nil ? "Terminal drawer is unavailable" : nil
        ) { shell = shell == nil ? terminal() : nil }
        HeaderToggle(icon: .panelRight, label: "Toggle right panel", on: showingPreview, command: "rightPanel.toggle") {
          showingPreview.toggle()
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
    .onChange(of: model.checkpoints.count) {
      // `T3_OPEN_DIFF=latest` opens the newest checkpoint's diff, for screenshots.
      if Debug.environment["T3_OPEN_DIFF"] == "latest", diffTarget == nil,
        let latest = model.checkpoints.max(by: { $0.value.turnCount < $1.value.turnCount })
      {
        diffTarget = DiffTarget(scope: .turn(checkpointId: latest.key))
      }
    }
    .task(id: context.cwd) {
      // `T3_OPEN_DIFF=branch|unstaged` opens those scopes once the thread's folder is known.
      let scopes: [String: DiffScope] = ["branch": .branch, "unstaged": .unstaged]
      if let scope = Debug.environment["T3_OPEN_DIFF"].flatMap({ scopes[$0] }), context.cwd != nil { diffTarget = DiffTarget(scope: scope) }
    }
    .task(id: ObjectIdentifier(model.connection)) { await SessionScopes.shared.load(model.connection) }
    .sheet(item: $signingIn) { target in
      AgentSignInSheet(target: target, connection: model.connection) { done in
        if done { signedIn.insert(target.server) }
        signingIn = nil
      }
    }
    .sheet(item: $diffTarget) { target in
      ThreadDiffView(thread: model, cwd: context.cwd, target: target) { diffTarget = nil }
    }
    // ChatOverlayHosts.tsx `RevertConfirmHost`. File restore needs an isolated
    // worktree, so the web's "Revert files too" is offered only there.
    .alert(
      "Edit from here?", isPresented: Binding(get: { rewinding != nil }, set: { if !$0 { rewinding = nil } }),
      presenting: rewinding
    ) { row in
      Button("Revert and keep changes") { Task { await model.rewind(to: row, restoreFiles: false) } }
        .keyboardShortcut(.defaultAction)
      if model.hasWorktree {
        Button("Revert files too", role: .destructive) { Task { await model.rewind(to: row, restoreFiles: true) } }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(
        model.hasWorktree
          ? "Rewind chat to before this message. Your prompt returns to the composer. “Revert files too” also undoes your own edits."
          : "Rewind chat to before this message. Your prompt returns to the composer. Files stay as they are.")
    }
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

  private func findMark(_ id: String) -> FindMark? {
    guard finding, found.rows.contains(id) else { return nil }
    return FindMark(query: findQuery.trimmingCharacters(in: .whitespacesAndNewlines), active: found.entryId == id)
  }

  private func togglePanel(_ surface: PanelSurface) {
    if showingPreview, panelSurface == surface {
      showingPreview = false
    } else {
      panelSurface = surface
      showingPreview = true
    }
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
      "diff.toggle": {
        if diffTarget != nil {
          diffTarget = nil
        } else {
          guard context.cwd != nil || !model.checkpoints.isEmpty else { return false }
          diffTarget = DiffTarget()
        }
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
    HStack(spacing: Zoom.px(6)) {
      Icon(.search, size: 14).foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Find in thread", text: $findQuery)
        .textFieldStyle(.roundedBorder)
        .focused($findFocused)
        .onAppear { findFocused = true }
        .onSubmit {
          Task { found = await model.find(findQuery, index: found.entryId == nil ? 0 : (found.index + 1) % max(found.total, 1)) }
          findFocused = true
        }
      Text(found.total == 0 ? (findQuery.isEmpty ? "" : "No matches") : "\(found.index + 1) of \(found.total)")
        .font(.ui(.caption)).foregroundStyle(.secondary).monospacedDigit()
      Button { Task { found = await model.find(findQuery, index: (found.index - 1 + found.total) % max(found.total, 1)) } } label: { Icon(.chevronUp, size: 14) }
        .disabled(found.total == 0)
        .accessibilityLabel("Previous match")
      Button { Task { found = await model.find(findQuery, index: (found.index + 1) % max(found.total, 1)) } } label: { Icon(.chevronDown, size: 14) }
        .disabled(found.total == 0)
        .accessibilityLabel("Next match")
      Button("Done") {
        finding = false
        found = ThreadModel.FindResult()
      }
      .keyboardShortcut(.cancelAction)
    }
    .buttonStyle(.borderless)
    .padding(Zoom.px(8))
    .background(.bar)
    .task(id: findQuery) {
      try? await Task.sleep(for: .milliseconds(250))
      if Task.isCancelled { return }
      found = await model.find(findQuery, index: 0)
    }
  }

  /// MessagesTimeline.tsx hover actions: "Edit from here" and copy on a
  /// prompt; copy and fork on a finished reply. The context menu has the same.
  private func messageActions(_ row: TranscriptRow) -> [MessageActionsBar.Action] {
    let copy = MessageActionsBar.Action(label: "Copy message", icon: .copy) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(row.body, forType: .string)
    }
    if row.kind == .user {
      let edit = model.extras.revertTargets[row.id] != nil && !model.running
      return (edit ? [.init(label: "Edit from here", icon: .pencil) { rewinding = row }] : []) + [copy]
    }
    let pinned = model.isPinned(row, environmentId: context.environmentId)
    let pin = MessageActionsBar.Action(label: pinned ? "Unpin response" : "Pin response", icon: pinned ? .pinOff : .pin) {
      model.togglePin(row, environmentId: context.environmentId)
    }
    guard !model.running, !model.extras.isProviderSubagent else { return row.messageId == nil ? [copy] : [copy, pin] }
    return [
      copy, pin,
      .init(label: "Fork from this response", icon: .gitFork) {
        Task { if let id = await model.fork(runId: row.runId, sourceThreadId: row.sourceThreadId) { model.app?.open(threadId: id) } }
      },
    ]
  }

  /// A row as text where it is text, else as a SwiftUI widget.
  private func segments(for row: TranscriptRow, version: Int) -> [TranscriptDocument.Segment] {
    let mark = findMark(row.id)
    func widget(_ view: @escaping () -> some View) -> TranscriptDocument.Segment {
      .init(id: row.id, version: Self.hash(version, mark), body: .widget {
        AnyView(view().findTint(mark).environment(\.findMark, mark))
      })
    }
    if let checkpointId = row.checkpointId {
      let open = { diffTarget = DiffTarget(scope: .turn(checkpointId: checkpointId)) }
      return [.init(
        id: row.id, version: version, body: .text { $0.notice(title: row.title, body: row.body, open: open) },
        menu: [TranscriptMenuItem(title: "Show Changes", run: open)])]
    }
    if let request = row.request {
      if case .input = request.kind { return [] }
      return [widget { RequestCard(request: request, thread: model) }]
    }
    if row.kind == .card { return [widget { requestCard(row) }] }
    if let line = row.line {
      if let target = McpSignInTarget(row.item, threadId: model.threadId) {
        return [widget { mcpRow(line, target) }]
      }
      return [self.line(line, row: row, version: version)]
    }
    switch row.kind {
    case .divider:
      return [widget { dividerRow(row) }]
    case .user:
      let actions = messageActions(row)
      var segments: [TranscriptDocument.Segment] = []
      if row.user?.freshContext == true {
        segments.append(.init(id: row.id + "#session", version: 0, body: .widget {
          AnyView(SystemDividerRow(icon: .eraser, label: "New session"))
        }))
      }
      if let line = row.foreignLine(threadTitle: context.threadTitle) {
        return segments + attachments(row) + [self.line(line, row: row, version: version, actions: actions)]
      }
      segments += attachments(row)
      segments.append(.init(id: row.id, version: version, body: .text { text in
        guard let user = row.user else { return }
        if let sender = user.author.label(threadTitle: context.threadTitle) { text.caption(sender) }
        if !user.text.isEmpty || !user.quotes.isEmpty { text.userBubble(user) { jump(toMessage: $0.messageId) } }
        if let note = row.deliveryNote { text.caption(note) }
        if let change = user.modelSwitch.map({ ModelSwitchNote.text($0, providers: providers) }), !change.isEmpty {
          text.caption(change)
        }
      }, actions: actions, trailingActions: true))
      return segments
    case _ where row.hasOutput:
      return [widget { CommandRowView(row: row, thread: model) }]
    case .subagent:
      return [widget { SubagentRowView(row: row, open: openThread) }]
    case .page:
      guard let page = row.page else { break }
      return [widget { HtmlPageView(page: page) }]
    case .plan:
      guard let planId = row.planId else { break }
      return [widget {
        PlanRowView(row: row) {
          Task { await model.implementPlan(planId: planId, markdown: row.body) }
        } inNewThread: {
          Task { if let id = await model.implementPlanInNewThread(planId: planId, markdown: row.body) { model.app?.open(threadId: id) } }
        }
      }]
    default:
      break
    }
    let actions = row.kind == .assistant && row.completed && !row.streaming ? messageActions(row) : []
    return [.init(id: row.id, version: version, body: .text { text in
      switch row.kind {
      case .assistant:
        text.markdown(row.body)
      case .reasoning:
        // Live, one line of the newest text like the web's work entry.
        let flat = row.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let shown = row.body.isEmpty ? "Thinking…" : row.streaming ? "…" + String(flat.suffix(120)) : String(flat.prefix(400))
        text.append(
          shown, font: NSFontManager.shared.convert(text.style.font(13), toHaveTrait: .italicFontMask), color: text.muted,
          text.paragraph())
      case .todo:
        text.card(title: row.title, body: row.body)
      default:
        text.notice(title: row.title, body: row.body)
      }
    }, actions: actions, citeMessageId: row.kind == .assistant && !row.streaming ? row.messageId : nil)]
  }

  /// One line of status; one with more to say opens on click.
  private func line(
    _ line: TranscriptLine, row: TranscriptRow, version: Int, actions: [MessageActionsBar.Action] = []
  ) -> TranscriptDocument.Segment {
    let open = expanded.contains(row.id)
    let toggle: (() -> Void)? = line.more.isEmpty ? nil : {
      if expanded.remove(row.id) == nil { expanded.insert(row.id) }
    }
    return .init(id: row.id, version: version, body: .text { text in
      text.line(line, open: line.threadId.map { thread in { openThread(thread) } }, expanded: open, toggle: toggle)
    }, actions: open ? actions : [])
  }

  private func attachments(_ row: TranscriptRow) -> [TranscriptDocument.Segment] {
    guard !row.attachments.isEmpty else { return [] }
    return [.init(id: row.id + "#attachments", version: Self.hash(row.attachments.map(\.id)), body: .widget {
      AnyView(SentAttachments(attachments: row.attachments, asCards: row.body.isEmpty))
    })]
  }

  private func mcpRow(_ line: TranscriptLine, _ target: McpSignInTarget) -> some View {
    McpSignInRow(
      line: line, target: target, settings: context.config["settings"] ?? .null, signedIn: signedIn.contains(target.server)
    ) { signingIn = target }
  }

  @ViewBuilder private func requestCard(_ row: TranscriptRow) -> some View {
    let thread = row.sourceThreadId ?? model.threadId
    switch row.item["type"]?.string {
    case "secret_request":
      SecretRequestCard(
        threadId: thread, itemId: row.id, request: SecretRequest(row.item), sources: AnswerSecretSource.configured(context.config))
    case "feedback_request":
      FeedbackRequestCard(threadId: thread, itemId: row.id, item: row.item)
    case "link_request", "handoff_request":
      MachineRequestCard(threadId: thread, itemId: row.id, item: row.item)
    default:
      if let line = row.line, let target = McpSignInTarget(row.item, threadId: model.threadId) { mcpRow(line, target) }
    }
  }

  @ViewBuilder private func dividerRow(_ row: TranscriptRow) -> some View {
    if row.isInterruption, row.runId != nil, row.runId == model.extras.resumableRunId, !model.running {
      SystemDividerRow(
        icon: .x, label: row.title, detail: row.body, danger: true, actionLabel: "Resume thread",
        actionText: "Resume"
      ) { Task { await model.resume() } }
    } else if let handoff = row.handoff {
      SystemDividerRow(
        icon: .arrowRightLeft, label: row.title, danger: row.danger,
        accessory: AnyView(
          HStack(spacing: Zoom.px(6)) {
            ForEach(Array(handoff.from.enumerated()), id: \.offset) { index, selection in
              HStack(spacing: 0) {
                HandoffEndpoint(selection: selection, providers: providers)
                if index < handoff.from.count - 1 { Text(",") }
              }
            }
            if !handoff.from.isEmpty { Icon(.arrowRight, size: 12) }
            HandoffEndpoint(selection: handoff.to, providers: providers)
          }
          .opacity(0.7)))
    } else if let linked = row.linkedThreadId {
      SystemDividerRow(
        icon: .gitFork, label: row.title, detail: row.body, danger: row.danger,
        actionLabel: row.title == "Forked from conversation" ? "Open source conversation" : "Open fork"
      ) { openThread(linked) }
    } else {
      SystemDividerRow(icon: row.isInterruption ? .x : .minus, label: row.title, detail: row.body, danger: row.danger)
    }
  }
}

/// TurnFoldTimelineRow: "Worked for 28s ›" over a hairline.
struct TurnFoldRow: View {
  let label: String
  let expanded: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack {
      Button(action: toggle) {
        HStack(spacing: Zoom.px(4)) {
          Text(label).monospacedDigit()
          Icon(expanded ? .chevronDown : .chevronRight, size: 12)
        }
        .font(.scaled(14))
        .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(4))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      Spacer()
    }
    .padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(8))
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
  }
}

/// The header's ghost toggles (PanelLayoutControls): a filled square when on.
struct PanelToggle: View {
  let icon: Lucide
  let on: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Icon(icon, size: 16)
        .foregroundStyle(on ? Theme.foreground : Theme.mutedForeground)
        .frame(width: Zoom.px(28), height: Zoom.px(28))
        .background(on || hovering ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(6)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(on ? .isSelected : [])
    .onHover { hovering = $0 }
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

/// A command row that expands to its streamed output.
struct CommandRowView: View {
  let row: TranscriptRow
  let thread: ThreadModel
  @State private var expanded = false
  @State private var output = ""
  @State private var running = false
  @State private var failed: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Button {
        expanded.toggle()
      } label: {
        HStack(spacing: Zoom.px(4)) {
          Icon(expanded ? .chevronDown : .chevronRight, size: 12)
          Text(row.title).font(Theme.Text.mono).lineLimit(expanded ? nil : 2)
        }
        .foregroundStyle(Theme.mutedForeground)
      }
      .buttonStyle(.plain)
      if expanded {
        ScrollView {
          Text(output.isEmpty ? (running ? "Waiting for output…" : "No output") : output)
            .font(.scaled(11, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .selectableInTranscript()
            .padding(Zoom.px(8))
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: Zoom.px(260))
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
        if let failed { Text(failed).font(.ui(.caption)).foregroundStyle(.red) }
      }
    }
    .task(id: expanded) {
      guard expanded else { return }
      running = true
      do {
        for try await update in thread.commandOutput(itemId: row.id) {
          output = update.text
          running = update.running
        }
      } catch {
        failed = "\(error)"
      }
      running = false
    }
  }
}

struct SubagentRowView: View {
  let row: TranscriptRow
  let open: (String) -> Void
  @State private var expanded = false

  var body: some View {
    if row.members.count > 1 { group } else { agentRow(row) }
  }

  private func agentRow(_ row: TranscriptRow) -> some View {
    let status = row.agent?.status ?? ""
    return HStack(alignment: .top, spacing: Zoom.px(8)) {
      Icon(.bot, size: 14).foregroundStyle(.purple)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
          Text(row.title).font(.ui(.callout)).lineLimit(3)
          if !row.body.isEmpty, status != "completed" {
            Text(Self.label(status)).font(.scaled(11)).foregroundStyle(status == "failed" ? Theme.error : Theme.mutedForeground)
          }
        }
        Text(row.body.isEmpty ? Self.label(status) : row.body).font(.ui(.caption))
          .foregroundStyle(status == "failed" ? Theme.error : Theme.mutedForeground).lineLimit(4)
      }
      Spacer()
      SubagentElapsed(status: status, startedAt: row.agent?.startedAt, completedAt: row.agent?.completedAt)
      if let child = row.childThreadId {
        Button("Open") { open(child) }.buttonStyle(.borderless)
      }
    }
    .padding(Zoom.px(8))
    .background(.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: Zoom.px(6)))
  }

  /// MessagesTimeline.tsx `V2SubagentGroup`: "2 subagents", their statuses
  /// and the group's elapsed time, opening to each agent's row.
  private var group: some View {
    let agents = row.members.compactMap(\.agent)
    let active = agents.contains { TranscriptRow.Agent.live($0.status) }
    let failed = agents.contains { $0.status == "failed" }
    let label = "\(row.members.count) subagents"
    let summary = Self.summary(agents.map(\.status))
    // `subagentGroupTiming`: earliest start to latest end, ending only once every agent has.
    let start = agents.compactMap(\.startedAt).min()
    let end = agents.allSatisfy { $0.completedAt != nil } ? agents.compactMap(\.completedAt).max() : nil
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Button { expanded.toggle() } label: {
        HStack(spacing: Zoom.px(12)) {
          Icon(.bot, size: 14).foregroundStyle(.purple)
          VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.scaled(12, weight: .semibold))
            Text(summary).font(.scaled(11)).lineLimit(1)
              .foregroundStyle(active ? Theme.info : failed ? Theme.error : Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          SubagentElapsed(status: active ? "running" : "completed", startedAt: start, completedAt: active ? nil : end)
          Icon(expanded ? .chevronUp : .chevronDown, size: 14).foregroundStyle(Theme.mutedForeground)
        }
        .padding(.vertical, Zoom.px(8))
        .foregroundStyle(Theme.foreground)
        .opacity(expanded || active ? 1 : 0.55)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(label)
      .accessibilityValue(summary)
      if expanded {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          ForEach(row.members) { agentRow($0) }
        }
      }
    }
  }

  /// V2LifecycleRow.tsx `STATUS_VISUALS` labels.
  static func label(_ status: String) -> String {
    switch status {
    case "pending": "Queued"
    case "running": "Running"
    case "waiting": "Waiting"
    case "idle": "Idle · resumable"
    case "completed": "Completed"
    case "failed": "Failed"
    case "cancelled", "interrupted": "Stopped"
    default: status.capitalized
    }
  }

  /// subagentDisplay.ts `summarizeSubagentStatuses`: "2 working · 1 done".
  static func summary(_ statuses: [String]) -> String {
    var counts = (working: 0, done: 0, failed: 0, stopped: 0, idle: 0)
    for status in statuses {
      switch status {
      case "pending", "running", "waiting": counts.working += 1
      case "completed": counts.done += 1
      case "failed": counts.failed += 1
      case "idle": counts.idle += 1
      default: counts.stopped += 1
      }
    }
    return [
      (counts.working, "working"), (counts.done, "done"), (counts.failed, "failed"), (counts.stopped, "stopped"),
      (counts.idle, "idle"),
    ]
    .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
  }
}

/// AgentElapsed.tsx: a live agent's time so far, ticking once a second; a
/// settled one's total; nothing before it starts.
struct SubagentElapsed: View {
  let status: String
  let startedAt: Double?
  let completedAt: Double?

  var body: some View {
    Group {
      if let startedAt, TranscriptRow.Agent.live(status) {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(Self.format(context.date.timeIntervalSince1970 * 1000 - startedAt))
        }
      } else if let startedAt, let completedAt {
        Text(Self.format(completedAt - startedAt))
      }
    }
    .font(.scaled(12)).monospacedDigit().foregroundStyle(Theme.mutedForeground)
  }

  /// AgentElapsed.tsx `formatElapsedSeconds`.
  static func format(_ ms: Double) -> String {
    let seconds = max(0, Int(ms / 1000))
    let (minutes, hours) = (seconds / 60, seconds / 3600)
    if minutes == 0 { return "\(seconds)s" }
    if hours == 0 { return "\(minutes)m \(String(format: "%02d", seconds % 60))s" }
    return "\(hours)h \(String(format: "%02d", minutes % 60))m"
  }
}

struct PlanRowView: View {
  let row: TranscriptRow
  let implement: () -> Void
  let inNewThread: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Label("Proposed plan", icon: .listTodo).font(.ui(.subheadline).bold())
      MarkdownView(text: row.body)
      if !row.streaming {
        HStack {
          Button("Implement", action: implement).buttonStyle(.borderedProminent)
          Button("Implement in new thread", action: inNewThread)
        }
        .controlSize(.small)
      }
    }
    .padding(Zoom.px(10))
    .background(.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: Zoom.px(8)))
  }
}
