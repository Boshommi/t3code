import SwiftTerm
import SwiftUI
import T3Core
import T3Net

/// One shell (`terminal.attach` / `write` / `resize` / `clear` / `close`), emulated by SwiftTerm so full-screen TUIs work.
@MainActor @Observable
final class TerminalSession {
  let id: String
  var status = "starting"
  var error: String?

  /// Raw output since the last snapshot, replayed when a view attaches.
  @ObservationIgnored private var history = ""
  /// The attached emulator; output goes straight to it. A replay holds output
  /// from before, whose queries were answered back then.
  @ObservationIgnored var sink: ((_ text: String, _ replay: Bool) -> Void)? {
    didSet { sink?(Self.reset + history, true) }
  }
  /// The shell exited or the server closed it; the drawer closes its pane, as the web does.
  @ObservationIgnored var onExit: (() -> Void)?
  @ObservationIgnored let connection: RpcConnection
  @ObservationIgnored let threadId: String
  @ObservationIgnored let cwd: String
  @ObservationIgnored private let worktreePath: String?
  @ObservationIgnored private var task: Task<Void, Never>?
  /// Keystrokes and resizes, sent one at a time in order by `writer`.
  @ObservationIgnored private var outgoing: AsyncStream<Outgoing>.Continuation?
  @ObservationIgnored private var writer: Task<Void, Never>?
  @ObservationIgnored private var size = Size(cols: 120, rows: 32)
  @ObservationIgnored private var scriptedInput = false
  /// Sent once the shell runs: a project action's command.
  @ObservationIgnored var firstInput: String?

  private struct Size: Equatable {
    var cols: Int
    var rows: Int
  }

  private enum Outgoing {
    case write(String, reply: Bool)
    case resize(Size)
  }

  static let reset = "\u{1b}c"
  static let historyLimit = 1_000_000

  init(id: String, connection: RpcConnection, threadId: String, cwd: String, worktreePath: String?) {
    self.id = id
    self.connection = connection
    self.threadId = threadId
    self.cwd = cwd
    self.worktreePath = worktreePath
  }

  private var session: [String: JSON] { TerminalPayloads.session(threadId: threadId, terminalId: id) }

  /// See `TerminalPayloads.attach` for `resume`. Without it, a shell that has stopped starts again.
  func start(resume: Bool) {
    stop()
    error = nil
    let input = TerminalPayloads.attach(
      threadId: threadId, terminalId: id, cwd: cwd, worktreePath: worktreePath, cols: size.cols, rows: size.rows,
      resume: resume, shell: ClientSettings.terminalShell)
    task = Task { [weak self, connection] in
      do {
        for try await events in connection.stream("terminal.attach", payload: input) {
          for event in events { self?.apply(event) }
        }
      } catch {
        if !Task.isCancelled, !(error is CancellationError) { self?.error = "\(error)" }
      }
    }
    let (stream, continuation) = AsyncStream<Outgoing>.makeStream()
    outgoing = continuation
    writer = Task { [weak self] in
      for await item in stream {
        guard let self else { return }
        switch item {
        case .write(let data, let reply): await write(data, reply: reply)
        case .resize(let size):
          await call("terminal.resize", TerminalPayloads.resize(threadId: threadId, terminalId: id, cols: size.cols, rows: size.rows))
        }
      }
    }
  }

  func stop() {
    task?.cancel()
    outgoing?.finish()
    outgoing = nil
    writer?.cancel()
  }

  private func apply(_ event: JSON) {
    switch event["type"]?.string {
    case "snapshot", "started", "restarted":
      history = event["snapshot"]?["history"]?.string ?? ""
      sink?(Self.reset + history, true)
      status = event["snapshot"]?["status"]?.string ?? "running"
      // A shell that exited while detached comes back as an exited snapshot.
      if status == "exited" {
        onExit?()
        return
      }
      if let input = firstInput {
        firstInput = nil
        send(input)
      }
      if let input = Debug.environment["T3_TERMINAL_INPUT"], !scriptedInput, id == "term-1" {
        scriptedInput = true
        Task { [weak self] in
          try? await Task.sleep(for: .seconds(1))
          self?.send(input.replacingOccurrences(of: "\\r", with: "\r"))
        }
      }
    case "output":
      let data = event["data"]?.string ?? ""
      history += data
      if history.utf8.count > Self.historyLimit { history = String(history.suffix(Self.historyLimit / 2)) }
      sink?(data, false)
    case "cleared":
      // The start of a sequence whose rest is still to come.
      history = event["pendingControlSequence"]?.string ?? ""
      sink?(Self.reset + history, true)
    case "exited", "closed":
      status = event["type"]?.string ?? ""
      onExit?()
    case "error":
      status = "error"
      error = event["message"]?.string
    default: return
    }
  }

