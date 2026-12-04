import AppKit
import SwiftUI
import T3Core
import T3Net
import UniformTypeIdentifiers

@main
struct T3App: App {
  @State private var state = AppState()

  init() {
    // A SwiftPM executable starts as a background process without a Dock icon.
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate()
    AppearanceSettingsView.apply(UserDefaults.standard.string(forKey: "appearance") ?? "system")
    Debug.scheduleSnapshot()
    Debug.traceOcclusion()
    Debug.scheduleHide()
  }

  var body: some Scene {
    WindowGroup("T3 Code") {
      RootView(state: state)
        .frame(minWidth: 820, minHeight: 520)
    }
    .defaultSize(width: 1100, height: 780)
    .commands {
      CommandGroup(replacing: .newItem) {
        let model = state.current
        Button("New Thread") {
          if let project = model?.sections.first?.id { model?.startDraft(projectId: project) }
        }
        .shortcut("chat.new", (model?.keybindings ?? []), fallback: KeyboardShortcut("n", modifiers: .command))
      }
      CommandMenu("Thread") {
        let model = state.current
        Button("Previous Thread") { state.openRelative(-1) }
          .shortcut("thread.previous", (model?.keybindings ?? []), fallback: KeyboardShortcut("[", modifiers: [.command, .shift]))
        Button("Next Thread") { state.openRelative(1) }
          .shortcut("thread.next", (model?.keybindings ?? []), fallback: KeyboardShortcut("]", modifiers: [.command, .shift]))
        Divider()
        Button("Stop") { Task { await model?.thread?.interrupt() } }
          .shortcut("thread.stop", (model?.keybindings ?? []), fallback: KeyboardShortcut(".", modifiers: .command))
          .disabled(model?.thread?.running != true)
        Button("Settle") {
          if let model, let id = model.selectedThreadId { Task { await model.perform(.settle, threadId: id) } }
        }
        .shortcut("thread.settle", (model?.keybindings ?? []), fallback: nil)
        Button("Pin") {
          if let model, let id = model.selectedThreadId { Task { await model.perform(.pin, threadId: id) } }
        }
        .shortcut("thread.pin", (model?.keybindings ?? []), fallback: nil)
        Divider()
        ForEach(1...9, id: \.self) { index in
          Button("Jump to Thread \(index)") {
            let rows = state.orderedThreads
            if index <= rows.count { state.open(rows[index - 1]) }
          }
          .shortcut("thread.jump.\(index)", (model?.keybindings ?? []), fallback: nil)
        }
      }
    }
    Settings {
      if let model = state.current {
        SettingsView(model: model, state: state)
      } else {
        Text("Connect to a server first.").padding(40)
      }
    }
  }
}

struct RootView: View {
  let state: AppState
  @State private var showingPalette = false
  @State private var addingServer = false

  var body: some View {
    if state.environments.isEmpty {
      PairingView(state: state)
    } else if let model = state.current {
      NavigationSplitView {
        ServersSidebar(state: state, addServer: { addingServer = true })
      } detail: {
        if let thread = model.thread {
          ThreadView(
            model: thread, providers: model.providers, openThread: { model.open(threadId: $0) },
            sourceControl: { model.sourceControl(projectId: thread.projectId, threadId: thread.threadId, worktreePath: thread.worktreePath) },
            terminal: { model.terminal(projectId: thread.projectId, threadId: thread.threadId, worktreePath: thread.worktreePath) },
            assist: model.composerAssist(projectId: thread.projectId, cwd: thread.worktreePath)
          ).id(model.key + thread.threadId)
        } else if let projectId = model.draftProjectId {
          DraftView(model: model, projectId: projectId)
        } else {
          ContentUnavailableView(
            "No thread selected", systemImage: "bubble.left.and.text.bubble.right",
            description: Text("Pick a thread, or press ⌘N to start one."))
        }
      }
      .environment(\.rpcConnection, model.viewConnection)
      .environment(\.keybindings, model.keybindings)
      .sheet(isPresented: $showingPalette) {
        CommandPaletteView(model: model) { showingPalette = false }
      }
      .modifier(ScriptedPullRequest(model: model))
      .sheet(isPresented: $addingServer) {
        PairingView(state: state) { addingServer = false }
      }
      .background {
        Button("") { showingPalette = true }
          .shortcut("commandPalette.toggle", model.keybindings, fallback: KeyboardShortcut("k", modifiers: .command)).hidden()
      }
      .overlay(alignment: .bottom) {
        if let error = model.actionError {
          Text(error).font(.caption).foregroundStyle(.red).padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).padding()
            .onTapGesture { model.actionError = nil }
        }
      }
    }
  }
}

/// Every environment's projects in one list; the bottom bar acts on the
/// selected environment.
struct ServersSidebar: View {
  let state: AppState
  let addServer: () -> Void

  var body: some View {
    List(selection: Binding(get: { state.selectionTag }, set: { state.select(tag: $0) })) {
      if state.environments.count > 1 {
        Section("Servers") {
          ForEach(state.environments, id: \.key) { environment in
            HStack(spacing: 6) {
              Image(systemName: "server.rack")
              Text(state.label(environment)).fontWeight(environment.key == state.current?.key ? .semibold : .regular)
              Spacer()
              switch environment.phase {
              case .live: Circle().fill(.green).frame(width: 6, height: 6)
              case .failed: Circle().fill(.red).frame(width: 6, height: 6)
              default: ProgressView().controlSize(.mini)
              }
            }
            .font(.caption)
            .contentShape(Rectangle())
            .onTapGesture { state.selectedKey = environment.key }
            .help("New projects and the footer act on the selected server")
            .contextMenu {
              Button("Remove server", role: .destructive) { state.remove(environment) }
            }
          }
        }
      }
      SidebarView(state: state)
    }
    .listStyle(.sidebar)
    .navigationSplitViewColumnWidth(min: 220, ideal: 280)
    .safeAreaInset(edge: .bottom) {
      if let model = state.current { SidebarFooter(model: model, addServer: addServer) }
    }
  }
}

struct PairingView: View {
  let state: AppState
  var done: (() -> Void)?
  @State private var link = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Connect to a T3 Code server").font(.title2.bold())
      Text("Paste a pairing link from `t3 pair` or Settings → Connections.")
        .foregroundStyle(.secondary)
      TextField("http://host:port/pair#token=…", text: $link)
        .textFieldStyle(.roundedBorder)
        .onSubmit(connect)
      HStack {
        Button("Connect", action: connect).keyboardShortcut(.defaultAction)
        if let done { Button("Cancel", action: done) }
        if state.pairing { ProgressView().controlSize(.small) }
      }
      if let message = state.pairingError {
        Text(message).foregroundStyle(.red).textSelection(.enabled)
      }
    }
    .padding(32)
    .frame(maxWidth: 520)
  }

  private func connect() {
    Task {
      await state.pair(link)
      if state.pairingError == nil { done?() }
    }
  }
}

enum Shelf { case pinned, active, snoozed, settled }

/// Every environment's projects, grouped across environments; each action goes
/// to the environment that owns the row or project.
struct SidebarView: View {
  let state: AppState
  @State private var expandedSettled: Set<String> = []
  @State private var renaming: ThreadRow?
  @State private var renameText = ""
  @State private var deleting: ThreadRow?
  @State private var showingArchived = false
  @State private var showingPullRequests = false
  @State private var addingProject = false
  @State private var projectPath = ""
  @State private var renamingProject: ProjectSection?
  @State private var projectTitle = ""
  @State private var removingProject: ProjectSection?

