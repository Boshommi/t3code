import AppKit
import SwiftUI
import T3Core
import T3Net

/// Opens files named in the chat in the viewer of the window that was clicked.
@MainActor enum FileLinks {
  /// False for a link that is not a file, which the system opens.
  static func open(_ url: URL) -> Bool {
    guard FileReference(href: url.relativeString, cwd: "/") != nil else { return false }
    NotificationCenter.default.post(name: .openFile, object: nil, userInfo: ["href": url.relativeString])
    return true
  }

  static func open(_ attachment: AttachmentRef) {
    let source = FileSource.attachment(id: attachment.id, name: attachment.name, mimeType: attachment.mimeType)
    NotificationCenter.default.post(name: .openFile, object: nil, userInfo: ["file": FileTarget(source: source)])
  }
}

/// The terminal and right panel switches of a thread's header.
struct PanelLayoutToggles: View {
  let panel: RightPanelModel
  let drawerShown: Bool
  let hasFolder: Bool
  let toggleDrawer: () -> Void

  var body: some View {
    HeaderToggle(
      icon: .panelBottom, label: "Toggle terminal drawer", on: drawerShown, command: "terminal.toggle",
      unavailable: hasFolder ? nil : "Terminal drawer is unavailable", action: toggleDrawer)
    HeaderToggle(icon: .panelRight, label: "Toggle right panel", on: panel.shown, command: "rightPanel.toggle") { panel.toggle() }
  }
}

/// A thread's right panel: one row of tabs for its browser, terminals, files, diff and side threads
/// (rightPanelStore.ts, RightPanelTabs.tsx). It keeps the browser subscription alive while the
/// thread is open, so agent-opened tabs show it.
struct RightPanelHost: ViewModifier {
  let thread: ThreadModel
  let context: ThreadContext
  let terminal: () -> TerminalModel?
  let drawerShown: Bool
  let toggleDrawer: () -> Void
  @Environment(\.rpcConnection) private var connection
  @Environment(\.serverCapabilities) private var capabilities
  @Environment(\.inSidePane) private var inSidePane
  @State private var preview: PreviewModel?
  @State private var files: FilesModel?
  @State private var terminals: TerminalModel?
  @State private var anchor = WindowAnchor()
  @State private var finder: FileFinder.Mode?
  @State private var movingThread = false
  @State private var adding = false
  /// CSS px; the zoom applies on top.
  @AppStorage("rightPanelWidth") private var storedWidth: Double = 540
  @State private var liveWidth: Double?
  @State private var dragStart: Double?
  @State private var overEdge = false
  @State private var total: CGFloat = 0
  private let profiles = BrowserProfileStore.shared

  static let minWidth: Double = 360
  /// Under this window width the panel lies over the chat (`RIGHT_PANEL_INLINE_LAYOUT_MEDIA_QUERY`).
  static let inlineFrom: CGFloat = 980

  private var panel: RightPanelModel { thread.panel }
  private var windowWidth: CGFloat { anchor.window?.frame.width ?? 1400 }
  private var overlays: Bool { total > 0 && windowWidth <= Zoom.px(Self.inlineFrom) }

  private var width: CGFloat {
    if overlays { return min(total, max(Zoom.px(320), min(windowWidth * 0.42, Zoom.px(448)))) }
    let limit = max(Zoom.px(Self.minWidth), min(windowWidth * 0.7, total - Zoom.px(Self.minWidth)))
    return min(max(Zoom.px(Self.minWidth), Zoom.px(liveWidth ?? storedWidth)), limit)
  }

  func body(content: Content) -> some View {
    if inSidePane { content } else { host(content) }
  }