  /// Queues a keystroke behind earlier ones.
  func send(_ data: String, reply: Bool = false) {
    guard !data.isEmpty else { return }
    outgoing?.yield(.write(data, reply: reply))
  }

  func resize(cols: Int, rows: Int) {
    let next = Size(cols: cols, rows: rows)
    guard cols >= 20, rows >= 4, next != size else { return }
    size = next
    outgoing?.yield(.resize(next))
  }

  func write(_ data: String, reply: Bool = false) async {
    for input in TerminalPayloads.writes(threadId: threadId, terminalId: id, data: data, reply: reply) {
      guard await call("terminal.write", input) else { return }
    }
  }

  func clear() async { await call("terminal.clear", .object(session)) }

  /// Servers no longer have `terminal.restart`: close the shell and attach a new one in its place.
  func restart() async {
    stop()
    await call("terminal.close", TerminalPayloads.close(threadId: threadId, terminalId: id))
    start(resume: false)
  }

  /// `deleteHistory`, falling back to `exit` like `useThreadTerminalActions`.
  func close() async {
    stop()
    do { _ = try await connection.call("terminal.close", payload: TerminalPayloads.close(threadId: threadId, terminalId: id)) } catch { await write("exit\n") }
  }

  @discardableResult private func call(_ method: String, _ input: JSON) async -> Bool {
    do {
      _ = try await connection.call(method, payload: input)
      error = nil
      return true
    } catch is CancellationError {
      // Closing or restarting the pane cancels its writes; that is no failure.
    } catch {
      self.error = "\(error)"
    }
    return false
  }
}

/// A thread's terminal drawer: groups of up to four panes, side by side or
/// stacked (apps/web/src/terminalUiStateStore.ts). Only the active group shows.
/// The layout outlives the drawer being hidden; the shells live on the server.
@MainActor @Observable
final class TerminalModel {
  struct Group: Equatable {
    var id: String
    var ids: [String]
    var stacked = false

    /// The pane that has the keys: `id` when it is one of these, else the first.
    func active(_ id: String?) -> String { id.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first ?? "" }
  }

  /// The drawer shows one group at a time; each tab of the right panel has a group of its own.
  enum Place { case drawer, panel }

  struct Layout {
    var groups: [Group] = []
    var active: String?
  }

  static let maxPerGroup = 4
  /// Per thread, while the app runs (the web persists it in localStorage).
  private static var layouts: [String: Layout] = [:]
  /// The terminals in each thread's right panel, which its drawer leaves out.
  private static var inPanel: [String: Set<String>] = [:]
  /// Ids handed out this session, maybe before the server lists them.
  private static var handedOut: [String: Set<String>] = [:]

  var groups: [Group] = []
  var active: String?
  var sessions: [String: TerminalSession] = [:]
  /// `subscribeTerminalMetadata`: label and running state per terminal.
  var summaries: [String: Summary] = [:]
  @ObservationIgnored var place = Place.drawer { didSet { layoutKey = place == .panel ? "panel|" + threadId : threadId } }
  @ObservationIgnored private lazy var layoutKey = threadId
  /// Whether the server's terminals are known, and who waits for that to pick an unused id.
  @ObservationIgnored private var listed = false
  @ObservationIgnored private var waiting: [() -> Void] = []

  struct Summary: Equatable {
    var label: String
    var running: Bool
  }

  @ObservationIgnored private let connection: RpcConnection
  @ObservationIgnored let threadId: String
  @ObservationIgnored let cwd: String
  @ObservationIgnored private let worktreePath: String?
  /// Every terminal id the server knows for this thread, so new ids never collide.
  @ObservationIgnored private var serverIds: Set<String> = []

  init(connection: RpcConnection, threadId: String, cwd: String, worktreePath: String?) {
    self.connection = connection
    self.threadId = threadId
    self.cwd = cwd
    self.worktreePath = worktreePath
  }

  var activeGroup: Group? { groups.first { $0.ids.contains(active ?? "") } ?? groups.first }
  var allIds: [String] { groups.flatMap(\.ids) }

  func label(_ id: String) -> String {
    if let label = summaries[id]?.label, !label.isEmpty { return label }
    // `getTerminalLabel`: term-N → Terminal N.
    if id.hasPrefix("term-"), let number = Int(id.dropFirst(5).prefix { $0.isNumber }) { return "Terminal \(number)" }
    return "Terminal"
  }

  /// The drawer's lifetime: restores the layout, follows terminal metadata,
  /// and on cancellation detaches every shell and saves the layout.
  func run() async {
    restore()
    allIds.forEach { attach($0, resume: true) }
    do {
      for try await events in connection.stream("subscribeTerminalMetadata", payload: [:]) {
        for event in events { applyMetadata(event) }
      }
    } catch {}
    // The shells stay attached until the drawer goes away, even if metadata ended first.
    let (closed, continuation) = AsyncStream<Never>.makeStream()
    for await _ in closed {}
    continuation.finish()
    sessions.values.forEach { $0.stop() }
    sessions = [:]
    remember()
  }