  var body: some View {
    Group {
      ForEach(state.sidebar) { section in
        let owner = state.environment(section.representative.environment)
        Section {
          ForEach(section.pinned) { row($0, .pinned) }
            .onMove { from, to in move(section.pinned, from: from, to: to, section: section, pinned: true) }
          if !section.working.isEmpty {
            Text("Working").font(.caption).foregroundStyle(.secondary)
            ForEach(section.working) { row($0, .active) }
          }
          ForEach(section.active) { row($0, .active) }
            .onMove(perform: owner?.canReorderActive == true
              ? { from, to in move(section.active, from: from, to: to, section: section, pinned: false) } : nil)
          if section.pinned.isEmpty, section.active.isEmpty, section.working.isEmpty {
            Text("No active threads").font(.callout).foregroundStyle(.tertiary)
          }
          ForEach(section.snoozed) { row($0, .snoozed) }
          if !section.settled.isEmpty {
            let expanded = expandedSettled.contains(section.id)
            Button(expanded ? "Settled" : "Settled (\(section.settled.count))") {
              if expanded { expandedSettled.remove(section.id) } else { expandedSettled.insert(section.id) }
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            if expanded {
              ForEach(section.settled) { row($0, .settled) }
            }
          }
        } header: {
          HStack {
            Text(section.title)
            if !section.otherEnvironments.isEmpty {
              Image(systemName: "server.rack").help("Also on \(section.otherEnvironments.joined(separator: ", "))")
            }
            Spacer()
            Button { owner?.startDraft(projectId: section.representative.projectId) } label: {
              Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("New thread in \(section.title)")
          }
          .contextMenu {
            Button("New thread") { owner?.startDraft(projectId: section.representative.projectId) }
            Button("Rename project…") {
              projectTitle = section.title
              renamingProject = section
            }
            Button("Remove project…", role: .destructive) { removingProject = section }
          }
        }
      }
    }
    .alert("Add project", isPresented: $addingProject) {
      TextField("Folder path on the server", text: $projectPath)
      Button("Add") { Task { await state.current?.addProject(path: projectPath, title: nil) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The server is on another machine, so enter the folder's path there.")
    }
    .alert("Rename project", isPresented: Binding(get: { renamingProject != nil }, set: { if !$0 { renamingProject = nil } })) {
      TextField("Title", text: $projectTitle)
      Button("Rename") {
        if let project = renamingProject {
          Task {
            await state.environment(project.representative.environment)?
              .renameProject(project.representative.projectId, title: projectTitle)
          }
        }
        renamingProject = nil
      }
      Button("Cancel", role: .cancel) { renamingProject = nil }
    }
    .confirmationDialog(
      "Remove “\(removingProject?.title ?? "")”?",
      isPresented: Binding(get: { removingProject != nil }, set: { if !$0 { removingProject = nil } })
    ) {
      Button("Remove", role: .destructive) {
        if let project = removingProject {
          Task {
            await state.environment(project.representative.environment)?.removeProject(project.representative.projectId)
          }
        }
        removingProject = nil
      }
    } message: {
      Text("The project leaves T3 Code. Its folder and files are not touched.")
    }
    .onReceive(NotificationCenter.default.publisher(for: .showArchived)) { _ in showingArchived = true }
    .onReceive(NotificationCenter.default.publisher(for: .showPullRequests)) { _ in showingPullRequests = true }
    .onReceive(NotificationCenter.default.publisher(for: .addProject)) { note in
      if let model = (note.object as? String).flatMap(state.environment) { addProject(model) }
    }
    .sheet(isPresented: $showingPullRequests) {
      if let model = state.current { PullRequestsView(model: model) { showingPullRequests = false } }
    }
    .sheet(isPresented: $showingArchived) {
      if let model = state.current { ArchivedThreadsView(model: model) { showingArchived = false } }
    }
    .alert("Rename thread", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Title", text: $renameText)
      Button("Rename") {
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let thread = renaming, !title.isEmpty {
          Task { await state.environment(thread.environment)?.perform(.rename(title), threadId: thread.threadId) }
        }
        renaming = nil
      }
      Button("Cancel", role: .cancel) { renaming = nil }
    }
    .confirmationDialog(
      "Delete “\(deleting?.title ?? "")”?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button("Delete", role: .destructive) {
        if let thread = deleting {
          Task { await state.environment(thread.environment)?.perform(.delete, threadId: thread.threadId) }
        }
        deleting = nil
      }
    } message: {
      Text("The thread and its history are removed. This cannot be undone.")
    }
  }

  private func row(_ thread: ThreadRow, _ shelf: Shelf) -> some View {
    ThreadRowView(thread: thread, icon: shelf == .pinned ? "pin.fill" : shelf == .snoozed ? "moon.zzz" : nil)
      .tag(thread.id)
      .contextMenu {
        Button("Rename…") {
          renameText = thread.title
          renaming = thread
        }
        Divider()
        if shelf == .pinned {
          action("Unpin", .unpin, thread)
        } else {
          action("Pin", .pin, thread)
        }
        if shelf == .settled {
          action("Unsettle", .unsettle, thread)
        } else {
          action("Settle", .settle, thread)
        }
        if shelf == .snoozed {
          action("Unsnooze", .unsnooze, thread)
        } else {
          Menu("Snooze") {
            action("1 hour", .snooze(until: Date().addingTimeInterval(3600)), thread)
            action("3 hours", .snooze(until: Date().addingTimeInterval(3 * 3600)), thread)
            action("Tomorrow morning", .snooze(until: Self.tomorrowMorning()), thread)
          }
        }
        Divider()
        action("Archive", .archive, thread)
        Button("Delete…", role: .destructive) { deleting = thread }
      }
  }

  private func action(_ title: String, _ action: ThreadAction, _ thread: ThreadRow) -> some View {
    Button(title) { Task { await state.environment(thread.environment)?.perform(action, threadId: thread.threadId) } }
  }

  /// A local server can use this Mac's folder picker; a remote one needs its own path.
  private func addProject(_ model: AppModel) {
    guard model.serverIsLocal else {
      projectPath = ""
      addingProject = true
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Add Project"
    if panel.runModal() == .OK, let url = panel.url {
      Task { await model.addProject(path: url.path, title: nil) }
    }
  }

  /// Order keys live on each environment's threads, so a grouped section
  /// reorders only the moved thread's environment.
  private func move(_ rows: [ThreadRow], from: IndexSet, to: Int, section: ProjectSection, pinned: Bool) {
    guard let moved = from.first.map({ rows[$0] }), let model = state.environment(moved.environment) else { return }
    var ordered = rows
    ordered.move(fromOffsets: from, toOffset: to)
    let ids = ordered.filter { $0.environment == moved.environment }.map(\.threadId)
    let projectIds = Set(section.members.filter { $0.environment == moved.environment }.map(\.projectId))
    Task { await model.reorder(projectIds: projectIds, pinned: pinned, orderedIds: ids, movedId: moved.threadId) }
  }

  static func tomorrowMorning() -> Date {
    let calendar = Calendar.current
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!
    return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)!
  }
}

struct SidebarFooter: View {
  let model: AppModel
  let addServer: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if case .failed(let message) = model.phase {
        Text(message).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Button { NotificationCenter.default.post(name: .showArchived, object: nil) } label: {
          Label("Archived", systemImage: "archivebox")
        }
        Button { NotificationCenter.default.post(name: .showPullRequests, object: nil) } label: {
          Label("Pull requests", systemImage: "arrow.triangle.pull")
        }
        Spacer()
        Button { NotificationCenter.default.post(name: .addProject, object: model.key) } label: {
          Image(systemName: "folder.badge.plus")
        }
        .help("Add project")
        Button(action: addServer) { Image(systemName: "server.rack") }.help("Add another server")
      }
      .buttonStyle(.borderless)
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
  }
}

struct ThreadRowView: View {
  let thread: ThreadRow
  var icon: String?

  var body: some View {
    HStack(spacing: 6) {
      if let icon { Image(systemName: icon).font(.caption2).foregroundStyle(.secondary) }
      Text(thread.title).lineLimit(1).fontWeight(thread.unread ? .semibold : .regular)
      Spacer(minLength: 0)
      if thread.subagents > 0 {
        Label("\(thread.subagents)", systemImage: "arrow.triangle.branch").font(.caption2)
          .foregroundStyle(.purple).labelStyle(.titleAndIcon).help("\(thread.subagents) subagents")
      }
      if let color = Self.color(thread) {
        Circle().fill(color).frame(width: 7, height: 7).help(Self.label(thread))
      }
    }
  }

  /// Static dots only: continuously repainting indicators cost GPU all day.
  static func color(_ thread: ThreadRow) -> Color? {
    switch thread.status {
    case "working": .blue
    case "approval", "input": .orange
    case "failed": .red
    case "limited": .purple
    case "waiting": .gray
    default: thread.unread ? .accentColor : nil
    }
  }

  static func label(_ thread: ThreadRow) -> String {
    switch thread.status {
    case "working": "Working"
    case "approval": "Needs approval"
    case "input": "Needs your answer"
    case "failed": "Failed"
    case "limited": "Usage limit reached"
    case "waiting": "Waiting"
    default: "Finished — not viewed yet"
    }
  }
}

struct ThreadView: View {
  let model: ThreadModel
  let providers: [ProviderOption]
  var openThread: (String) -> Void = { _ in }
  var sourceControl: () -> SourceControlModel? = { nil }
  var terminal: () -> TerminalModel? = { nil }
  @State private var shell: TerminalModel?
  @State private var showingPreview = false
  var assist = ComposerAssist()
  @State private var showingSide = false
  @Environment(\.keybindings) private var bindings
  @State private var git: SourceControlModel?
  @State private var finding = false
  @State private var findQuery = ""
  @State private var found = ThreadModel.FindResult()
  /// Rows rendered from the end. A bottom-anchored LazyVStack measures every
  /// row above the viewport, so long threads open in time proportional to
  /// their length; a window keeps that work constant.
  @State private var window = ThreadView.page
  /// Follow streamed growth only while the reader is at the bottom, so scrolling
  /// up to read earlier output is never yanked back down.
  @State private var atBottom = true
  @State private var diffTarget: DiffTarget?
  @State private var restoring: (checkpointId: String, files: Bool)?

  static let page = Int(ProcessInfo.processInfo.environment["T3_WINDOW"] ?? "") ?? 60

  var body: some View {
    VStack(spacing: 0) {
      if finding {
        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Find in thread", text: $findQuery)
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { found = await model.find(findQuery, index: found.entryId == nil ? 0 : found.index + 1) } }
          Text(found.total == 0 ? (findQuery.isEmpty ? "" : "No matches") : "\(found.index + 1) of \(found.total)")
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
          Button { Task { found = await model.find(findQuery, index: max(0, found.index - 1)) } } label: { Image(systemName: "chevron.up") }
            .disabled(found.total == 0)
          Button { Task { found = await model.find(findQuery, index: (found.index + 1) % max(found.total, 1)) } } label: { Image(systemName: "chevron.down") }
            .disabled(found.total == 0)
          Button("Done") {
            finding = false
            found = ThreadModel.FindResult()
          }
          .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .padding(8)
        .background(.bar)
        .task(id: findQuery) {
          try? await Task.sleep(for: .milliseconds(250))
          if Task.isCancelled { return }
          found = await model.find(findQuery, index: 0)
        }
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            if model.rows.count > window || model.hasMoreHistory {
              ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                .onAppear {
                  let anchor = model.rows.suffix(window).first?.id
                  Task {
                    // Everything loaded is already on screen: page in older history.
                    if model.rows.count <= window { await model.loadEarlier() }
                    window += ThreadView.page
                    if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                  }
                }
            }
            ForEach(model.rows.suffix(window)) { row in
              if let checkpointId = row.checkpointId {
                RowView(row: row).id(row.id)
                  .onTapGesture { diffTarget = DiffTarget(checkpointId: checkpointId, title: row.title) }
                  .contextMenu {
                    Button("Show changes") { diffTarget = DiffTarget(checkpointId: checkpointId, title: row.title) }
                    Divider()
                    if model.hasWorktree {
                      Button("Restore conversation and files…") { restoring = (checkpointId, true) }
                        .disabled(model.running)
                    }
                    Button("Restore conversation only…") { restoring = (checkpointId, false) }
                      .disabled(model.running)
                  }
                  .help("Click to see this turn's changes")
              } else if row.hasOutput {
                CommandRowView(row: row, thread: model).id(row.id)
              } else if row.kind == .subagent {
                SubagentRowView(row: row, open: openThread).id(row.id)
              } else if row.kind == .plan, let planId = row.planId {
                PlanRowView(row: row) {
                  Task { await model.implementPlan(planId: planId, markdown: row.body) }
                } inNewThread: {
                  Task { if let id = await model.implementPlanInNewThread(planId: planId, markdown: row.body) { openThread(id) } }
                }
                .id(row.id)
              } else if row.kind == .assistant, row.completed, !model.running {
                RowView(row: row).id(row.id)
                  .contextMenu {
                    Button("Fork from here") {
                      Task { if let id = await model.fork(runId: row.runId) { openThread(id) } }
                    }
                  }
              } else {
                RowView(row: row).id(row.id)
              }
            }
          }
          .padding(16)
        }
        .defaultScrollAnchor(.bottom)
        // The bottom anchor places the first load; follow only rows that
        // arrive later, so opening a thread lays out once.
        .onChange(of: model.rows.last?.id) { previous, last in
          if previous != nil, let last { proxy.scrollTo(last, anchor: .bottom) }
        }
        .onChange(of: model.rows.last?.revision) {
          if atBottom, let last = model.rows.last?.id { proxy.scrollTo(last, anchor: .bottom) }
        }
        .onChange(of: found.entryId) { _, entry in
          guard let entry, let position = model.rows.firstIndex(where: { $0.id == entry }) else { return }
          window = max(window, model.rows.count - position)
          DispatchQueue.main.async { proxy.scrollTo(entry, anchor: .center) }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 48
        } action: { _, isAtBottom in
          atBottom = isAtBottom
        }
      }
      if let error = model.error {
        Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal).lineLimit(3)
      }
      ForEach(model.pendingRequests) { request in
        PendingRequestView(request: request, thread: model)
      }
      if !model.queue.queued.isEmpty {
        QueueView(thread: model)
      }
      if let shell {
        Divider()
        TerminalPanel(model: shell) { self.shell = nil }
      }
      // `T3_TERMINAL_INPUT` opens the terminal and types into it, for scripted checks.
      Color.clear.frame(height: 0).task(id: model.rows.count) {
        if shell == nil, Debug.environment["T3_TERMINAL_INPUT"] != nil { shell = terminal() }
      }
      Divider()
      ComposerView(
        settings: model.settings, providers: providers, running: model.running, assist: assist,
        onSend: { text, images in Task { await model.send(text, images: images) } },
        onQueue: { text in Task { await model.enqueue(text) } },
        onStop: { Task { await model.interrupt() } },
        onModelSelection: { selection in Task { await model.setModelSelection(selection) } },
        onRuntimeMode: { mode in Task { await model.setRuntimeMode(mode) } },
        onInteractionMode: { mode in Task { await model.setInteractionMode(mode) } })
    }
    .navigationTitle(model.deleted ? "Deleted thread" : model.title)
    .modifier(PreviewHost(threadId: model.threadId, shown: $showingPreview))
    .background {
      Button("") { finding = true }
        .shortcut("chat.find", bindings, fallback: KeyboardShortcut("f", modifiers: .command)).hidden()
    }
    .toolbar {
      if let parent = model.parentThreadId {
        Button { openThread(parent) } label: { Label("Parent thread", systemImage: "arrow.turn.left.up") }
          .help("Open the thread this one came from")
      }
      Button { shell = shell == nil ? terminal() : nil } label: {
        Label("Terminal", systemImage: "terminal")
      }
      .shortcut("terminal.toggle", bindings, fallback: KeyboardShortcut("j", modifiers: .command))
      .help("Toggle the thread's terminal (⌘J)")
      Button { showingPreview.toggle() } label: {
        Label("Browser", systemImage: "globe")
      }
      .shortcut("preview.toggle", bindings, fallback: KeyboardShortcut("j", modifiers: [.command, .shift]))
      .help("Toggle the thread's browser (⇧⌘J)")
      Button { git = sourceControl() } label: {
        Label("Source control", systemImage: "arrow.triangle.branch")
      }
      .help("Branch, changes, commit, push and pull requests")
      .popover(isPresented: Binding(get: { git != nil }, set: { if !$0 { git = nil } })) {
        if let git { SourceControlView(model: git, thread: model) }
      }
      Button { showingSide = true } label: {
        Label("Side questions", systemImage: "bubble.left.and.bubble.right")
      }
      .help("Ask a side question without interrupting the thread")
      .popover(isPresented: $showingSide) { SideQuestionsView(thread: model) }
      Button {
        diffTarget = DiffTarget(checkpointId: nil, title: "All changes in this thread")
      } label: {
        Label("Changes", systemImage: "plusminus")
      }
      .disabled(model.checkpoints.isEmpty)
      .help("Show every change this thread made")
    }
    .onChange(of: model.checkpoints.count) {
      // `T3_OPEN_DIFF=latest` opens the newest checkpoint's diff, for screenshots.
      if Debug.environment["T3_OPEN_DIFF"] == "latest", diffTarget == nil,
        let latest = model.checkpoints.max(by: { $0.value.turnCount < $1.value.turnCount })
      {
        diffTarget = DiffTarget(checkpointId: latest.key, title: "Turn \(latest.value.turnCount) changes")
      }
    }
    .sheet(item: $diffTarget) { target in
      DiffView(thread: model, target: target) { diffTarget = nil }
    }
    .confirmationDialog(
      restoring?.files == true ? "Restore conversation and files?" : "Restore conversation only?",
      isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })
    ) {
      Button("Restore", role: .destructive) {
        if let restoring { Task { await model.restore(checkpointId: restoring.checkpointId, restoreFiles: restoring.files) } }
        restoring = nil
      }
    } message: {
      Text(
        restoring?.files == true
          ? "Turns after this checkpoint are rolled back, and the workspace files return to this point."
          : "Turns after this checkpoint are rolled back. Workspace files are left as they are.")
    }
  }
}

