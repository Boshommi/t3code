import AppKit
import SwiftUI
import T3Core

/// ⌘K: search commands, projects and threads; nested pages for "New thread
/// in...", themes and adding a project (CommandPalette.tsx, CommandPaletteContent.tsx).
struct CommandPaletteView: View {
  let state: AppState
  @Bindable var session: PaletteSession
  let close: () -> Void
  @State private var threadCache = ThreadItemCache()
  /// Browses a path typed at the root.
  @State private var rootEntry: ProjectEntry?

  private var catalog: PaletteCatalog { PaletteCatalog(state: state) }
  private var page: PalettePage? { session.page }
  private var entry: ProjectEntry? { page.map(\.entry) ?? (rootEntry?.isBrowsing == true ? rootEntry : nil) }
  private var actionsOnly: Bool { session.query.hasPrefix(">") }
  /// Content search runs at the root, outside the `>` actions filter.
  private var threadSearchQuery: String {
    page == nil && !actionsOnly && entry == nil ? session.query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
  }

  private var searchPending: Bool { threadSearchQuery.count >= 2 && session.matchesQuery != threadSearchQuery }

  private var groups: [PaletteGroup] {
    if let entry { return entry.groups }
    let catalog = catalog
    if let page {
      let scoped = PaletteSearch.filter(page.groups(), query: session.query, inPage: true)
      // A page with no match falls back to the whole palette.
      if !scoped.isEmpty || page.standsAlone || session.query.trimmingCharacters(in: .whitespaces).isEmpty { return scoped }
    }
    let threads = threadCache.items(catalog: catalog, state: state, session: session)
    let actions = catalog.actionItems
    var root = [PaletteGroup(id: "actions", label: "Actions", items: actions)]
    let current = "thread:\(state.selectionTag ?? "")"
    let recent = Array(threads.lazy.filter { $0.id != current }.prefix(PaletteCatalog.recentThreadLimit))
    if !recent.isEmpty { root.append(PaletteGroup(id: "recent-threads", label: "Recent Threads", items: recent)) }
    let searching = !PaletteSearch.normalize(session.query).isEmpty && !actionsOnly
    guard searching else { return PaletteSearch.filter(root, query: session.query, inPage: false) }
    return PaletteSearch.filter(
      root, query: session.query, inPage: false, projects: catalog.projectSearchItems, threads: threads,
      nested: PaletteSearch.nested(actions, query: session.query), settings: catalog.settingsItems,
      messages: session.matchesQuery == threadSearchQuery ? threadCache.messages : [])
  }

  private var emptyText: String {
    if let entry { return entry.empty ?? "No matching commands, projects, or threads." }
    if searchPending { return "Searching thread messages…" }
    return page?.empty ?? (actionsOnly ? "No matching actions." : "No matching commands, projects, or threads.")
  }