  func restore() {
    guard groups.isEmpty, let saved = Self.layouts[layoutKey] else { return }
    (groups, active) = (saved.groups, saved.active)
  }

  private func remember() {
    Self.layouts[layoutKey] = Layout(groups: groups, active: active)
    if place == .panel { Self.inPanel[threadId] = Set(allIds) }
  }

  private func applyMetadata(_ event: JSON) {
    func record(_ summary: JSON) {
      guard summary["threadId"]?.string == threadId, let id = summary["terminalId"]?.string else { return }
      serverIds.insert(id)
      summaries[id] = Summary(label: summary["label"]?.string ?? "", running: summary["hasRunningSubprocess"]?.bool == true)
    }
    switch event["type"]?.string {
    case "snapshot":
      let terminals = event["terminals"]?.array ?? []
      terminals.forEach(record)
      listed = true
      let waited = waiting
      waiting = []
      waited.forEach { $0() }
      guard place == .drawer, groups.isEmpty else { return }
      let elsewhere = Self.inPanel[threadId] ?? []
      // First open this session: show the shells still running on the server.
      let live = terminals.filter {
        $0["threadId"]?.string == threadId && ["running", "starting"].contains($0["status"]?.string ?? "")
      }.compactMap { $0["terminalId"]?.string }.filter { !elsewhere.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      if live.isEmpty { newTerminal() } else { live.forEach { addGroup($0, resume: true) } }
      if Debug.environment["T3_TERMINAL_SPLIT"] != nil { split(stacked: false) }
    case "upsert": event["terminal"].map(record)
    case "remove":
      if event["threadId"]?.string == threadId, let id = event["terminalId"]?.string { summaries[id] = nil }
    default: break
    }
  }

  /// `nextTerminalId`: the lowest unused `term-N`.
  private func nextId() -> String {
    let used = serverIds.union(allIds).union(Self.handedOut[threadId] ?? [])
    var number = 1
    while used.contains("term-\(number)") { number += 1 }
    Self.handedOut[threadId, default: []].insert("term-\(number)")
    return "term-\(number)"
  }

  /// A pane whose shell ended is closed like a user close (`onSessionExited`),
  /// so the server forgets it and the next new pane gets a fresh shell.
  private func attach(_ id: String, resume: Bool) {
    guard sessions[id] == nil else { return }
    let session = TerminalSession(id: id, connection: connection, threadId: threadId, cwd: cwd, worktreePath: worktreePath)
    session.onExit = { [weak self] in self?.end(id) }
    sessions[id] = session
    session.start(resume: resume)
  }

  private func addGroup(_ id: String, resume: Bool) {
    groups.append(Group(id: "group-\(id)", ids: [id]))
    active = id
    attach(id, resume: resume)
    remember()
  }

  func newTerminal() { addGroup(nextId(), resume: false) }

  /// A terminal in a group of its own; `done` gets the group's id once the server's terminals are known.
  func add(_ done: @escaping (String) -> Void) {
    let start = { [self] in
      newTerminal()
      if let group = groups.last { done(group.id) }
    }
    if listed { start() } else { waiting.append(start) }
  }

  func activateGroup(_ id: String) {
    if let group = groups.first(where: { $0.id == id }) { active = group.active(active) }
  }

  func endGroup(_ id: String) { groups.first { $0.id == id }?.ids.forEach(end) }

  /// Inserts after the active pane; a no-op once the group holds four.
  func split(stacked: Bool) {
    guard let group = activeGroup, let index = groups.firstIndex(of: group) else { return newTerminal() }
    guard group.ids.count < Self.maxPerGroup else { return }
    let id = nextId()
    let position = (group.ids.firstIndex(of: active ?? "") ?? group.ids.count - 1) + 1
    groups[index].ids.insert(id, at: position)
    if group.ids.count == 1 { groups[index].stacked = stacked }
    active = id
    attach(id, resume: false)
    remember()
  }

  func close(_ id: String) {
    guard ClientSettings.confirmTerminalClose else { return end(id) }
    let question = "Close terminal “\(label(id))”?\nThis stops the running process and clears its history."
    Task { if await WebConfirm.ask(question, variant: .destructive, confirm: "Close") { end(id) } }
  }

  /// One of these terminals has the keyboard.
  var hasFocus: Bool {
    guard let view = NSApp.keyWindow?.firstResponder as? T3TerminalView, let session = view.session else { return false }
    return sessions[session.id] === session
  }

  /// `terminal.*` commands. `open` makes the terminal that the drawer or a tab starts with.
  func handlers(focusOnly: Bool, open: @escaping () -> Void) -> [String: () -> Bool] {
    func run(_ action: @escaping (TerminalModel) -> Void) -> () -> Bool {
      { [weak self] in
        guard let self, !focusOnly || hasFocus else { return false }
        action(self)
        return true
      }
    }
    return [
      "terminal.split": run { $0.split(stacked: false) },
      "terminal.splitVertical": run { $0.split(stacked: true) },
      "terminal.new": run { _ in open() },
      "terminal.close": run { model in if let id = model.active { model.close(id) } },
      "terminal.previous": { [weak self] in self.map { (!focusOnly || $0.hasFocus) && $0.cycle(-1) } ?? false },
      "terminal.next": { [weak self] in self.map { (!focusOnly || $0.hasFocus) && $0.cycle(1) } ?? false },
    ]
  }

  /// `terminal.previous` / `terminal.next`, around the ends.
  func cycle(_ step: Int) -> Bool {
    let ids = place == .panel ? activeGroup?.ids ?? [] : allIds
    guard ids.count > 1, let index = ids.firstIndex(of: active ?? "") else { return false }
    active = ids[(index + step + ids.count) % ids.count]
    return true
  }

  private func end(_ id: String) {
    let session = sessions[id]
    remove(id)
    Task { await session?.close() }
  }

  private func remove(_ id: String) {
    sessions[id]?.stop()
    sessions[id] = nil
    let beside = groups.first { $0.ids.contains(id) }?.ids.last { $0 != id }
    for index in groups.indices { groups[index].ids.removeAll { $0 == id } }
    groups.removeAll { $0.ids.isEmpty }
    if active == id { active = beside ?? groups.last?.ids.last }
    remember()
  }

  func activate(_ id: String) { active = id }

  /// URLs open where Settings → Browser says; paths open in the preferred editor.
  func open(link: String) {
    var target = link
    if target.hasPrefix("file://") { target = URL(string: target)?.path ?? target }
    if target.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil {
      // A terminal link always takes a ⌘-click.
      if !BrowserPrefs.open(target, threadId: threadId, keys: [.control, .shift, .option]), let url = URL(string: target) { NSWorkspace.shared.open(url) }
      return
    }
    let resolved = Self.resolvePath(target, cwd: cwd)
    Task { [connection] in
      var editor = UserDefaults.standard.string(forKey: "preferredEditor") ?? ""
      if editor.isEmpty {
        let config = try? await connection.call("server.getConfig", payload: [:])
        let editors = config?["availableEditors"]?.array?.compactMap(\.string) ?? []
        editor = editors.first { $0 != "file-manager" } ?? editors.first ?? ""
      }
      guard !editor.isEmpty else { return }
      _ = try? await connection.call("shell.openInEditor", payload: ["cwd": .string(resolved), "editor": .string(editor)])
    }
  }

  /// `resolvePathLinkTarget`: `~/` from the cwd's home, relative paths from the cwd; `:line:col` kept.
  static func resolvePath(_ link: String, cwd: String) -> String {
    if link.hasPrefix("/") { return link }
    if link.hasPrefix("~/") {
      let home = cwd.range(of: "^/(Users|home)/[^/]+", options: .regularExpression).map { String(cwd[$0]) }
      return home.map { $0 + link.dropFirst() } ?? link
    }
    var relative = Substring(link)
    while relative.hasPrefix("./") { relative = relative.dropFirst(2) }
    return (cwd.hasSuffix("/") ? cwd : cwd + "/") + relative
  }
}

extension Notification.Name {
  /// `userInfo`: `threadId`, `url`. The thread's `RightPanelHost` opens it.
  static let openInPreview = Notification.Name("T3OpenInPreview")
}

/// The terminal drawer under a thread (ThreadTerminalDrawer.tsx).
struct TerminalPanel: View {
  let model: TerminalModel
  let close: () -> Void
  @AppStorage("terminalHeight") private var height: Double = 280
  /// The height while dragging; stored once the drag ends.
  @State private var liveHeight: Double?
  @State private var dragStart: Double?
  @State private var anchor = WindowAnchor()