struct DiffTarget: Identifiable {
  let checkpointId: String?
  let title: String
  var id: String { checkpointId ?? "thread" }
}

struct DiffView: View {
  let thread: ThreadModel
  let target: DiffTarget
  let close: () -> Void
  @State private var files: [DiffFile]?
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(target.title).font(.headline)
        if let files {
          Text("\(files.count) file\(files.count == 1 ? "" : "s") · +\(files.reduce(0) { $0 + $1.additions }) −\(files.reduce(0) { $0 + $1.deletions })")
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Done", action: close).keyboardShortcut(.cancelAction)
      }
      .padding()
      Divider()
      if let error {
        Text(error).foregroundStyle(.red).padding()
      } else if let files {
        DiffFilesView(files: files)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minWidth: 760, minHeight: 520)
    .task {
      do {
        files = DiffFile.parse(try await thread.diff(checkpointId: target.checkpointId))
      } catch {
        self.error = "Could not load the diff: \(error)"
      }
    }
  }
}

/// Parsed unified diff, one pinned header per file.
struct DiffFilesView: View {
  let files: [DiffFile]

  var body: some View {
    if files.isEmpty {
      ContentUnavailableView("No changes", systemImage: "checkmark.circle")
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
          ForEach(files) { file in
            Section {
              ForEach(file.lines) { line in DiffLineView(line: line) }
            } header: {
              HStack {
                Text(file.path).font(.callout.monospaced().bold())
                Text("+\(file.additions)").foregroundStyle(.green)
                Text("−\(file.deletions)").foregroundStyle(.red)
                Spacer()
              }
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(.bar)
            }
          }
        }
      }
    }
  }
}

