import SwiftUI
import T3Core

/// The window's content while Issues is open: the list, with the open issues in a panel beside it
/// (apps/web/src/components/issue/IssuesPage.tsx).
struct IssuesPage: View {
  let state: AppState
  @State private var model: IssuesModel
  @State private var width: CGFloat = 0
  @State private var listWidth: CGFloat = 0
  @State private var creating = false
  @State private var searched = ""

  init(state: AppState) {
    self.state = state
    _model = State(initialValue: IssuesModel(state: state))
  }

  private var presenter: IssuesPresenter { .shared }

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
      list.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
      if presenter.showsPanel, let tab = presenter.tab {
        IssuePanel(tab: tab, state: state, room: width) { tab in
          if let environment = state.environment(tab.environment) {
            IssueDetailView(
              model: presenter.model(tab, environment: environment) { [model] in model.update($0, ref: tab.ref, in: tab.environment) },
              entry: tab.entry, state: state
            )
            .id(tab.id)
          } else {
            WebEmpty("Could not load this issue", icon: .circleDot, description: "Not connected to the server.")
              .frame(maxHeight: .infinity)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .background(Theme.background)
    .navigationTitle("Issues")
    .task(id: reloadKey) {
      let query = reloadKey.filters.query
      if query != searched {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searched = query
      }
      await model.reload()
    }
    .onChange(of: state.selectionTag) { _, tag in if tag != nil { presenter.dismissed() } }
    .onChange(of: state.current?.draftProjectId) { _, draft in if draft != nil { presenter.dismissed() } }
    .shortcutHandlers([
      "navigation.back": {
        presenter.close(state)
        return true
      },
      "rightPanel.toggle": {
        guard presenter.tab != nil else { return false }
        presenter.showsPanel.toggle()
        return true
      },
      "rightPanel.close": {
        guard presenter.showsPanel, let tab = presenter.tab else { return false }
        presenter.close([tab.id])
        return true
      },
    ])
    .onChange(of: presenter.creating, initial: true) { _, asked in
      if asked { (creating, presenter.creating) = (true, false) }
    }
    .webDialog(isPresented: $creating, width: 576) {
      NewIssueView(model: model) { environment, ref in
        presenter.show(.init(environment: environment, ref: ref))
        Task { await model.reload(refresh: true) }
      }
    }
  }

  // MARK: List

  private var list: some View {
    WebPage(width: .expanded, spacing: 16) {
      IssueListControls(model: model, wide: listWidth >= Zoom.px(512))
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .workspaceHeader {
      Text("Issues").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1).accessibilityAddTraits(.isHeader)
    } trailing: {
      WebToggle(
        icon: .panelRight, label: "Toggle right panel",
        isOn: Binding { presenter.showsPanel } set: { presenter.showsPanel = $0 }, size: .sm
      )
      .disabled(presenter.tab == nil)
      .webTooltip(
        presenter.tab == nil
          ? "Select an issue first"
          : Shortcuts.shared.label("rightPanel.toggle").map { "Toggle right panel (\($0))" } ?? "Toggle right panel",
        side: .bottom, describes: false
      )
      .padding(.trailing, Zoom.px(8))
    }
  }

  @ViewBuilder private var content: some View {
    let groups = model.shownGroups
    if model.environments.isEmpty {
      if state.environments.contains(where: { $0.phase == .live }) {
        WebEmpty("Issues unavailable", icon: .circleDot, description: "Update this environment's T3 Code server to browse issues.")
      } else {
        IssueListGhost()
      }
    } else if model.everyProjectHidden {
      WebEmpty("Every project is hidden", icon: .circleDot) {
        WebButton("Show all projects", variant: .outline) { model.filters.hiddenProjects = [:] }
      }
    } else if groups.isEmpty, !model.loaded {
      IssueListGhost()
    } else if groups.isEmpty, let failure = model.failures.first {
      WebEmpty("Could not load issues", icon: .circleDot, description: failure.message) {
        WebButton("Retry", icon: .refreshCw, variant: .outline, size: .sm) { Task { await model.reload(refresh: true) } }
          .disabled(model.loading)
      }
    } else if groups.isEmpty {
      WebEmpty("No trackers to read", icon: .circleDot, description: "Add a project whose remote is on a supported tracker.")
    } else {
      VStack(alignment: .leading, spacing: Zoom.px(24)) {
        if let failure = model.failures.first { partial(failure.message) }
        ForEach(groups) { section($0, among: groups.count) }
      }
    }
  }

  private func partial(_ message: String) -> some View {
    HStack(spacing: Zoom.px(12)) {
      Text("\(message) Showing the issues that loaded.").textStyle(.xs).foregroundStyle(Theme.foreground)
        .frame(maxWidth: .infinity, alignment: .leading)
      WebButton("Retry", variant: .outline, size: .xs) { Task { await model.reload(refresh: true) } }
    }
    .padding(.horizontal, Zoom.px(12) + Theme.borderWidth).padding(.vertical, Zoom.px(8) + Theme.borderWidth)
    .box(Theme.warningSurface, border: Theme.warning.opacity(0.3), radius: Theme.Radius.lg)
  }

  private func section(_ group: IssueGroup, among count: Int) -> some View {
    let configured = group.tracker["configured"]?.bool == true
    let scopes = Set(group.rows.compactMap { $0.entry["scope"]?.string?.lowercased() }).count > 1
    let several = model.environments.count > 1
    return LazyVStack(alignment: .leading, spacing: Zoom.px(4)) {
      heading(group)
      if !configured {
        note(group.tracker["detail"]?.string ?? "This tracker cannot be read right now.")
      }
      ForEach(group.errors.indices, id: \.self) { problem("\(group.errors[$0].project): \(group.errors[$0].message)") }
      if configured, group.rows.isEmpty, group.errors.isEmpty {
        note(model.answeredQuery.isEmpty ? "No issues under these filters." : "Nothing matches that.")
      }
      ForEach(group.rows) { row in
        if row.id != group.rows.first?.id { WebSeparator() }
        let tab = row.ref.map { IssuesPresenter.Tab(environment: row.environment, ref: $0, entry: row.entry) }
        IssueRow(
          entry: row.entry, selected: presenter.showsPanel && tab != nil && tab?.id == presenter.selected, showsScope: scopes,
          showsTracker: count > 1, environment: several ? state.environment(row.environment).map(state.label) : nil,
          narrow: listWidth < Zoom.px(448), labels: min(listWidth - 12, Zoom.px(1152)) - Zoom.px(48) >= Zoom.px(576)
        ) {
          if let tab { presenter.show(tab) }
        }
        .webContextMenu {
          WebMenuItem("Open issue", icon: .panelRight) { if let tab { presenter.show(tab) } }
          IssueLinks.menu(row.entry, ref: row.ref, environment: state.environment(row.environment))
        }
      }
      if !group.more.isEmpty {
        let failure = model.moreFailure(group)
        if let failure { problem(failure) }
        let busy = model.loadingMore.contains(group.id)
        WebButton(busy ? "Loading…" : failure == nil ? "Load more" : "Retry", variant: .ghostMuted, size: .sm) {
          Task { await model.loadMore(group) }
        }
        .disabled(!model.loadingMore.isEmpty)
      }
    }
  }

  private func heading(_ group: IssueGroup) -> some View {
    let projects = group.tracker["projectCount"]?.int ?? 0
    let name = IssueText.trackerName(group.kind)
    let host = name.lowercased() == group.host ? "" : "· \(group.host) "
    return HStack(spacing: Zoom.px(6)) {
      IssueTrackerIcon(kind: group.kind, size: 14)
      Text(name).textStyle(.xs, .medium).fixedSize()
      Text("\(host)· \(projects) \(projects == 1 ? "project" : "projects")").textStyle(.xs).lineLimit(1)
    }
    .foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(12))
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(12))
  }

