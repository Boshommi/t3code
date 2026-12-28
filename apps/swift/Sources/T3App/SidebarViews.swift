import AppKit
import SwiftUI
import T3Core
import T3Net
import UniformTypeIdentifiers

struct PairingView: View {
  let state: AppState
  var done: (() -> Void)?
  @State private var link = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      if done == nil, case .failed = state.localBackend.phase {
        LocalServerSettingsView(backend: state.localBackend).padding(.bottom, 20)
      } else if done == nil, state.localBackend.phase != .off {
        LocalBackendStatus(backend: state.localBackend).padding(.bottom, 20)
      }
      Text("Connect to a T3 Code server").font(.ui(.title2).bold())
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
      SshConnectSection(state: state, done: done)
    }
    .padding(Zoom.px(32))
    .frame(maxWidth: Zoom.px(520))
  }

  private func connect() {
    Task {
      await state.pair(link)
      if state.pairingError == nil { done?() }
    }
  }
}

/// SidebarThreadHeader.tsx: the thread title filter plus add-project and new-thread.
/// `SidebarMenuButton size="icon"`: a muted glyph on a hover surface.
struct SidebarIconButton: View {
  let icon: String
  let label: String
  var size: CGFloat = 32
  var glyph: LucideGlyph.Kind?
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Group {
        if let glyph { LucideGlyph(kind: glyph).icon(size: Zoom.px(16)) } else { Image(systemName: icon).font(.scaled(14)) }
      }
        .foregroundStyle(hovered ? Theme.foreground : Theme.mutedForeground.opacity(0.75))
        .frame(width: Zoom.px(size), height: Zoom.px(size))
        .background(hovered ? Theme.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(label)
    .accessibilityLabel(label)
  }
}

/// Tier 2, Mail's message list: the selected source's threads, lazily, in a
/// native list. Each action goes to the environment that owns the row.
struct SidebarView: View {
  let state: AppState
  @AppStorage("sidebar.source") private var sourceRaw = "all"
  @State private var query = ""
  @State private var filter = ThreadListFilter.all
  /// "<shelf>|<section>" for shelves opened (snoozed, settled) or closed (working).
  @State private var shelfToggles: Set<String> = []
  @AppStorage("sidebar.toggledGroups") private var toggledGroups = ""
  @AppStorage("sidebar.excludedEnvironments") private var excludedEnvironments = ""
  @State private var showingArchived = false
  /// `T3_OPEN_PULL_REQUESTS=1` opens the list at launch, for scripted checks.
  @State private var showingPullRequests = Debug.environment["T3_OPEN_PULL_REQUESTS"] != nil
  @State private var hoverCard = ThreadHoverCard()

  private var source: SidebarSource { SidebarSource(raw: sourceRaw) }
  private var section: ProjectSection? {
    source.isSmartList ? nil : state.merged(source.projectIds)
  }

  /// One list item: a thread under its shelf, or a shelf's collapsible divider.
  private enum Item: Identifiable {
    case thread(ThreadRow, ThreadListSection)
    case group(ThreadGroup, ThreadListSection, members: [ThreadRow], collapsed: Bool)
    case shelf(label: String, count: Int, key: String, expanded: Bool)

    var id: String {
      switch self {
      case .thread(let row, _): row.id
      case .group(let group, let section, _, _): "group|\(section.rawValue)|\(group.id)"
      case .shelf(_, _, let key, _): "shelf|\(key)"
      }
    }
  }

  private func keep(_ rows: [ThreadRow]) -> [ThreadRow] {
    let excluded = Set(StoredList.decode(excludedEnvironments))
    return rows.filter {
      filter.keeps($0) && !excluded.contains($0.environment) && (query.isEmpty || $0.title.localizedStandardContains(query))
    }
  }

