import SwiftUI
import T3Core

/// PullRequestCompactFilterMenu.tsx without an outline: the chosen option's name, in the condensed header.
struct PullRequestChoiceMenu: View {
  let label: String
  @Binding var selection: String
  let options: [WebOption<String>]

  var body: some View {
    WebMenu(align: .start) {
      WebMenuPicker(selection: $selection, options: options)
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(options.first { $0.value == selection }?.title ?? "").lineLimit(1)
        Icon(.chevronDown, size: 12).foregroundStyle(Theme.mutedForeground)
      }
      .textStyle(.sm, .medium)
    }
    .buttonStyle(.webBare)
    .accessibilityLabel(label)
  }
}

/// The Filters button and its submenus (PullRequestListFilters.tsx).
struct PullRequestFilterMenu: View {
  @Bindable var list: PullRequestListModel

  static let sorts: [WebOption<String>] = [
    .init("ready", "Merge readiness", icon: .listChecks), .init("blocked", "Blocked on me", icon: .userLock),
    .init("updated", "Recently updated", icon: .clock), .init("newest", "Newest shown", icon: .calendarArrowDown),
    .init("oldest", "Oldest shown", icon: .calendarArrowUp), .init("largest", "Largest shown", icon: .maximize2),
    .init("smallest", "Smallest shown", icon: .minimize2),
  ]
  static let states: [WebOption<String>] = [
    .init("all", "All", icon: .layers), .init("open", "Open", icon: .gitPullRequestArrow),
    .init("closed", "Closed", icon: .gitPullRequestClosed), .init("merged", "Merged", icon: .gitMerge),
  ]
  static let involvements: [WebOption<String>] = [
    .init("all", "All", icon: .layers), .init("reviewing", "Reviewing", icon: .eye), .init("authored", "Authored", icon: .penLine),
  ]
  private static let drafts: [WebOption<String?>] = [
    .init(nil, "All", icon: .layers), .init("only", "Drafts only", icon: .gitPullRequestDraft), .init("hide", "Hide drafts", icon: .eyeOff),
  ]
  private static let reviews: [WebOption<String?>] = [
    .init(nil, "All", icon: .layers), .init("approved", "Approved", icon: .circleCheck),
    .init("changes-requested", "Changes requested", icon: .circleX), .init("review-required", "Review required", icon: .circleDashed),
    .init("none", "No reviews", icon: .circleSlash),
  ]
  private static let checks: [WebOption<String?>] = [
    .init(nil, "All", icon: .layers), .init("passing", "Passing", icon: .circleCheck), .init("failing", "Failing", icon: .circleX),
  ]

  static func hosts(_ list: PullRequestListModel) -> [WebOption<String?>] {
    [.init(nil, "All", icon: .plug2)]
      + list.hosts.map { host in
        let (name, kind) = (host["host"]?.string ?? "", host["kind"]?.string)
        let shared = list.hosts.filter { $0["kind"]?.string == kind }.count > 1
        return .init(
          name, shared ? name : PullRequestLook.hostName(kind) ?? name, detail: host["configured"]?.bool == false ? "Unavailable" : nil,
          disabled: host["configured"]?.bool == false)
      }
  }

  private var count: Int {
    let set = list.preferences
    return set.filterCount + (set.state == "open" ? 0 : 1) + (set.involvement == "all" ? 0 : 1) + (set.host == nil ? 0 : 1)
  }

