import SwiftUI
import T3Core
import T3Net

/// The Pull requests page's rows and remembered filters (usePullRequestListView.ts).
@MainActor @Observable
final class PullRequestListModel {
  private static let preferencesKey = "t3.pullRequests.preferences"
  private static let viewsKey = "t3.pullRequests.savedViews"

  let environment: AppModel
  var preferences: PullRequestListPreferences {
    didSet { if preferences != oldValue { Self.store(preferences.normalized, Self.preferencesKey) } }
  }
  private(set) var views: [PullRequestSavedView]
  private(set) var entries: [JSON]?
  private(set) var problems: [String] = []
  private(set) var error: String?
  private(set) var cursors: JSON?
  /// The host holds more than it lists, with no way to read on.
  private(set) var truncated = false
  private(set) var loadingMore = false
  private(set) var loading = false
  private(set) var refreshing = false
  /// The text the held rows answer.
  private(set) var searchedText = ""
  /// The hosts of the last listing: `host`, `kind`, `actions`, `configured`.
  private(set) var hosts: [JSON] = []
  /// Rows a quick action runs on.
  private(set) var acting: Set<String> = []
  private(set) var stacks: [PullRequestRef: PullRequestStack] = [:]
  private(set) var stackErrors: [PullRequestRef: String] = [:]
  private var viewers: JSON?
  private var searchingHosts: Set<String> = []
  /// Line counts listings leave out, by row.
  private var stats: [String: JSON] = [:]
  @ObservationIgnored private var wanted: [String: PullRequestRef] = [:]
  @ObservationIgnored private var asked: Set<String> = []
  @ObservationIgnored private var statsTask: Task<Void, Never>?

  init(environment: AppModel) {
    self.environment = environment
    preferences = Self.read(PullRequestListPreferences.self, Self.preferencesKey) ?? PullRequestListPreferences()
    views = Self.read([PullRequestSavedView].self, Self.viewsKey) ?? []
  }

  private static func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  private static func store(_ value: some Encodable, _ key: String) {
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
  }

  // MARK: Saved views

  var currentView: PullRequestSavedView? { views.first { $0.preferences.matches(preferences) } }

  func save(_ name: String) { setViews(views + [PullRequestSavedView(name: String(name.prefix(80)), preferences: preferences.normalized)]) }
  func rename(_ id: String, _ name: String) {
    setViews(views.map { view in
      var view = view
      if view.id == id { view.name = String(name.prefix(80)) }
      return view
    })
  }
  func update(_ id: String) {
    let current = preferences.normalized
    setViews(views.map { $0.id == id ? PullRequestSavedView(id: id, name: $0.name, preferences: current) : $0 })
  }
  func remove(_ id: String) { setViews(views.filter { $0.id != id }) }
  private func setViews(_ views: [PullRequestSavedView]) {
    self.views = views
    Self.store(views, Self.viewsKey)
  }

  // MARK: Rows

  var projects: [(id: String, project: JSON)] {
    environment.sections.compactMap { section in environment.project(section.id).map { (section.id, $0) } }
  }

  var projectIds: [String] {
    let ids = environment.sections.map(\.id)
    return preferences.projectId.map { ids.contains($0) ? [$0] : ids } ?? ids
  }

  private var parsed: (text: String, filters: PullRequestFilters) { PullRequestQuery.parse(preferences.q ?? "") }

  /// What a read depends on; the sort only reorders held rows.
  var request: PullRequestListPreferences {
    var request = preferences.normalized
    request.sort = nil
    return request
  }

  var groups: [PullRequestRows.Group] {
    let (text, typed) = parsed
    let filters = preferences.filters.combined(typed: typed)
    let host = preferences.host
    let rows = (entries ?? []).filter {
      (host == nil || $0["host"]?.string?.lowercased() == host?.lowercased()) && PullRequestRows.matches($0, filters, viewers: viewers)
    }.map { entry in
      guard entry["additions"]?.int == 0, entry["deletions"]?.int == 0, let stat = stats[PullRequestRows.key(entry)] else { return entry }
      return entry.setting("additions", stat["additions"]).setting("deletions", stat["deletions"])
    }.filter { entry in
      text.isEmpty || searchingHosts.contains(entry["host"]?.string ?? "") || Self.matches(entry, text)
    }
    let groups = PullRequestRows.groups(rows, viewers: viewers, involvement: preferences.involvement)
    return PullRequestRows.sorted(groups, by: preferences.sort ?? "ready", searching: !text.isEmpty, involvement: preferences.involvement)
  }

