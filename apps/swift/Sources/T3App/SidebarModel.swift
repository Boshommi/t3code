import AppKit
import SwiftUI
import T3Core

/// One row of the sidebar's list, top to bottom.
enum SidebarItem: Identifiable, Equatable {
  /// How a thread's row is drawn: a card, one line, or a member under its group's heading.
  enum Style: Equatable {
    case card, slim
    case member(last: Bool, active: Bool)
  }

  case draft(DraftRow)
  case draftDivider
  case group(ThreadGroup, ThreadListSection, members: [ThreadRow], collapsed: Bool)
  case thread(ThreadRow, ThreadListSection, Style)
  case shelf(ThreadListSection, count: Int, expanded: Bool)
  case more(Int)

  var id: String {
    switch self {
    case .draft(let draft): "draft|\(draft.id)"
    case .draftDivider: "draft-divider"
    case .group(let group, let section, _, _): "group|\(section.rawValue)|\(group.id)"
    case .thread(let row, _, _): row.id
    case .shelf(let section, _, _): "shelf|\(section.rawValue)"
    case .more: "more"
    }
  }

  var section: ThreadListSection? {
    switch self {
    case .group(_, let section, _, _), .thread(_, let section, _), .shelf(let section, _, _): section
    case .more: .settled
    case .draft, .draftDivider: nil
    }
  }

  /// In CSS px. Known ahead of layout, so the shelves can sit at the bottom and a drop finds its row.
  @MainActor func height(_ layout: SidebarRowLayout) -> CGFloat {
    switch self {
    case .draft: 64
    case .draftDivider: 13
    case .group: 36
    case .shelf: 32
    case .more: 36
    case .thread(let row, _, .card): RowLines(layout, row).cardHeight + 4
    case .thread(_, _, .slim): 36
    case .thread(let row, let section, .member):
      section == .snoozed || section == .settled || RowLines(layout, row).memberMetaFolds ? 36 : 54
    }
  }
}

/// Which lines of a row have something to show (sidebarRowLayout.ts).
struct RowLines {
  let layout: SidebarRowLayout
  let thread: ThreadRow

  init(_ layout: SidebarRowLayout, _ thread: ThreadRow) { (self.layout, self.thread) = (layout, thread) }

  func has(_ item: SidebarRowLayout.Item) -> Bool {
    switch item {
    case .title, .time, .projectIcon, .projectName, .environment: true
    case .branch: thread.branch != nil || thread.worktreePath != nil
    case .pullRequest: thread.pullRequest != nil
    case .issues: thread.issues > 0
    case .agents: !thread.providers.isEmpty
    case .subagents: thread.subagents > 0
    // The shell does not say which terminals run.
    case .spacer, .terminals: false
    }
  }

  /// A line with only the provider's mark gives it to the title's line.
  func folds(_ tokens: [SidebarRowLayout.Token]) -> Bool {
    !layout.keepsLines && !tokens.contains { $0.item == .title || ($0.item != .agents && has($0.item)) }
  }

  var middleFolds: Bool { folds(layout.middle) }
  var bottomFolds: Bool { folds(layout.bottom) }

  var cardHeight: CGFloat {
    let holds = { (tokens: [SidebarRowLayout.Token]) in tokens.contains { $0.item == .title } }
    let wraps = (layout.top + layout.middle + layout.bottom).contains { $0.item == .title && $0.form == "wrap" }
    return 36 + (middleFolds ? 0 : 24) + (bottomFolds ? 0 : holds(layout.bottom) ? 22 : 18) + (wraps ? 20 : 0)
  }

  /// A group member's second line: whatever the layout shows besides icon, title and status.
  var memberMeta: [SidebarRowLayout.Token] {
    (layout.top + layout.middle + layout.bottom).filter {
      ![.title, .projectIcon, .projectName, .time, .spacer].contains($0.item) && has($0.item)
    }
  }
  var memberMetaFolds: Bool { memberMeta.isEmpty }
}

/// A new thread typed but not sent, listed above the threads (SidebarDraftBlock.tsx).
struct DraftRow: Identifiable, Equatable {
  /// Its `ComposerDrafts` key.
  let id: String
  let environment: String
  let projectId: String
  let preview: String
}

/// What the sidebar remembers beyond the threads themselves (uiStateStore.ts).
@MainActor @Observable final class SidebarModel {
  static let shared = SidebarModel()
  private static let defaults = UserDefaults.standard