  var body: some View {
    WebMenu(align: .end) {
      sub("State", $list.preferences.state, Self.states)
      sub("Involvement", $list.preferences.involvement, Self.involvements)
      WebMenuDivider()
      WebMenuSub("Author", icon: .userRound, detail: list.preferences.author ?? "Anyone") {
        WebMenuCustom { PullRequestFacetPicker(list: list, kind: .authors) }
      }
      WebMenuSub("Labels", icon: .tag, detail: list.preferences.labels.map { "\($0.count) selected" } ?? "Any") {
        WebMenuCustom { PullRequestFacetPicker(list: list, kind: .labels) }
      }
      sub("Draft", $list.preferences.draft, Self.drafts)
      sub("Review", $list.preferences.review, Self.reviews)
      sub("Checks", $list.preferences.checks, Self.checks)
      if list.hosts.count > 1 { sub("Host", $list.preferences.host, Self.hosts(list)) }
      WebMenuDivider()
      project
    } label: {
      HStack(spacing: Zoom.px(8)) {
        WebButtonLabel(title: "Filters", icon: .listFilter)
        if count > 0 {
          Text("\(count)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(6)).background(Theme.muted, in: Capsule())
        }
      }
    }
    .buttonStyle(.web(.outline))
  }

  private func sub<Value: Hashable>(_ title: String, _ selection: Binding<Value>, _ options: [WebOption<Value>]) -> WebMenuSub {
    let current = options.first { $0.value == selection.wrappedValue } ?? options[0]
    return WebMenuSub(title, icon: current.icon, detail: current.title) {
      WebMenuSection(title) { WebMenuPicker(selection: selection, options: options) }
    }
  }

  private var project: WebMenuSub {
    let projects = list.projects
    let current = projects.first { $0.id == list.preferences.projectId }
    let menu = WebMenuSub("Project", icon: .layers, detail: current?.project["title"]?.string ?? "All projects") {
      WebMenuSection("Project") {
        WebMenuPicker(selection: $list.preferences.projectId, options: [.init(nil, "All projects", icon: .layers)])
        for (id, project) in projects {
          let on = id == list.preferences.projectId
          WebMenuItem(project["title"]?.string ?? "") { list.preferences.projectId = on ? nil : id }
            .image { favicon(project) }
        }
      }
    }
    return current.map { current in menu.image { favicon(current.project) } } ?? menu
  }

  private func favicon(_ project: JSON) -> some View {
    ProjectFavicon(
      title: project["title"]?.string ?? "", icon: project["projectIcon"],
      source: list.environment.viewConnection.flatMap { connection in
        project["workspaceRoot"]?.string.map { .init(connection: connection, root: $0, path: project["faviconPath"]?.string) }
      }, size: 14)
  }
}

/// The author or label choices: the loaded rows' own first, the host's as they arrive.
private struct PullRequestFacetPicker: View {
  let list: PullRequestListModel
  let kind: PullRequestListModel.Facet
  @State private var query = ""
  @State private var hosted: [JSON] = []
  @State private var pending = true
  @State private var failed = false
  @FocusState private var focused: Bool
  @Environment(\.webDismiss) private var dismiss

  private var picked: [String] { kind == .authors ? list.preferences.author.map { [$0] } ?? [] : list.preferences.labels ?? [] }

  private var choices: [(value: JSON, count: Int)] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    let known = list.facets(kind)
    let field = kind == .authors ? "login" : "name"
    let chosen = picked.map { name in known.first { PullRequestListModel.name($0.value, kind)?.lowercased() == name.lowercased() } ?? ([field: .string(name)], 0) }
    var seen = Set<String>()
    return ((kind == .authors ? chosen : []) + known + hosted.map { ($0, 0) } + chosen).filter { choice in
      guard let name = PullRequestListModel.name(choice.value, kind) else { return false }
      return (needle.isEmpty || name.localizedStandardContains(needle)) && seen.insert(name.lowercased()).inserted
    }.prefix(kind == .authors ? 30 : 100).map(\.self)
  }