struct DiffLineView: View {
  let line: DiffFile.Line

  var body: some View {
    Text(line.text.isEmpty ? " " : line.text)
      .font(.system(size: 12, design: .monospaced))
      .foregroundStyle(line.kind == .hunk ? Color.blue : Color.primary)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(background)
      .textSelection(.enabled)
  }

  private var background: Color {
    switch line.kind {
    case .added: .green.opacity(0.14)
    case .removed: .red.opacity(0.14)
    case .hunk: .blue.opacity(0.06)
    default: .clear
    }
  }
}

struct DraftView: View {
  @Bindable var model: AppModel
  let projectId: String

  var body: some View {
    VStack(spacing: 0) {
      ContentUnavailableView(
        "New thread", systemImage: "square.and.pencil",
        description: Text("in \(model.project(projectId)?["title"]?.string ?? "project")"))
      HStack(spacing: 10) {
        Picker("Workspace", selection: $model.draftUsesWorktree) {
          Text("Project folder").tag(false)
          Text("New worktree").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .disabled(model.draftBranches.isEmpty)
        if model.draftUsesWorktree, !model.draftBranches.isEmpty {
          Picker("from", selection: Binding(get: { model.draftBaseRef ?? "" }, set: { model.draftBaseRef = $0 })) {
            ForEach(model.draftBranches, id: \.self) { Text($0).tag($0) }
          }
          .fixedSize()
        }
        Spacer()
      }
      .controlSize(.small)
      .padding(.horizontal, 12)
      .padding(.bottom, 8)
      Divider()
      ComposerView(
        settings: model.draftSettings, providers: model.providers, running: false,
        assist: model.composerAssist(projectId: projectId, cwd: nil),
        onSend: { text, images in Task { await model.launchDraft(text: text, images: images) } },
        onStop: {},
        onModelSelection: { model.draftSettings.modelSelection = $0 },
        onRuntimeMode: { model.draftSettings.runtimeMode = $0 },
        onInteractionMode: { model.draftSettings.interactionMode = $0 })
    }
    .navigationTitle("New thread")
  }
}

struct ComposerView: View {
  let settings: ComposerSettings?
  let providers: [ProviderOption]
  let running: Bool
  var assist = ComposerAssist()
  let onSend: (String, [ImageDraft]) -> Void
  var onQueue: ((String) -> Void)? = nil
  let onStop: () -> Void
  let onModelSelection: (JSON) -> Void
  let onRuntimeMode: (String) -> Void
  let onInteractionMode: (String) -> Void
  @State private var draft = ""
  @State private var images: [ImageDraft] = []
  @State private var rejected: String?
  @State private var suggestions: [ComposerSuggestion] = []
  @State private var pasteMonitor: Any?
  @Environment(\.keybindings) private var bindings
  @State private var selected = 0
  @State private var corpus: [String] = []
  @State private var showingHistory = false
  @State private var historyQuery = ""