  /// Rows under their groups' headings. A collapsed group still shows the open thread;
  /// a search lists its results flat, as on the web.
  private func grouped(_ rows: [ThreadRow], _ section: ThreadListSection) -> [Item] {
    guard query.isEmpty, rows.contains(where: { $0.group != nil }) else { return rows.map { .thread($0, section) } }
    let toggled = StoredList.decode(toggledGroups)
    let members = Dictionary(grouping: rows.filter { $0.group != nil }, by: { $0.group!.id })
    let groupsFirst = source.projectIds.count == 1 && (section == .active || section == .snoozed)
    var opened = Set<String>()
    var collapsed = Set<String>()
    var items: [Item] = []
    for row in ThreadGroups.adjacent(rows, groupsFirst: groupsFirst, group: \.group) {
      if let id = row.group?.id, let rows = members[id] {
        if opened.insert(id).inserted {
          // Smart lists mix pinned and active threads; a pinned member makes it a pinned group.
          let shelf = section == .active && rows.contains { $0.section == .pinned } ? .pinned : section
          let closed = ThreadGroups.collapsed(shelf, id, toggled: toggled)
          if closed { collapsed.insert(id) }
          let icon = rows.lazy.compactMap(\.group).first { $0.icon != nil }?.icon
          items.append(.group(ThreadGroup(id: id, name: rows[0].group!.name, icon: icon), shelf, members: rows, collapsed: closed))
        }
        if collapsed.contains(id), row.id != state.selectionTag { continue }
      }
      items.append(.thread(row, section))
    }
    return items
  }

  /// A project lists pinned, working and active threads, then its snoozed and
  /// settled shelves, closed unless searching or holding the open thread.
  private var items: [Item] {
    guard let section else {
      let rows = keep(source.threads(in: state.sidebar))
      // Needs Attention and Running stay flat, so no thread in them hides under a closed heading.
      return source == .all || source == .pinned
        ? grouped(rows, source == .pinned ? .pinned : .active) : rows.map { .thread($0, $0.section) }
    }
    let searching = !query.isEmpty
    var items = grouped(keep(section.pinned), .pinned)
    let working = keep(section.working)
    if !working.isEmpty {
      let open = !shelfToggles.contains("working|\(section.id)")
      items.append(.shelf(label: "Working", count: working.count, key: "working|\(section.id)", expanded: open))
      if open { items += working.map { .thread($0, .working) } }
    }
    items += grouped(keep(section.active), .active)
    for (label, shelf, rows) in [("Snoozed", ThreadListSection.snoozed, section.snoozed), ("Settled", .settled, section.settled)] {
      let rows = keep(rows)
      guard !rows.isEmpty else { continue }
      let key = "\(label.lowercased())|\(section.id)"
      let open = searching || shelfToggles.contains(key)
      items.append(.shelf(label: label, count: rows.count, key: key, expanded: open))
      // Sidebar.tsx `routeThreadOnly`: a closed shelf still shows the open thread.
      items += open ? grouped(rows, shelf) : rows.filter { $0.id == state.selectionTag }.map { .thread($0, shelf) }
    }
    return items
  }

  private var title: String {
    switch source {
    case .all: "All Threads"
    case .attention: "Needs Attention"
    case .running: "Running"
    case .pinned: "Pinned"
    case .project, .projects: section?.title ?? "Project"
    }
  }

  /// "8 threads · This Mac · 1 running".
  private var subtitle: String {
    let excluded = Set(StoredList.decode(excludedEnvironments))
    let rows = (section?.everyThread ?? source.threads(in: state.sidebar)).filter { !excluded.contains($0.environment) }
    var parts = ["\(rows.count) thread\(rows.count == 1 ? "" : "s")"]
    if source.projectIds.count == 1, let section, let owner = state.owner(of: section) { parts.append(state.label(owner)) }
    let running = rows.filter(\.running).count
    if running > 0 { parts.append("\(running) running") }
    return parts.joined(separator: " · ")
  }

  private func projectTitle(of thread: ThreadRow) -> String? {
    guard source.projectIds.count != 1 else { return nil }
    return homeTitle(of: thread)
  }

  private func homeTitle(of thread: ThreadRow) -> String? {
    guard let projectId = thread.projectId else { return nil }
    let ref = ProjectRef(environment: thread.environment, projectId: projectId)
    return state.sidebar.first { $0.members.contains(ref) }?.title
  }