  var body: some View {
    let entry = entry
    let groups = groups
    let enabled = groups.flatMap(\.items).filter { !$0.disabled }
    VStack(spacing: 0) {
      field(entry: entry, enabled: enabled)
      if let summary = entry?.summary { PaletteSummary(label: summary.label, title: summary.title, detail: summary.detail, icon: summary.icon) }
      if entry?.isLoading == true, groups.allSatisfy({ $0.items.first?.id == "browse:up" }) {
        Text("Loading folders...").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      }
      if groups.isEmpty {
        Text(emptyText).textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(40))
      } else {
        // Entries take typing first: Enter submits them, and no row stands highlighted.
        PaletteList(groups: groups, session: session, first: entry == nil ? enabled.first?.id : nil, execute: execute)
          .layoutPriority(-1)
      }
      PaletteFooter(session: session, page: page, entry: entry, searching: searchPending && !groups.isEmpty)
    }
    .padding(Theme.borderWidth)
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dialog, radius: Theme.Radius.xl2)
    .accessibilityElement(children: .contain).accessibilityLabel("Command palette")
    .onAppear { rootEntry = .root(state) }
    .task(id: threadSearchQuery) { await searchThreads(threadSearchQuery) }
    .task(id: entry.map { "\($0.model.key) \($0.isBrowsing ? ProjectPath.directory(session.query) : "")" }) { await entry?.load() }
    .shortcutHandlers(handlers(enabled: enabled), modal: true)
  }

  private func field(entry: ProjectEntry?, enabled: [PaletteItem]) -> some View {
    HStack(spacing: 0) {
      if let page, !page.standsAlone {
        Button(action: session.pop) { Icon(.arrowLeft, size: 16) }
          .buttonStyle(.webBare).foregroundStyle(Theme.foreground.opacity(0.8)).accessibilityLabel("Back")
      } else {
        Icon(entry == nil ? .search : .folderPlus, size: 16).foregroundStyle(entry == nil ? Theme.iconMuted.opacity(0.8) : Theme.foreground.opacity(0.8))
          .padding(.leading, Zoom.px(entry == nil ? 2 : 0)).padding(.trailing, -Zoom.px(entry == nil ? 2 : 0)).accessibilityHidden(true)
      }
      PaletteSearchField(
        text: Binding(get: { session.query }, set: edit), placeholder: page == nil && entry == nil ? "Search commands, projects, and threads..." : entry?.placeholder ?? page?.placeholder ?? "",
        onSubmit: entry.map { entry in { entry.submit() } }, onTab: entry.map { entry in { entry.complete() } },
        onKey: { key($0, enabled: enabled) }
      )
      // AppKit draws the text half a point low and a point early.
      .padding(.leading, Zoom.px(9)).offset(y: -0.5)
      if let entry { PaletteSubmitButton(session: session, entry: entry) }
    }
    .padding(.leading, Zoom.px(16)).padding(.trailing, Zoom.px(entry == nil ? 16 : 10))
    .frame(height: Zoom.px(48))
  }

  // MARK: Behavior

  private func edit(_ text: String) {
    let previous = session.query
    let next = entry?.isBrowsing == true ? ProjectEntry.pasted(previous, text) : text
    guard next != previous else { return }
    (session.query, session.highlighted, session.pending) = (next, nil, nil)
    session.scroller.top()
    entry?.edited()
    // Clearing the path leaves the folders, as the page began with one.
    if next.isEmpty, case .folder = page?.entry?.step { session.pop() }
  }

  private func key(_ key: PaletteSearchField.Key, enabled: [PaletteItem]) -> Bool {
    switch key {
    case .escape: return false
    case .backspaceWhenEmpty:
      guard let page, !page.standsAlone else { return false }
      session.pop()
    case .enter:
      if let entry, session.highlighted == nil { entry.submit() } else {
        let id = session.highlighted ?? enabled.first?.id
        if let item = enabled.first(where: { $0.id == id }) { execute(item) }
      }
    case .up, .down:
      guard !enabled.isEmpty else { return true }
      let current = enabled.firstIndex { $0.id == session.highlighted } ?? (entry == nil ? 0 : nil)
      let next =
        switch (key, current) {
        case (.down, nil): 0
        case (.up, nil): enabled.count - 1
        case (.down, let index?): (index + 1) % enabled.count
        case (_, let index): ((index ?? 0) - 1 + enabled.count) % enabled.count
        }
      session.highlighted = enabled[next].id
      if next == 0 { session.scroller.top() } else { PaletteList.show(enabled[next].id, in: groups, session.scroller) }
    }
    return true
  }

  private func execute(_ item: PaletteItem) {
    guard !item.disabled else { return }
    switch item.action {
    case .page(let page): session.push(page)
    case .stay(let run): run()
    case .run(let run):
      if item.id.hasPrefix("thread:"), !threadSearchQuery.isEmpty { RecentSearches.shared.remember(threadSearchQuery) }
      close()
      run()
    }
  }

  /// Commands while open (CommandPalette.tsx `handleKeyDown` and the window listener).
  /// The scope is modal, so the window's other commands wait until it closes.
  private func handlers(enabled: [PaletteItem]) -> [String: () -> Bool] {
    let runShortcut = { (command: String) -> Bool in
      if let item = enabled.first(where: { $0.shortcut == command }) { execute(item) }
      return true
    }
    var handlers: [String: () -> Bool] = [
      "commandPalette.toggle": {
        close()
        return true
      },
      "theme.select": {
        session.reset(catalog.themePage)
        return true
      },
      "appearance.cycle": {
        let modes = ["system", "light", "dark"]
        let current = UserDefaults.standard.string(forKey: "appearance") ?? "system"
        ThemeStore.shared.setAppearance(modes[((modes.firstIndex(of: current) ?? 0) + 1) % modes.count])
        return true
      },
      "usage.open": {
        close()
        NotificationCenter.default.post(name: .showSettings, object: SettingsPage.usage)
        return true
      },
      "thread.pin": {
        let id = session.highlighted ?? (entry == nil ? enabled.first?.id : nil)
        guard let pin = enabled.first(where: { $0.id == id })?.pin else { return false }
        pin.toggle()
        return true
      },
    ]
    for command in ["chat.new", "chat.newLocal", "chat.newWithoutProject"] { handlers[command] = { runShortcut(command) } }
    for command in ["chat.find", "thread.copyReference"] {
      handlers[command] = {
        guard let item = catalog.actionItems.first(where: { $0.shortcut == command }) else { return true }
        execute(item)
        return true
      }
    }
    for index in 1...9 { handlers["thread.jump.\(index)"] = { runShortcut("thread.jump.\(index)") } }
    return handlers
  }

  /// useThreadSearch: 200 ms after typing stops, at two characters or more, on every live environment.
  private func searchThreads(_ query: String) async {
    guard query.count >= 2 else { return }
    try? await Task.sleep(for: .milliseconds(200))
    if Task.isCancelled { return }
    var found: [String: AppModel.SearchMatch] = [:]
    for model in state.environments where model.phase == .live {
      for match in await model.searchThreads(query) where found["\(model.key)|\(match.threadId)"] == nil {
        found["\(model.key)|\(match.threadId)"] = match
      }
    }
    if Task.isCancelled { return }
    session.matches = found
    session.matchesQuery = query
  }
}