  private func problem(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.destructive).textSelection(.enabled).padding(.horizontal, Zoom.px(12))
  }
}

/// IssueRow.tsx.
private struct IssueRow: View {
  let entry: JSON
  let selected: Bool
  let showsScope: Bool
  let showsTracker: Bool
  let environment: String?
  /// The title takes its own line or two.
  let narrow: Bool
  let labels: Bool
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: Zoom.px(8)) {
        IssueStateGlyph(state: entry["state"] ?? .null)
        VStack(alignment: .leading, spacing: 0) {
          let title = Text(entry["title"]?.string ?? "").textStyle(.sm).foregroundStyle(Theme.foreground)
          let number = Text(entry["displayKey"]?.string ?? "").textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).fixedSize()
          if narrow {
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              title.lineLimit(2).multilineTextAlignment(.leading)
              HStack(spacing: Zoom.px(6)) {
                number
                Spacer(minLength: 0)
                status
              }
            }
          } else {
            HStack(spacing: Zoom.px(6)) {
              HStack(spacing: Zoom.px(6)) {
                title.lineLimit(1)
                number
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              status
            }
          }
          meta
        }
      }
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(selected ? Theme.accent : hovering ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.md))
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private var status: some View {
    let assignees = entry["assignees"]?.array ?? []
    let comments = entry["commentCount"]?.int ?? 0
    if !assignees.isEmpty || comments > 0 {
      HStack(spacing: Zoom.px(6)) {
        if !assignees.isEmpty {
          HStack(spacing: -Zoom.px(4)) {
            ForEach(assignees.prefix(3).indices, id: \.self) { ActorAvatar(actor: assignees[$0], ringed: true) }
          }
          .accessibilityLabel("Assigned to \(assignees.map { ActorLabel.name($0) }.joined(separator: ", "))")
        }
        if comments > 0 {
          HStack(spacing: Zoom.px(2)) {
            Icon(.messageSquare, size: 12)
            Text(comments, format: .number).textStyle(.xs2).monospacedDigit()
          }
        }
      }
      .foregroundStyle(Theme.foreground).fixedSize()
    }
  }

  private var meta: some View {
    HStack(spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(6)) {
        HStack(spacing: Zoom.px(4)) {
          ActorAvatar(actor: entry["author"], size: 14)
          Text(entry["author"]?["login"]?.string ?? "ghost").lineLimit(1)
        }
        .webTooltip(ActorLabel.name(entry["author"]), describes: false)
        if showsTracker {
          IssueTrackerIcon(kind: entry["tracker"]?.string ?? "", size: 12)
            .accessibilityLabel(IssueText.trackerName(entry["tracker"]?.string ?? ""))
        }
        if showsScope { Text(entry["scope"]?.string ?? "").lineLimit(1) }
        if let environment { Text(environment).lineLimit(1) }
        if labels, let held = entry["labels"]?.array, !held.isEmpty {
          HStack(spacing: Zoom.px(4)) {
            ForEach(held.prefix(3).indices, id: \.self) { index in
              IssueLabelChip(label: held[index], more: index == 2 ? held.count - 3 : 0)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      RelativeTimeText(iso: entry["updatedAt"]?.string)
    }
    .textStyle(.xs2)
    .foregroundStyle(Theme.mutedForeground)
    .frame(height: Zoom.px(16))
    .clipped()
  }
}

/// `PullRequestListGhost`.
private struct IssueListGhost: View {
  private static let titles: [CGFloat] = [3 / 5, 2 / 5, 1 / 2, 2 / 3, 2 / 5, 3 / 5, 1 / 2]
  private static let metas: [CGFloat] = [2 / 5, 1 / 3, 2 / 5, 1 / 4, 1 / 3, 2 / 5, 1 / 3]

  var body: some View {
    VStack(spacing: Zoom.px(2)) {
      ForEach(Self.titles.indices, id: \.self) { index in
        HStack(spacing: Zoom.px(8)) {
          WebSkeleton(.pill).frame(width: Zoom.px(16), height: Zoom.px(16))
          GeometryReader { box in
            VStack(alignment: .leading, spacing: Zoom.px(6)) {
              WebSkeleton().frame(width: box.size.width * Self.titles[index], height: Zoom.px(16))
              WebSkeleton().frame(width: box.size.width * Self.metas[index], height: Zoom.px(14))
            }
          }
          VStack(alignment: .trailing, spacing: Zoom.px(6)) {
            WebSkeleton().frame(width: Zoom.px(48), height: Zoom.px(12))
            WebSkeleton().frame(width: Zoom.px(64), height: Zoom.px(12))
          }
        }
        .frame(height: Zoom.px(36))
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
      }
    }
    .accessibilityElement(children: .ignore).accessibilityLabel("Loading issues")
  }
}