  /// CSS px, at most three quarters of the window.
  private var shown: Double {
    let limit = anchor.window.map { $0.frame.height * 0.75 / Zoom.shared.factor } ?? 900
    return min(max(180, liveHeight ?? height), max(180, limit))
  }

  var body: some View {
    Group {
      if model.groups.isEmpty {
        TerminalEmpty(hide: close) { model.newTerminal() }
      } else {
        TerminalPanes(model: model, groups: model.groups, group: model.activeGroup, newTerminal: { model.newTerminal() }, hide: close)
      }
    }
    .frame(height: Zoom.px(shown) - Theme.borderWidth)
    .padding(.top, Theme.borderWidth)
    .overlay(alignment: .top) { Rectangle().fill(Theme.foreground.opacity(0.17)).frame(height: Theme.borderWidth) }
    .overlay(alignment: .top) { edge }
    .background(anchor)
    .background(TerminalTheme.background)
    .shortcutAnchor("terminal")
    .task { await model.run() }
    // Closing the last terminal hides the drawer, as on the web.
    .onChange(of: model.allIds.isEmpty) { _, empty in if empty { close() } }
  }

  private var edge: some View {
    Color.clear.frame(height: Zoom.px(6)).contentShape(.rect)
      .pointerStyle(.rowResize)
      .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
        let start = dragStart ?? shown
        dragStart = start
        liveHeight = start - drag.translation.height / Zoom.shared.factor
      }.onEnded { _ in
        height = shown
        liveHeight = nil
        dragStart = nil
      })
      .accessibilityHidden(true)
  }
}