  private var completion: String? {
    ComposerTokens.activeToken(draft) == nil ? ComposerTokens.completion(corpus, typed: draft) : nil
  }

  private var canSend: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !images.isEmpty || rejected != nil {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(images) { image in
              HStack(spacing: 4) {
                if image.isImage, let preview = NSImage(data: image.data) {
                  Image(nsImage: preview).resizable().scaledToFill().frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Text(image.name).lineLimit(1).font(.caption)
                Button { images.removeAll { $0.id == image.id } } label: { Image(systemName: "xmark.circle.fill") }
                  .buttonStyle(.borderless)
              }
              .padding(4)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            if let rejected { Text(rejected).font(.caption).foregroundStyle(.red) }
          }
        }
      }
      if !suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(suggestions.prefix(8).enumerated()), id: \.element.id) { index, suggestion in
            Button { accept(suggestion) } label: {
              HStack {
                Text(suggestion.label).font(.callout.monospaced()).lineLimit(1)
                Text(suggestion.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
              }
              .padding(.horizontal, 8).padding(.vertical, 3)
              .background(index == selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
          }
        }
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
      }
      TextField("Ask anything", text: $draft, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...10)
        .onSubmit(send)
        .onKeyPress(.tab) {
          if let suggestion = suggestions[safe: selected] {
            accept(suggestion)
            return .handled
          }
          if let completion {
            draft += completion
            return .handled
          }
          return .ignored
        }
        .onKeyPress(.downArrow) {
          guard !suggestions.isEmpty else { return .ignored }
          selected = min(selected + 1, min(suggestions.count, 8) - 1)
          return .handled
        }
        .onKeyPress(.upArrow) {
          guard !suggestions.isEmpty else { return .ignored }
          selected = max(selected - 1, 0)
          return .handled
        }
        .onKeyPress(.escape) {
          guard !suggestions.isEmpty else { return .ignored }
          suggestions = []
          return .handled
        }
      if let completion {
        Text("Tab: …\(completion)").font(.caption).foregroundStyle(.tertiary).lineLimit(1)
      }
      HStack(spacing: 10) {
        Button { pickImages() } label: { Image(systemName: "paperclip") }
          .buttonStyle(.borderless)
          .help("Attach files or images (or drop or paste them here)")
        if let settings {
          Menu(settings.label(in: providers)) {
            ForEach(providers) { provider in
              Menu(provider.ready ? provider.name : "\(provider.name) (unavailable)") {
                ForEach(provider.models) { model in
                  Button {
                    onModelSelection(["instanceId": .string(provider.id), "model": .string(model.id)])
                  } label: {
                    if provider.id == settings.instanceId, model.id == settings.model {
                      Label(model.name, systemImage: "checkmark")
                    } else {
                      Text(model.name)
                    }
                  }
                }
              }
              .disabled(!provider.ready)
            }
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          let descriptors = settings.descriptors(in: providers)
          if !descriptors.isEmpty {
            Menu {
              ForEach(descriptors) { descriptor in
                if let choices = descriptor.choices {
                  Picker(
                    descriptor.label,
                    selection: Binding(
                      get: { settings.value(of: descriptor).string ?? "" },
                      set: { onModelSelection(settings.setting(option: descriptor.id, to: .string($0))) })
                  ) {
                    ForEach(choices, id: \.id) { Text($0.label).tag($0.id) }
                  }
                } else {
                  Toggle(
                    descriptor.label,
                    isOn: Binding(
                      get: { settings.value(of: descriptor).bool ?? false },
                      set: { onModelSelection(settings.setting(option: descriptor.id, to: .bool($0))) }))
                }
              }
            } label: {
              Image(systemName: "slider.horizontal.3")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Model options")
          }
          Picker("Access", selection: Binding(get: { settings.runtimeMode }, set: onRuntimeMode)) {
            ForEach(ComposerSettings.runtimeModes, id: \.id) { Text($0.label).tag($0.id) }
          }
          .pickerStyle(.menu)
          .labelsHidden()
          .fixedSize()
          Toggle(
            "Plan",
            isOn: Binding(
              get: { settings.interactionMode == "plan" },
              set: { onInteractionMode($0 ? "plan" : "default") })
          )
          .toggleStyle(.button)
        }
        Spacer()
        if running {
          Button("Stop", action: onStop).help("Stop (Thread menu)")
          if let onQueue {
            Button("Queue") {
              let text = draft
              guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
              draft = ""
              onQueue(text)
            }
            .keyboardShortcut(.return, modifiers: [.command, .option])
            .help("Send after the current turn (⌥⌘↩)")
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
        Button("Send", action: send)
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(!canSend)
      }
      .controlSize(.small)
    }
    .padding(12)
    .task(id: draft) { await updateSuggestions() }
    .onAppear {
      pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "v",
          NSApp.keyWindow?.firstResponder is NSTextView, pasteAttachments()
        else { return event }
        return nil
      }
    }
    .onDisappear {
      if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
      pasteMonitor = nil
    }
    .task { corpus = await assist.recentPrompts() }
    .background {
      Button("") { showingHistory = true }
        .shortcut("composer.searchPromptHistory", bindings, fallback: KeyboardShortcut("r", modifiers: .control)).hidden()
    }
    .popover(isPresented: $showingHistory) {
      VStack(alignment: .leading, spacing: 6) {
        TextField("Search past prompts", text: $historyQuery).textFieldStyle(.roundedBorder)
        List(ComposerTokens.search(corpus, query: historyQuery, limit: 30), id: \.self) { prompt in
          Button {
            draft = prompt
            showingHistory = false
          } label: { Text(prompt).lineLimit(2) }
          .buttonStyle(.plain)
        }
      }
      .padding(10)
      .frame(width: 460, height: 340)
    }
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
      for provider in providers {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          guard let url else { return }
          Task { @MainActor in add(url) }
        }
      }
      return true
    }
  }

  private func accept(_ suggestion: ComposerSuggestion) {
    guard let token = ComposerTokens.activeToken(draft) else { return }
    draft.replaceSubrange(token.range, with: suggestion.insert)
    suggestions = []
    selected = 0
  }

  private func updateSuggestions() async {
    guard let token = ComposerTokens.activeToken(draft) else {
      suggestions = []
      return
    }
    let query = token.query.lowercased()
    let provider = providers.first { $0.id == settings?.instanceId }
    var next: [ComposerSuggestion] = []
    switch token.sigil {
    case "@":
      try? await Task.sleep(for: .milliseconds(120))
      if Task.isCancelled { return }
      next = await assist.searchFiles(token.query).map {
        ComposerSuggestion(id: $0, label: $0, detail: "", insert: ComposerTokens.mention($0))
      }
    case "$":
      next = (provider?.skills ?? []).filter { query.isEmpty || $0.name.lowercased().contains(query) }.map {
        ComposerSuggestion(id: $0.name, label: "$\($0.name)", detail: $0.detail, insert: "$\($0.name) ")
      }
    default:
      next = (provider?.commands ?? []).filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }.map {
        ComposerSuggestion(id: $0.name, label: "/\($0.name)", detail: $0.detail, insert: "/\($0.name) ")
      }
    }
    if Task.isCancelled { return }
    suggestions = next
    selected = 0
  }

  private func add(_ url: URL) {
    if let image = ImageDraft(url: url) {
      images.append(image)
      rejected = nil
    } else {
      rejected = "\(url.lastPathComponent) is too large (images ≤10 MB, files ≤50 MB)"
    }
  }

  private func pickImages() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.item]
    if panel.runModal() == .OK { panel.urls.forEach(add) }
  }

  /// ⌘V with an image or files on the clipboard attaches them; text pastes as usual.
  private func pasteAttachments() -> Bool {
    let board = NSPasteboard.general
    if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    {
      urls.forEach(add)
      return true
    }
    guard board.string(forType: .string) == nil else { return false }
    if let png = board.data(forType: .png) {
      images.append(ImageDraft(name: "Pasted image.png", mimeType: "image/png", data: png))
      return true
    }
    if let tiff = board.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:])
    {
      images.append(ImageDraft(name: "Pasted image.png", mimeType: "image/png", data: png))
      return true
    }
    return false
  }

  private func send() {
    guard canSend else { return }
    let (text, attached) = (draft, images)
    draft = ""
    images = []
    rejected = nil
    onSend(text, attached)
  }
}