  var body: some View {
    let choices = choices
    VStack(alignment: .leading, spacing: 0) {
      WebInput(
        kind == .authors ? "Search authors" : "Search labels", text: $query, size: .sm, variant: .ghost, icon: .search, busy: pending
      )
      .focused($focused)
      .padding(.bottom, Zoom.px(4))
      WebScrollArea {
        LazyVStack(alignment: .leading, spacing: 0) {
          if kind == .authors {
            row("Anyone", on: picked.isEmpty, detail: nil) { Icon(.layers, size: 14).foregroundStyle(Theme.mutedForeground) } pick: {
              list.preferences.author = nil
              dismiss()
            }
          }
          ForEach(choices, id: \.value) { choice in
            let name = PullRequestListModel.name(choice.value, kind) ?? ""
            let on = picked.contains { $0.lowercased() == name.lowercased() }
            row(name, on: on, detail: detail(choice.count)) { mark(choice.value) } pick: { toggle(name, on) }
          }
          if choices.isEmpty, !pending { Text(emptyText).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(8)) }
        }
      }
      .frame(height: min(Zoom.px(288), Zoom.px(28) * CGFloat(max(1, choices.count + (kind == .authors ? 1 : 0)))))
    }
    .frame(width: Zoom.px(240))
    .onAppear { focused = true }
    .task(id: query) {
      pending = true
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
      guard !Task.isCancelled else { return }
      let found = try? await list.options(kind, query)
      guard !Task.isCancelled else { return }
      (hosted, failed, pending) = (found ?? [], found == nil, false)
    }
  }

  private var emptyText: String {
    switch (kind, failed) {
    case (.authors, false): "No authors found"
    case (.authors, true): "Couldn't search authors on the host"
    case (.labels, false): "No labels found"
    case (.labels, true): "Couldn't search labels on the host"
    }
  }

  private func detail(_ count: Int) -> String? {
    guard count > 0 else { return nil }
    return kind == .labels ? "\(count)" : count == 1 ? "1 merge loaded" : "\(count) merges loaded"
  }

  @ViewBuilder private func mark(_ value: JSON) -> some View {
    if kind == .authors {
      PullRequestAvatar(actor: value)
    } else {
      Circle().fill(Color(label: value["color"]?.string) ?? Theme.mutedForeground).frame(width: Zoom.px(10), height: Zoom.px(10))
    }
  }

  private func row(_ title: String, on: Bool, detail: String?, @ViewBuilder mark: () -> some View, pick: @escaping () -> Void) -> some View {
    PullRequestPickRow(on: on, checkbox: kind == .labels, action: pick) {
      mark()
      Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      if let detail { Text(detail).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).fixedSize() }
    }
  }

  private func toggle(_ name: String, _ on: Bool) {
    if kind == .authors {
      list.preferences.author = on ? nil : name
      dismiss()
    } else {
      let rest = picked.filter { $0.lowercased() != name.lowercased() }
      list.preferences.labels = on ? (rest.isEmpty ? nil : rest) : Array((rest + [name]).prefix(10))
    }
  }
}

