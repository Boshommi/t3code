import AppKit
import SwiftUI
import T3Core

/// DraftHeroHeadline.tsx: the headline over a draft's composer, whose project name is a picker.
struct DraftHero: View {
  let app: AppModel
  let projectId: String
  /// Room for the name inside the sentence; narrower windows put it below.
  let wide: Bool

  var body: some View {
    let project = app.project(projectId)
    let scratch = app.isScratch(project)
    let title = project?["title"]?.string ?? "Choose a project"
    VStack(spacing: 0) {
      if scratch {
        Text("What should we work on?").modifier(HeroText())
      } else if wide {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("What should we build in").padding(.trailing, Zoom.px(8))
            DraftProjectPicker(app: app, title: title)
            Text("?")
          }
          .fixedSize()
          .modifier(HeroText())
          stacked(title)
        }
      } else {
        stacked(title)
      }
      if app.config["scratchWorkspaceRoot"]?.string != nil {
        Group {
          if scratch {
            DraftProjectPicker(app: app, title: "No project", hint: false)
          } else {
            Button("or start without a project") { Task { await app.startDraftWithoutProject() } }
              .buttonStyle(.webInline(.muted)).webTooltip(Shortcuts.shared.label("chat.newWithoutProject"), side: .bottom)
          }
        }
        .textStyle(.sm).frame(height: Zoom.px(24)).padding(.top, Zoom.px(8))
      }
      if let group = app.draftGroup, app.hasThreadGroups {
        HStack(spacing: Zoom.px(6)) {
          Icon(.listTree, size: 16)
          Text("In group \(group.name)").textStyle(.sm).lineLimit(1)
        }
        .foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(8))
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func stacked(_ title: String) -> some View {
    VStack(spacing: Zoom.px(8)) {
      Text("What should we build?").modifier(HeroText())
      DraftProjectPicker(app: app, title: title).textStyle(.base)
    }
  }
}

private struct HeroText: ViewModifier {
  func body(content: Content) -> some View {
    content.textStyle(.xl3).tracking(Zoom.px(-0.75)).foregroundStyle(Theme.foreground).multilineTextAlignment(.center)
      .accessibilityAddTraits(.isHeader)
  }
}

/// DraftHeroProjectPicker: moves the draft to another project.
struct DraftProjectPicker: View {
  let app: AppModel
  let title: String
  var hint = true
  @State private var open = false
  @State private var query = ""

  var body: some View {
    WebCombobox(
      search: "Search projects...", empty: "No matching projects.", query: $query, width: 288, align: .center, isOpen: $open
    ) {
      entries
    } label: {
      Text(title).fontWeight(.medium).lineLimit(1).underline(open)
    }
    .buttonStyle(.webBare)
    .webTooltip(hint ? title : nil)
    .accessibilityLabel(title)
    .onChange(of: open) { if !open { query = "" } }
  }

  @WebMenuBuilder private var entries: [WebMenuEntry] {
    if let state = AppState.shown {
      let sections = sections(state)
      let spans = state.sidebar.contains { $0.members.contains { $0.environment != state.environments.first?.key } }
      for section in sections {
        let current = section.members.contains(ProjectRef(environment: app.key, projectId: app.draftProjectId ?? ""))
        WebMenuCustom {
          ProjectPickerRow(state: state, section: section, current: current, showsMachines: spans) {
            open = false
            if !current { choose(section, state) }
          }
        }
      }
      if query.isEmpty {
        WebMenuItem("Add project", icon: .folderPlus) { NotificationCenter.default.post(name: .addProject, object: nil) }
      }
    }
  }

  /// The draft's own project first, then the sidebar's order.
  private func sections(_ state: AppState) -> [ProjectSection] {
    let own = ProjectRef(environment: app.key, projectId: app.draftProjectId ?? "")
    let needle = query.trimmingCharacters(in: .whitespaces)
    let all = state.sidebar.filter { !$0.isScratch && !$0.isArchived && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle)) }
    return all.filter { $0.members.contains(own) } + all.filter { !$0.members.contains(own) }
  }

  private func choose(_ section: ProjectSection, _ state: AppState) {
    let target = section.members.first { $0.environment == app.key } ?? section.representative
    guard let next = state.environment(target.environment) else { return }
    let (settings, group) = (app.draftSettings, app.draftGroup)
    state.selectedKey = next.key
    next.startDraft(projectId: target.projectId)
    // The draft moves: what was picked for it stays.
    if next === app { (next.draftSettings, next.draftGroup) = (settings, group) }
  }
}