struct PendingRequestView: View {
  let request: PendingRequest
  let thread: ThreadModel
  @State private var selections: [String: Set<String>] = [:]
  @State private var custom: [String: String] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch request.kind {
      case .approval(let kind, let prompt, let options):
        Label(Self.title(kind), systemImage: "hand.raised").font(.headline)
        Text(prompt).font(.callout.monospaced()).textSelection(.enabled).lineLimit(12)
        HStack {
          ForEach(options) { option in
            Button(option.label) { Task { await thread.respond(to: request.id, decision: option.decision) } }
              .buttonStyle(.bordered)
              .tint(option.decision == "decline" || option.decision == "cancel" ? .red : nil)
          }
        }
      case .input(let questions):
        Label("The agent has a question", systemImage: "questionmark.bubble").font(.headline)
        ForEach(questions) { question in
          VStack(alignment: .leading, spacing: 6) {
            Text(question.header).font(.subheadline.bold())
            Text(question.question).font(.callout)
            ForEach(question.options) { option in
              Toggle(isOn: binding(question, option.value)) {
                VStack(alignment: .leading) {
                  Text(option.label)
                  if !option.description.isEmpty {
                    Text(option.description).font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
              .toggleStyle(.checkbox)
            }
            if question.allowCustomAnswer {
              TextField("Other answer", text: Binding(get: { custom[question.id] ?? "" }, set: { custom[question.id] = $0 }))
                .textFieldStyle(.roundedBorder)
            }
          }
        }
        HStack {
          Button("Submit") { Task { await submit(questions) } }
            .buttonStyle(.borderedProminent)
            .disabled(answers(questions) == nil)
          Button("Dismiss") { Task { await thread.dismiss(request: request.id) } }
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    .padding(.horizontal, 12)
    .padding(.top, 8)
  }

  static func title(_ kind: String) -> String {
    switch kind {
    case "command": "Run this command?"
    case "file-change": "Apply these file changes?"
    case "file-read": "Read this file?"
    default: "Permission requested"
    }
  }

  private func binding(_ question: PendingRequest.Question, _ value: String) -> Binding<Bool> {
    Binding(
      get: { selections[question.id]?.contains(value) == true },
      set: { on in
        var set = question.multiSelect ? selections[question.id] ?? [] : []
        if on { set.insert(value) } else { set.remove(value) }
        selections[question.id] = set
        if on { custom[question.id] = "" }
      })
  }

  /// apps/web/src/pendingUserInput.ts `resolvePendingUserInputAnswer`: free
  /// text wins, then selected option values; every question needs an answer.
  private func answers(_ questions: [PendingRequest.Question]) -> [String: JSON]? {
    var result: [String: JSON] = [:]
    for question in questions {
      let text = (custom[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let picked = question.options.map(\.value).filter { selections[question.id]?.contains($0) == true }
      if question.allowCustomAnswer, !text.isEmpty {
        result[question.id] = .string(text)
      } else if question.multiSelect, !picked.isEmpty {
        result[question.id] = .array(picked.map(JSON.string))
      } else if let first = picked.first {
        result[question.id] = .string(first)
      } else {
        return nil
      }
    }
    return result
  }

  private func submit(_ questions: [PendingRequest.Question]) async {
    guard let answers = answers(questions) else { return }
    await thread.answer(request: request.id, answers: answers)
  }
}

struct RowView: View {
  let row: TranscriptRow

  var body: some View {
    switch row.kind {
    case .user:
      VStack(alignment: .trailing, spacing: 6) {
        if !row.attachments.isEmpty {
          HStack(spacing: 6) {
            Spacer(minLength: 80)
            ForEach(row.attachments) { AttachmentThumb(attachment: $0) }
          }
        }
        if !row.body.isEmpty {
          HStack {
            Spacer(minLength: 80)
            Text(row.body)
              .textSelection(.enabled)
              .padding(10)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
          }
        }
      }
    case .assistant:
      MarkdownView(text: row.body)
    case .reasoning:
      Text(row.body.isEmpty ? "Thinking…" : row.body)
        .font(.callout).italic().foregroundStyle(.secondary).lineLimit(row.streaming ? nil : 3)
    case .tool, .notice:
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(2)
        if !row.body.isEmpty { Text(row.body).font(.callout).foregroundStyle(.secondary) }
      }
    case .error:
      Text(row.body).foregroundStyle(.red).textSelection(.enabled)
    case .todo:
      VStack(alignment: .leading, spacing: 4) {
        Text(row.title).font(.subheadline.bold())
        Text(row.body).font(.callout).textSelection(.enabled)
      }
      .padding(8)
      .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    case .subagent, .plan:
      Text(row.title).font(.callout)
    }
  }
}

/// Settings → Archived in the web client: archived threads by project, with
/// the way back out (unarchive) and permanent removal.
struct ArchivedThreadsView: View {
  let model: AppModel
  let close: () -> Void
  @State private var deleting: ThreadRow?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Archived threads").font(.headline)
        Spacer()
        Button("Done", action: close).keyboardShortcut(.cancelAction)
      }
      .padding()
      Divider()
      if let sections = model.archived {
        if sections.isEmpty {
          ContentUnavailableView("No archived threads", systemImage: "archivebox")
        } else {
          List {
            ForEach(sections) { section in
              Section(section.title) {
                ForEach(section.active) { thread in
                  HStack {
                    Text(thread.title).lineLimit(1)
                    Spacer()
                    Button("Open") {
                      model.open(threadId: thread.threadId)
                      close()
                    }
                    Button("Unarchive") { Task { await model.perform(.unarchive, threadId: thread.threadId) } }
                    Button("Delete…", role: .destructive) { deleting = thread }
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
    .frame(minWidth: 520, minHeight: 420)
    .task { await model.loadArchived() }
    .confirmationDialog(
      "Delete “\(deleting?.title ?? "")”?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button("Delete", role: .destructive) {
        if let thread = deleting { Task { await model.perform(.delete, threadId: thread.threadId) } }
        deleting = nil
      }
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
    VStack(alignment: .leading, spacing: 4) {
      Button {
        expanded.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
          Text(row.title).font(.callout.monospaced()).lineLimit(expanded ? nil : 2)
        }
        .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      if expanded {
        ScrollView {
          Text(output.isEmpty ? (running ? "Waiting for output…" : "No output") : output)
            .font(.system(size: 11, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .padding(8)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 260)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        if let failed { Text(failed).font(.caption).foregroundStyle(.red) }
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

/// Messages waiting behind the active turn (QueuedRunsControl.tsx).
struct QueueView: View {
  let thread: ThreadModel
  @State private var editing: String?
  @State private var editText = ""

  var body: some View {
    let queue = thread.queue
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label("Queued (\(queue.queued.count))", systemImage: "text.line.last.and.arrowtriangle.forward")
          .font(.subheadline.bold())
        Spacer()
        if queue.isHeld {
          Text("Paused").foregroundStyle(.orange).font(.caption)
          Button("Resume") { Task { await thread.resumeQueue() } }
        }
      }
      ForEach(Array(queue.queued.enumerated()), id: \.element.id) { index, entry in
        HStack(alignment: .top, spacing: 6) {
          if editing == entry.runId {
            TextField("Message", text: $editText, axis: .vertical)
              .textFieldStyle(.roundedBorder)
              .lineLimit(1...6)
            Button("Save") {
              let text = editText
              editing = nil
              Task { await thread.editQueued(entry.runId, text: text) }
            }
            Button("Cancel") { editing = nil }
          } else {
            Text(entry.text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if queue.canReorder {
              Button { Task { await thread.moveQueued(entry.runId, before: index > 0 ? queue.queued[index - 1].runId : nil) } } label: {
                Image(systemName: "arrow.up")
              }
              .disabled(index == 0)
              .help("Move up")
              Button {
                Task { await thread.moveQueued(entry.runId, before: index + 2 < queue.queued.count ? queue.queued[index + 2].runId : nil) }
              } label: {
                Image(systemName: "arrow.down")
              }
              .disabled(index == queue.queued.count - 1)
              .help("Move down")
            }
            if queue.canPromoteToSteer {
              Button("Steer now") { Task { await thread.promoteQueued(entry.runId) } }
            }
            Button("Edit") {
              editText = entry.text
              editing = entry.runId
            }
            Button(role: .destructive) { Task { await thread.cancelQueued(entry.runId) } } label: {
              Image(systemName: "xmark")
            }
            .help("Remove from queue")
          }
        }
        .buttonStyle(.borderless)
        .font(.callout)
      }
    }
    .padding(10)
    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    .padding(.horizontal, 12)
    .padding(.top, 8)
  }
}

struct SettingsView: View {
  let model: AppModel
  let state: AppState

  var body: some View {
    TabView {
      GeneralSettingsView(model: model).tabItem { Label("General", systemImage: "gearshape") }
      AppearanceSettingsView().tabItem { Label("Appearance", systemImage: "paintpalette") }
      ProvidersSettingsView(model: model).tabItem { Label("Providers", systemImage: "cpu") }
      SourceControlSettingsView(model: model).tabItem { Label("Source control", systemImage: "arrow.triangle.branch") }
      ProjectsSettingsView(model: model).tabItem { Label("Projects", systemImage: "folder") }
      IntegrationsSettingsView(model: model).tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
      UsageSettingsView(model: model).tabItem { Label("Usage", systemImage: "chart.bar") }
      ScheduledTasksView(model: model).tabItem { Label("Scheduled", systemImage: "clock.arrow.circlepath") }
      KeybindingsSettingsView(model: model).tabItem { Label("Keybindings", systemImage: "keyboard") }
      ConnectionsSettingsView(model: model).tabItem { Label("Connections", systemImage: "iphone.and.arrow.forward") }
      StorageSettingsView(model: model).tabItem { Label("Storage", systemImage: "internaldrive") }
      DiagnosticsSettingsView(model: model).tabItem { Label("Diagnostics", systemImage: "stethoscope") }
      ServerSettingsView(model: model, state: state).tabItem { Label("Server", systemImage: "server.rack") }
    }
    .frame(width: 1040, height: 620)
    .task { await model.reloadConfig() }
  }
}

struct ProvidersSettingsView: View {
  let model: AppModel
  @State private var paths: [String: String] = [:]

  var body: some View {
    List {
      ForEach(model.config["providers"]?.array ?? [], id: \.self) { provider in
        let id = provider["instanceId"]?.string ?? ""
        let driver = provider["driver"]?.string ?? id
        let enabled = provider["enabled"]?.bool ?? false
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Toggle(
              isOn: Binding(
                get: { enabled },
                set: { value in Task { await model.updateProvider(id, driver: driver, enabled: value) } })
            ) {
              Text(provider["displayName"]?.string ?? id).font(.headline)
            }
            .toggleStyle(.switch)
            Spacer()
            Text(Self.statusLabel(provider)).font(.caption)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Self.statusColor(provider).opacity(0.18), in: Capsule())
            Button { Task { await model.refreshProvider(id) } } label: { Image(systemName: "arrow.clockwise") }
              .buttonStyle(.borderless)
              .help("Check again")
          }
          Text(Self.details(provider)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
          ProviderModelsDisclosure(model: model, instanceId: id, driver: driver)
          if let message = provider["message"]?.string {
            Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled)
          }
          HStack {
            TextField(
              "Binary path (default: \(driver))",
              text: Binding(
                get: { paths[id] ?? model.serverSettings["providerInstances"]?[id]?["config"]?["binaryPath"]?.string ?? "" },
                set: { paths[id] = $0 }))
            .textFieldStyle(.roundedBorder)
            .font(.caption.monospaced())
            if let edited = paths[id] {
              Button("Save") {
                Task {
                  await model.updateProvider(id, driver: driver, binaryPath: .some(edited))
                  paths[id] = nil
                }
              }
            }
          }
          .controlSize(.small)
        }
        .padding(.vertical, 4)
      }
    }
  }

  static func statusLabel(_ provider: JSON) -> String {
    if provider["enabled"]?.bool == false { return "Disabled" }
    if provider["installed"]?.bool == false { return "Not installed" }
    switch provider["status"]?.string {
    case "ready": return provider["auth"]?["status"]?.string == "unauthenticated" ? "Signed out" : "Ready"
    case let status?: return status.capitalized
    default: return "Unknown"
    }
  }

  static func statusColor(_ provider: JSON) -> Color {
    switch statusLabel(provider) {
    case "Ready": .green
    case "Disabled", "Unknown": .gray
    default: .orange
    }
  }

  static func details(_ provider: JSON) -> String {
    [
      provider["driver"]?.string,
      provider["version"]?.string.map { "v\($0)" },
      provider["auth"]?["label"]?.string ?? provider["auth"]?["email"]?.string,
      (provider["models"]?.array?.count).map { "\($0) models" },
    ]
    .compactMap { $0 }
    .joined(separator: " · ")
  }
}

struct ServerSettingsView: View {
  let model: AppModel
  let state: AppState
  @State private var confirmingForget = false

  var body: some View {
    Form {
      LabeledContent("Server", value: model.config["environment"]?["label"]?.string ?? "—")
      LabeledContent("Version", value: model.config["environment"]?["serverVersion"]?.string ?? "—")
      LabeledContent("Working directory", value: model.config["cwd"]?.string ?? "—")
      LabeledContent("Connection") {
        switch model.phase {
        case .live: Text("Connected").foregroundStyle(.green)
        case .connecting: Text("Connecting…")
        case .needsPairing: Text("Not paired")
        case .failed(let message): Text(message).foregroundStyle(.red)
        }
      }
      Button("Forget this server…", role: .destructive) { confirmingForget = true }
    }
    .formStyle(.grouped)
    .confirmationDialog("Forget this server?", isPresented: $confirmingForget) {
      Button("Forget", role: .destructive) { state.remove(model) }
    } message: {
      Text("The saved credential is removed. You will need a new pairing link to reconnect.")
    }
  }
}

/// ⌘K: jump to a thread by title or content, or run an action.
struct CommandPaletteView: View {
  let model: AppModel
  let close: () -> Void
  @State private var query = ""
  @State private var serverMatches: [AppModel.SearchMatch] = []
  @Environment(\.openSettings) private var openSettings

  private var titleMatches: [(id: String, title: String, project: String)] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    let all = model.threadTitles
    guard !needle.isEmpty else { return Array(all.prefix(8)) }
    return Array(all.filter { $0.title.lowercased().contains(needle) }.prefix(12))
  }

  private var actions: [(title: String, run: () -> Void)] {
    var list: [(String, () -> Void)] = model.sections.map { section in
      ("New thread in \(section.title)", { model.startDraft(projectId: section.id) })
    }
    list.append(("Archived threads…", { NotificationCenter.default.post(name: .showArchived, object: nil) }))
    list.append(("Pull requests…", { NotificationCenter.default.post(name: .showPullRequests, object: nil) }))
    list.append(("Settings…", { openSettings() }))
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return needle.isEmpty ? list : list.filter { $0.0.lowercased().contains(needle) }
  }

  var body: some View {
    VStack(spacing: 0) {
      TextField("Search threads or run a command", text: $query)
        .textFieldStyle(.plain)
        .font(.title3)
        .padding(14)
        .onSubmit(openFirst)
      Divider()
      List {
        if !titleMatches.isEmpty {
          Section("Threads") {
            ForEach(titleMatches, id: \.id) { match in
              Button { open(match.id) } label: {
                HStack {
                  Text(match.title).lineLimit(1)
                  Spacer()
                  Text(match.project).foregroundStyle(.secondary).font(.caption)
                }
              }
              .buttonStyle(.plain)
            }
          }
        }
        if !serverMatches.isEmpty {
          Section("In messages") {
            ForEach(serverMatches) { match in
              Button { open(match.threadId) } label: {
                VStack(alignment: .leading, spacing: 2) {
                  Text(match.title).lineLimit(1)
                  Text(match.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
              }
              .buttonStyle(.plain)
            }
          }
        }
        if !actions.isEmpty {
          Section("Actions") {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
              Button(action.title) {
                close()
                action.run()
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .frame(width: 560, height: 420)
    .task(id: query) {
      // Wait for a pause in typing before asking the server.
      try? await Task.sleep(for: .milliseconds(220))
      if Task.isCancelled { return }
      serverMatches = await model.searchThreads(query)
    }
    .onExitCommand(perform: close)
  }

  private func open(_ id: String) {
    close()
    model.open(threadId: id)
  }

  private func openFirst() {
    if let first = titleMatches.first {
      open(first.id)
    } else if let first = serverMatches.first {
      open(first.threadId)
    }
  }
}

extension Notification.Name {
  static let showArchived = Notification.Name("T3ShowArchived")
  static let showPullRequests = Notification.Name("T3ShowPullRequests")
  static let addProject = Notification.Name("T3AddProject")
}

extension Array {
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct SubagentRowView: View {
  let row: TranscriptRow
  let open: (String) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "arrow.triangle.branch").foregroundStyle(.purple)
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title).font(.callout).lineLimit(3)
        if !row.body.isEmpty { Text(row.body).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
      }
      Spacer()
      if let child = row.childThreadId {
        Button("Open") { open(child) }.buttonStyle(.borderless)
      }
    }
    .padding(8)
    .background(.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
  }
}

struct PlanRowView: View {
  let row: TranscriptRow
  let implement: () -> Void
  let inNewThread: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Proposed plan", systemImage: "list.bullet.clipboard").font(.subheadline.bold())
      MarkdownView(text: row.body)
      if !row.streaming {
        HStack {
          Button("Implement", action: implement).buttonStyle(.borderedProminent)
          Button("Implement in new thread", action: inNewThread)
        }
        .controlSize(.small)
      }
    }
    .padding(10)
    .background(.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
  }
}

/// Side questions: answered beside the thread, never interrupting it.
struct SideQuestionsView: View {
  let thread: ThreadModel
  @State private var question = ""
  @State private var replyingTo: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Side questions").font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if thread.sideThreads.isEmpty {
            Text("Ask something about this thread without interrupting it.").foregroundStyle(.secondary)
          }
          ForEach(thread.sideThreads, id: \.id) { side in
            VStack(alignment: .leading, spacing: 4) {
              ForEach(Array(side.messages.enumerated()), id: \.offset) { _, message in
                if message.role == "user" {
                  Text(message.text).bold()
                } else {
                  MarkdownView(text: message.text.isEmpty ? "…" : message.text)
                }
              }
              HStack {
                Button("Follow up") { replyingTo = side.id }
                Button("Delete", role: .destructive) { Task { await thread.deleteSide(side.id) } }
              }
              .buttonStyle(.borderless).font(.caption)
            }
            .padding(8)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
          }
        }
      }
      HStack {
        TextField(replyingTo == nil ? "Ask a side question" : "Follow up", text: $question)
          .textFieldStyle(.roundedBorder)
          .onSubmit(ask)
        Button("Ask", action: ask).disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(12)
    .frame(width: 440, height: 420)
  }

  private func ask() {
    let (text, side) = (question, replyingTo)
    question = ""
    replyingTo = nil
    Task { await thread.askSide(text, sideThreadId: side) }
  }
}

private struct KeybindingsKey: EnvironmentKey {
  static let defaultValue: [Keybinding] = []
}

private struct RpcConnectionKey: EnvironmentKey {
  static let defaultValue: RpcConnection? = nil
}

extension EnvironmentValues {
  var keybindings: [Keybinding] {
    get { self[KeybindingsKey.self] }
    set { self[KeybindingsKey.self] = newValue }
  }

  var rpcConnection: RpcConnection? {
    get { self[RpcConnectionKey.self] }
    set { self[RpcConnectionKey.self] = newValue }
  }
}

/// An attachment on a sent message: a thumbnail for images, a chip for files.
struct AttachmentThumb: View {
  let attachment: AttachmentRef
  @Environment(\.rpcConnection) private var connection
  @State private var image: NSImage?

  var body: some View {
    Group {
      if attachment.isImage {
        if let image {
          Image(nsImage: image).resizable().scaledToFill()
        } else {
          Rectangle().fill(.quaternary)
        }
      } else {
        Label(attachment.name, systemImage: "doc").font(.caption).lineLimit(1).padding(6)
      }
    }
    .frame(width: attachment.isImage ? 96 : nil, height: attachment.isImage ? 72 : nil)
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .background(.quaternary.opacity(attachment.isImage ? 0 : 0.6), in: RoundedRectangle(cornerRadius: 6))
    .help(attachment.name)
    .task {
      guard attachment.isImage, image == nil, let connection else { return }
      image = await AttachmentImages.image(id: attachment.id, name: attachment.name, mimeType: attachment.mimeType, connection: connection)
    }
  }
}

struct GeneralSettingsView: View {
  let model: AppModel
  @State private var workingShelf = ClientSettings.workingShelf
  @State private var notifications = ClientSettings.notifications
  @State private var grouping = ClientSettings.projectGrouping

  var body: some View {
    Form {
      Picker("Projects in the sidebar", selection: $grouping) {
        Text("Group by repository").tag("repository")
        Text("Group by repository path").tag("repository_path")
        Text("Keep separate").tag("separate")
      }
      .onChange(of: grouping) { _, value in
        ClientSettings.projectGrouping = value
        model.refreshSidebar()
      }
      Toggle("Group threads an agent is working on into a Working shelf", isOn: $workingShelf)
        .onChange(of: workingShelf) { _, value in
          ClientSettings.workingShelf = value
          model.refreshSidebar()
        }
      Toggle("Notify when a thread completes or needs you", isOn: $notifications)
        .onChange(of: notifications) { _, value in ClientSettings.notifications = value }
      GeneralServerSettingsSections(model: model)
      SettingsErrorRow(model: model)
    }
    .formStyle(.grouped)
  }
}