/// One choice inside a menu's own list: filled when chosen, or with a check mark before it.
struct PullRequestPickRow<Content: View>: View {
  let on: Bool
  var checkbox = false
  let action: () -> Void
  @ViewBuilder let content: Content
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        if checkbox { Icon(.check).opacity(on ? 1 : 0) }
        content
      }
      .textStyle(.sm)
      .foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(8))
      .frame(minHeight: Zoom.px(28))
      .background(hovering || on && !checkbox ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// SavedViewsMenu.tsx for pull requests.
struct PullRequestViewsMenu: View {
  let list: PullRequestListModel
  @State private var naming: Naming?
  @State private var chosen: String?

  private struct Naming {
    /// Nil saves the current filters as a new view.
    let id: String?
    let name: String
  }

  var body: some View {
    let current = list.currentView ?? list.views.first { $0.id == chosen }
    let modified = list.currentView == nil
    WebMenu(align: .end) {
      for view in list.views {
        WebMenuItem(view.name, icon: view.id == current?.id && !modified ? .check : .bookmark) {
          list.preferences = view.preferences
          chosen = view.id
        }
      }
      WebMenuDivider()
      WebMenuItem("Save current view…", icon: .plus) {
        naming = Naming(id: nil, name: list.preferences.involvement == "reviewing" ? "PRs Requesting My Review" : "")
      }
      if let current {
        if modified { WebMenuItem("Update saved view") { list.update(current.id) } }
        WebMenuItem("Rename view…") { naming = Naming(id: current.id, name: current.name) }
        WebMenuItem("Delete view", role: .destructive) { list.remove(current.id) }
      }
    } label: {
      HStack(spacing: Zoom.px(8)) {
        WebButtonLabel(title: current.map { modified ? "\($0.name) *" : $0.name } ?? "Views", icon: .bookmark)
        Icon(.chevronDown, size: 12).foregroundStyle(Theme.mutedForeground).webIconInset()
      }
      .frame(maxWidth: Zoom.px(176))
    }
    .buttonStyle(.web(.outline))
    .accessibilityLabel("Saved pull request views")
    .webDialog(item: $naming) { naming in
      PullRequestViewNamer(list: list, id: naming.id, name: naming.name) { chosen = $0 }
    }
  }
}

private struct PullRequestViewNamer: View {
  let list: PullRequestListModel
  let id: String?
  @State var name: String
  let saved: (String?) -> Void
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let error = PullRequestSavedView.nameError(name, in: list.views, id: id)
    WebDialog(id == nil ? "Save PR view" : "Rename PR view", description: "Save your search, filters, and sort order on this device.") {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebLabel("View name")
        WebInput("PRs Requesting My Review", text: $name, invalid: !name.isEmpty && error != nil).onSubmit(save)
        if !name.isEmpty, let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructiveForeground) }
      }
    } footer: {
      WebDialogClose()
      WebButton("Save", action: save).disabled(error != nil)
    }
  }

  private func save() {
    guard PullRequestSavedView.nameError(name, in: list.views, id: id) == nil else { return }
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let id { list.rename(id, name) } else { list.save(name) }
    saved(id ?? list.views.last?.id)
    dismiss()
  }
}

// MARK: - Loading and empty

/// `PullRequestListGhost`.
struct PullRequestListGhost: View {
  var rows = 7
  var caption: String?

  private static let titles: [CGFloat] = [0.6, 0.4, 0.5, 2 / 3, 0.4, 0.6, 0.5]
  private static let metas: [CGFloat] = [0.4, 1 / 3, 0.4, 0.25, 1 / 3, 0.4, 1 / 3]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      if let caption {
        Text(caption).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(4))
      }
      ForEach(0..<rows, id: \.self) { index in
        HStack(spacing: Zoom.px(8)) {
          WebSkeleton(.pill).frame(width: Zoom.px(16), height: Zoom.px(16))
          VStack(alignment: .leading, spacing: Zoom.px(6)) {
            bar(Self.titles[index % 7], height: 16)
            bar(Self.metas[index % 7], height: 14)
          }
          VStack(alignment: .trailing, spacing: Zoom.px(6)) {
            WebSkeleton().frame(width: Zoom.px(48), height: Zoom.px(12))
            WebSkeleton().frame(width: Zoom.px(64), height: Zoom.px(12))
          }
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(caption ?? "Loading pull requests")
  }

  private func bar(_ part: CGFloat, height: CGFloat) -> some View {
    GeometryReader { WebSkeleton().frame(width: $0.size.width * part) }.frame(height: Zoom.px(height))
  }
}

/// PullRequestListEmptyState.tsx.
struct PullRequestListEmpty: View {
  let list: PullRequestListModel
  let clear: () -> Void

  private var filtered: Bool {
    let set = list.preferences
    return set.filterCount > 0 || set.state != "open" || set.involvement != "all" || set.host != nil
  }