/// Thread items are the palette's biggest list; they rebuild only when the
/// sidebar, the selection or the content matches change, not per keystroke.
@MainActor final class ThreadItemCache {
  private var key: (sidebar: [ProjectSection], selection: String?, query: String)?
  private var cached: [PaletteItem] = []
  private(set) var messages: [PaletteItem] = []

  func items(catalog: PaletteCatalog, state: AppState, session: PaletteSession) -> [PaletteItem] {
    let next = (state.sidebar, state.selectionTag, session.matchesQuery)
    if let key, key.sidebar == next.0, key.selection == next.1, key.query == next.2 { return cached }
    key = next
    cached = catalog.threadItems(matches: session.matches, query: session.matchesQuery)
    messages = PaletteCatalog.messageItems(cached)
    return cached
  }
}

/// Whether the pointer moved since the last hover event.
@MainActor final class PointerMoves {
  static let shared = PointerMoves()
  private var last = CGPoint(x: -1, y: -1)

  /// A palette opening under a still pointer does not highlight the row there.
  func reset() { last = NSEvent.mouseLocation }

  func moved() -> Bool {
    let location = NSEvent.mouseLocation
    defer { last = location }
    return location != last
  }
}

// MARK: - Parts

/// The rows under their headings. Heights are known, so the panel hugs the list without laying it all out.
private struct PaletteList: View {
  let groups: [PaletteGroup]
  let session: PaletteSession
  /// The row that stands highlighted until another is chosen.
  let first: String?
  let execute: (PaletteItem) -> Void

  var body: some View {
    let height = Zoom.px(Self.height(groups))
    WebScrollArea(fade: true, scroller: session.scroller) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
          if !group.label.isEmpty {
            Text(group.label).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28))
              .padding(.top, index == 0 ? 0 : Zoom.px(6)).accessibilityAddTraits(.isHeader)
          }
          ForEach(group.items) { item in
            Row(item: item, session: session, first: first == item.id) { execute(item) }
          }
        }
      }
      .padding(Zoom.px(8))
      // The lazy stack only estimates its height, which hid the fade over more rows.
      .frame(height: height, alignment: .top)
    }
    .frame(idealHeight: height, maxHeight: height)
  }

  /// Reads the highlight itself, so moving it redraws two rows and not the palette.
  private struct Row: View {
    let item: PaletteItem
    let session: PaletteSession
    let first: Bool
    let action: () -> Void

    var body: some View {
      PaletteRow(
        item: item, highlighted: session.highlighted.map { $0 == item.id } ?? first, pending: session.pending == item.id, action: action
      )
      .onContinuousHover { phase in
        // Rows scrolling under a still pointer do not take the highlight.
        if case .active = phase, !item.disabled, PointerMoves.shared.moved(), session.highlighted != item.id { session.highlighted = item.id }
      }
    }
  }

  private static func heading(_ group: PaletteGroup, first: Bool) -> CGFloat { group.label.isEmpty ? 0 : first ? 28 : 34 }

  static func height(_ groups: [PaletteGroup]) -> CGFloat {
    groups.enumerated().reduce(16) { sum, next in
      sum + heading(next.element, first: next.offset == 0) + next.element.items.reduce(0) { $0 + $1.height }
    }
  }

  static func show(_ id: String, in groups: [PaletteGroup], _ scroller: WebScroller) {
    var y: CGFloat = 8
    for (index, group) in groups.enumerated() {
      y += heading(group, first: index == 0)
      for item in group.items {
        if item.id == id { return scroller.show(from: Zoom.px(y - 24), to: Zoom.px(y + item.height + 24)) }
        y += item.height
      }
    }
  }
}

