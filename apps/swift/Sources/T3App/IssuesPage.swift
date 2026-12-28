import SwiftUI
import T3Core
import T3Net

/// The window's content while Issues is open: the list, and the chosen issue beside it or, in a
/// narrow window, in its place (apps/web/src/components/issue/IssuesPage.tsx).
struct IssuesPage: View {
  let state: AppState
  @State private var model: IssuesModel
  @State private var selection: Selection?
  @State private var width: CGFloat = 0
  @State private var creating = false
  @State private var connecting = false
  @State private var searched = ""

  struct Selection: Equatable {
    let environment: String
    let ref: IssueRef
    /// The list row it was picked from.
    var row: String?
  }

  init(state: AppState) {
    self.state = state
    _model = State(initialValue: IssuesModel(state: state))
  }

  private var sideBySide: Bool { width >= Zoom.px(820) }

  private struct ReloadKey: Equatable {
    let filters: IssueListFilters
    let environments: [String]
  }

  /// The tracker filter only hides sections, so it reads nothing again.
  private var reloadKey: ReloadKey {
    var filters = model.filters
    filters.host = nil
    filters.query = IssueListFilters.searchText(filters.query)
    return ReloadKey(filters: filters, environments: model.environments.map(\.key))
  }

  var body: some View {
    HStack(spacing: 0) {
      if sideBySide || selection == nil {
        VStack(spacing: 0) {
          IssueListControls(model: model)
          Divider()
          list
        }
        .frame(width: sideBySide ? max(Zoom.px(340), width * 0.38) : nil)
        .frame(maxWidth: sideBySide ? nil : .infinity)
      }
      if sideBySide { Divider() }
      if let selection, let environment = state.environment(selection.environment) {
        IssueDetailView(
          state: state, environment: environment, ref: selection.ref,
          changed: { model.update($0, ref: selection.ref, in: selection.environment) },
          back: sideBySide ? nil : { self.selection = nil })
          .id("\(selection.environment)|\(selection.ref.hashValue)")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if sideBySide {
        ContentUnavailableView("No issue selected", systemImage: "smallcircle.filled.circle", description: Text("Pick an issue to read it here."))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .background(Theme.background)
    .navigationTitle("Issues")
    .workspaceHeader {
      HStack(spacing: Zoom.px(8)) {
        Text("Issues").font(.scaled(14, weight: .medium)).foregroundStyle(Theme.foreground)
        if model.loading { ProgressView().controlSize(.small) }
      }
    } trailing: {
      SidebarIconButton(icon: "plus", label: "New issue") { creating = true }
        .disabled(model.environments.isEmpty)
      SidebarIconButton(icon: "arrow.clockwise", label: "Refresh issues") { Task { await model.reload(refresh: true) } }
        .disabled(model.loading)
      SidebarIconButton(icon: "link", label: "Issue trackers") { connecting = true }
      SidebarIconButton(icon: "xmark", label: "Close issues") { IssuesPresenter.shared.close(state) }
    }
    .task(id: reloadKey) {
      let query = reloadKey.filters.query
      if query != searched {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searched = query
      }
      await model.reload()
    }
    .onChange(of: IssuesPresenter.shared.target?.ref, initial: true) {
      guard let target = IssuesPresenter.shared.target else { return }
      selection = Selection(environment: target.environment, ref: target.ref)
      IssuesPresenter.shared.target = nil
    }
    .onChange(of: state.selectionTag) { _, tag in if tag != nil { IssuesPresenter.shared.dismissed() } }
    .onChange(of: state.current?.draftProjectId) { _, draft in if draft != nil { IssuesPresenter.shared.dismissed() } }
    .shortcutHandlers([
      "navigation.back": {
        if selection != nil, !sideBySide { selection = nil } else { IssuesPresenter.shared.close(state) }
        return true
      }
    ])
    .sheet(isPresented: $creating) {
      NewIssueView(model: model) { environment, ref in
        creating = false
        guard let ref else { return }
        selection = Selection(environment: environment, ref: ref)
        Task { await model.reload(refresh: true) }
      }
    }
    .sheet(isPresented: $connecting) {
      IssueTrackersSheet(state: state) {
        connecting = false
        Task { await model.reload(refresh: true) }
      }
    }
  }

  // MARK: List

  @ViewBuilder private var list: some View {
    let groups = model.shownGroups
    if model.environments.isEmpty {
      ContentUnavailableView(
        "Issues unavailable", systemImage: "smallcircle.filled.circle",
        description: Text(
          state.environments.contains { $0.phase == .live }
            ? "Update this environment's T3 Code server to browse issues." : "Not connected to a server."))
        .frame(maxHeight: .infinity)
    } else if model.everyProjectHidden {
      ContentUnavailableView {
        Label("Every project is hidden", systemImage: "eye.slash")
      } actions: {
        Button("Show all projects") { model.filters.hiddenProjects = [:] }
      }
      .frame(maxHeight: .infinity)
    } else if groups.isEmpty, model.failures.isEmpty {
      if model.loaded {
        ContentUnavailableView {
          Label("No trackers to read", systemImage: "smallcircle.filled.circle")
        } description: {
          Text("Add a project whose remote is on a supported tracker, or connect Linear or Jira.")
        } actions: {
          Button("Connect a tracker…") { connecting = true }
        }
        .frame(maxHeight: .infinity)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    } else {
      List(selection: Binding(get: { selection?.row }, set: { select($0, in: groups) })) {
        ForEach(model.failures, id: \.environment) { failure in
          IssueListProblem(title: failure.environment, message: failure.message)
        }
        ForEach(groups) { group in
          Section {
            section(group)
          } header: {
            header(group)
          }
        }
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
    }
  }

  private func select(_ id: String?, in groups: [IssueGroup]) {
    guard let id, let row = groups.lazy.flatMap(\.rows).first(where: { $0.id == id }), let ref = row.ref else { return }
    selection = Selection(environment: row.environment, ref: ref, row: id)
  }

  private func header(_ group: IssueGroup) -> some View {
    let projects = group.tracker["projectCount"]?.int ?? 0
    return Text("\(IssueText.trackerName(group.kind)) · \(group.host) · \(projects) \(projects == 1 ? "project" : "projects")")
      .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
  }

  @ViewBuilder private func section(_ group: IssueGroup) -> some View {
    if group.tracker["configured"]?.bool != true {
      HStack {
        IssueListProblem(
          title: "Not connected", message: group.tracker["detail"]?.string ?? "This tracker cannot be read right now.")
        Spacer(minLength: 0)
        Button("Set up…") {
          if ["linear", "jira"].contains(group.kind) {
            connecting = true
          } else {
            NotificationCenter.default.post(name: .showSettings, object: SettingsPage.sourceControl)
          }
        }
        .controlSize(.small)
      }
    }
    ForEach(group.errors.indices, id: \.self) { index in
      IssueListProblem(title: group.errors[index].project, message: group.errors[index].message)
    }
    ForEach(group.rows) { row in
      IssueRowView(entry: row.entry, sort: model.filters.sort).tag(row.id)
    }
    if group.rows.isEmpty, group.errors.isEmpty, group.tracker["configured"]?.bool == true, !model.loading {
      Text(model.filters.query.isEmpty ? "No issues under these filters." : "Nothing matches that.")
        .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
    }
    if !group.more.isEmpty {
      let failure = model.moreFailure(group)
      HStack {
        if let failure { Text(failure).font(Theme.Text.xs).foregroundStyle(Theme.error).lineLimit(2) }
        Button(failure == nil ? "Load more" : "Retry") { Task { await model.loadMore(group) } }
          .controlSize(.small).disabled(model.loadingMore.contains(group.id))
        if model.loadingMore.contains(group.id) { ProgressView().controlSize(.small) }
      }
      .frame(maxWidth: .infinity)
      .selectionDisabled()
    }
  }
}

private struct IssueListProblem: View {
  let title: String
  let message: String

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      Label(title, systemImage: "exclamationmark.triangle").font(Theme.Text.sm)
      Text(message).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
    }
    .padding(.vertical, Zoom.px(2))
    .selectionDisabled()
  }
}

/// IssueRow.tsx: state, title, then the key, dates, comments, labels and people.
struct IssueRowView: View {
  let entry: JSON
  let sort: String

  var body: some View {
    let labels = entry["labels"]?.array ?? []
    let assignees = (entry["assignees"]?.array ?? []).compactMap { $0["login"]?.string }
    let comments = entry["commentCount"]?.int ?? 0
    HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
      IssueStateGlyph(state: entry["state"] ?? .null)
      VStack(alignment: .leading, spacing: Zoom.px(3)) {
        Text(entry["title"]?.string ?? "").font(.scaled(13, weight: .medium)).lineLimit(2)
        HStack(spacing: Zoom.px(6)) {
          Text(IssuePresentation.displayKey(entry)).lineLimit(1).truncationMode(.middle)
          Text(IssueText.ago(entry[sort == "created" ? "createdAt" : "updatedAt"]?.string)).fixedSize()
          if comments > 0 { Label("\(comments)", systemImage: "bubble.left").labelStyle(.titleAndIcon).fixedSize() }
        }
        .font(Theme.Text.xs).foregroundStyle(.secondary)
        if !labels.isEmpty || !assignees.isEmpty {
          HStack(spacing: Zoom.px(4)) {
            ForEach(labels.prefix(3).indices, id: \.self) { IssueLabelChip(label: labels[$0]) }
            if labels.count > 3 { Text("+\(labels.count - 3)").font(Theme.Text.xxs).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            if let first = assignees.first {
              Text(assignees.count > 1 ? "\(first) +\(assignees.count - 1)" : first)
                .font(Theme.Text.xxs).foregroundStyle(.secondary).lineLimit(1)
                .help("Assigned to \(assignees.joined(separator: ", "))")
            }
          }
        }
      }
    }
    .padding(.vertical, Zoom.px(4))
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Search, state tabs, saved views and the filter menu above the list.
private struct IssueListControls: View {
  @Bindable var model: IssuesModel
  @State private var picking: Pick?
  @State private var naming = false
  @State private var viewName = ""

  private enum Pick: Identifiable {
    case labels, assignee, projects
    var id: Self { self }
  }

  private static let involvements = [
    ("all", "Everyone"), ("assigned", "Assigned to me"), ("authored", "Opened by me"), ("mentioned", "Mentioning me"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(6)) {
        Image(systemName: "magnifyingglass").foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
        TextField("Search issues", text: $model.filters.query).textFieldStyle(.plain)
          .onExitCommand { model.filters.query = "" }
        if !model.filters.query.isEmpty {
          Button("Clear search", systemImage: "xmark.circle.fill") { model.filters.query = "" }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.mutedForeground)
        }
      }
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28))
      .overlay { RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.border) }
      HStack(spacing: Zoom.px(8)) {
        Picker("State", selection: $model.filters.state) {
          Text("Open").tag("open")
          Text("Closed").tag("closed")
          Text("All").tag("all")
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Spacer(minLength: 0)
        viewsMenu
        filterMenu.popover(item: $picking, arrowEdge: .bottom) { picker($0) }
      }
      chips
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(12))
    .alert("Save this view", isPresented: $naming) {
      TextField("Name", text: $viewName)
      Button("Save") { model.saveView(viewName) }.disabled(model.nameProblem(viewName) != nil)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(viewName.isEmpty ? "Keeps the filters, search and order under a name." : model.nameProblem(viewName) ?? "")
    }
  }

  private var viewsMenu: some View {
    Menu {
      ForEach(model.views) { view in
        Toggle(view.name, isOn: Binding(get: { model.currentView?.id == view.id }, set: { _ in model.filters = view.filters }))
      }
      if !model.views.isEmpty { Divider() }
      Button("Save Current Filters…") {
        viewName = model.filters.involvement == "assigned" ? "Issues Assigned to Me" : ""
        naming = true
      }
      .disabled(model.currentView != nil)
      if !model.views.isEmpty {
        Menu("Update View") { ForEach(model.views) { view in Button(view.name) { model.overwrite(view) } } }
          .disabled(model.currentView != nil)
        Menu("Delete View") { ForEach(model.views) { view in Button(view.name, role: .destructive) { model.delete(view) } } }
      }
    } label: {
      Label(model.currentView?.name ?? "Views", systemImage: "bookmark").lineLimit(1)
    }
    .menuStyle(.button).buttonStyle(.borderless).fixedSize()
    .help("Saved views")
  }

  private var filterMenu: some View {
    Menu {
      Picker("Who", selection: $model.filters.involvement) {
        ForEach(Self.involvements, id: \.0) { Text($0.1).tag($0.0) }
      }
      .pickerStyle(.inline)
      Picker("Sort", selection: $model.filters.sort) {
        Text("Recently updated").tag("updated")
        Text("Newest").tag("created")
      }
      .pickerStyle(.inline)
      if model.groups.count > 1 || model.filters.host != nil {
        Picker("Tracker", selection: $model.filters.host) {
          Text("All trackers").tag(String?.none)
          ForEach(model.groups) { Text("\(IssueText.trackerName($0.kind)) · \($0.host)").tag(Optional($0.host)) }
        }
        .pickerStyle(.menu)
      }
      Divider()
      Button("Labels…") { picking = .labels }
      Button("Assignee…") { picking = .assignee }
      Button("Projects…") { picking = .projects }
    } label: {
      Label("Filter", systemImage: "line.3.horizontal.decrease")
    }
    .menuStyle(.button).buttonStyle(.borderless).fixedSize()
  }

  @ViewBuilder private func picker(_ pick: Pick) -> some View {
    let candidates = model.candidates
    switch pick {
    case .labels:
      // A picked label the listed scopes no longer offer stays here to be removed.
      let offered = candidates.labels.map(IssueCandidates.labelOption)
      let missing = model.filters.labels.filter { name in !offered.contains { $0.id == name } }
      IssueChecklist(
        placeholder: "Filter labels", options: missing.map { .init(id: $0, title: $0) } + offered, loading: candidates.loading,
        error: candidates.error, empty: "These trackers offer no labels.", isPicked: model.filters.labels.contains, toggle: model.toggleLabel
      )
      .task { await model.loadCandidates() }
    case .assignee:
      IssueChecklist(
        placeholder: "Filter people", options: candidates.people.map(IssueCandidates.personOption), loading: candidates.loading,
        error: candidates.error, empty: "These trackers offer no assignees.",
        isPicked: { $0 == model.filters.assignee?.lowercased() }, toggle: model.toggleAssignee, search: candidates.search
      )
      .task { await model.loadCandidates() }
    case .projects:
      let projects = model.projects
      IssueChecklist(
        placeholder: "Filter projects",
        options: projects.map { .init(id: "\($0.environment.key)|\($0.id)", title: $0.title) },
        isPicked: { id in projects.first { "\($0.environment.key)|\($0.id)" == id }.map { !model.isHidden($0.id, in: $0.environment) } ?? false },
        toggle: { id in
          guard let project = projects.first(where: { "\($0.environment.key)|\($0.id)" == id }) else { return }
          model.setHidden(!model.isHidden(project.id, in: project.environment), project.id, in: project.environment)
        })
    }
  }

  /// The filters in force, each with a way out.
  @ViewBuilder private var chips: some View {
    let filters = model.filters
    let hidden = filters.hiddenProjects.values.reduce(0) { $0 + $1.count }
    if filters.involvement != "all" || filters.host != nil || !filters.labels.isEmpty || filters.assignee != nil || hidden > 0 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Zoom.px(6)) {
          if let who = Self.involvements.first(where: { $0.0 == filters.involvement && $0.0 != "all" }) {
            chip(who.1) { model.filters.involvement = "all" }
          }
          if let host = filters.host { chip(host) { model.filters.host = nil } }
          ForEach(filters.labels, id: \.self) { name in chip(name) { model.toggleLabel(name) } }
          if let assignee = filters.assignee { chip("Assigned to \(assignee)") { model.filters.assignee = nil } }
          if hidden > 0 { chip("\(hidden) \(hidden == 1 ? "project" : "projects") hidden") { model.filters.hiddenProjects = [:] } }
        }
      }
    }
  }

  private func chip(_ text: String, remove: @escaping () -> Void) -> some View {
    Button(action: remove) {
      HStack(spacing: Zoom.px(4)) {
        Text(text).lineLimit(1)
        Image(systemName: "xmark").font(.scaled(8, weight: .bold))
      }
      .font(Theme.Text.xs)
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(3))
      .background(Theme.accent, in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Remove filter \(text)")
  }
}