/// One terminal tab of the right panel: a group of panes.
struct TerminalSurface: View {
  let model: TerminalModel
  let groupId: String
  let newTerminal: () -> Void

  var body: some View {
    Group {
      if let group = model.groups.first(where: { $0.id == groupId }) {
        TerminalPanes(model: model, groups: [group], group: group, newTerminal: newTerminal, hide: nil)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(TerminalTheme.background)
    .shortcutAnchor("terminal")
    .shortcutHandlers(model.handlers(focusOnly: true, open: newTerminal))
  }
}

private struct TerminalEmpty: View {
  let hide: () -> Void
  let newTerminal: () -> Void

  var body: some View {
    VStack(spacing: Zoom.px(12)) {
      Text("No terminal sessions for this thread yet.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      WebButton(TerminalActions.title("New Terminal", "terminal.new"), variant: .outline, size: .xs, action: newTerminal)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .topTrailing) {
      TerminalAction(icon: .x, label: TerminalActions.title("Hide Terminal", "terminal.toggle"), run: hide)
        .modifier(FloatingTerminalToolbar())
    }
  }
}

private struct FloatingTerminalToolbar: ViewModifier {
  func body(content: Content) -> some View {
    content.box(Theme.background, border: Theme.border.opacity(0.8), radius: Theme.Radius.md, shadow: .xs)
      .clipShape(rounded(Theme.Radius.md))
      .padding(Zoom.px(8))
  }
}

private struct TerminalPanes: View {
  let model: TerminalModel
  let groups: [TerminalModel.Group]
  let group: TerminalModel.Group?
  let newTerminal: () -> Void
  let hide: (() -> Void)?

  var body: some View {
    let many = groups.reduce(0) { $0 + $1.ids.count } > 1
    let actions = TerminalActions(model: model, group: group, newTerminal: newTerminal, hide: hide)
    HStack(spacing: many ? Zoom.px(6) : 0) {
      panes.frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
          if !many { actions.modifier(FloatingTerminalToolbar()) }
        }
      if many { TerminalList(model: model, groups: groups, actions: actions).frame(width: Zoom.px(144)) }
    }
  }

  @ViewBuilder private var panes: some View {
    if let group {
      let layout = group.stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
      let active = group.active(model.active)
      layout {
        ForEach(Array(group.ids.enumerated()), id: \.element) { index, id in
          if let session = model.sessions[id] {
            VStack(spacing: 0) {
              EmulatorView(session: session, model: model, focused: id == model.active)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .padding(Zoom.px(4))
              if let error = session.error {
                Text(error).textStyle(.xs2).foregroundStyle(Theme.destructive).lineLimit(2).padding(.horizontal, Zoom.px(6))
              }
            }
            .webContextMenu { menu(id, session) }
            .overlay(alignment: group.stacked ? .top : .leading) {
              if index > 0 {
                (id == active ? Theme.border : Theme.border.opacity(0.7))
                  .frame(width: group.stacked ? nil : Theme.borderWidth, height: group.stacked ? Theme.borderWidth : nil)
              }
            }
          }
        }
      }
    }
  }

  @WebMenuBuilder private func menu(_ id: String, _ session: TerminalSession) -> [WebMenuEntry] {
    WebMenuItem("Copy", shortcut: "⌘C") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
    WebMenuItem("Paste", shortcut: "⌘V") { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
    WebMenuItem("Find", shortcut: "⌘F") { FocusedFind.show(in: "terminal") }
    WebMenuDivider()
    WebMenuItem("Clear") { Task { await session.clear() } }
    WebMenuItem("Restart") { Task { await session.restart() } }
    WebMenuItem("Close Terminal", role: .destructive) { model.close(id) }
  }
}

private struct TerminalAction: View {
  let icon: Lucide
  let label: String
  var disabled = false
  /// In the list's header rather than over the terminal.
  var inList = false
  let run: () -> Void
  @State private var hovering = false

  var body: some View {
    Button { if !disabled { run() } } label: {
      Icon(icon, size: 13).foregroundStyle(Theme.foreground.opacity(0.9))
        .padding(.horizontal, Zoom.px(4)).padding(.vertical, inList ? 0 : Zoom.px(4))
        .frame(maxHeight: inList ? .infinity : nil)
        .background(hovering && !disabled ? Theme.accent.opacity(inList ? 0.7 : 1) : .clear)
        .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .opacity(disabled ? 0.64 : 1)
    .onHover { hovering = $0 }
    .webTooltip(label, side: .bottom, align: .center, offset: 6, describes: false)
    .accessibilityLabel(label)
  }
}

private struct TerminalActions: View {
  let model: TerminalModel
  let group: TerminalModel.Group?
  var inList = false
  let newTerminal: () -> Void
  let hide: (() -> Void)?

  static func title(_ title: String, _ command: String) -> String {
    Shortcuts.shared.label(command, when: ["terminalFocus"]).map { "\(title) (\($0))" } ?? title
  }

  var body: some View {
    let full = (group?.ids.count ?? 0) >= TerminalModel.maxPerGroup
    let split = { (name: String, command: String) in
      full ? "Split Terminal \(name) (max 4 per group)" : Self.title("Split Terminal \(name)", command)
    }
    HStack(spacing: 0) {
      action(.squareSplitHorizontal, split("Horizontally", "terminal.split"), disabled: full) { model.split(stacked: false) }
      line
      action(.squareSplitVertical, split("Vertically", "terminal.splitVertical"), disabled: full) { model.split(stacked: true) }
      line
      action(.plus, Self.title("New Terminal", "terminal.new"), run: newTerminal)
      line
      action(.trash2, Self.title("Close Terminal", "terminal.close")) {
        if let group { model.close(group.active(model.active)) }
      }
      if let hide {
        line
        action(.x, Self.title("Hide Terminal", "terminal.toggle"), run: hide)
      }
    }
  }

  private func action(_ icon: Lucide, _ label: String, disabled: Bool = false, run: @escaping () -> Void) -> some View {
    TerminalAction(icon: icon, label: label, disabled: disabled, inList: inList, run: run)
  }

  private var line: some View {
    Rectangle().fill(Theme.border.opacity(inList ? 0.7 : 0.8)).frame(width: Theme.borderWidth, height: inList ? nil : Zoom.px(16))
  }
}

/// The list at the right once there is more than one terminal: groups, then panes.
private struct TerminalList: View {
  let model: TerminalModel
  let groups: [TerminalModel.Group]
  let actions: TerminalActions

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        TerminalActions(model: actions.model, group: actions.group, inList: true, newTerminal: actions.newTerminal, hide: actions.hide)
      }
      .frame(height: Zoom.px(22)).divider(.bottom, Theme.border.opacity(0.7))
      WebScrollArea {
        VStack(spacing: 0) {
          ForEach(groups, id: \.id) { group in
            VStack(spacing: 0) {
              TerminalGroupHeader(group: group, active: group.ids.contains(model.active ?? "")) {
                model.activate(group.active(model.active))
              }
              VStack(spacing: Zoom.px(2)) {
                ForEach(group.ids, id: \.self) { TerminalRow(model: model, id: $0) }
              }
            }
            .padding(.bottom, Zoom.px(2))
          }
        }
        .padding(Zoom.px(4))
      }
    }
    .background(Theme.muted.opacity(0.1))
    .overlay { Rectangle().strokeBorder(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth).allowsHitTesting(false) }
  }
}

private struct TerminalGroupHeader: View {
  let group: TerminalModel.Group
  let active: Bool
  let select: () -> Void
  @State private var hovering = false

