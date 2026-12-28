import SwiftUI
import T3Core

/// Search, sort, filters and saved views above the list.
struct IssueListControls: View {
  @Bindable var model: IssuesModel
  /// Everything on one line; else the search has its own.
  let wide: Bool
  @State private var naming: Naming?
  @State private var projectQuery = ""
  @State private var personQuery = ""

  private struct Naming: Equatable {
    var id: UUID?
    var name: String
  }

  private var searching: Bool {
    let query = IssueListFilters.searchText(model.filters.query)
    return !query.isEmpty && model.loading || query != model.answeredQuery && model.loaded
  }

  var body: some View {
    let layout = wide ? AnyLayout(HStackLayout(spacing: Zoom.px(8))) : AnyLayout(VStackLayout(alignment: .leading, spacing: Zoom.px(8)))
    layout {
      WebInput("Search issues", text: $model.filters.query, size: .group, icon: .search, busy: searching)
        .onExitCommand { model.filters.query = "" }
        .accessibilityLabel("Search issues")
      IssueFlow(spacing: Zoom.px(8)) {
        sort
        filters
        views
        tracker
        Button { Task { await model.reload(refresh: true) } } label: { WebRefreshIcon(refreshing: model.loading, size: 16, color: Theme.mutedForeground) }
          .buttonStyle(.web(.outline, size: .icon))
          .disabled(model.loading)
          .accessibilityLabel("Refresh issues")
      }
      .fixedSize(horizontal: wide, vertical: true)
    }
    .webDialog(isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) { nameDialog }
  }

  private var sort: some View {
    WebMenu(align: .start) {
      WebMenuPicker(
        selection: $model.filters.sort,
        options: [.init("updated", "Recently updated", icon: .clock), .init("created", "Newest", icon: .calendarArrowDown)],
        brightIcons: true)
    } label: {
      WebButtonLabel(title: "Sort", icon: .arrowDownUp)
    }
    .buttonStyle(.web(.outline))
    .accessibilityLabel("Sort issues")
  }

  // MARK: Filters

  private static let states: [WebOption<String>] = [
    .init("open", "Open", icon: .circleDot), .init("closed", "Closed", icon: .circleCheck), .init("all", "All", icon: .layers),
  ]
  private static let involvements: [WebOption<String>] = [
    .init("all", "Everyone", icon: .users), .init("assigned", "Assigned to me", icon: .userCheck),
    .init("authored", "Opened by me", icon: .penLine), .init("mentioned", "Mentioning me", icon: .atSign),
  ]