  private func context(_ thread: ThreadRow) -> RowContext {
    guard let model = state.environment(thread.environment) else { return RowContext() }
    let drivers = thread.providers.map { id in model.providers.first { $0.id == id }?.driver ?? "" }
    guard SidebarRows.shared.layout != nil else { return RowContext(drivers: drivers) }
    return RowContext(project: homeTitle(of: thread), environment: state.label(model), drivers: drivers)
  }

  /// The first rows the list shows, the ones a click is likely to open next. A
  /// running thread changes too often to keep a copy of.
  private func prefetchable(_ items: [Item]) -> [ThreadRow] {
    Array(items.compactMap { if case .thread(let row, _) = $0, !row.running { row } else { nil } }.prefix(20))
  }

  var body: some View {
    let items = items
    VStack(spacing: 0) {
      ThreadListHeader(
        title: title, subtitle: subtitle, filter: $filter, narrowed: !excludedEnvironments.isEmpty || source.projectIds.count > 1,
        newThread: newThread, filters: { AnyView(SidebarFilterItems(state: state, source: $sourceRaw)) }, more: { AnyView(moreMenu) })
      ThreadSearchField(query: $query) { move($0, in: items) }
      ScrollViewReader { proxy in
        // One shared minute tick for every relative time; rows only repaint when their label changes.
        TimelineView(.everyMinute) { context in
          List(selection: Binding(get: { state.selectionTag }, set: open)) {
            ForEach(items) { item in
              switch item {
              case .thread(let thread, let shelf): row(thread, shelf, now: context.date)
              case .group(let group, let section, let members, let collapsed):
                heading(group, section, members, collapsed: collapsed, now: context.date)
              case .shelf(let label, let count, let key, let expanded):
                ShelfDivider(label: label, count: count, expanded: expanded) { toggleShelf(key) }
                  .listRowSeparator(.hidden)
                  .selectionDisabled()
              }
            }
            .onMove(perform: reorderable ? { move(items, from: $0, to: $1) } : nil)
            if items.isEmpty {
              Text(query.isEmpty && filter == .all && excludedEnvironments.isEmpty ? "No threads" : "No threads found")
                .font(Theme.Text.xs).foregroundStyle(.secondary).selectionDisabled()
            }
          }
          .listStyle(.inset)
          .scrollContentBackground(.hidden)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { hoverCard.rowWidth = $0 }
        }
        .onChange(of: state.selectionTag) { _, tag in reveal(tag, proxy: proxy) }
      }
    }
    .task(id: prefetchable(items).map(\.id).sorted()) {
      // Waits out quick hops between lists before fetching what this one shows.
      guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
      for (key, rows) in Dictionary(grouping: prefetchable(items), by: \.environment) {
        state.environment(key)?.prefetch(rows.map(\.threadId))
      }
    }
    .background(Theme.background.ignoresSafeArea())
    .safeAreaInset(edge: .bottom, spacing: 0) { HostPressureNotices(state: state) }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if let model = state.environments.first(where: { $0.undoNotice != nil }) {
        UndoNotice(model: model).padding(Zoom.px(8))
      }
    }
    .modifier(ThreadListSheets(state: state, showingArchived: $showingArchived, showingPullRequests: $showingPullRequests))
    .onDisappear { hoverCard.tearDown() }
    .onChange(of: state.sidebar, initial: true) { resolveStaleSource() }
    .onReceive(NotificationCenter.default.publisher(for: .showArchived)) { _ in showingArchived = true }
    .onReceive(NotificationCenter.default.publisher(for: .showPullRequests)) { _ in showingPullRequests = true }
  }

  /// Drag to reorder: a project's pinned and active threads, when not filtered.
  private var reorderable: Bool { source.projectIds.count == 1 && query.isEmpty && filter == .all }

  @ViewBuilder private var moreMenu: some View {
    Button("Archived Threads…") { showingArchived = true }
    Button("Pull Requests…") { showingPullRequests = true }
    if state.environments.contains(where: \.servesIssues) {
      Button("Issues") { NotificationCenter.default.post(name: .showIssues, object: nil) }
    }
    if section != nil {
      Divider()
      Button("Project Settings…") { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.projects) }
    }
  }

  /// In a project, a draft there; in a smart list, the palette asks which project.
  private func newThread() {
    if source.projectIds.count == 1, let section {
      state.owner(of: section)?.startDraft(projectId: section.representative.projectId)
    } else {
      CommandPalettePresenter.shared.present(.newThreadIn, state: state)
    }
  }

  /// Choosing a search result keeps the search.
  private func open(_ tag: String?) {
    if tag != nil, !query.isEmpty { RecentSearches.shared.remember(query) }
    state.select(tag: tag)
  }

  private func heading(
    _ group: ThreadGroup, _ section: ThreadListSection, _ members: [ThreadRow], collapsed: Bool, now: Date
  ) -> some View {
    ThreadGroupHeading(group: group, section: section, members: members, collapsed: collapsed, now: now) {
      toggledGroups = StoredList.encode(ThreadGroups.toggle(StoredList.decode(toggledGroups), section, group.id))
    }
    .selectionDisabled()
    .contextMenu { ThreadMenu { GroupActions(state: state, group: group, section: section, rows: members).groups } }
    .threadDrop(accepts: { $0.group?.id != group.id && state.environment($0.environment)?.hasThreadGroups == true }) { row in
      Task { await state.setGroup(group, for: [row]) }
    }
  }

  private func time(_ thread: ThreadRow, now: Date) -> String {
    switch thread.section {
    case .snoozed: SnoozePreset.wakeLabel(thread.wakesAt, now: now)
    case .settled: RowTime.label(thread.settledAt, now: now)
    default: RowTime.label(thread.activityAt, now: now)
    }
  }

  private func row(_ thread: ThreadRow, _ shelf: ThreadListSection, now: Date) -> some View {
    MailThreadRow(
      thread: thread, time: time(thread, now: now), shelf: shelf, project: projectTitle(of: thread), context: context(thread),
      indented: thread.group != nil && query.isEmpty && (section != nil || source == .all || source == .pinned),
      layout: SidebarRows.shared.layout, selected: thread.id == state.selectionTag
    )
    .equatable()
    .itemProvider { ThreadDrag.provider(thread) }
    .tag(thread.id)
    // Over the native highlight, which turns grey once focus leaves the list.
    .listRowBackground(
      thread.id == state.selectionTag
        ? RoundedRectangle(cornerRadius: Zoom.px(8)).fill(Theme.primary).padding(.horizontal, Zoom.px(6)) : nil)
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        hoverCard.hover(thread.id, at: location) {
          state.environment(thread.environment).map {
            ThreadHoverCardInfo(thread, model: $0, environmentLabel: state.label($0))
          }
        }
      case .ended: hoverCard.leave(thread.id)
      }
    }
    // A row that changes shelves or scrolls out of the lazy list never reports `.ended`.
    .onDisappear { hoverCard.leave(thread.id) }
    .swipeActions(edge: .trailing) {
      switch thread.section {
      case .settled: Button("Unsettle") { run(.unsettle, thread) }.tint(.blue)
      case .snoozed: Button("Wake") { run(.unsnooze, thread) }.tint(.blue)
      case .pinned, .active, .working: Button("Settle") { run(.settle, thread) }.tint(.green)
      }
      Button("Archive") { run(.archive, thread) }.tint(.gray)
    }
    .swipeActions(edge: .leading) {
      Button(thread.section == .pinned ? "Unpin" : "Pin") { run(thread.section == .pinned ? .unpin : .pin, thread) }.tint(.orange)
    }
    .contextMenu {
      ThreadMenu { ThreadActions(state: state, row: thread).groups }
      Divider()
      if state.environment(thread.environment)?.servesIssues == true {
        Button("Link Issue…") { NotificationCenter.default.post(name: .linkIssue, object: thread) }
      }
      Button("Project Settings…") { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.projects) }
    }
  }

  private func run(_ action: ThreadAction, _ thread: ThreadRow) { ThreadOrganiser.shared.run(action, [thread], state: state) }

  /// A thread opened elsewhere (palette, notification, ⌘1…9) that this list
  /// does not hold switches the list to its project and opens its shelf.
  private func reveal(_ tag: String?, proxy: ScrollViewProxy) {
    guard let tag else { return }
    let listed = items.contains { $0.id == tag }
    if !listed, let home = state.sidebar.first(where: { $0.everyThread.contains { $0.id == tag } }) {
      if !source.projectIds.contains(home.id) {
        sourceRaw = SidebarSource.project(home.id).raw
      }
      query = ""
      filter = .all
      if home.settled.contains(where: { $0.id == tag }) { shelfToggles.insert("settled|\(home.id)") }
      if home.snoozed.contains(where: { $0.id == tag }) { shelfToggles.insert("snoozed|\(home.id)") }
      shelfToggles.remove("working|\(home.id)")
      if StoredList.decode(excludedEnvironments).contains(where: { tag.hasPrefix($0 + "|") }) { excludedEnvironments = "" }
    }
    DispatchQueue.main.async { proxy.scrollTo(tag) }
  }

  /// A project's group id changes once its repository is known (and with the
  /// grouping setting), so a saved one can go stale: fall back to the open
  /// thread's project, else every thread.
  private func resolveStaleSource() {
    guard !source.isSmartList, !state.sidebar.isEmpty else { return }
    let known = source.projectIds.filter { id in state.sidebar.contains { $0.id == id } }
    if !known.isEmpty {
      if known.count < source.projectIds.count { sourceRaw = SidebarSource(projects: known).raw }
      return
    }
    let home = state.selectionTag.flatMap { tag in state.sidebar.first { $0.everyThread.contains { $0.id == tag } } }
    sourceRaw = home.map { SidebarSource.project($0.id).raw } ?? SidebarSource.all.raw
  }

  /// ↑/↓ from the search field: the next or previous listed thread; stops at either end.
  private func move(_ delta: Int, in items: [Item]) {
    let rows = items.compactMap { if case .thread(let row, _) = $0 { row } else { nil } }
    guard !rows.isEmpty else { return }
    let index = state.selectionTag.flatMap { tag in rows.firstIndex { $0.id == tag } }
    let next = index.map { min(max($0 + delta, 0), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
    guard next != index else { return }
    state.open(rows[next])
  }

  private func toggleShelf(_ key: String) {
    if shelfToggles.contains(key) { shelfToggles.remove(key) } else { shelfToggles.insert(key) }
  }

  /// Order keys live on each environment's threads, so a grouped section
  /// reorders only the moved thread's environment, within its own shelf.
  private func move(_ items: [Item], from: IndexSet, to: Int) {
    guard let section, let index = from.first, case .thread(let moved, let shelf) = items[index],
      shelf == .pinned || (shelf == .active && state.environment(moved.environment)?.canReorderActive == true),
      let model = state.environment(moved.environment)
    else { return }
    let peers = shelf == .pinned ? section.pinned : section.active
    var ordered = items.compactMap { item -> ThreadRow? in
      if case .thread(let row, let rowShelf) = item, rowShelf == shelf, peers.contains(row) { row } else { nil }
    }
    guard let from = ordered.firstIndex(of: moved) else { return }
    // `to` counts every list item; place the thread before the item now at `to`.
    let before = items.dropFirst(to).lazy.compactMap { item -> ThreadRow? in if case .thread(let row, _) = item { row } else { nil } }.first
    ordered.remove(at: from)
    ordered.insert(moved, at: before.flatMap { ordered.firstIndex(of: $0) } ?? ordered.count)
    let ids = ordered.filter { $0.environment == moved.environment }.map(\.threadId)
    let projectIds = Set(section.members.filter { $0.environment == moved.environment }.map(\.projectId))
    Task { await model.reorder(projectIds: projectIds, pinned: shelf == .pinned, orderedIds: ids, movedId: moved.threadId) }
  }

}

/// The sheets tier 2's More menu and the footer open.
private struct ThreadListSheets: ViewModifier {
  let state: AppState
  @Binding var showingArchived: Bool
  @Binding var showingPullRequests: Bool

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $showingPullRequests) {
        if let model = state.current { PullRequestsView(model: model) { showingPullRequests = false } }
      }
      .sheet(isPresented: $showingArchived) {
        if let model = state.current { ArchivedThreadsView(model: model) { showingArchived = false } }
      }
  }
}