  /// Whether the host matched the search on something the row does not show.
  func matchedElsewhere(_ entry: JSON) -> Bool { PullRequestRows.matchedElsewhere(entry, parsed.text) }

  static func matches(_ entry: JSON, _ text: String) -> Bool {
    let fields = [
      "#\(entry["number"]?.int ?? 0)", entry["title"]?.string, entry["repository"]?.string, entry["headBranch"]?.string,
      entry["author"]?["login"]?.string,
    ].compactMap(\.self).joined(separator: " ")
    return text.split(whereSeparator: \.isWhitespace).allSatisfy { fields.localizedStandardContains($0) }
  }

  func load(more: Bool = false) async {
    let projectIds = projectIds
    guard let connection = environment.viewConnection, !projectIds.isEmpty else { return }
    let (text, typed) = parsed
    let request = request
    (loading, loadingMore) = (true, more)
    defer { if !Task.isCancelled { (loading, loadingMore) = (false, false) } }
    do {
      let result = try await connection.pullRequests(
        "list",
        PullRequestRef.list(
          projectIds: projectIds, state: request.state, involvement: request.involvement,
          filters: request.filters.combined(typed: typed), query: text, cursors: more ? cursors : nil))
      guard !Task.isCancelled, request == self.request, projectIds == self.projectIds else { return }
      let page = result["entries"]?.array ?? []
      if more {
        let held = Set((entries ?? []).map(PullRequestRows.key))
        entries = (entries ?? []) + page.filter { !held.contains(PullRequestRows.key($0)) }
      } else {
        entries = page
      }
      viewers = result["viewers"]
      hosts = result["providers"]?.array ?? []
      searchingHosts = Set(hosts.filter { $0["searchesOnHost"]?.bool == true }.compactMap { $0["host"]?.string })
      searchedText = request.q ?? ""
      problems = (result["errors"]?.array ?? []).compactMap { $0["message"]?.string }
      cursors = result["nextCursors"]?.object?.isEmpty == false ? result["nextCursors"] : nil
      truncated = cursors == nil && result["truncated"]?.bool == true
      error = nil
      if ["largest", "smallest"].contains(preferences.sort) { (entries ?? []).forEach(wantStats) }
    } catch {
      guard !Task.isCancelled else { return }
      self.error = PullRequestModel.message(error)
    }
  }

  func refresh() async {
    refreshing = true
    defer { refreshing = false }
    _ = try? await environment.viewConnection?.pullRequests("invalidate", [:])
    asked = []
    await load()
  }

  /// Rows on screen ask for their line counts together.
  func wantStats(_ entry: JSON) {
    let key = PullRequestRows.key(entry)
    guard entry["additions"]?.int == 0, entry["deletions"]?.int == 0, stats[key] == nil, let ref = PullRequestRef(entry: entry),
      asked.insert(key).inserted
    else { return }
    wanted[key] = ref
    guard statsTask == nil else { return }
    statsTask = Task {
      try? await Task.sleep(for: .milliseconds(150))
      let refs = Array(wanted.values.prefix(500))
      wanted = [:]
      statsTask = nil
      guard let result = try? await environment.viewConnection?.pullRequests("listStats", PullRequestRef.listStats(refs)) else { return }
      for stat in result["stats"]?.array ?? [] { stats[PullRequestRows.key(stat)] = stat }
    }
  }

  // MARK: Filter choices

  enum Facet: String { case authors, labels }

  /// Values the loaded rows carry, with how many rows have each, for the pickers before the host answers.
  func facets(_ kind: Facet) -> [(value: JSON, count: Int)] {
    var found: [String: (value: JSON, count: Int)] = [:]
    for entry in entries ?? [] {
      let values = kind == .labels ? entry["labels"]?.array ?? [] : [entry["author"] ?? .null]
      for value in values {
        guard let key = Self.name(value, kind)?.lowercased() else { continue }
        let counts = kind == .labels || entry["state"]?.string == "merged"
        found[key] = (value, (found[key]?.count ?? 0) + (counts ? 1 : 0))
      }
    }
    return found.values.sorted {
      $0.count != $1.count
        ? $0.count > $1.count : (Self.name($0.value, kind) ?? "").localizedStandardCompare(Self.name($1.value, kind) ?? "") == .orderedAscending
    }
  }

  static func name(_ value: JSON, _ kind: Facet) -> String? { value[kind == .authors ? "login" : "name"]?.string }