  var body: some View {
    let single = group.ids.count == 1
    Button(action: select) {
      HStack(spacing: Zoom.px(4)) {
        Icon(single ? .square : group.stacked ? .squareSplitVertical : .squareSplitHorizontal, size: 12)
        Text(single ? "Single" : group.stacked ? "Stacked" : "Side by side").lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text("\(group.ids.count)").textStyle(.xs3).monospacedDigit().foregroundStyle(Theme.mutedForeground.opacity(0.7))
      }
      .textStyle(.xs2)
      .foregroundStyle(active || hovering ? Theme.foreground : Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(6)).frame(height: Zoom.px(22))
      .background(active ? Theme.accent.opacity(0.5) : hovering ? Theme.accent.opacity(0.4) : .clear, in: rounded(Theme.Radius.sm))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
  }
}

private struct TerminalRow: View {
  let model: TerminalModel
  let id: String
  @State private var hovering = false

  var body: some View {
    let active = id == model.active
    let label = model.label(id)
    let close = active ? TerminalActions.title("Close \(label)", "terminal.close") : "Close \(label)"
    HStack(spacing: Zoom.px(2)) {
      Button { model.close(id) } label: {
        Icon(hovering ? .x : .terminalSquare, size: 12).frame(width: Zoom.px(16), height: Zoom.px(16)).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).accessibilityLabel(close).webTooltip(close, describes: false)
      Button { model.activate(id) } label: {
        Text(label).lineLimit(1).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).accessibilityAddTraits(active ? .isSelected : [])
    }
    .textStyle(.xs)
    .foregroundStyle(active || hovering ? Theme.foreground : Theme.mutedForeground)
    .padding(.leading, Zoom.px(6)).padding(.trailing, Zoom.px(8)).frame(height: Zoom.px(24))
    .background(active ? Theme.accent : hovering ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.md))
    .onHover { hovering = $0 }
  }
}

/// The web terminal's palette (`terminalThemeFromApp`, apps/web/src/index.css).
@MainActor enum TerminalTheme {
  static var background: SwiftUI.Color { Theme.terminalBackground }
  static let light: [UInt32] = [
    0x000000, 0xCD3131, 0x107C10, 0x949800, 0x0451A5, 0xBC05BC, 0x0598BC, 0x555555,
    0x666666, 0xCD3131, 0x14CE14, 0xB5BA00, 0x0451A5, 0xBC05BC, 0x0598BC, 0xA5A5A5,
  ]
  static let dark: [UInt32] = [
    0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
    0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xE5E5E5,
  ]