struct ProjectColorPanel: View {
  let name: String
  let color: UInt32?
  let setColor: (UInt32?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      Text(name).font(.scaled(12, weight: .medium)).lineLimit(1)
        .padding(.horizontal, Zoom.px(8)).frame(maxWidth: .infinity, minHeight: Zoom.px(32), alignment: .leading)
        .background(
          Color(hex: color ?? 0x3B82F6).opacity(ProjectTint.opacity), in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
      HStack(spacing: Zoom.px(6)) {
        ForEach(ProjectTint.presets, id: \.self) { preset in
          Button { setColor(preset) } label: {
            Circle().fill(Color(hex: preset)).frame(width: Zoom.px(20), height: Zoom.px(20))
              .overlay { Circle().strokeBorder(Theme.foreground.opacity(color == preset ? 0.8 : 0.1), lineWidth: color == preset ? 2 : 1) }
              .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Use #\(String(preset, radix: 16))")
        }
      }
      Button {
        setColor(nil)
      } label: {
        Label("Clear color", systemImage: "xmark").font(Theme.Text.xs)
      }
      .buttonStyle(.plain)
      .foregroundStyle(Theme.mutedForeground)
      .disabled(color == nil)
    }
    .padding(Zoom.px(12))
    .frame(width: Zoom.px(232))
  }
}

/// `CollapsibleSectionHeader` tone "muted": label, hairline, chevron.
struct ShelfDivider: View {
  let label: String
  let count: Int
  let expanded: Bool
  /// The snoozed shelf reads in the info tone.
  var tint = Theme.mutedForeground.opacity(0.6)
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        Text(expanded ? label : "\(label) (\(count))")
        Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1)
        Image(systemName: "chevron.down")
          .font(.scaled(9, weight: .semibold))
          .rotationEffect(.degrees(expanded ? 0 : 180))
      }
      .font(.scaled(12, weight: .medium))
      .foregroundStyle(tint)
      .padding(.horizontal, Zoom.px(8))
      .frame(height: Zoom.px(32))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 2)
  }
}