  func options(_ kind: Facet, _ query: String) async throws -> [JSON] {
    guard let connection = environment.viewConnection else { return [] }
    let result = try await connection.pullRequests(
      "filterOptions", PullRequestRef.filterOptions(kind: kind.rawValue, projectIds: projectIds, query: query))
    return result[kind.rawValue]?.array ?? []
  }

  // MARK: One row

  var showsProvider: Bool { Set((entries ?? []).compactMap { $0["provider"]?.string }).count > 1 }

  func offers(_ action: String, on entry: JSON) -> Bool {
    let host = hosts.first { $0["host"]?.string?.lowercased() == entry["host"]?.string?.lowercased() }
    return host?["actions"]?.array?.contains(.string(action)) == true
  }

  func checks(_ ref: PullRequestRef) async throws -> [JSON] {
    guard let connection = environment.viewConnection else { return [] }
    return try await connection.pullRequests("detail", .object(ref.payload))["checks"]?.array ?? []
  }

  func loadStack(_ ref: PullRequestRef) async {
    guard let connection = environment.viewConnection else { return }
    do {
      stacks[ref] = PullRequestStack(try await connection.pullRequests("stack", .object(ref.payload)))
      stackErrors[ref] = stacks[ref] == nil ? "This pull request is no longer in a stack." : nil
    } catch {
      stackErrors[ref] = PullRequestModel.message(error)
    }
  }

  /// A quick action from the row, on what the host reports now.
  func act(_ action: String, on entry: JSON) async {
    let key = PullRequestRows.key(entry)
    guard let connection = environment.viewConnection, let ref = PullRequestRef(entry: entry), acting.insert(key).inserted else { return }
    defer { acting.remove(key) }
    let model = PullRequestModel(ref: ref, connection: connection, environment: environment.capabilities)
    await model.load()
    if await model.run(action) { await load() }
  }

  /// A pasted pull request URL, on a project of its repository or else one on the same host that can lend its account.
  func pasted(_ text: String) -> PullRequestRef? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("http"), !text.contains(where: \.isWhitespace), let key = ThreadCommands.pullRequestKey(text) else { return nil }
    let identities = environment.sections.compactMap { section in
      environment.project(section.id)?["repositoryIdentity"]?["canonicalKey"]?.string.map { (id: section.id, key: $0.lowercased()) }
    }
    let match =
      identities.first { $0.key == "\(key.host)/\(key.repository)" } ?? identities.first { $0.key.hasPrefix("\(key.host)/") }
    return match.map { PullRequestRef(projectId: $0.id, host: key.host, repository: key.repository, number: key.number) }
  }
}

/// PullRequestsColumn.tsx: search, filters and the grouped rows.
struct PullRequestsColumn: View {
  @Bindable var list: PullRequestListModel
  let selected: PullRequestRef?
  let open: (PullRequestRef) -> Void
  /// At the header's right end while no pull request is open.
  let panelControl: AnyView?
  @State private var search: String
  @State private var width: CGFloat = 1143
  @State private var condensed = false
  @State private var searchOpen = false
  @FocusState private var searching: Bool

  private struct Listing: Equatable {
    let request: PullRequestListPreferences
    let projectIds: [String]
  }

  init(list: PullRequestListModel, selected: PullRequestRef?, panelControl: AnyView?, open: @escaping (PullRequestRef) -> Void) {
    (self.list, self.selected, self.panelControl, self.open) = (list, selected, panelControl, open)
    _search = State(initialValue: list.preferences.q ?? "")
  }

