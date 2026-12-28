import SwiftUI
import T3Core
import T3Net

/// Sidebar.tsx's one list: drafts, pinned and active threads, then the Working, Snoozed and
/// Settled shelves at the bottom. Every row's height is known ahead of layout, so the stack
/// stays lazy and a drop finds its place without measuring.
struct SidebarThreadList: View {
  let state: AppState
  private let model = SidebarModel.shared
  @State private var hoverCard = ThreadHoverCard()
  @State private var drag = SidebarDrag()
  @FocusState private var listFocused: Bool
  @State private var position = ScrollPosition()
  @State private var scrolled = Scrolled()

  /// Not observed: scrolling must not redraw the list.
  private final class Scrolled {
    var offset: CGFloat = 0
    /// Where the list was put to show the open thread.
    var shown: CGFloat?
  }

  init(state: AppState) { self.state = state }

  var body: some View {
    let layout = SidebarRows.shared.layout
    let items = model.items(state)
    let firstShelf = items.firstIndex { if case .shelf = $0 { true } else { false } } ?? items.count
    let lookup = SidebarLookup(state)
    let hints = model.jumpHints ? jumpHints(items) : [:]
    GeometryReader { viewport in
      let filler = max(0, viewport.size.height - Zoom.px(8) - total(items, layout) - Zoom.px(1))
      let show = { (id: String) in
        guard let row = span(of: id, layout, viewport: viewport.size.height) else { return }
        let height = viewport.size.height
        let top = min(max(scrolled.offset, row.upperBound - height), row.lowerBound)
        guard top != scrolled.offset else { return }
        scrolled.shown = top
        position.scrollTo(y: top)
      }
      ScrollView {
        // One shared minute tick for every relative time; a row repaints only when its label changes.
        TimelineView(.everyMinute) { tick in
          LazyVStack(spacing: Zoom.px(1)) {
            ForEach(items[..<firstShelf]) { row($0, layout, lookup, hints, now: tick.date) }
            if firstShelf == 0 || onlyShelves(items) { emptyState }
            if filler > 0 { Color.clear.frame(height: filler) }
            ForEach(items[firstShelf...]) { row($0, layout, lookup, hints, now: tick.date) }
          }
          .padding(.horizontal, Zoom.px(8)).padding(.bottom, Zoom.px(8))
        }
        .overlay(alignment: .topLeading) { if let hint = drag.hint { DropLine(hint: hint) } }
        .onDrop(of: [ThreadDrag.type], delegate: SidebarDropDelegate(
          drag: drag, state: state, spots: { spots(items, layout, filler: filler, firstShelf: firstShelf) }))
      }
      .scrollPosition($position)
      .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in scrolled.offset = y }
      .focusable()
      .focusEffectDisabled()
      .focused($listFocused)
      .onKeyPress(phases: [.down, .repeat]) { press($0, items) }
      .onChange(of: state.selectionTag) { _, tag in reveal(tag, show) }
      .onChange(of: model.focused) { _, id in if listFocused, let id { show(id) } }
      .onChange(of: listFocused) { _, on in if !on { model.focused = nil } }
      .onAppear { if let tag = state.selectionTag { DispatchQueue.main.async { show(tag) } } }
      .onChange(of: viewport.size.height) {
        // The window takes its size after the first thread opened: undo a scroll it no longer needs.
        guard let shown = scrolled.shown, abs(shown - scrolled.offset) < 1, let tag = state.selectionTag else { return }
        scrolled.offset = 0
        position.scrollTo(y: 0)
        show(tag)
      }
      .onChange(of: viewport.size.width, initial: true) { _, width in hoverCard.rowWidth = width - Zoom.px(16) }
    }
    .onDisappear { hoverCard.tearDown() }
    .task(id: prefetchable(items).map(\.id).sorted()) {
      // Waits out quick changes before fetching what the list shows.
      guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
      for (key, rows) in Dictionary(grouping: prefetchable(items), by: \.environment) {
        state.environment(key)?.prefetch(rows.map(\.threadId))
      }
    }
  }

  /// Where a row lies in the list. A lazy stack only guesses that for rows it has not drawn, so
  /// `ScrollViewProxy` can move a list whose row already shows.
  private func span(of id: String, _ layout: SidebarRowLayout, viewport: CGFloat) -> ClosedRange<CGFloat>? {
    let items = model.items(state)
    let firstShelf = items.firstIndex { if case .shelf = $0 { true } else { false } } ?? items.count
    let filler = max(0, viewport - Zoom.px(8) - total(items, layout) - Zoom.px(1))
    return spots(items, layout, filler: filler, firstShelf: firstShelf).first { $0.item.id == id }.map { $0.top...($0.top + $0.height) }
  }

  private func total(_ items: [SidebarItem], _ layout: SidebarRowLayout) -> CGFloat {
    items.reduce(0) { $0 + Zoom.px($1.height(layout)) + Zoom.px(1) }
  }

  private func onlyShelves(_ items: [SidebarItem]) -> Bool {
    !items.contains { if case .thread = $0 { true } else if case .group = $0 { true } else if case .draft = $0 { true } else { false } }
  }

  /// The first rows, the ones a click is likely to open next. A running thread changes too often to keep a copy of.
  private func prefetchable(_ items: [SidebarItem]) -> [ThreadRow] {
    Array(items.lazy.compactMap { if case .thread(let row, _, _) = $0, !row.running { row } else { nil } }.prefix(20))
  }

  /// Drafts sit above the threads, but only threads take the number shortcuts here.
  private func jumpHints(_ items: [SidebarItem]) -> [String: String] {
    let rows = items.compactMap { if case .thread(let row, _, _) = $0 { row.id } else { nil } }.prefix(9)
    return Dictionary(uniqueKeysWithValues: rows.enumerated().compactMap { index, id in
      Shortcuts.shared.label("thread.jump.\(index + 1)").map { (id, $0) }
    })
  }

  // MARK: - Rows

  @ViewBuilder private func row(
    _ item: SidebarItem, _ layout: SidebarRowLayout, _ lookup: SidebarLookup, _ hints: [String: String], now: Date
  ) -> some View {
    Group {
      switch item {
      case .draft(let draft): SidebarDraftRow(draft: draft, project: lookup.icon(draft.environment, draft.projectId), state: state)
      case .draftDivider:
        Rectangle().fill(Theme.InSidebar.border.opacity(0.6)).frame(height: 1).padding(.horizontal, Zoom.px(10))
      case .group(let group, let section, let members, let collapsed):
        ThreadGroupHeading(
          group: group, section: section, members: members, collapsed: collapsed,
          active: members.contains { $0.id == state.selectionTag }, now: now, state: state
        ) {
          model.toggledGroups = ThreadGroups.toggle(model.toggledGroups, section, group.id)
        }
      case .thread(let thread, let section, let style): threadRow(thread, section, style, layout, lookup, hints[thread.id], now: now)
      case .shelf(let section, let count, let expanded):
        ShelfHeader(section: section, count: count, expanded: expanded) { model.toggle(section) }
      case .more(let count):
        MoreRow(count: count) { model.settledLimit += 25 }.onAppear { model.settledLimit += 25 }
      }
    }
    .frame(height: Zoom.px(item.height(layout)))
  }

  private func threadRow(
    _ thread: ThreadRow, _ section: ThreadListSection, _ style: SidebarItem.Style, _ layout: SidebarRowLayout,
    _ lookup: SidebarLookup, _ jump: String?, now: Date
  ) -> some View {
    SidebarThreadRow(
      thread: thread, section: section, style: style, context: lookup.context(thread), layout: layout,
      time: RowTime.text(thread, section, now: now), active: thread.id == state.selectionTag, picked: model.picked.contains(thread.id),
      focused: listFocused && model.focused == thread.id, renaming: model.renaming == thread.id, jump: jump, state: state
    )
    .equatable()
    .id(thread.id)
    .onTapGesture { model.click(thread, state: state) }
    .simultaneousGesture(TapGesture(count: 2).onEnded { if NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) { model.renaming = thread.id } })
    .onDrag { ThreadDrag.provider(thread) }
    .webContextMenu { menu(thread) }
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        hoverCard.hover(thread.id, at: location) {
          state.environment(thread.environment).map { ThreadHoverCardInfo(thread, model: $0, context: lookup.context(thread)) }
        }
      case .ended: hoverCard.leave(thread.id)
      }
    }
    .background {
      if Debug.environment["T3_HOVER_ROW"] == thread.title {
        GeometryReader { row in
          Color.clear.task {
            guard let model = state.environment(thread.environment) else { return }
            hoverCard.preview(ThreadHoverCardInfo(thread, model: model, context: lookup.context(thread)), row: row.frame(in: .global))
          }
        }
      }
    }
    // A row that changes shelves or scrolls out of the lazy stack never reports `.ended`.
    .onDisappear { hoverCard.leave(thread.id) }
  }

  private func menu(_ thread: ThreadRow) -> [[ThreadMenuItem]] {
    let picked = model.picked.contains(thread.id) ? state.orderedThreads.filter { model.picked.contains($0.id) } : []
    return picked.count > 1 ? PickedThreadActions(state: state, rows: picked).groups : ThreadActions(state: state, row: thread).groups
  }

  // MARK: - Empty

  @ViewBuilder private var emptyState: some View {
    let scoped = model.scopedSections(state)
    let settled = !state.list.settled.isEmpty || !state.list.snoozed.isEmpty
    if state.sidebar.isEmpty, state.environments.contains(where: { $0.phase == .live }) {
      EmptyList(text: "No projects yet", action: "Add project") { NotificationCenter.default.post(name: .addProject, object: nil) }
    } else if !scoped.isEmpty {
      let name = scoped.count == 1 ? scoped[0].title : "these projects"
      EmptyList(text: settled ? "No active threads in \(name)" : "No threads in \(name) yet", action: "Show all projects") {
        model.setScope([])
      }
    } else if !model.excluded.isEmpty, !state.list.all.isEmpty {
      EmptyList(text: "No threads in the selected environments", action: "Show all environments") { model.excluded = [] }
    } else if state.environments.allSatisfy({ $0.phase == .connecting }) {
      LoadingRows()
    } else if case .failed(let reason) = state.environments.first?.phase, state.sidebar.isEmpty {
      EmptyList(text: reason)
    } else if !settled {
      EmptyList(text: "No threads yet")
    }
  }

  // MARK: - Keyboard

  /// Arrows move between rows without opening them; Return or Space opens, F2 renames.
  private func press(_ press: KeyPress, _ items: [SidebarItem]) -> KeyPress.Result {
    guard model.renaming == nil else { return .ignored }
    let rows = items.compactMap { if case .thread(let row, _, _) = $0 { row } else { nil } }
    guard !rows.isEmpty else { return .ignored }
    let index = (model.focused ?? state.selectionTag).flatMap { id in rows.firstIndex { $0.id == id } }
    switch press.key {
    case .downArrow: model.focused = rows[min((index ?? -1) + 1, rows.count - 1)].id
    case .upArrow: model.focused = rows[max((index ?? rows.count) - 1, 0)].id
    case .home: model.focused = rows[0].id
    case .end: model.focused = rows[rows.count - 1].id
    case .return, .space:
      guard let index else { return .ignored }
      state.open(rows[index])
    case KeyEquivalent("\u{F705}"): // F2
      guard let index else { return .ignored }
      model.renaming = rows[index].id
    case .escape:
      guard !model.picked.isEmpty else { return .ignored }
      model.picked = []
    default: return .ignored
    }
    return .handled
  }

  /// A thread opened elsewhere (palette, notification, ⌘1…9) widens the list until it shows.
  private func reveal(_ tag: String?, _ show: @escaping (String) -> Void) {
    guard let tag, let row = state.list.all.first(where: { $0.id == tag }) else { return }
    if !model.items(state).contains(where: { $0.id == tag }) {
      if model.excluded.contains(row.environment) { model.excluded.removeAll { $0 == row.environment } }
      if !model.scope.isEmpty { model.setScope([]) }
    }
    DispatchQueue.main.async { show(tag) }
  }

  // MARK: - Dropping

  private func spots(_ items: [SidebarItem], _ layout: SidebarRowLayout, filler: CGFloat, firstShelf: Int) -> [SidebarDrag.Spot] {
    var y: CGFloat = 0
    return items.enumerated().map { index, item in
      if index == firstShelf, filler > 0 { y += filler + Zoom.px(1) }
      let height = Zoom.px(item.height(layout))
      defer { y += height + Zoom.px(1) }
      return SidebarDrag.Spot(item: item, top: y, height: height)
    }
  }
}