  static let defaultWidth: Double = 256
  static let minWidth: Double = 208
  /// What the content keeps when the sidebar grows.
  static let minContentWidth: Double = 640
  /// Below this window width the sidebar covers the content instead of sharing the window.
  static let sheetBelow: Double = 768

  var width = defaults.object(forKey: "sidebar.width") as? Double ?? defaultWidth {
    didSet { Self.defaults.set(width, forKey: "sidebar.width") }
  }
  var open = defaults.object(forKey: "sidebar.open") as? Bool ?? true {
    didSet { Self.defaults.set(open, forKey: "sidebar.open") }
  }
  /// The sidebar over a narrow window's content.
  var sheet = false
  var narrow = false
  var fullScreen = false

  /// Ids of the projects the list is narrowed to; empty lists them all.
  var scope = StoredList.decode(defaults.string(forKey: "sidebar.scope") ?? "") {
    didSet { Self.defaults.set(StoredList.encode(scope), forKey: "sidebar.scope") }
  }
  var excluded = StoredList.decode(defaults.string(forKey: "sidebar.excludedEnvironments") ?? "") {
    didSet { Self.defaults.set(StoredList.encode(excluded), forKey: "sidebar.excludedEnvironments") }
  }
  var toggledGroups = StoredList.decode(defaults.string(forKey: "sidebar.toggledGroups") ?? "") {
    didSet { Self.defaults.set(StoredList.encode(toggledGroups), forKey: "sidebar.toggledGroups") }
  }
  /// Opened shelves; all start closed.
  var openShelves = StoredList.decode(defaults.string(forKey: "sidebar.openShelves") ?? "") {
    didSet { Self.defaults.set(StoredList.encode(openShelves), forKey: "sidebar.openShelves") }
  }
  var settledLimit = 10

  var query = ""
  var scopeMenuOpen = Debug.environment["T3_OPEN_SIDEBAR_FILTER"] != nil
  /// Threads picked with ⌘- or ⇧-click, for the menu's bulk actions.
  var picked: Set<String> = []
  @ObservationIgnored private var anchor: String?
  /// What the last ⇧-click added; the next one replaces it.
  @ObservationIgnored private var ranged: Set<String> = []
  /// The row whose title is being edited.
  var renaming: String?
  /// The row the keyboard is on, without opening it.
  var focused: String?
  /// ⌘ is held: rows show their number shortcuts.
  var jumpHints = false

  @ObservationIgnored private var monitors: [Any] = []