private struct ProjectPickerRow: View {
  let state: AppState
  let section: ProjectSection
  let current, showsMachines: Bool
  let choose: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      ProjectIconView(info: SidebarLookup(state).icon(section.representative.environment, section.representative.projectId))
      Text(section.title).textStyle(.sm).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      if state.owner(of: section)?.canOrganiseProjects == true, hovering || section.isPinned {
        let label = section.isPinned ? "Unpin \(section.title)" : "Pin \(section.title)"
        Button {
          Task { await state.setProject(section) { ThreadOrganise.setProject($0, pinned: !section.isPinned) } }
        } label: {
          Icon(hovering && section.isPinned ? .pinOff : .pin, size: 14)
        }
        .buttonStyle(.web(.ghostMuted, size: .iconXs)).padding(.vertical, -Zoom.px(4)).webTooltip(label).accessibilityLabel(label)
      }
      if showsMachines, let badge { badge }
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4)).frame(minHeight: Zoom.px(28))
    .background { if hovering { rounded(Zoom.px(4)).fill(Theme.accent) } }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: choose)
    .accessibilityElement(children: .combine).accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
  }

  /// ProjectEnvironmentBadge.tsx.
  private var badge: (some View)? {
    let primary = state.environments.first?.key
    let remote = section.members.filter { $0.environment != primary }.compactMap { state.environment($0.environment) }
      .sorted { state.label($0).localizedCompare(state.label($1)) == .orderedAscending }
    return remote.first.map { first in
      let names = remote.map(state.label).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
      let text = remote.count < section.members.count ? "Also on \(names)" : "On \(names)"
      return MachineIcon(kind: first.machineKind, size: 14).foregroundStyle(Theme.mutedForeground).webTooltip(text).accessibilityLabel(text)
    }
  }
}

/// `_chat.index`: a new thread in the last used project, or the way to a first project.
struct HomeView: View {
  let state: AppState
  let model: AppModel

  var body: some View {
    Group {
      if state.sidebar.isEmpty, model.phase == .live, model.config.object != nil {
        noProjects
      } else {
        Color.clear
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .workspaceHeader {}
    .navigationTitle("T3 Code")
    .task(id: ready) {
      guard ready else { return }
      // A thread may still be opening: a restored one, or one a link or notification asked for.
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled, state.current === model, model.thread == nil, model.selectedThreadId == nil, model.draftProjectId == nil,
        let project = home
      else { return }
      if state.environment(project.environment) !== model { state.selectedKey = project.environment }
      state.environment(project.environment)?.startDraft(projectId: project.projectId)
    }
  }

  private var ready: Bool { model.phase == .live && model.serverSettings.object != nil && !model.providers.isEmpty && home != nil }

  /// The project of the newest thread, else the first one listed.
  private var home: ProjectRef? {
    let sections = state.sidebar.filter { !$0.isArchived && !$0.isScratch }
    let newest = sections.flatMap { section in section.everyThread.map { (section, $0.usedAt) } }.max { $0.1 < $1.1 }?.0
    return (newest ?? sections.first).map { section in section.members.first { $0.environment == model.key } ?? section.representative }
  }

  private var noProjects: some View {
    let scratch = model.config["scratchWorkspaceRoot"]?.string != nil
    return WebEmpty(
      "What should we work on?", description: scratch ? "Add a project, or start without one." : "Add a project to start your first thread.",
      size: .hero
    ) {
      HStack(spacing: Zoom.px(8)) {
        WebButton("Add project", icon: .plus, size: .sm) { NotificationCenter.default.post(name: .addProject, object: nil) }
        if scratch {
          WebButton("Start without a project", icon: .messageSquareDashed, variant: .outline, size: .sm) {
            Task { await model.startDraftWithoutProject() }
          }
        }
      }
    }
  }
}
