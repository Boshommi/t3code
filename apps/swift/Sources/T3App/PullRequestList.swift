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
  private(set) var loadingMore = false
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
  func remove(_ id: String) { setViews(views.filter { $0.id != id }) }
  private func setViews(_ views: [PullRequestSavedView]) {
    self.views = views
    Self.store(views, Self.viewsKey)
  }

  // MARK: Rows

  var projects: [(id: String, title: String)] {
    environment.sections.compactMap { section in
      environment.project(section.id).map { (section.id, $0["title"]?.string ?? section.title) }
    }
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
    let rows = (entries ?? []).filter { PullRequestRows.matches($0, filters, viewers: viewers) }.map { entry in
      guard entry["additions"]?.int == 0, entry["deletions"]?.int == 0, let stat = stats[PullRequestRows.key(entry)] else { return entry }
      return entry.setting("additions", stat["additions"]).setting("deletions", stat["deletions"])
    }.filter { entry in
      text.isEmpty || searchingHosts.contains(entry["host"]?.string ?? "") || Self.matches(entry, text)
    }
    let groups = PullRequestRows.groups(rows, viewers: viewers, involvement: preferences.involvement)
    return PullRequestRows.sorted(groups, by: preferences.sort ?? "ready", searching: !text.isEmpty, involvement: preferences.involvement)
  }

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
    loadingMore = more
    defer { loadingMore = false }
    do {
      let result = try await connection.call(
        "pullRequests.list",
        payload: PullRequestRef.list(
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
      searchingHosts = Set((result["providers"]?.array ?? []).filter { $0["searchesOnHost"]?.bool == true }.compactMap { $0["host"]?.string })
      problems = (result["errors"]?.array ?? []).map { "\($0["projectTitle"]?.string ?? ""): \($0["message"]?.string ?? "")" }
      cursors = result["nextCursors"]?.object?.isEmpty == false ? result["nextCursors"] : nil
      error = nil
      if ["largest", "smallest"].contains(preferences.sort) { (entries ?? []).forEach(wantStats) }
    } catch {
      guard !Task.isCancelled else { return }
      self.error = PullRequestModel.message(error)
    }
  }

  func refresh() async {
    _ = try? await environment.viewConnection?.call("pullRequests.invalidate", payload: [:])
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
      guard let result = try? await environment.viewConnection?.call("pullRequests.listStats", payload: PullRequestRef.listStats(refs)) else { return }
      for stat in result["stats"]?.array ?? [] { stats[PullRequestRows.key(stat)] = stat }
    }
  }

  /// Values the loaded rows carry, for the filter pickers before the host answers.
  func facets(_ kind: PullRequestFilterPicker.Kind) -> [String] {
    let values = (entries ?? []).flatMap { entry in
      kind == .authors ? [entry["author"]?["login"]?.string].compactMap(\.self) : (entry["labels"]?.array ?? []).compactMap { $0["name"]?.string }
    }
    var seen = Set<String>()
    return values.filter { seen.insert($0.lowercased()).inserted }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  func options(_ kind: PullRequestFilterPicker.Kind, _ query: String) async -> [String] {
    guard let connection = environment.viewConnection else { return [] }
    let result = try? await connection.call(
      "pullRequests.filterOptions",
      payload: PullRequestRef.filterOptions(kind: kind.rawValue, projectIds: projectIds, query: query))
    return (result?[kind.rawValue]?.array ?? []).compactMap { $0[kind == .authors ? "login" : "name"]?.string }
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

/// The Pull requests page: the server's listing across this environment's
/// projects, plus pull requests linked to threads.
struct PullRequestsView: View {
  let model: AppModel
  let close: () -> Void
  @State private var list: PullRequestListModel
  @State private var search: String
  @State private var opened: PullRequestRef?
  @State private var naming: Naming?
  @State private var name = ""
  @FocusState private var searching: Bool

  private struct Naming: Identifiable {
    /// Nil saves the current filters as a new view.
    let view: PullRequestSavedView?
    var id: String { view?.id ?? "new" }
  }

  private struct Listing: Equatable {
    let request: PullRequestListPreferences
    let projectIds: [String]
  }

  init(model: AppModel, close: @escaping () -> Void) {
    self.model = model
    self.close = close
    let list = PullRequestListModel(environment: model)
    _list = State(initialValue: list)
    _search = State(initialValue: list.preferences.q ?? "")
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      rows
    }
    .frame(minWidth: Zoom.px(820), minHeight: Zoom.px(560))
    .task(id: Listing(request: list.request, projectIds: list.projectIds)) { await list.load() }
    .task(id: search) {
      if let ref = list.pasted(search) {
        opened = ref
        search = ""
        list.preferences.q = nil
        return
      }
      guard search != list.preferences.q ?? "" else { return }
      // Typing settles before the host is searched.
      try? await Task.sleep(for: .milliseconds(300))
      if !Task.isCancelled { list.preferences.q = search.isEmpty ? nil : search }
    }
    .sheet(item: $opened) { ref in
      if let connection = model.viewConnection {
        PullRequestDetailView(ref: ref, connection: connection, environment: model.capabilities) { opened = nil }
      }
    }
    .alert(naming?.view == nil ? "Save view" : "Rename view", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { naming in
      TextField("Name", text: $name)
      Button("Save") {
        if let view = naming.view { list.rename(view.id, trimmedName) } else { list.save(trimmedName) }
      }
      .disabled(nameError(naming) != nil)
      Button("Cancel", role: .cancel) {}
    } message: { naming in
      Text(nameError(naming) ?? "Keeps the scope, filters, search and order.")
    }
  }

  private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func nameError(_ naming: Naming) -> String? { PullRequestSavedView.nameError(name, in: list.views, id: naming.view?.id) }

  // MARK: Toolbar

  private var toolbar: some View {
    @Bindable var list = list
    return VStack(spacing: Zoom.px(8)) {
      HStack {
        Text("Pull requests").font(.ui(.headline))
        TextField("Search, or paste a pull request URL", text: $search).textFieldStyle(.roundedBorder).focused($searching)
          .help("Also takes label:, -label:, author:, draft:, review: and checks:")
        Button("Search") { searching = true }.keyboardShortcut("f").hidden().frame(width: 0)
        Picker("Sort", selection: Binding(get: { list.preferences.sort ?? "ready" }, set: { list.preferences.sort = $0 == "ready" ? nil : $0 })) {
          Text("Ready to merge").tag("ready")
          Text("Blocked").tag("blocked")
          Text("Recently updated").tag("updated")
          Text("Newest").tag("newest")
          Text("Oldest").tag("oldest")
          Text("Largest").tag("largest")
          Text("Smallest").tag("smallest")
        }
        .fixedSize()
        viewsMenu
        Button { Task { await list.refresh() } } label: { Image(systemName: "arrow.clockwise") }
          .help("Refresh").accessibilityLabel("Refresh")
        Button("Done", action: close).keyboardShortcut(.cancelAction)
      }
      HStack {
        Picker("", selection: $list.preferences.state) {
          Text("Open").tag("open")
          Text("Merged").tag("merged")
          Text("Closed").tag("closed")
          Text("All").tag("all")
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Picker("Involvement", selection: $list.preferences.involvement) {
          Text("Everyone’s").tag("all")
          Text("Review requested").tag("reviewing")
          Text("Authored by me").tag("authored")
        }
        .labelsHidden().fixedSize()
        filtersMenu
        PullRequestFilterPicker(list: list, kind: .authors)
        PullRequestFilterPicker(list: list, kind: .labels)
        Spacer()
      }
    }
    .padding()
  }

  private var filtersMenu: some View {
    @Bindable var list = list
    let count = [list.preferences.draft, list.preferences.review, list.preferences.checks, list.preferences.projectId].compactMap(\.self).count
    return Menu(count == 0 ? "Filters" : "Filters (\(count))") {
      Picker("Project", selection: $list.preferences.projectId) {
        Text("All projects").tag(String?.none)
        ForEach(list.projects, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
      }
      .pickerStyle(.menu)
      Picker("Drafts", selection: $list.preferences.draft) {
        Text("Any").tag(String?.none)
        Text("Only drafts").tag(String?.some("only"))
        Text("Hide drafts").tag(String?.some("hide"))
      }
      .pickerStyle(.menu)
      Picker("Review", selection: $list.preferences.review) {
        Text("Any").tag(String?.none)
        Text("Approved").tag(String?.some("approved"))
        Text("Changes requested").tag(String?.some("changes-requested"))
        Text("Review required").tag(String?.some("review-required"))
        Text("No decision").tag(String?.some("none"))
      }
      .pickerStyle(.menu)
      Picker("Checks", selection: $list.preferences.checks) {
        Text("Any").tag(String?.none)
        Text("Passing").tag(String?.some("passing"))
        Text("Failing").tag(String?.some("failing"))
      }
      .pickerStyle(.menu)
      Divider()
      Button("Reset filters") { reset() }.disabled(list.preferences.filterCount == 0 && search.isEmpty)
    }
    .fixedSize()
  }

  private func reset() {
    var fresh = PullRequestListPreferences()
    fresh.state = list.preferences.state
    fresh.involvement = list.preferences.involvement
    fresh.sort = list.preferences.sort
    list.preferences = fresh
    search = ""
  }

  private var viewsMenu: some View {
    let current = list.currentView
    return Menu(current?.name ?? "Views") {
      ForEach(list.views) { view in
        Button {
          list.preferences = view.preferences
          search = view.preferences.q ?? ""
        } label: {
          if view.id == current?.id { Label(view.name, systemImage: "checkmark") } else { Text(view.name) }
        }
      }
      if !list.views.isEmpty { Divider() }
      Button("Save current filters as a view…") {
        name = list.preferences.involvement == "reviewing" ? "PRs Requesting My Review" : ""
        naming = Naming(view: nil)
      }
      .disabled(current != nil)
      if let current {
        Button("Rename “\(current.name)”…") {
          name = current.name
          naming = Naming(view: current)
        }
        Button("Delete “\(current.name)”") { list.remove(current.id) }
      }
    }
    .fixedSize()
  }

  // MARK: Rows

  private var rows: some View {
    let groups = list.groups
    let text = PullRequestQuery.parse(list.preferences.q ?? "").text
    let linked = list.preferences.filterCount > 0 || list.preferences.involvement != "all" ? [] : model.allPullRequests.filter { entry in
      (list.preferences.state == "all" || (entry.link.state ?? "open") == list.preferences.state)
        && (text.isEmpty || "\(entry.link.title) \(entry.link.repository)#\(entry.link.number)".localizedStandardContains(text))
    }
    return List {
      if let error = list.error { Text(error).foregroundStyle(Theme.error).textSelection(.enabled) }
      ForEach(list.problems, id: \.self) { Text($0).font(.ui(.caption)).foregroundStyle(Theme.warning).textSelection(.enabled) }
      if !linked.isEmpty {
        Section("Linked to threads") {
          ForEach(linked) { entry in
            HStack {
              PullRequestRow(
                title: entry.link.title, subtitle: "\(entry.link.repository)#\(entry.link.number) · \(entry.threadTitle)",
                state: entry.link.state, checks: entry.link.checks)
              Button("Thread") {
                close()
                model.open(threadId: entry.threadId)
              }
              Button("Details") {
                opened = PullRequestRef(
                  projectId: entry.projectId, host: entry.link.host, repository: entry.link.repository, number: entry.link.number)
              }
            }
            .buttonStyle(.borderless)
          }
        }
      }
      if list.entries == nil, list.error == nil, !list.projectIds.isEmpty {
        ProgressView().frame(maxWidth: .infinity)
      } else if groups.allSatisfy(\.entries.isEmpty), list.error == nil, list.problems.isEmpty {
        Text("No pull requests match.").foregroundStyle(.secondary)
      }
      ForEach(groups) { group in
        Section(group.title.isEmpty ? "On the host" : group.title) {
          ForEach(group.entries, id: \.self["url"]) { entry in
            Button { opened = PullRequestRef(entry: entry) } label: {
              PullRequestRow(
                title: entry["title"]?.string ?? "",
                subtitle: "\(entry["repository"]?.string ?? "")#\(entry["number"]?.int ?? 0) · \(entry["author"]?["login"]?.string ?? "ghost") · \(entry["headBranch"]?.string ?? "")",
                state: entry["state"]?.string, draft: entry["isDraft"]?.bool == true, checks: entry["checksState"]?.string, entry: entry)
            }
            .buttonStyle(.plain)
            .onAppear { list.wantStats(entry) }
            .contextMenu {
              if let url = entry["url"]?.string {
                Button("Copy link") { copyToPasteboard(url) }
                if let url = URL(string: url) { Link("Open on host", destination: url) }
              }
              Button("Copy number") { copyToPasteboard("#\(entry["number"]?.int ?? 0)") }
            }
          }
        }
      }
      if list.cursors != nil {
        Button(list.loadingMore ? "Loading…" : "Load more") { Task { await list.load(more: true) } }.disabled(list.loadingMore)
      }
    }
  }
}

private struct PullRequestRow: View {
  let title: String
  let subtitle: String
  let state: String?
  var draft = false
  var checks: String?
  var entry: JSON?

  private var decision: (String, String, Color)? {
    switch entry?["reviewDecision"]?.string {
    case "approved": ("person.crop.circle.badge.checkmark", "Approved", Theme.success)
    case "changes-requested": ("person.crop.circle.badge.exclamationmark", "Changes requested", Theme.error)
    default: nil
    }
  }

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: Zoom.px(6)) {
          Text(title).lineLimit(1)
          ForEach(Array((entry?["labels"]?.array ?? []).prefix(3).enumerated()), id: \.offset) { _, label in PullRequestLabelChip(label: label) }
        }
        Text(subtitle).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      if entry?["mergeability"]?.string == "conflicting" {
        Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning).help("Conflicts with its base branch")
          .accessibilityLabel("Conflicts")
      }
      if let entry, let additions = entry["additions"]?.int, let deletions = entry["deletions"]?.int, additions + deletions > 0 {
        DiffCounts(additions: additions, deletions: deletions)
      }
      if let (icon, label, color) = decision { Image(systemName: icon).foregroundStyle(color).help(label).accessibilityLabel(label) }
      if let checks {
        Image(systemName: PullRequestDetailView.checkIcon(checks)).foregroundStyle(PullRequestDetailView.checkColor(checks))
          .help("Checks \(checks)").accessibilityLabel("Checks \(checks)")
      }
      PullRequestStateBadge(state: state, draft: draft)
    }
    .contentShape(Rectangle())
  }
}