struct SidebarFooter: View {
  let model: AppModel
  let addServer: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      // An open thread shows the drop in its reconnecting banner instead.
      if case .failed(let message) = model.phase, model.thread == nil {
        Text(message).font(Theme.Text.xs).foregroundStyle(Theme.error)
      }
      HStack(spacing: 0) {
        SidebarIconButton(icon: "gearshape", label: "Settings") {
          NotificationCenter.default.post(name: .showSettings, object: nil)
        }
        SidebarIconButton(icon: "arrow.triangle.pull", label: "Pull requests") {
          NotificationCenter.default.post(name: .showPullRequests, object: nil)
        }
        if model.servesIssues {
          SidebarIconButton(icon: "smallcircle.filled.circle", label: "Issues") {
            NotificationCenter.default.post(name: .showIssues, object: nil)
          }
        }
        SidebarIconButton(icon: "chart.bar", label: "Usage") {
          NotificationCenter.default.post(name: .showSettings, object: SettingsPage.usage)
        }
        Spacer()
        SidebarIconButton(icon: "folder.badge.plus", label: "Add project") {
          NotificationCenter.default.post(name: .addProject, object: nil)
        }
        SidebarIconButton(icon: "archivebox", label: "Archived threads") {
          NotificationCenter.default.post(name: .showArchived, object: nil)
        }
        SidebarIconButton(icon: "server.rack", label: "Add another server", action: addServer)
      }
    }
    .padding(Zoom.px(8))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.sidebar)
  }
}

/// The split view keeps the sidebar's current width when the zoom changes,
/// so zoomed rows would clip; scale the divider by the same ratio instead.
@MainActor enum SidebarColumn {
  static func rescale(by ratio: CGFloat) {
    guard let root = NSApplication.shared.windows.first(where: \.isVisible)?.contentView,
      let split = outermostSplitView(in: root), let sidebar = split.arrangedSubviews.first
    else { return }
    split.setPosition((sidebar.frame.width * ratio).rounded(), ofDividerAt: 0)
  }

  private static func outermostSplitView(in root: NSView) -> NSSplitView? {
    var queue = [root]
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let split = view as? NSSplitView, split.isVertical { return split }
      queue += view.subviews
    }
    return nil
  }
}