  private init() {
    if Debug.environment["T3_JUMP_HINTS"] != nil { jumpHints = true }
    guard let monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
      let held = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
      MainActor.assumeIsolated { self?.showHints(held) }
      return event
    }) else { return }
    monitors = [monitor]
    NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.showHints(false) }
    }
  }

  private func showHints(_ on: Bool) { if jumpHints != on { jumpHints = on } }

  // MARK: - Items

  func scopedSections(_ state: AppState) -> [ProjectSection] {
    scope.isEmpty ? [] : state.sidebar.filter { scope.contains($0.id) && !$0.isArchived }
  }

  private func listed(_ state: AppState) -> (shelves: ThreadShelves, refs: Set<ProjectRef>?) {
    let sections = scopedSections(state)
    let refs = sections.isEmpty ? nil : Set(sections.flatMap(\.members))
    guard refs != nil || !excluded.isEmpty else { return (state.list, nil) }
    let hidden = Set(excluded)
    let shelves = state.list.filter { row in
      !hidden.contains(row.environment)
        && refs.map { refs in row.projectId.map { refs.contains(ProjectRef(environment: row.environment, projectId: $0)) } ?? false } ?? true
    }
    return (shelves, refs)
  }

  func items(_ state: AppState) -> [SidebarItem] {
    let (shelves, refs) = listed(state)
    let open = state.selectionTag
    let drafts = ComposerDrafts.rows.shown.filter { draft in
      !excluded.contains(draft.environment) && state.environment(draft.environment) != nil
        && refs?.contains(ProjectRef(environment: draft.environment, projectId: draft.projectId)) ?? true
    }
    var items = drafts.map(SidebarItem.draft)
    if !items.isEmpty { items.append(.draftDivider) }
    items += grouped(shelves.pinned, .pinned, .card, open: open)
    items += grouped(shelves.active, .active, .card, open: open)
    for (section, rows) in [(ThreadListSection.working, shelves.working), (.snoozed, shelves.snoozed), (.settled, shelves.settled)] {
      if rows.isEmpty, section != .settled { continue }
      let expanded = openShelves.contains(section.rawValue)
      items.append(.shelf(section, count: rows.count, expanded: expanded))
      let style = section == .working ? SidebarItem.Style.card : .slim
      if expanded {
        let shown = section == .settled ? Array(rows.prefix(settledLimit)) : rows
        items += grouped(shown, section, style, open: open)
        if shown.count < rows.count { items.append(.more(min(25, rows.count - shown.count))) }
      } else {
        // `routeThreadOnly`: a closed shelf still shows the open thread, and one being renamed.
        items += rows.filter { $0.id == open || $0.id == renaming }.map { .thread($0, section, style) }
      }
    }
    return items
  }

  /// Rows under their groups' headings; a collapsed group still shows the open thread.
  private func grouped(
    _ rows: [ThreadRow], _ section: ThreadListSection, _ style: SidebarItem.Style, open: String?
  ) -> [SidebarItem] {
    var items: [SidebarItem] = []
    var index = 0
    while index < rows.count {
      guard let group = rows[index].group else {
        items.append(.thread(rows[index], section, style))
        index += 1
        continue
      }
      let members = Array(rows[index...].prefix { $0.group?.id == group.id })
      let collapsed = ThreadGroups.collapsed(section, group.id, toggled: toggledGroups)
      let icon = members.lazy.compactMap(\.group).first { $0.icon != nil }?.icon
      items.append(.group(ThreadGroup(id: group.id, name: group.name, icon: icon), section, members: members, collapsed: collapsed))
      let shown = collapsed ? members.filter { $0.id == open || $0.id == renaming } : members
      let active = members.contains { $0.id == open }
      items += shown.enumerated().map { .thread($0.element, section, .member(last: $0.offset == shown.count - 1, active: active)) }
      index += members.count
    }
    return items
  }

  func toggle(_ section: ThreadListSection) {
    if openShelves.contains(section.rawValue) {
      openShelves.removeAll { $0 == section.rawValue }
      if section == .settled { settledLimit = 10 }
    } else {
      openShelves.append(section.rawValue)
    }
  }

  func setScope(_ ids: [String]) {
    scope = ids
    settledLimit = 10
    picked = []
  }

  /// A project's group id changes once its repository is known, so a saved scope can go stale.
  func dropStaleScope(_ state: AppState) {
    guard !scope.isEmpty, !state.sidebar.isEmpty, state.environments.allSatisfy({ $0.phase == .live }) else { return }
    let known = scope.filter { id in state.sidebar.contains { $0.id == id && !$0.isArchived } }
    if known != scope { scope = known }
  }

  // MARK: - Picking

  func click(_ row: ThreadRow, state: AppState) {
    let flags = NSApp.currentEvent?.modifierFlags ?? []
    if flags.contains(.command) {
      if picked.isEmpty, let open = state.selectionTag, open != row.id {
        picked = [open, row.id]
      } else if picked.remove(row.id) == nil {
        picked.insert(row.id)
      }
      let next = picked.contains(row.id) ? row.id : anchor == row.id ? nil : anchor
      if next != anchor { (anchor, ranged) = (next, []) }
    } else if flags.contains(.shift) {
      let ids = state.orderedThreads.map(\.id)
      let kept = picked.subtracting(ranged)
      let start = picked.isEmpty ? state.selectionTag : anchor
      guard let start, let from = ids.firstIndex(of: start), let to = ids.firstIndex(of: row.id) else {
        (picked, anchor, ranged) = (kept.union([row.id]), row.id, [])
        return
      }
      (anchor, ranged) = (start, Set(ids[min(from, to)...max(from, to)]).subtracting(kept))
      picked = kept.union(ranged)
    } else {
      if !picked.isEmpty { picked = [] }
      (anchor, ranged) = (nil, [])
      focused = nil
      sheet = false
      if state.selectionTag == row.id, !IssuesPresenter.shared.isOpen, !PullRequestsPresenter.shared.isOpen {
        _ = Shortcuts.shared.click("composer")
      } else {
        state.open(row)
      }
    }
  }
}