  var body: some View {
    let wide = width >= Zoom.px(512)
    WebScrollArea {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        Group {
          if wide {
            HStack(spacing: Zoom.px(8)) {
              searchField.frame(minWidth: Zoom.px(192))
              controls
            }
          } else {
            VStack(alignment: .leading, spacing: Zoom.px(8)) {
              searchField
              PullRequestFlow(spacing: Zoom.px(8)) { controls }
            }
          }
        }
        // `h-px` marker under the controls.
        .padding(.bottom, 1)
        results
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Zoom.px(24)).padding(.top, Zoom.px(24)).padding(.bottom, Zoom.px(48))
      .frame(maxWidth: Zoom.px(1152))
      .padding(.horizontal, Zoom.px(6))
      .frame(maxWidth: .infinity)
    }
    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > Zoom.px(wide ? 59 : 99) } action: { condensed = $1 }
    .webTopbarFade()
    .workspaceHeader { heading } trailing: {
      HStack(spacing: Zoom.px(6)) {
        if condensed { compactControls }
        if let panelControl { panelControl.padding(.trailing, Zoom.px(1)) }
      }
    }
    .background(Theme.background)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .task(id: Listing(request: list.request, projectIds: list.projectIds)) { await list.load() }
    .task(id: search) {
      if openPasted() { return }
      guard search != list.preferences.q ?? "" else { return }
      // Typing settles before the host is searched.
      try? await Task.sleep(for: .milliseconds(300))
      if !Task.isCancelled { list.preferences.q = search.isEmpty ? nil : search }
    }
    .onChange(of: list.preferences.q) { _, q in if !searching, (q ?? "") != search { search = q ?? "" } }
    .onAppear { PullRequestSpeedMode.shared.start() }
    .onDisappear { PullRequestSpeedMode.shared.stop() }
    .background {
      Button("Search pull requests") {
        if condensed { searchOpen = true }
        DispatchQueue.main.async { searching = true }
      }
      .keyboardShortcut("f").hidden()
    }
  }

  private func openPasted() -> Bool {
    guard let ref = list.pasted(search) else { return false }
    open(ref)
    search = ""
    list.preferences.q = nil
    return true
  }

  // MARK: Header

  @ViewBuilder private var heading: some View {
    HStack(spacing: Zoom.px(6)) {
      if !condensed || !(searchOpen || !search.isEmpty) {
        Text("Pull requests").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1).accessibilityAddTraits(.isHeader)
      }
      if condensed {
        if !(searchOpen || !search.isEmpty) { Text("/").textStyle(.sm).foregroundStyle(Theme.mutedForeground.opacity(0.5)) }
        PullRequestChoiceMenu(label: "Filter by state", selection: $list.preferences.state, options: PullRequestFilterMenu.states)
        PullRequestChoiceMenu(label: "Filter by involvement", selection: $list.preferences.involvement, options: PullRequestFilterMenu.involvements)
      }
    }
  }

  @ViewBuilder private var compactControls: some View {
    if searchOpen || !search.isEmpty {
      searchField.frame(minWidth: Zoom.px(120), maxWidth: Zoom.px(256))
        .onChange(of: searching) { _, on in if !on, search.isEmpty { searchOpen = false } }
    } else {
      WebButton(icon: .search, label: "Search pull requests", size: .iconSm) {
        searchOpen = true
        DispatchQueue.main.async { searching = true }
      }
    }
    refresh(.ghost, size: .iconSm)
  }

  private var searchField: some View {
    WebInput(
      "Search pull requests, or label:bug", text: $search, height: 34, icon: .search,
      busy: !search.isEmpty && (search != list.preferences.q ?? "" || list.searchedText != search)
    )
    .focused($searching)
    .onSubmit { if !openPasted() { list.preferences.q = search.isEmpty ? nil : search } }
    .onKeyPress(.escape) {
      guard !search.isEmpty else { return .ignored }
      search = ""
      list.preferences.q = nil
      return .handled
    }
    .accessibilityLabel("Search pull requests")
  }

  private func refresh(_ variant: WebButtonVariant, size: WebButtonSize) -> some View {
    Button { Task { await list.refresh() } } label: {
      WebRefreshIcon(refreshing: list.refreshing, size: 16, color: Theme.mutedForeground)
    }
    .buttonStyle(.web(variant, size: size))
    .disabled(list.refreshing)
    .accessibilityLabel("Refresh pull requests")
  }

  // MARK: Controls

  @ViewBuilder private var controls: some View {
    WebMenu(align: .end) {
      WebMenuPicker(selection: sort, options: PullRequestFilterMenu.sorts)
    } label: { WebButtonLabel(title: "Sort", icon: .arrowDownUp) }
      .buttonStyle(.web(.outline))
      .accessibilityLabel("Sort pull requests")
    PullRequestFilterMenu(list: list)
    PullRequestViewsMenu(list: list)
    WebMenu(align: .end) {
      WebMenuPicker(selection: $list.preferences.host, options: PullRequestFilterMenu.hosts(list))
    } label: { WebButtonLabel(title: list.preferences.host == nil ? "All" : nil, icon: .plug2) }
      .buttonStyle(.web(.outline, size: list.preferences.host == nil ? .default : .icon))
      .accessibilityLabel("Filter by provider")
    refresh(.outline, size: .icon).opacity(condensed ? 0 : 1)
  }

  private var sort: Binding<String> {
    Binding { list.preferences.sort ?? "ready" } set: { list.preferences.sort = $0 == "ready" ? nil : $0 }
  }

  // MARK: Rows

  @ViewBuilder private var results: some View {
    let groups = list.groups
    let empty = groups.allSatisfy(\.entries.isEmpty)
    if list.entries == nil, list.error == nil, !list.projectIds.isEmpty {
      PullRequestListGhost(caption: "Loading pull requests…")
    } else if empty, let error = list.error {
      WebEmpty("Could not load pull requests", icon: .gitPullRequestArrow, description: error) {
        WebButton("Retry", variant: .outline, size: .sm, loading: list.loading) { Task { await list.load() } }.disabled(list.loading)
      }
    } else if empty {
      PullRequestListEmpty(list: list, clear: {
        search = ""
        list.preferences.q = nil
      })
    } else {
      TimelineView(.everyMinute) { context in
        rows(groups).environment(\.pullRequestNow, context.date)
      }
      if let error = list.error {
        HStack(spacing: Zoom.px(12)) {
          Text("\(error) Showing the last pull requests loaded.").textStyle(.xs).frame(maxWidth: .infinity, alignment: .leading)
          WebButton("Retry", variant: .outline, size: .xs) { Task { await list.load() } }
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
        .box(Theme.warningSurface, border: Theme.warning.opacity(0.3), radius: Theme.Radius.lg)
      }
      if list.cursors != nil {
        Group {
          if list.loadingMore {
            HStack(spacing: Zoom.px(8)) {
              WebSpinner(size: 14)
              Text("Loading more").textStyle(.xs)
            }
          } else {
            WebButton("Load more pull requests", variant: .outline, size: .sm) { Task { await list.load(more: true) } }.disabled(list.loading)
          }
        }
        .foregroundStyle(Theme.mutedForeground)
        .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(12))
      } else if list.truncated {
        Text("Narrow your search to find more pull requests.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(12))
      }
    }
  }

  private func rows(_ groups: [PullRequestRows.Group]) -> some View {
    let rowWidth = PullRequestRowWidth(column: width)
    return LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
        if !group.title.isEmpty { heading(of: group).padding(.top, index > 0 ? Zoom.px(12) : 0) }
        ForEach(Array(group.entries.enumerated()), id: \.element["url"]) { index, entry in
          VStack(spacing: 0) {
            if index > 0 { WebSeparator() }
            PullRequestListRow(
              list: list, entry: entry, selected: selected != nil && PullRequestRef(entry: entry) == selected, width: rowWidth, open: open)
          }
        }
      }
    }
  }

  private func heading(of group: PullRequestRows.Group) -> some View {
    let icons: [String: Lucide] = ["authored": .penLine, "reviewRequested": .eye, "others": .users]
    return HStack(spacing: Zoom.px(8)) {
      Icon(icons[group.id] ?? .layers, size: 14)
      Text(group.title).accessibilityAddTraits(.isHeader)
      Text("\(group.entries.count)").monospacedDigit().foregroundStyle(Theme.mutedForeground.opacity(0.5))
      WebSeparator()
    }
    .textStyle(.xs, .medium)
    .foregroundStyle(Theme.mutedForeground.opacity(0.7))
    .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(4))
  }
}

/// `flex-wrap`: left to right, onto a new line when the width runs out.
struct PullRequestFlow: Layout {
  var spacing: CGFloat = 8
  var lineSpacing: CGFloat?

  private func place(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], sizes: [CGSize], size: CGSize) {
    var (x, y, line, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
    var (points, sizes): ([CGPoint], [CGSize]) = ([], [])
    for view in subviews {
      let ideal = view.sizeThatFits(.unspecified)
      let size = ideal.width > width ? view.sizeThatFits(.init(width: width, height: nil)) : ideal
      if x > 0, x + size.width > width {
        y += line + (lineSpacing ?? spacing)
        (x, line) = (0, 0)
      }
      points.append(CGPoint(x: x, y: y))
      sizes.append(size)
      x += size.width + spacing
      line = max(line, size.height)
      widest = max(widest, x - spacing)
    }
    return (points, sizes, CGSize(width: widest, height: y + line))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    place(proposal.width ?? .infinity, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let placed = place(bounds.width, subviews)
    for (index, view) in subviews.enumerated() {
      view.place(
        at: CGPoint(x: bounds.minX + placed.points[index].x, y: bounds.minY + placed.points[index].y), proposal: .init(placed.sizes[index]))
    }
  }
}