/// What is cloned, or where the new project goes, over the list.
private struct PaletteSummary: View {
  let label: String?
  let title: String
  let detail: String
  let icon: PaletteItem.Icon

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let label {
        Text(label).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28))
      }
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        Group {
          switch icon {
          case .brand(let brand): BrandIcon(brand, size: 16)
          case .symbol(let icon): Icon(icon, size: 16)
          default: EmptyView()
          }
        }
        .foregroundStyle(Theme.iconMuted).frame(height: Zoom.px(20))
        VStack(alignment: .leading, spacing: 0) {
          Text(title).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
          Text(detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.85)).lineLimit(1)
        }
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding([.horizontal, .top], Zoom.px(8))
  }
}

/// `CommandPaletteSubmitButton`: Enter does it, or ⌘Enter while a row is highlighted.
private struct PaletteSubmitButton: View {
  let session: PaletteSession
  let entry: ProjectEntry

  var body: some View {
    if case .folder = entry.step, !entry.isBrowsing { EmptyView() } else {
      let title = entry.submitTitle(highlighted: session.highlighted)
      let keys = session.highlighted == nil ? "Enter" : "⌘ Enter"
      Button(action: entry.submit) {
        HStack(spacing: Zoom.px(6)) {
          Text(title)
          WebKbd(keys).padding(.trailing, -Zoom.px(2))
        }
      }
      .buttonStyle(.web(.outline, size: .xs)).disabled(!entry.canSubmit).fixedSize()
      .webTooltip("\(title) (\(keys))", describes: false)
    }
  }
}

private struct PaletteFooter: View {
  let session: PaletteSession
  let page: PalettePage?
  let entry: ProjectEntry?
  /// Messages may still join the results.
  let searching: Bool

  var body: some View {
    let nested = page.map { !$0.standsAlone } ?? false
    let verb = entry.map { $0.footerVerb(highlighted: session.highlighted) } ?? page?.verb ?? "Select"
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        PaletteKey { Icon(.arrowUp, size: 12) }
        PaletteKey { Icon(.arrowDown, size: 12) }
        Text("Navigate").textStyle(.sm, .medium)
      }
      if let verb { PaletteHint(name: "Enter", action: verb) }
      if nested { PaletteHint(name: "Backspace", action: "Back") }
      PaletteHint(name: "Esc", action: nested ? "Back" : "Close")
      Spacer(minLength: 0)
      if let entry, entry.opensFinder {
        Button("Open in Finder", action: entry.pickInFinder).buttonStyle(.webInline(.muted)).textStyle(.xs, .medium)
          .padding(.horizontal, Zoom.px(8)).disabled(entry.busy)
      } else if let note = page?.note ?? (searching ? "Searching messages…" : nil) {
        Text(note).textStyle(.xs)
      }
    }
    .paletteFooter(height: entry?.opensFinder == true ? 44 : 40)
  }
}

/// A key and what it does, in a `CommandFooter`.
struct PaletteHint: View {
  let name: String
  let action: String

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      PaletteKey { Text(name).textStyle(.xs, .medium) }
      Text(action).textStyle(.sm, .medium)
    }
    .fixedSize()
  }
}

struct PaletteKey<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content.foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(4)).frame(minWidth: Zoom.px(20), minHeight: Zoom.px(20))
      .background(Theme.foreground.opacity(0.08), in: rounded(Theme.Radius.sm))
  }
}

extension View {
  /// `CommandFooter`'s bar around the hints.
  func paletteFooter(height: CGFloat = 40) -> some View {
    foregroundStyle(Theme.mutedForeground).lineLimit(1)
      .padding(.horizontal, Zoom.px(16)).padding(.top, Theme.borderWidth)
      .frame(height: Zoom.px(height) + Theme.borderWidth)
      .background { Theme.foreground.opacity(0.025).divider(.top, Theme.foreground.opacity(0.07)) }
  }
}