/// What rows show about their project and machine, collected once per list pass.
@MainActor struct SidebarLookup {
  private let state: AppState
  private let titles: [ProjectRef: String]
  private let machines: [String: (label: String, kind: String, phase: ConnectionPhase, model: AppModel)]

  init(_ state: AppState) {
    self.state = state
    titles = Dictionary(
      state.sidebar.flatMap { section in section.members.map { ($0, section.title) } }, uniquingKeysWith: { first, _ in first })
    machines = Dictionary(
      state.environments.map { ($0.key, (state.label($0), $0.machineKind, $0.phase, $0)) }, uniquingKeysWith: { first, _ in first })
  }

  func icon(_ environment: String, _ projectId: String?) -> ProjectIconInfo {
    let title = projectId.flatMap { titles[ProjectRef(environment: environment, projectId: $0)] }
    return ProjectIconInfo(projectId, title: title, model: machines[environment]?.model)
  }

  func context(_ thread: ThreadRow) -> RowContext {
    let machine = machines[thread.environment]
    return RowContext(
      project: icon(thread.environment, thread.projectId), environment: machine?.label ?? "", machine: machine?.kind ?? "laptop",
      drivers: thread.providers.map { id in machine?.model.providers.first { $0.id == id }?.driver ?? "" },
      connection: machine?.phase ?? .live, pressure: machine.flatMap { $0.phase == .live ? $0.model.hostPressure?.note(threadId: thread.threadId) : nil })
  }
}