  static func apply(to view: SwiftTerm.TerminalView) {
    let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    view.installColors((dark ? Self.dark : Self.light).map(Self.color))
    let colors = ThemeStore.shared.current(dark: dark).variables(dark: dark).root
    view.nativeBackgroundColor = NSColor(colors[.terminalBackground]!)
    view.nativeForegroundColor = NSColor(colors[.terminalForeground]!)
    view.caretColor = NSColor(colors[.terminalCursor]!)
    view.selectedTextBackgroundColor = NSColor(colors[.terminalSelection]!)
  }

  private static func color(_ rgb: UInt32) -> SwiftTerm.Color {
    func channel(_ shift: UInt32) -> UInt16 { UInt16((rgb >> shift) & 0xFF) * 257 }
    return SwiftTerm.Color(red: channel(16), green: channel(8), blue: channel(0))
  }
}

/// Prompt glyphs (powerline, Nerd Font icons) live in the private use area, which
/// no system font covers; the web lists the usual Nerd Fonts after SF Mono
/// (ghostty/surface.ts `TERMINAL_GLYPH_FALLBACKS`).
enum TerminalFont {
  /// Full Nerd Fonts, web order, Mono variants first so icons keep one cell.
  private static let full = [
    "JetBrainsMono Nerd Font Mono", "JetBrainsMono Nerd Font", "JetBrainsMono NF", "FiraCode Nerd Font Mono",
    "FiraCode Nerd Font", "Hack Nerd Font Mono", "Hack Nerd Font", "MesloLGS Nerd Font Mono", "MesloLGS NF",
    "CaskaydiaCove Nerd Font Mono", "CaskaydiaCove Nerd Font",
  ]
  /// Glyph-only fonts, usable only as a fallback after SF Mono.
  private static let symbols = ["Symbols Nerd Font Mono", "Symbols Nerd Font", "PowerlineSymbols"]

  /// Without separate fonts the terminal has the code font, at its size.
  @MainActor static var current: NSFont {
    let fonts = FontSettings.shared
    let separate = UserDefaults.standard.bool(forKey: "typographyAdvanced")
    return make(size: separate ? fonts.terminalSize : fonts.codeSize, family: separate ? fonts.terminalFamily : fonts.codeFamily)
  }

  static func make(size: CGFloat, family: String) -> NSFont {
    if !family.isEmpty, let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return font }
    let families = NSFontManager.shared.availableFontFamilies
    let installed = Set(families)
    // A full Nerd Font is the face itself: SwiftTerm derives bold and italic
    // without the cascade list, so a fallback would cover regular text only.
    let nerd = full.first(where: installed.contains)
      ?? families.first { $0.hasSuffix("Nerd Font Mono") && !$0.hasPrefix("Symbols") }
    if let nerd, let font = NSFontManager.shared.font(withFamily: nerd, traits: [], weight: 5, size: size) {
      return font
    }
    let base = FontSettings.shared.nsFont(size, mono: true)
    let cascade = symbols.filter(installed.contains).map { NSFontDescriptor(fontAttributes: [.family: $0]) }
    guard !cascade.isEmpty else { return base }
    return NSFont(descriptor: base.fontDescriptor.addingAttributes([.cascadeList: cascade]), size: size) ?? base
  }
}