  var body: some View {
    let query = list.preferences.q ?? ""
    let shown = query.count <= 48 ? query : query.prefix(48).trimmingCharacters(in: .whitespaces) + "…"
    if !query.isEmpty, list.loading, list.searchedText != query {
      PullRequestListGhost(rows: 5, caption: "Searching every host for “\(shown)”")
    } else {
      VStack(spacing: Zoom.px(24)) {
        PullRequestBranchMark().frame(width: Zoom.px(128), height: Zoom.px(80))
        VStack(spacing: Zoom.px(4)) {
          Text(title(shown)).textStyle(.xl, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
          Text(message(query)).textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: Zoom.px(384))
        HStack(spacing: Zoom.px(8)) { actions(query) }
      }
      .multilineTextAlignment(.center)
      .padding(Zoom.px(48))
      .frame(maxWidth: .infinity)
    }
  }

  private func title(_ query: String) -> String {
    if list.projectIds.isEmpty { return "No projects in this workspace" }
    if !query.isEmpty { return list.problems.isEmpty ? "Nothing matches “\(query)”" : "Could not finish searching for “\(query)”" }
    return !list.problems.isEmpty ? "Could not load pull requests" : filtered ? "Nothing under these filters" : "No pull requests"
  }

  private func message(_ query: String) -> String {
    if list.projectIds.isEmpty { return "Add a project, and the pull requests from its repository appear here." }
    if let problem = list.problems.first {
      let others = list.problems.count - 1
      return others == 0 ? problem : "\(problem) \(others) more project\(others == 1 ? "" : "s") could not be searched."
    }
    if !query.isEmpty {
      return list.cursors != nil
        ? "Nothing loaded so far matches it. Load more pull requests to search older ones, or try fewer words."
        : "The hosts were searched for it. Try fewer words, or search by number, author or branch."
    }
    return filtered
      ? "Widen the state, involvement or project filter to see more." : "Pull requests from every project in this workspace appear here."
  }

  @ViewBuilder private func actions(_ query: String) -> some View {
    if !list.projectIds.isEmpty {
      if list.cursors != nil {
        WebButton(list.loadingMore ? "Loading..." : "Load more pull requests", variant: .outline, size: .sm) {
          Task { await list.load(more: true) }
        }
        .disabled(list.loadingMore)
      }
      if !query.isEmpty { WebButton("Clear search", icon: .search, variant: .outline, size: .sm, action: clear) }
      Button { Task { await list.refresh() } } label: {
        HStack(spacing: Zoom.px(6)) {
          WebRefreshIcon(refreshing: list.refreshing, color: Theme.mutedForeground).webIconInset()
          Text(list.refreshing ? "Checking..." : "Check again")
        }
      }
      .buttonStyle(.web(.outline, size: .sm))
      .disabled(list.refreshing)
    }
  }
}

/// `BranchMark`: a branch leaving the line and not coming back.
struct PullRequestBranchMark: View {
  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / 120, size.height / 72)
      context.translateBy(x: (size.width - 120 * scale) / 2, y: (size.height - 72 * scale) / 2)
      context.scaleBy(x: scale, y: scale)
      let style = { (dash: [CGFloat]) in StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dash) }
      let color = Theme.mutedForeground
      context.stroke(Path { $0.move(to: .init(x: 10, y: 58)); $0.addLine(to: .init(x: 110, y: 58)) }, with: .color(color.opacity(0.3)), style: style([]))
      for x in [10.0, 110] {
        let dot = Path(ellipseIn: CGRect(x: x - 5, y: 53, width: 10, height: 10))
        context.fill(dot, with: .color(color.opacity(0.15)))
        context.stroke(dot, with: .color(color.opacity(0.6)), style: style([]))
      }
      let arm = { (from: CGFloat, side: CGFloat) in
        Path {
          $0.move(to: .init(x: from, y: 58))
          $0.addCurve(to: .init(x: from + 24 * side, y: 32), control1: .init(x: from, y: 40), control2: .init(x: from + 8 * side, y: 32))
          $0.addLine(to: .init(x: from + 28 * side, y: 32))
        }
      }
      context.stroke(arm(30, 1), with: .color(color.opacity(0.6)), style: style([]))
      context.stroke(arm(90, -1), with: .color(color.opacity(0.5)), style: style([2, 7]))
      context.stroke(Path(ellipseIn: CGRect(x: 56, y: 28, width: 8, height: 8)), with: .color(color.opacity(0.45)), style: style([]))
    }
    .accessibilityHidden(true)
  }
}