  private func host(_ content: Content) -> some View {
    let shown = panel.shown
    // The panel lies over room kept for it, so maximizing it leaves the chat's layout alone.
    return HStack(spacing: 0) {
      content.background(anchor).accessibilityHidden(panel.maximized && shown)
      if shown, !overlays { Color.clear.frame(width: width) }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { total = $0 }
    .onChange(of: overlays, initial: true) { panel.isBeside = !overlays }
    .overlay(alignment: .bottomTrailing) {
      if shown {
        surfaces
          .frame(width: panel.maximized ? max(total, 1) : width)
          .background(Theme.background)
          .clipped()
          .shortcutAnchor("rightPanel")
          .overlay(alignment: .leading) { if !panel.maximized { edge } }
          .padding(.top, overlays && !panel.maximized ? TitleBar.height : 0)
      }
    }
    .overlay(alignment: .topTrailing) { controls }
    .webDialog(item: $finder, width: 576) { mode in
      if let files {
        FileFinder(files: files, mode: mode, open: { files.open($0) }, close: { finder = nil })
          // The palette's place: a quarter of the way down.
          .offset(y: Zoom.px(210) - (anchor.window?.frame.height ?? 0) / 4)
      }
    }
    .onChange(of: ThreadOrganiser.shared.handingOff == thread.threadId && thread.canHandOff, initial: true) { _, asked in
      guard asked else { return }
      ThreadOrganiser.shared.handingOff = nil
      movingThread = true
    }
    .webDialog(isPresented: Binding(get: { NewBrowserProfile.shared.model != nil && NewBrowserProfile.shared.model === preview }, set: { if !$0 { NewBrowserProfile.shared.model = nil } }), width: 384) {
      if let preview { NewBrowserProfileDialog(model: preview) { NewBrowserProfile.shared.model = nil } }
    }
    .webDialog(isPresented: $movingThread) { HandoffDialog(thread: thread) }
    .shortcutHandlers(handlers)
    .onChange(of: context.cwd) {
      files = nil
      terminals = nil
    }
    .onReceive(NotificationCenter.default.publisher(for: .openFile)) { note in receive(note) }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection else { return }
      let model = PreviewModel(connection: connection, threadId: thread.threadId, capabilities: capabilities)
      preview = model
      if files?.connection !== connection { files = nil }
      terminals = nil
      openForDebug(model)
      await model.run()
    }
    .task(id: terminals.map(ObjectIdentifier.init)) { await terminals?.run() }
    .onChange(of: preview?.tabs.compactMap { $0["tabId"]?.string }, initial: true) { _, ids in sync(ids) }
    .onChange(of: preview?.revealCount) { _, count in
      if (count ?? 0) > 0, let id = preview?.selected { panel.open(.browser(id)) }
    }
    .onChange(of: preview?.selected) { _, id in
      if let id, panel.active.map({ if case .browser = $0 { true } else { false } }) == true { panel.open(.browser(id)) }
    }
    .onChange(of: terminals?.groups.map(\.id)) { _, ids in
      guard let ids else { return }
      panel.remove(Set(panel.tabs.filter { if case .terminal(let id) = $0 { !ids.contains(id) } else { false } }))
    }
    .onChange(of: panel.active, initial: true) { _, tab in prepare(tab) }
    .onChange(of: thread.app?.phase, initial: true) { dropDeletedThreads() }
    // Terminal links (⌘-click) and the details card's servers open here.
    .onReceive(NotificationCenter.default.publisher(for: .openInPreview)) { note in
      guard note.userInfo?["threadId"] as? String == thread.threadId, let url = note.userInfo?["url"] as? String else { return }
      browse(url)
    }
  }

  // MARK: Layout

  /// PanelLayoutControls.tsx: over the tabs at the window's corner, where the header has them while the panel is closed.
  @ViewBuilder private var controls: some View {
    if panel.shown, !overlays {
      HStack(spacing: Zoom.px(4)) {
        HeaderToggle(
          icon: panel.maximized ? .minimize2 : .maximize2, label: panel.maximized ? "Restore panel size" : "Maximize panel",
          on: panel.maximized, command: "rightPanel.toggleMaximized"
        ) { panel.maximized.toggle() }
        PanelLayoutToggles(panel: panel, drawerShown: drawerShown, hasFolder: context.cwd != nil, toggleDrawer: toggleDrawer)
      }
      .padding(.trailing, Zoom.px(13))
      .frame(height: TitleBar.height)
    }
  }