  private var filters: some View {
    let held = model.filters
    let hidden = held.hiddenProjects.values.reduce(0) { $0 + $1.count }
    let count =
      (held.state == "open" ? 0 : 1) + (held.involvement == "all" ? 0 : 1) + (hidden == 0 ? 0 : 1) + (held.assignee == nil ? 0 : 1)
      + held.labels.count
    return WebMenu(align: .end) {
      choice("State", options: Self.states, value: $model.filters.state)
      choice("Involvement", options: Self.involvements, value: $model.filters.involvement)
      if !model.projects.isEmpty || hidden > 0 { projects(hidden: hidden) }
      WebMenuDivider()
      labels
      assignee
    } label: {
      HStack(spacing: Zoom.px(8)) {
        Icon(.listFilter, size: 16).foregroundStyle(Theme.mutedForeground).webIconInset()
        Text("Filters").textStyle(.sm, .medium)
        if count > 0 {
          Text(count, format: .number).textStyle(.xs, .medium).monospacedDigit().foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(6)).background(Theme.muted, in: Capsule())
        }
      }
    }
    .buttonStyle(.web(.outline))
  }

  private func choice(_ title: String, options: [WebOption<String>], value: Binding<String>) -> WebMenuSub {
    let chosen = options.first { $0.value == value.wrappedValue } ?? options[0]
    return WebMenuSub(title, detail: chosen.title, smallDetail: true) {
      WebMenuSection(title) { WebMenuPicker(selection: value, options: options, staysOpen: true, brightIcons: true, checks: true) }
    }
    .image { Self.glyph(chosen.icon ?? .layers) }
  }

  private static func glyph(_ icon: Lucide) -> some View { Icon(icon, size: 14).foregroundStyle(Theme.mutedForeground).opacity(0.8) }

  private func projects(hidden: Int) -> WebMenuSub {
    let searchable = model.projects.count > 8
    let search: (@MainActor () -> WebMenuSearch)? =
      searchable ? { @MainActor in WebMenuSearch(placeholder: "Search projects", query: $projectQuery) } : nil
    return WebMenuSub(
      "Projects", detail: hidden == 0 ? "All projects" : "\(hidden) hidden", smallDetail: true, search: search
    ) {
      let all = model.projects
      let needle = searchable ? projectQuery.trimmingCharacters(in: .whitespaces) : ""
      let shown = needle.isEmpty ? all : all.filter { $0.title.localizedStandardContains(needle) }
      let none = model.filters.hiddenProjects.isEmpty
      Self.check("Show all", none, image: Icon(.layers, size: 14).foregroundStyle(Theme.foreground)) {
        model.filters.hiddenProjects =
          none ? Dictionary(grouping: all, by: \.environment.key).mapValues { $0.map(\.id) } : [:]
      }
      WebMenuDivider()
      if shown.isEmpty { WebMenuItem("No matching projects.", disabled: true) {} }
      for project in shown {
        let on = !model.isHidden(project.id, in: project.environment)
        Self.check(project.title, on, image: Self.favicon(project.id, project.title, project.environment)) {
          model.setHidden(on, project.id, in: project.environment)
        }
      }
    }
    .image { Self.glyph(.folderGit2) }
  }

  private static func favicon(_ id: String, _ title: String, _ environment: AppModel) -> some View {
    let project = environment.project(id)
    let source = environment.viewConnection.flatMap { connection in
      project?["workspaceRoot"]?.string.map {
        ProjectFavicon.Source(connection: connection, root: $0, path: project?["faviconPath"]?.string)
      }
    }
    return ProjectFavicon(title: project?["title"]?.string ?? title, icon: project?["projectIcon"], source: source, size: 14)
  }

  private static func check(_ title: String, _ on: Bool, image: some View, action: @escaping @MainActor () -> Void) -> [WebMenuEntry] {
    [WebMenuEntry(title: title, image: AnyView(image), mark: .check(on), staysOpen: true, action: action)]
  }

  private var labels: WebMenuSub {
    let picked = model.filters.labels
    return WebMenuSub(
      "Labels", detail: picked.isEmpty ? "Any" : picked.count == 1 ? picked[0] : "\(picked.count) labels", smallDetail: true,
      search: {
        let candidates = model.candidates
        return WebMenuSearch(
          placeholder: "Search labels",
          empty: candidates.loading ? "" : candidates.error == nil ? "No labels found" : "The labels could not be read",
          busy: candidates.loading)
      }
    ) {
      // A picked label the listed scopes no longer offer stays here to be removed.
      let offered = model.candidates.labels
      let names = Set(offered.compactMap { $0["name"]?.string })
      for label in model.filters.labels.filter({ !names.contains($0) }).map({ ["name": .string($0)] as JSON }) + offered {
        let name = label["name"]?.string ?? ""
        let dot = Circle().fill(IssueLabelChip.color(label["color"]?.string) ?? Theme.mutedForeground)
          .frame(width: Zoom.px(10), height: Zoom.px(10))
        Self.check(name, model.filters.labels.contains(name), image: dot) { model.toggleLabel(name) }
      }
      if model.candidates.truncated { WebMenuItem("More labels exist than are listed here.", disabled: true) {} }
    }
    .image { Self.glyph(.tag).task { await model.loadCandidates() } }
  }

  private var assignee: WebMenuSub {
    WebMenuSub(
      "Assignee", detail: model.filters.assignee ?? "Anyone", smallDetail: true,
      search: { WebMenuSearch(placeholder: "Search people", query: $personQuery, busy: model.candidates.loading) }
    ) {
      let candidates = model.candidates
      let needle = personQuery.trimmingCharacters(in: .whitespaces)
      let held = model.filters.assignee
      let missing = held.map { name in candidates.people.contains { $0["login"]?.string?.lowercased() == name.lowercased() } ? [] : [name] } ?? []
      let people = missing.map { ["login": .string($0)] as JSON } + candidates.people
      let shown = needle.isEmpty
        ? people
        : people.filter { "\($0["login"]?.string ?? "") \($0["name"]?.string ?? "")".localizedStandardContains(needle) }
      [
        WebMenuEntry(title: "Anyone", image: AnyView(Icon(.layers, size: 14).foregroundStyle(Theme.foreground)), mark: .selected(held == nil), staysOpen: true) {
          model.filters.assignee = nil
        }
      ]
      for person in shown {
        let login = person["login"]?.string ?? ""
        let name = person["name"]?.string ?? ""
        [
          WebMenuEntry(
            title: login, mark: .selected(held?.lowercased() == login.lowercased()), staysOpen: true,
            action: { model.filters.assignee = login }, suffix: name.isEmpty ? "" : " · \(name)")
        ]
      }
      if shown.isEmpty, !candidates.loading, candidates.error != nil { WebMenuItem("The people could not be read", disabled: true) {} }
      if candidates.truncated { WebMenuItem("More people exist than are listed here.", disabled: true) {} }
    }
    .image {
      Self.glyph(.user).task(id: personQuery) {
        let query = personQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, query.count <= 320 else { return }
        try? await Task.sleep(for: .milliseconds(250))
        if !Task.isCancelled { await model.candidates.search(query) }
      }
    }
  }

  @ViewBuilder private var tracker: some View {
    if model.groups.count > 1 || model.filters.host != nil {
      let options = trackerOptions
      let chosen = options.first { $0.value == model.filters.host } ?? options[0]
      WebMenu(align: .start) {
        for option in options {
          [
            WebMenuEntry(
              title: option.title, image: AnyView(Self.mark(option.kind)), disabled: option.disabled,
              mark: .selected(option.value == model.filters.host)
            ) { model.filters.host = option.value }
          ]
        }
      } label: {
        HStack(spacing: Zoom.px(8)) {
          Self.mark(chosen.kind).webIconInset()
          Text(chosen.title).textStyle(.sm, .medium).lineLimit(1)
        }
      }
      .buttonStyle(.web(.outline))
      .accessibilityLabel("Filter by tracker: \(chosen.title)")
    }
  }

  @ViewBuilder private static func mark(_ kind: String?) -> some View {
    if let kind { IssueTrackerIcon(kind: kind, size: 14) } else { glyph(.plug2) }
  }

  private struct TrackerOption {
    var value: String?
    let title: String
    var kind: String?
    var disabled = false
  }

  private var trackerOptions: [TrackerOption] {
    var options = [TrackerOption(title: "All")]
    for group in model.groups where !options.contains(where: { $0.value == group.host }) {
      let name = IssueText.trackerName(group.kind)
      options.append(
        .init(
          value: group.host, title: name == group.host ? name : "\(name) (\(group.host))", kind: group.kind,
          disabled: group.tracker["configured"]?.bool != true))
    }
    if let host = model.filters.host, !options.contains(where: { $0.value == host }) {
      options.append(.init(value: host, title: host))
    }
    return options
  }

  // MARK: Saved views

  private var views: some View {
    let current = model.currentView
    return WebMenu(align: .start) {
      for view in model.views {
        WebMenuItem(view.name, icon: current?.view.id == view.id && current?.modified == false ? .check : .bookmark) { model.apply(view) }
      }
      WebMenuDivider()
      WebMenuItem("Save current view…", icon: .plus) {
        naming = Naming(name: model.filters.involvement == "assigned" ? "Issues Assigned to Me" : "")
      }
      if let current {
        if current.modified { WebMenuItem("Update saved view") { model.overwrite(current.view) } }
        WebMenuItem("Rename view…") { naming = Naming(id: current.view.id, name: current.view.name) }
        WebMenuItem("Delete view", role: .destructive) { model.delete(current.view) }
      }
    } label: {
      HStack(spacing: Zoom.px(8)) {
        Icon(.bookmark, size: 16).foregroundStyle(Theme.mutedForeground).webIconInset()
        Text(current?.view.name ?? "Views").textStyle(.sm, .medium).lineLimit(1).modifier(WebMaxWidth(limit: 160))
        if current?.modified == true { Text("*").textStyle(.sm, .medium).accessibilityLabel("Modified view") }
        Icon(.chevronDown, size: 12).foregroundStyle(Theme.mutedForeground).webIconInset()
      }
    }
    .buttonStyle(.web(.outline))
    .webTooltip(current?.view.name ?? "Saved issue views", describes: false)
    .accessibilityLabel("Saved issue views")
  }

  @ViewBuilder private var nameDialog: some View {
    let problem = naming.flatMap { model.nameProblem($0.name, editing: $0.id) }
    let name = Binding { naming?.name ?? "" } set: { naming?.name = String($0.prefix(80)) }
    WebDialog(
      naming?.id == nil ? "Save issue view" : "Rename issue view", description: "Save your search, filters, and sort order on this device."
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebLabel("View name")
        WebInput("Issues Assigned to Me", text: name, invalid: problem != nil && naming?.name.isEmpty == false)
          .onSubmit(save)
          .accessibilityLabel("View name")
        if let problem, naming?.name.isEmpty == false {
          Text(problem).textStyle(.sm).foregroundStyle(Theme.destructiveForeground)
        }
      }
    } footer: {
      WebDialogClose()
      WebButton("Save", action: save).disabled(problem != nil)
    }
  }

  private func save() {
    guard let naming, model.nameProblem(naming.name, editing: naming.id) == nil else { return }
    model.saveView(naming.name, editing: naming.id)
    self.naming = nil
  }
}