/// SwiftTerm plus the web terminal's key handling (apps/web/src/keybindings.ts).
/// Drawer commands (split, new, close) reach `Shortcuts` before this view.
final class T3TerminalView: SwiftTerm.TerminalView {
  weak var session: TerminalSession?

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    TerminalTheme.apply(to: self)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    switch (flags, event.keyCode) {
    case ([.command], 3): FocusedFind.perform(.showFindInterface, on: self)
    case ([.command], 5): FocusedFind.perform(.nextMatch, on: self)
    case ([.command, .shift], 5): FocusedFind.perform(.previousMatch, on: self)
    case ([.command], 40): send(txt: "\u{0c}")  // ⌘K clears like Ctrl+L
    case ([.command], 123): send(txt: "\u{01}")  // ⌘← line start
    case ([.command], 124): send(txt: "\u{05}")  // ⌘→ line end
    case ([.command], 51): send(txt: "\u{15}")  // ⌘⌫ delete to line start
    case ([.command], 8): copy(self)
    case ([.command], 9): paste(self)
    case ([.command], 0): selectAll(self)
    // ⌥←/⌥→ move by word (ESC b / ESC f), whatever the shell's keymap.
    case ([.option], 123): send(txt: "\u{1b}b")
    case ([.option], 124): send(txt: "\u{1b}f")
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

/// One pane: keystrokes go to `terminal.write`, size to `terminal.resize`.
struct EmulatorView: NSViewRepresentable {
  let session: TerminalSession
  let model: TerminalModel
  let focused: Bool

  func makeNSView(context: Context) -> T3TerminalView {
    // A zero frame would start a 1×1 terminal and resize the server's shell to it.
    let view = T3TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 230))
    view.session = session
    view.font = TerminalFont.current
    TerminalTheme.apply(to: view)
    view.changeScrollback(10_000)
    view.optionAsMetaKey = true
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.terminalDelegate = context.coordinator
    session.sink = { [weak view, weak coordinator = context.coordinator] text, replay in
      coordinator?.feeding = replay ? .replay : .live
      view?.feed(text: text)
      coordinator?.feeding = nil
    }
    return view
  }

  /// Takes focus only when this pane becomes the active one, so clicks
  /// elsewhere (the composer, a find field) keep theirs on later updates.
  func updateNSView(_ view: T3TerminalView, context: Context) {
    let coordinator = context.coordinator
    guard focused else {
      coordinator.focused = false
      return
    }
    guard !coordinator.focused, view.window != nil else { return }
    coordinator.focused = true
    if view.window?.firstResponder !== view {
      DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
  }

  /// The emulator's intrinsic width would otherwise widen the whole window.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: T3TerminalView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 400, height: proposal.height ?? 230)
  }

  static func dismantleNSView(_ view: T3TerminalView, coordinator: Coordinator) {
    coordinator.session.sink = nil
  }

  func makeCoordinator() -> Coordinator { Coordinator(session: session, model: model) }

  final class Coordinator: NSObject, TerminalViewDelegate {
    let session: TerminalSession
    let model: TerminalModel
    /// `focused` as of the last update, to act only on its rising edge.
    var focused = false
    /// Set while the emulator parses output, when what it sends is an answer to a query.
    enum Feeding { case replay, live }
    var feeding: Feeding?
    init(session: TerminalSession, model: TerminalModel) {
      self.session = session
      self.model = model
    }

    // SwiftTerm calls these on the main thread; queuing synchronously keeps keystrokes in order.
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
      let text = String(decoding: data, as: UTF8.self)
      let (session, feeding) = (session, feeding)
      // A replayed query already has its answer; another would reach the shell as typing.
      guard feeding != .replay else { return }
      MainActor.assumeIsolated { session.send(text, reply: feeding == .live) }
    }

    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
      let session = session
      MainActor.assumeIsolated { session.resize(cols: newCols, rows: newRows) }
    }

    /// ⌘-click on a URL or path (`isTerminalLinkActivation`).
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {
      let model = model
      Task { @MainActor in model.open(link: link) }
    }

    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
    }
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
  }
}

/// A terminal that only shows text, as tall as its lines.
struct TerminalSampleView: NSViewRepresentable {
  let text: [String]
  let font: NSFont
  /// Changes when the colors do.
  let look: String

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> Sample {
    let view = Sample(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
    view.subviews.forEach { if $0 is NSScroller { $0.isHidden = true } }
    return view
  }

  func updateNSView(_ view: Sample, context: Context) {
    guard context.coordinator.shown != "\(look) \(font)" else { return }
    context.coordinator.shown = "\(look) \(font)"
    view.font = font
    TerminalTheme.apply(to: view)
    view.feed(text: "\u{1b}[?25l\u{1b}[2J\u{1b}[H" + text.joined(separator: "\r\n"))
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: Sample, context: Context) -> CGSize? {
    CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: view.lineHeight * CGFloat(text.count))
  }

  final class Coordinator { var shown = "" }

  final class Sample: SwiftTerm.TerminalView {
    var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