  private var edge: some View {
    ZStack(alignment: .leading) {
      Rectangle().fill(Theme.border).frame(width: Theme.borderWidth)
      if !overlays {
        Rectangle().fill(overEdge || dragStart != nil ? Theme.border : .clear).frame(width: Zoom.px(1))
        Color.clear.frame(width: Zoom.px(8)).contentShape(.rect)
          .onHover { overEdge = $0 }
          .pointerStyle(.columnResize)
          .gesture(
            DragGesture(coordinateSpace: .global).onChanged { drag in
              let start = dragStart ?? width / Zoom.shared.factor
              dragStart = start
              liveWidth = start - drag.translation.width / Zoom.shared.factor
            }.onEnded { _ in
              if liveWidth != nil { storedWidth = width / Zoom.shared.factor }
              liveWidth = nil
              dragStart = nil
            })
          .accessibilityHidden(true)
      }
    }
  }

  private var surfaces: some View {
    VStack(spacing: 0) {
      PanelTabStrip(
        panel: panel, actions: actions, profiles: BrowserProfiles.builtIn + profiles.user, face: face, close: close,
        openProfile: { browse("", profile: $0) }, menu: menu, adding: $adding)
      Group {
        if let tab = panel.active { surface(tab) } else {
          PanelStart(actions: actions, profiles: BrowserProfiles.builtIn + profiles.user) { browse("", profile: $0) }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .padding(.leading, panel.maximized ? 0 : Theme.borderWidth)
  }

  @ViewBuilder private func surface(_ tab: PanelTab) -> some View {
    switch tab {
    case .browser(let id):
      Group { if let preview { PreviewPanel(model: preview, tabId: id) } }.shortcutAnchor("preview")
    case .terminal(let id):
      if let terminals { TerminalSurface(model: terminals, groupId: id, newTerminal: addTerminal) }
    case .files:
      if let files { FileBrowser(files: files) }
    case .file(let source):
      if let files {
        FileSurface(files: files, document: files.document(source)) { browse($0.absoluteString) }.id(source)
      }
    case .diff:
      ThreadDiffView(
        thread: thread, cwd: context.cwd, target: panel.diffTarget, openFile: { files?.open(FileTarget(source: .workspace($0), lines: $1)) }
      )
      .id(panel.diffTarget.id)
    case .subagents:
      if let app = thread.app { SubagentsPanel(thread: thread, app: app).shortcutAnchor("sideThread") }
    case .thread(let id):
      if let app = thread.app {
        SideThreadPane(
          parent: thread, app: app, threadId: id, fromAgents: panel.fromAgents.contains(id), context: context,
          close: { close([tab]) }
        )
        .id(id).shortcutAnchor("sideThread")
      }
    case .pullRequest(let ref):
      PullRequestDetailView(ref: ref, connection: thread.connection, environment: thread.capabilities, app: thread.app).id(ref)
    }
  }

  // MARK: Tabs

  private func face(_ tab: PanelTab) -> PanelTabFace {
    switch tab {
    case .browser(let id):
      let record = preview?.tabs.first { $0["tabId"]?.string == id } ?? [:]
      return PanelTabFace(title: PreviewPanel.label(record), icon: .lucide(.globe2), tooltip: record["navStatus"]?["url"]?.string)
    case .terminal(let id):
      let group = terminals?.groups.first { $0.id == id }
      let title = group.flatMap { terminals?.label($0.active(terminals?.active)) } ?? "Terminal"
      return PanelTabFace(title: title, icon: .lucide(.terminalSquare))
    case .files: return PanelTabFace(title: "Files", icon: .lucide(.files))
    case .file(let source):
      return PanelTabFace(title: source.name, icon: .file(source.name), italic: panel.preview == tab, tooltip: source.path)
    case .diff: return PanelTabFace(title: "Diff", icon: .lucide(.fileDiff))
    case .subagents:
      let rows = thread.overview.rows
      let dot: PanelTabFace.Dot? =
        rows.contains { $0.request != nil } ? .attention : rows.contains { ["running", "pending"].contains($0.status) } ? .running : nil
      return PanelTabFace(title: "Subagents", icon: .lucide(.bot), dot: dot)
    case .thread(let id):
      let shell = thread.app?.threadShell(id)
      let sideChat = shell?["lineage"]?["sideChat"]?.bool == true
      let title = shell?["title"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      return PanelTabFace(
        title: sideChat ? title ?? "Side chat" : SubagentOverview.displayTitle(title) ?? "Subagent",
        icon: .lucide(sideChat || shell == nil ? .messagesSquare : .bot),
        dot: ["running", "starting"].contains(shell?["session"]?["status"]?.string) ? .running : nil)
    case .pullRequest(let ref): return PanelTabFace(title: "#\(ref.number)", icon: .lucide(.gitPullRequestArrow))
    }
  }

  private func menu(_ tab: PanelTab) -> [WebMenuEntry] {
    var entries: [WebMenuEntry] = []
    func add(_ title: String, _ run: @escaping @MainActor () -> Void) { entries += WebMenuItem(title, action: run).entries }
    switch tab {
    case .thread(let id): add("Open in main view") { thread.app?.open(threadId: id) }
    case .file(let source):
      if panel.preview == tab { add("Keep open") { panel.keep(tab) } }
      if let path = source.path, let files {
        add("Copy path") { files.copy(files.absolute(path)) }
        entries += WebMenuDivider().entries + FileActions.entries(files, source)
        entries += WebMenuDivider().entries
      }
    case .browser(let id):
      if let preview, let record = preview.tabs.first(where: { $0["tabId"]?.string == id }) {
        if let url = record["navStatus"]?["url"]?.string {
          add("Reload") { Task { await preview.reload(record) } }
          add("Copy address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
          }
        }
        add("Duplicate") { Task { await preview.duplicate(record) } }
      }
    default: break
    }
    return entries
  }

  private func close(_ closing: Set<PanelTab>) {
    let groups = closing.compactMap { if case .terminal(let id) = $0 { id } else { nil } }
    if ClientSettings.confirmTerminalClose, !groups.isEmpty, let terminals {
      let name = groups.count == 1 ? terminals.groups.first { $0.id == groups[0] }.map { terminals.label($0.active(terminals.active)) } : nil
      Task {
        let question = name.map { "Close terminal “\($0)”?" } ?? "Close \(groups.count) terminals?"
        if await WebConfirm.ask(question + "\nThis stops the running process and clears its history.", variant: .destructive) { end(closing) }
      }
    } else {
      end(closing)
    }
  }

  private func end(_ closing: Set<PanelTab>) {
    for tab in closing {
      switch tab {
      case .browser(let id): Task { await preview?.close(id) }
      case .terminal(let id): terminals?.endGroup(id)
      case .file(let source): files?.close(source)
      case .thread(let id): thread.discardUnusedSideChat(id)
      default: break
      }
    }
    panel.remove(closing)
  }

  /// Follows the server's list of browser tabs, which agents and other clients change too.
  private func sync(_ ids: [String]?) {
    guard let ids, preview?.isListed == true else { return }
    panel.remove(Set(panel.tabs.filter { if case .browser(let id) = $0 { !ids.contains(id) } else { false } }))
    for id in ids { panel.add(.browser(id)) }
  }

  /// A thread deleted since leaves nothing to restore.
  private func dropDeletedThreads() {
    guard let app = thread.app, app.phase == .live else { return }
    panel.remove(Set(panel.tabs.filter { if case .thread(let id) = $0 { app.threadShell(id) == nil } else { false } }))
  }

  /// The models a surface needs, made on first use: a thread whose files stay closed asks the server nothing.
  private func prepare(_ tab: PanelTab?) {
    switch tab {
    case .browser(let id): preview?.selected = id
    case .terminal(let id):
      terminalModel()?.activateGroup(id)
    case .files, .file, .diff: _ = filesModel()
    default: break
    }
  }

  @discardableResult private func filesModel() -> FilesModel? {
    if let files { return files }
    guard let connection else { return nil }
    let model = FilesModel(
      connection: connection, threadId: thread.threadId, cwd: context.cwd ?? "", editors: context.editors, panel: panel)
    files = model
    return model
  }

  @discardableResult private func terminalModel() -> TerminalModel? {
    if let terminals { return terminals }
    let model = terminal()
    model?.place = .panel
    model?.restore()
    terminals = model
    return model
  }

  // MARK: Opening

  private var actions: [PanelAction] {
    let review = thread.pullRequestLinks.first.flatMap { link -> PullRequestRef? in
      guard let key = ThreadCommands.pullRequestKey(link.url), let projectId = thread.projectId else { return nil }
      return PullRequestRef(projectId: projectId, host: key.host, repository: key.repository, number: key.number)
    }
    return [
      PanelAction(title: "Browser", icon: .globe2, key: "B") { browse("") },
      PanelAction(
        title: "Terminal", icon: .terminalSquare, key: "T",
        problem: context.cwd == nil ? "Terminal surfaces are only available from a project thread." : nil, run: addTerminal),
      PanelAction(
        title: "Files", icon: .files, key: "F",
        problem: context.cwd == nil ? "Files are only available when a project is open." : nil, run: openFiles),
      PanelAction(
        title: "Diff", icon: .fileDiff, key: "D",
        problem: canDiff ? nil : "Diff is only available for server threads in Git repositories.") { panel.open(.diff) },
      PanelAction(
        title: "Pull request", icon: .gitPullRequestArrow, key: "P",
        problem: review == nil ? "This thread's branch has no pull request yet." : nil
      ) { if let review { panel.open(.pullRequest(review)) } },
      PanelAction(
        title: "Linked items", icon: .link2, key: "L",
        problem: thread.pullRequestLinks.isEmpty && thread.issueLinks.isEmpty ? "This thread has no linked items." : nil
      ) { UserDefaults.standard.set(true, forKey: "threadDetailsShown") },
      PanelAction(title: "Device", icon: .smartphone, key: "M", problem: "Devices are not available in this app yet.") {},
      PanelAction(
        title: "Subagents", icon: .bot, key: "A",
        problem: thread.details.hasSubagents || !thread.overview.rows.isEmpty ? nil : "This thread has no subagents yet."
      ) { panel.open(.subagents) },
      PanelAction(
        title: "Side chat", icon: .messagesSquare, key: "S",
        problem: thread.canSideChat ? nil : "Side chats start after the first message."
      ) { Task { await thread.openSideChat() } },
    ]
  }

  private var canDiff: Bool { context.cwd != nil || !thread.checkpoints.isEmpty }

  private func browse(_ url: String, profile: String? = nil, runtime: String? = nil) {
    guard let preview else { return }
    let chosen = profile ?? (url.isEmpty ? BrowserProfiles.defaultId : "default")
    Task {
      await preview.open(url, profileId: chosen == "default" ? nil : chosen, runtime: runtime)
      if let id = preview.selected { panel.open(.browser(id)) }
    }
  }

  private func addTerminal() {
    guard let model = terminalModel() else { return }
    model.add { id in panel.open(.terminal(id)) }
  }

  private func openFiles() {
    guard filesModel() != nil else { return }
    // One file explorer at a time: the open file's own tree is it.
    if let file = panel.tabs.last(where: { if case .file = $0 { true } else { false } }) {
      UserDefaults.standard.set(true, forKey: "fileExplorerOpen")
      panel.activate(file)
    } else {
      panel.open(.files)
    }
  }

  private func find(_ mode: FileFinder.Mode) -> Bool {
    guard context.cwd != nil, filesModel() != nil else { return false }
    finder = finder == mode ? nil : mode
    return true
  }

  private func receive(_ note: Notification) {
    guard anchor.window != nil, anchor.window === NSApp.keyWindow ?? NSApp.mainWindow, let files = filesModel() else { return }
    if let target = note.userInfo?["file"] as? FileTarget {
      files.open(target)
    } else if let href = note.userInfo?["href"] as? String, let cwd = context.cwd, let reference = FileReference(href: href, cwd: cwd) {
      files.open(FileTarget(reference))
    }
  }

  /// Launch hooks for scripted checks: `T3_OPEN_PANEL=1|add|terminal`, `T3_OPEN_FILE=<path[:line]>`, `T3_OPEN_FILES=1`,
  /// `T3_OPEN_FINDER=files|contents`, `T3_OPEN_SIDE=subagents|<thread id>`, `T3_PREVIEW_OPEN=[server:]<url>`.
  private func openForDebug(_ model: PreviewModel) {
    let environment = Debug.environment
    if let path = environment["T3_OPEN_FILE"], let cwd = context.cwd {
      for path in path.split(separator: ",") {
        if let reference = FileReference(href: String(path), cwd: cwd) { filesModel()?.open(FileTarget(reference), asPreview: true) }
      }
    } else if environment["T3_OPEN_FILES"] != nil {
      openFiles()
    }
    if let mode = environment["T3_OPEN_FINDER"].flatMap(FileFinder.Mode.init(rawValue:)) { _ = find(mode) }
    if let url = environment["T3_PREVIEW_OPEN"] {
      let server = url.hasPrefix("server:")
      browse(server ? String(url.dropFirst(7)) : url, runtime: server ? "server" : nil)
    }
    if let side = environment["T3_OPEN_SIDE"] {
      thread.side = side == "subagents" ? .agents : .thread(side, fromAgents: false)
    }
    switch environment["T3_OPEN_PANEL"] {
    case "terminal": addTerminal()
    case "add":
      panel.show()
      adding = true
    case nil: break
    default: panel.show()
    }
  }

  // MARK: Commands

  private var handlers: [String: () -> Bool] {
    let isBrowser = { if case .browser = panel.active { true } else { false } }
    let isFile = { if case .file = panel.active { true } else { panel.active == .files } }
    return [
      "preview.toggle": {
        if panel.shown, isBrowser() {
          panel.hide()
        } else if let tab = panel.tabs.last(where: { if case .browser = $0 { true } else { false } }) {
          panel.activate(tab)
        } else {
          browse("")
        }
        return true
      },
      "files.toggle": {
        guard context.cwd != nil else { return false }
        if panel.shown, isFile() { panel.hide() } else { openFiles() }
        return true
      },
      "diff.toggle": {
        if panel.shown, panel.active == .diff {
          panel.hide()
        } else {
          guard canDiff else { return false }
          panel.open(.diff)
        }
        return true
      },
      "filePicker.toggle": { find(.files) },
      "projectSearch.toggle": { find(.contents) },
      "rightPanel.toggle": {
        panel.toggle()
        return true
      },
      "rightPanel.toggleMaximized": {
        panel.show()
        panel.maximized.toggle()
        return true
      },
      "rightPanel.new": {
        guard panel.shown else { return false }
        adding.toggle()
        return true
      },
      "rightPanel.close": {
        guard panel.shown else { return false }
        if let tab = panel.active { close([tab]) } else { panel.hide() }
        return true
      },
      "view.reopenClosed": {
        switch panel.takeClosed() {
        case nil, .terminal: return false
        case .browser: return preview?.reopenClosed() ?? false
        case .file(let source):
          filesModel()?.open(FileTarget(source: source))
          return true
        case .some(let tab):
          panel.open(tab)
          return true
        }
      },
      SideCommand.subagents: {
        if thread.side == .agents { thread.closeSide() } else { panel.open(.subagents) }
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
}

/// The row of controls under the tabs (`data-surface-subheader`).
struct PanelSubheader<Content: View>: View {
  var padding: CGFloat = 8
  var spacing: CGFloat = 4
  /// The bar's own height; `space` below it belongs to the bar as well.
  var height: CGFloat = 27
  var space: CGFloat = 13
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: Zoom.px(spacing)) { content }
      .padding(.horizontal, Zoom.px(padding))
      .frame(height: Zoom.px(height))
      .padding(.bottom, Zoom.px(space))
      .frame(maxWidth: .infinity)
  }
}

/// Finds the hosting window; the panel can open while the app is in the background, with no key window.
struct WindowAnchor: NSViewRepresentable {
  final class Box { weak var view: NSView? }
  let box = Box()
  var window: NSWindow? { box.view?.window }
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {}
}