extension RowTime {
  static func text(_ thread: ThreadRow, _ section: ThreadListSection, now: Date) -> String {
    switch section {
    case .snoozed: SnoozePreset.wakeLabel(thread.wakesAt, now: now)
    case .settled: label(thread.settledAt, now: now)
    default: label(thread.activityAt, now: now)
    }
  }
}

// MARK: - Other rows

/// SidebarDraftBlock.tsx: a new thread that was typed but not sent.
private struct SidebarDraftRow: View {
  let draft: DraftRow
  let project: ProjectIconInfo
  let state: AppState
  @State private var hovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      HStack(spacing: Zoom.px(6)) {
        Icon(.squarePen, size: 12).foregroundStyle(ThreadBadge.Tone.warningText)
        ProjectIconView(info: project)
        Text(project.title).textStyle(.xs, .medium).foregroundStyle(SidebarTone.secondary).lineLimit(1)
        Spacer(minLength: 0)
        if hovered { RowButton(label: "Discard draft", icon: .x, size: 12, pad: 4) { ComposerDrafts.discard(draft.id) } }
      }
      .frame(height: Zoom.px(20))
      Text(draft.preview).textStyle(.sm, .medium).foregroundStyle(Theme.InSidebar.foreground.opacity(0.9)).lineLimit(1)
        .frame(height: Zoom.px(20))
    }
    .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(Theme.InSidebar.warning.opacity(hovered ? 0.08 : 0.04), in: rounded(Theme.Radius.md))
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .onTapGesture {
      SidebarModel.shared.sheet = false
      state.environment(draft.environment)?.startDraft(projectId: draft.projectId)
    }
    .webContextMenu { WebMenuItem("Discard draft", role: .destructive) { ComposerDrafts.discard(draft.id) } }
    .padding(.vertical, Zoom.px(2))
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    .accessibilityLabel("Draft in \(project.title), \(draft.preview)")
  }
}