/// Author or labels, suggested from the loaded rows and searched on the host.
struct PullRequestFilterPicker: View {
  enum Kind: String { case authors, labels }

  let list: PullRequestListModel
  let kind: Kind
  @State private var open = false
  @State private var query = ""
  @State private var hosted: [String] = []

  private var selected: [String] {
    kind == .authors ? list.preferences.author.map { [$0] } ?? [] : list.preferences.labels ?? []
  }

  private var title: String {
    if kind == .authors { return list.preferences.author.map { "Author: \($0 == "me" ? "me" : $0)" } ?? "Author" }
    return selected.isEmpty ? "Labels" : selected.count == 1 ? selected[0] : "Labels (\(selected.count))"
  }

  private var choices: [String] {
    let loaded = list.facets(kind).filter { query.isEmpty || $0.localizedStandardContains(query) }
    let mine = kind == .authors && (query.isEmpty || "me".hasPrefix(query.lowercased())) ? ["me"] : []
    var seen = Set<String>()
    return (selected + mine + loaded.prefix(50) + hosted).filter { seen.insert($0.lowercased()).inserted }.prefix(100).map(\.self)
  }

  var body: some View {
    Button(title) { open = true }
      .popover(isPresented: $open, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          TextField(kind == .authors ? "Search authors" : "Search labels", text: $query).textFieldStyle(.roundedBorder)
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(choices, id: \.self) { value in
                let on = selected.contains { $0.lowercased() == value.lowercased() }
                Button { toggle(value, on) } label: {
                  HStack {
                    Text(value == "me" && kind == .authors ? "Me" : value).lineLimit(1)
                    Spacer()
                    if on { Image(systemName: "checkmark") }
                  }
                  .padding(.vertical, Zoom.px(4)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
              }
            }
          }
          .frame(height: Zoom.px(220))
          if !selected.isEmpty {
            Button("Clear") { if kind == .authors { list.preferences.author = nil } else { list.preferences.labels = nil } }
          }
        }
        .font(.ui(.callout))
        .padding(Zoom.px(10))
        .frame(width: Zoom.px(240))
        .task(id: query) {
          if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
          guard !Task.isCancelled else { return }
          let found = await list.options(kind, query)
          if !Task.isCancelled { hosted = found }
        }
      }
  }

  private func toggle(_ value: String, _ on: Bool) {
    if kind == .authors {
      list.preferences.author = on ? nil : value
      open = false
    } else {
      let rest = selected.filter { $0.lowercased() != value.lowercased() }
      list.preferences.labels = on ? (rest.isEmpty ? nil : rest) : Array((rest + [value]).prefix(10))
    }
  }
}