/// `SidebarSectionHeader`.
private struct ShelfHeader: View {
  let section: ThreadListSection
  let count: Int
  let expanded: Bool
  let toggle: () -> Void
  @State private var hovered = false

  var body: some View {
    let tint = hovered && count > 0 ? Theme.InSidebar.foreground : Theme.InSidebar.mutedForeground
    Button { if count > 0 { toggle() } } label: {
      HStack(spacing: Zoom.px(8)) {
        Text(section.rawValue.capitalized).textStyle(.xs, .medium)
        Spacer(minLength: 0)
        Text("\(count)").monospacedDigit().textStyle(.xs)
        if count > 0 { Icon(.chevronDown, size: 12).rotationEffect(.degrees(expanded ? 0 : -90)) }
      }
      .font(.scaled(12)).foregroundStyle(tint)
      .padding(.horizontal, Zoom.px(8)).frame(maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .padding(.horizontal, Zoom.px(2))
    .accessibilityLabel("\(section.rawValue.capitalized), \(count) threads")
    .accessibilityHint(count == 0 ? "" : expanded ? "Collapses the list" : "Expands the list")
  }
}

private struct MoreRow: View {
  let count: Int
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(10)) {
        Icon(.chevronDown, size: 16)
        Text("Show \(count) more").textStyle(.sm)
        Spacer(minLength: 0)
      }
      .foregroundStyle(Theme.InSidebar.mutedForeground).padding(.horizontal, Zoom.px(10)).frame(maxHeight: .infinity).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct EmptyList: View {
  let text: String
  var action: String?
  var run: () -> Void = {}

  var body: some View {
    VStack(spacing: Zoom.px(8)) {
      Text(text).multilineTextAlignment(.center)
      if let action { Button(action, action: run).buttonStyle(.plain).foregroundStyle(Theme.InSidebar.foreground).underline() }
    }
    .font(.scaled(12)).foregroundStyle(Theme.InSidebar.mutedForeground.opacity(0.6))
    .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(24)).padding(.horizontal, Zoom.px(10))
  }
}

/// Still cards in place of threads that have not arrived.
private struct LoadingRows: View {
  var body: some View {
    VStack(spacing: Zoom.px(24)) {
      ForEach(0..<4, id: \.self) { _ in
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          bar(80, 12)
          bar(180, 14)
          bar(110, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(Zoom.px(10))
    .accessibilityElement().accessibilityLabel("Loading threads")
  }

  private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
    rounded(Zoom.px(4)).fill(Theme.InSidebar.foreground.opacity(0.06)).frame(width: Zoom.px(width), height: Zoom.px(height))
  }
}
