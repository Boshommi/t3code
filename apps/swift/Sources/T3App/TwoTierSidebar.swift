import AppKit
import SwiftUI
import T3Core
import T3Net

/// What the thread list (tier 2) shows: a smart list across every server, or one project.
enum SidebarSource: Hashable {
  case all, attention, running, pinned
  case project(String)
  /// Two or more projects, chosen with ⌘-click or the filter menu.
  case projects([String])

  init(projects ids: [String]) {
    self = ids.isEmpty ? .all : ids.count == 1 ? .project(ids[0]) : .projects(ids)
  }

  var projectIds: [String] {
    switch self {
    case .project(let id): [id]
    case .projects(let ids): ids
    default: []
    }
  }

  init(raw: String) {
    switch raw {
    case "all": self = .all
    case "attention": self = .attention
    case "running": self = .running
    case "pinned": self = .pinned
    default:
      self = raw.hasPrefix("projects:")
        ? SidebarSource(projects: raw.dropFirst(9).split(separator: "\t").map(String.init))
        : raw.hasPrefix("project:") ? .project(String(raw.dropFirst(8))) : .all
    }
  }

  var raw: String {
    switch self {
    case .all: "all"
    case .attention: "attention"
    case .running: "running"
    case .pinned: "pinned"
    case .project(let id): "project:\(id)"
    case .projects(let ids): "projects:\(ids.joined(separator: "\t"))"
    }
  }

  var isSmartList: Bool { projectIds.isEmpty }

  /// A smart list's threads, newest activity first. An archived project's appear only while
  /// they run or need someone.
  func threads(in sections: [ProjectSection]) -> [ThreadRow] {
    let rows: [ThreadRow] =
      switch self {
      case .all: sections.filter { !$0.isArchived }.flatMap(\.open)
      case .attention: sections.flatMap(\.everyThread).filter(\.needsAttention)
      case .running: sections.flatMap(\.everyThread).filter(\.running)
      case .pinned: sections.filter { !$0.isArchived }.flatMap(\.pinned)
      case .project, .projects: sections.filter { projectIds.contains($0.id) }.flatMap(\.open)
      }
    return isSmartList ? rows.sorted { ($0.activityAt ?? 0) > ($1.activityAt ?? 0) } : rows
  }
}

extension AppState {
  /// The server a section's new threads and renames go to.
  func owner(of section: ProjectSection) -> AppModel? {
    environment(section.representative.environment) ?? current
  }

  /// Sections under each server, in sidebar order.
  func sections(on environment: AppModel) -> [ProjectSection] {
    sidebar.filter { !$0.isArchived && owner(of: $0) === environment }
  }

  /// The chosen projects as one: each shelf merged, newest activity first.
  func merged(_ ids: [String]) -> ProjectSection? {
    let sections = sidebar.filter { ids.contains($0.id) }
    guard let first = sections.first else { return nil }
    if sections.count == 1 { return first }
    let newest = { (rows: [ThreadRow]) in rows.sorted { ($0.activityAt ?? 0) > ($1.activityAt ?? 0) } }
    return ProjectSection(
      id: sections.map(\.id).joined(separator: "\t"), title: "\(sections.count) Projects", representative: first.representative,
      members: sections.flatMap(\.members), pinned: newest(sections.flatMap(\.pinned)),
      working: newest(sections.flatMap(\.working)), active: newest(sections.flatMap(\.active)),
      snoozed: sections.flatMap(\.snoozed).sorted { ($0.wakesAt ?? 0) < ($1.wakesAt ?? 0) },
      settled: sections.flatMap(\.settled).sorted { ($0.settledAt ?? 0) > ($1.settledAt ?? 0) })
  }
}

/// Tier 1, Mail's mailbox column: smart lists, then each server's projects.
struct SourcesSidebar: View {
  let state: AppState
  let toggle: () -> Void
  let addServer: () -> Void
  @AppStorage("sidebar.source") private var sourceRaw = "all"
  @AppStorage("sidebar.projectColors") private var projectColors = ""
  @State private var addingProject = false
  @State private var projectPath = ""
  @State private var projectTarget: AppModel?
  @State private var choosingProjectServer = false
  @State private var renamingProject: ProjectSection?
  @State private var projectTitle = ""
  @State private var removingProject: ProjectSection?
  @State private var removingServer: AppModel?
  @State private var colorPicking: String?
  @State private var showingArchivedProjects = false
  @AppStorage("sidebar.pinnedEnvironments") private var pinnedEnvironments = ""

  /// Pinned servers first.
  private var servers: [AppModel] {
    let pinned = StoredList.decode(pinnedEnvironments)
    return state.environments.filter { pinned.contains($0.key) } + state.environments.filter { !pinned.contains($0.key) }
  }

  /// One smart list, or any number of projects: ⌘-clicking a project adds it to the others.
  private var selection: Binding<Set<SidebarSource>> {
    Binding {
      let source = SidebarSource(raw: sourceRaw)
      return source.isSmartList ? [source] : Set(source.projectIds.map(SidebarSource.project))
    } set: { next in
      let current = SidebarSource(raw: sourceRaw)
      if let smart = next.first(where: { $0.isSmartList && $0 != current }) {
        sourceRaw = smart.raw
      } else {
        let chosen = Set(next.flatMap(\.projectIds))
        if !chosen.isEmpty { sourceRaw = SidebarSource(projects: state.sidebar.map(\.id).filter(chosen.contains)).raw }
      }
    }
  }

  var body: some View {
    let colors = ProjectTint.decode(projectColors)
    let all = state.sidebar.flatMap(\.everyThread)
    List(selection: selection) {
      Section("Favourites") {
        SourceRow(title: "All Threads", icon: "tray", count: state.sidebar.reduce(0) { $0 + $1.open.count })
          .tag(SidebarSource.all)
        SourceRow(
          title: "Needs Attention", icon: "exclamationmark.bubble", count: all.filter(\.needsAttention).count, alert: true
        )
        .tag(SidebarSource.attention)
        SourceRow(title: "Running", icon: "arrow.trianglehead.2.clockwise", count: all.filter(\.running).count)
          .tag(SidebarSource.running)
        SourceRow(title: "Pinned", icon: "pin", count: nil).tag(SidebarSource.pinned)
      }
      ForEach(servers, id: \.key) { environment in
        Section {
          ForEach(state.sections(on: environment)) { section in
            projectRow(section, color: colors[section.id])
          }
        } header: {
          ServerHeader(
            label: state.label(environment), phase: environment.phase, local: environment.serverIsLocal,
            selected: state.environments.count > 1 && environment.key == state.current?.key
          ) {
            state.selectedKey = environment.key
          }
          .contextMenu {
            Button("Add Project…") { addProject(environment) }
            if state.environments.count > 1 {
              Button("Use for New Projects and the Footer") { state.selectedKey = environment.key }
              Button(StoredList.decode(pinnedEnvironments).contains(environment.key) ? "Unpin Server" : "Pin Server") {
                pinnedEnvironments = StoredList.toggle(pinnedEnvironments, environment.key)
              }
            }
            Divider()
            Button("Remove Server…", role: .destructive) { removingServer = environment }
          }
        }
      }
      let archived = state.sidebar.filter(\.isArchived)
      if !archived.isEmpty {
        Section("Archived Projects", isExpanded: $showingArchivedProjects) {
          ForEach(archived) { projectRow($0, color: colors[$0.id]) }
        }
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .background(Theme.sidebar.ignoresSafeArea())
    .safeAreaInset(edge: .top, spacing: 0) { SidebarTitleBar(toggle: toggle, brand: false) }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if let model = state.current { SidebarFooter(model: model, addServer: addServer) }
    }
    .navigationSplitViewColumnWidth(min: Zoom.px(180), ideal: Zoom.px(220), max: Zoom.px(320))
    .onChange(of: Zoom.shared.factor) { old, new in SidebarColumn.rescale(by: new / old) }
    .modifier(projectDialogs)
    // With several servers the web asks which one first.
    .onReceive(NotificationCenter.default.publisher(for: .addProject)) { note in
      if let model = (note.object as? String).flatMap(state.environment) {
        addProject(model)
      } else if state.environments.count > 1 {
        choosingProjectServer = true
      } else if let model = state.current {
        addProject(model)
      }
    }
  }

  private func projectRow(_ section: ProjectSection, color: UInt32?) -> some View {
    let owner = state.owner(of: section)
    let attention = section.everyThread.filter(\.needsAttention).count
    let project = owner?.project(section.representative.projectId)
    return ProjectSourceRow(
      title: section.title, color: color, count: attention > 0 ? attention : section.open.count, alert: attention > 0,
      otherServers: section.otherEnvironments,
      emoji: project?["projectIcon"]?["kind"]?.string == "emoji" ? project?["projectIcon"]?["emoji"]?.string : nil,
      favicon: project?["workspaceRoot"]?.string.flatMap { root in
        owner?.viewConnection.map { ProjectFavicons.Source(connection: $0, root: root, path: project?["faviconPath"]?.string) }
      },
      pinned: section.isPinned, scratch: section.isScratch
    )
    .threadDrop(accepts: { dropTarget(section, for: $0) != nil }) { row in
      ThreadOrganiser.shared.sheet = .move(row, first: dropTarget(section, for: row))
    }
    .tag(SidebarSource.project(section.id))
    .popover(
      isPresented: Binding(get: { colorPicking == section.id }, set: { if !$0 { colorPicking = nil } }), arrowEdge: .trailing
    ) {
      ProjectColorPanel(name: section.title, color: color) { setColor($0, for: section.id) }
    }
    .contextMenu {
      Button("New Thread") { owner?.startDraft(projectId: section.representative.projectId) }
      Button("Set Color…") { colorPicking = section.id }
      if owner?.canOrganiseProjects == true {
        Divider()
        if !section.isArchived {
          Button(section.isPinned ? "Unpin Project" : "Pin Project") {
            Task { await state.setProject(section) { ThreadOrganise.setProject($0, pinned: !section.isPinned) } }
          }
        }
        if !section.isScratch {
          Button(section.isArchived ? "Unarchive Project" : "Archive Project") {
            Task { await state.setProject(section) { ThreadOrganise.setProject($0, archived: !section.isArchived) } }
          }
        }
      }
      Divider()
      if !section.isScratch {
        Button("Rename Project…") {
          projectTitle = section.title
          renamingProject = section
        }
      }
      Button("Project Settings…") { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.projects) }
      Button("Remove Project…", role: .destructive) { removingProject = section }
    }
  }

  /// Where a dragged thread would go in `section`: its project on the thread's own server.
  private func dropTarget(_ section: ProjectSection, for row: ThreadRow) -> String? {
    guard let model = state.environment(row.environment), model.canMoveThreads, !row.running, let shell = model.shell(row.threadId),
      let member = section.members.first(where: { $0.environment == row.environment }), member.projectId != row.projectId,
      let project = model.project(member.projectId), ThreadOrganise.canMove(shell, to: project)
    else { return nil }
    return section.isScratch ? "scratch" : member.projectId
  }

  private func setColor(_ color: UInt32?, for id: String) {
    var colors = ProjectTint.decode(projectColors)
    colors[id] = color
    projectColors = ProjectTint.encode(colors)
  }

  /// A local server can use this Mac's folder picker; a remote one needs its own path.
  private func addProject(_ model: AppModel) {
    projectTarget = model
    guard model.serverIsLocal else {
      projectPath = ""
      addingProject = true
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Add Project"
    if state.environments.count > 1 { panel.message = "Add a project on \(state.label(model))" }
    // After the server dialog has closed, so the panel is not opened under it.
    DispatchQueue.main.async {
      if panel.runModal() == .OK, let url = panel.url {
        Task { await model.addProject(path: url.path, title: nil) }
      }
    }
  }

  private var projectDialogs: ProjectDialogs {
    ProjectDialogs(
      state: state, addingProject: $addingProject, projectPath: $projectPath, projectTarget: projectTarget,
      choosingProjectServer: $choosingProjectServer, renamingProject: $renamingProject, projectTitle: $projectTitle,
      removingProject: $removingProject, removingServer: $removingServer, addProject: addProject)
  }
}

/// The project and server confirmations tier 1's menus open.
private struct ProjectDialogs: ViewModifier {
  let state: AppState
  @Binding var addingProject: Bool
  @Binding var projectPath: String
  let projectTarget: AppModel?
  @Binding var choosingProjectServer: Bool
  @Binding var renamingProject: ProjectSection?
  @Binding var projectTitle: String
  @Binding var removingProject: ProjectSection?
  @Binding var removingServer: AppModel?
  let addProject: (AppModel) -> Void

  func body(content: Content) -> some View {
    content
      .alert("Add project on \(projectTarget.map(state.label) ?? "the server")", isPresented: $addingProject) {
        TextField("Folder path on the server", text: $projectPath)
        Button("Add") { Task { await projectTarget?.addProject(path: projectPath, title: nil) } }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The server is on another machine, so enter the folder's path there.")
      }
      .confirmationDialog("Add a project on which server?", isPresented: $choosingProjectServer) {
        ForEach(state.environments, id: \.key) { environment in
          Button(state.label(environment)) { addProject(environment) }
        }
      }
      .confirmationDialog(
        "Remove \(removingServer.map(state.label) ?? "server") from this device?",
        isPresented: Binding(get: { removingServer != nil }, set: { if !$0 { removingServer = nil } })
      ) {
        if let server = removingServer {
          Button("Remove", role: .destructive) {
            // Removing swaps the detail view's toolbar; doing that while the
            // dialog's sheet is still dismissing raised an AppKit exception.
            Task {
              try? await Task.sleep(for: .milliseconds(300))
              state.remove(server)
            }
          }
        }
      } message: {
        Text("This forgets its pairing, credentials, and cached threads here.")
      }
      .alert(
        "Rename project", isPresented: Binding(get: { renamingProject != nil }, set: { if !$0 { renamingProject = nil } })
      ) {
        TextField("Title", text: $projectTitle)
        Button("Rename") {
          if let project = renamingProject {
            Task { await state.owner(of: project)?.renameProject(project.representative.projectId, title: projectTitle) }
          }
          renamingProject = nil
        }
        Button("Cancel", role: .cancel) { renamingProject = nil }
      }
      .confirmationDialog(
        "Remove “\(removingProject?.title ?? "")”?",
        isPresented: Binding(get: { removingProject != nil }, set: { if !$0 { removingProject = nil } })
      ) {
        Button("Remove", role: .destructive) {
          if let project = removingProject {
            Task { await state.owner(of: project)?.removeProject(project.representative.projectId) }
          }
          removingProject = nil
        }
      } message: {
        Text("The project leaves T3 Code. Its folder and files are not touched.")
      }
  }
}

/// A smart list: symbol, name, and a grey count or an orange badge.
private struct SourceRow: View {
  let title: String
  let icon: String
  let count: Int?
  var alert = false

  var body: some View {
    Label {
      HStack {
        Text(title).lineLimit(1)
        Spacer(minLength: 0)
        if let count, count > 0 { CountBadge(count: count, alert: alert) }
      }
    } icon: {
      Image(systemName: icon).foregroundStyle(.tint)
    }
    .font(.scaled(13))
  }
}

/// A project: its color square and initial, name, and count.
private struct ProjectSourceRow: View {
  let title: String
  let color: UInt32?
  let count: Int
  let alert: Bool
  let otherServers: [String]
  let emoji: String?
  let favicon: ProjectFavicons.Source?
  let pinned: Bool
  /// The threads without a project.
  let scratch: Bool
  @State private var image: NSImage?

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      tile.frame(width: Zoom.px(18), height: Zoom.px(18)).accessibilityHidden(true)
      Text(title).lineLimit(1)
      if !otherServers.isEmpty {
        Image(systemName: "server.rack").font(.scaled(9)).foregroundStyle(.secondary)
          .help("Also on \(otherServers.joined(separator: ", "))")
      }
      Spacer(minLength: 0)
      if pinned { Image(systemName: "pin.fill").font(.scaled(8)).foregroundStyle(.tertiary).accessibilityLabel("Pinned") }
      if count > 0 { CountBadge(count: count, alert: alert) }
    }
    .font(.scaled(13))
    .task(id: favicon) {
      guard emoji == nil, let favicon else { return }
      image = await ProjectFavicons.image(favicon)
    }
  }

  /// ProjectFavicon.tsx: an emoji override, then the repository's own icon, then the letter.
  @ViewBuilder private var tile: some View {
    if scratch {
      Image(systemName: "tray").foregroundStyle(.secondary)
    } else if let emoji {
      Text(emoji).font(.scaled(13))
    } else if let image {
      Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Zoom.px(4)))
    } else {
      Text(title.first.map { String($0).uppercased() } ?? "?")
        .font(.scaled(10, weight: .bold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color.map { Color(hex: $0) } ?? ProjectIconColor.color(ProjectIconColor.name(for: title)), in: RoundedRectangle(cornerRadius: Zoom.px(5)))
    }
  }
}

/// Project icons the server finds in the repository (`assets.createUrl`
/// `project-favicon`), fetched once per server and workspace root.
@MainActor
enum ProjectFavicons {
  struct Source: Hashable {
    let connection: RpcConnection
    let root: String
    let path: String?

    static func == (a: Source, b: Source) -> Bool { a.connection === b.connection && a.root == b.root && a.path == b.path }
    func hash(into hasher: inout Hasher) {
      hasher.combine(ObjectIdentifier(connection))
      hasher.combine(root)
      hasher.combine(path)
    }
  }

  /// A project without an icon is cached as `nil`, so it is asked about once.
  private static var cache: [Source: NSImage?] = [:]

  static func image(_ source: Source) async -> NSImage? {
    if let hit = cache[source] { return hit }
    var resource: [String: JSON] = ["_tag": "project-favicon", "cwd": .string(source.root)]
    if let path = source.path { resource["path"] = .string(path) }
    guard let result = try? await source.connection.call("assets.createUrl", payload: ["resource": .object(resource)]),
      let relative = result["relativeUrl"]?.string, let url = source.connection.resolve(relative)
    else { return nil }
    // packages/shared/src/projectFavicon.ts: the server names a missing icon with this marker.
    guard url.lastPathComponent != "project-favicon-missing",
      let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data)
    else {
      cache[source] = .some(nil)
      return nil
    }
    cache[source] = image
    return image
  }
}

private struct CountBadge: View {
  let count: Int
  let alert: Bool

  var body: some View {
    Text("\(count)")
      .font(.scaled(11, weight: alert ? .semibold : .regular)).monospacedDigit()
      .foregroundStyle(alert ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
      .padding(.horizontal, alert ? Zoom.px(6) : 0)
      .frame(minHeight: Zoom.px(16))
      .background(alert ? Color.orange : .clear, in: Capsule())
      .accessibilityLabel(alert ? "\(count) need attention" : "\(count) threads")
  }
}

/// A server's section header: connection dot, name, and where it runs.
private struct ServerHeader: View {
  let label: String
  let phase: ConnectionPhase
  let local: Bool
  let selected: Bool
  let select: () -> Void

  var body: some View {
    Button(action: select) {
      HStack(spacing: Zoom.px(6)) {
        Circle().fill(phase == .live ? Color.green : Color.secondary.opacity(0.5))
          .frame(width: Zoom.px(6), height: Zoom.px(6))
          .accessibilityLabel(phase == .live ? "Connected" : "Not connected")
        Text(label).lineLimit(1).fontWeight(selected ? .semibold : .regular)
        Spacer(minLength: 0)
        Text(local ? "local" : "remote").foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("New projects and the footer act on the selected server")
  }
}

/// Tier 2's row, after Mail: status dot, title and time, branch, two lines of the latest reply.
struct MailThreadRow: View, Equatable {
  let thread: ThreadRow
  let time: String
  let shelf: ThreadListSection
  /// Smart lists name the project before the branch.
  let project: String?
  var context = RowContext()
  /// Under a group's heading.
  var indented = false
  /// Nil for the row drawn here.
  var layout: SidebarRowLayout?
  /// The open thread: an accent card whether or not the list has focus, as in Mail's mockup.
  let selected: Bool

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.thread == rhs.thread && lhs.time == rhs.time && lhs.shelf == rhs.shelf && lhs.project == rhs.project
      && lhs.selected == rhs.selected && lhs.context == rhs.context && lhs.indented == rhs.indented && lhs.layout == rhs.layout
  }

  var body: some View {
    // A selected row is accent-filled, so its text and dot turn white.
    let muted: Color = selected ? .white.opacity(0.85) : .secondary
    HStack(alignment: .top, spacing: Zoom.px(6)) {
      // A fixed gutter, so titles line up whether or not a row has a dot.
      Color.clear.frame(width: Zoom.px(10), height: Zoom.px(16)).overlay { dot(selected: selected) }
      if let layout {
        LayoutThreadRow(layout: layout, thread: thread, time: time, context: context, selected: selected)
      } else {
        mail(muted: muted)
      }
    }
    .padding(.vertical, Zoom.px(5))
    .padding(.leading, indented ? Zoom.px(14) : 0)
    .accessibilityElement(children: .combine)
  }

  private var attention: String {
    switch thread.status {
    case "input": "Needs input"
    case "action": "Needs action"
    case "request": "Guest message"
    default: "Needs approval"
    }
  }

  @ViewBuilder private func mail(muted: Color) -> some View {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(thread.title).font(.scaled(13, weight: .semibold)).lineLimit(1)
          .foregroundStyle(selected ? .white : shelf == .settled ? .secondary : .primary)
        if project != nil || thread.branch != nil || thread.needsAttention {
          HStack(spacing: Zoom.px(4)) {
            if let project { Text(project).lineLimit(1).layoutPriority(1) }
            if let branch = thread.branch {
              if project != nil { Text("·") }
              Image(systemName: "arrow.triangle.branch").font(.scaled(10))
              Text(branch).lineLimit(1).truncationMode(.middle)
            }
            if thread.needsAttention {
              Text(attention)
                .font(.scaled(10, weight: .medium))
                .padding(.horizontal, Zoom.px(5)).padding(.vertical, 1)
                .background(selected ? .white.opacity(0.2) : Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(selected ? .white : .orange)
            }
          }
          .font(.scaled(11))
          .foregroundStyle(muted)
        }
        if let preview = thread.preview, !preview.isEmpty {
          Text(preview).font(.scaled(12)).lineLimit(2).foregroundStyle(muted)
        }
      }
      Spacer(minLength: Zoom.px(4))
      // Time and PR stack in their own column, so the PR badge needs no row of its own.
      VStack(alignment: .trailing, spacing: Zoom.px(4)) {
        RowTimeView(thread: thread, time: time, selected: selected)
        HStack(spacing: Zoom.px(5)) {
          if let pr = thread.pullRequest {
            Label(pr.text, systemImage: pr.icon).labelStyle(.titleAndIcon).monospacedDigit()
              .foregroundStyle(selected ? .white : pr.color)
          }
          // One provider is the common case and says nothing; a stack says the thread changed hands.
          if context.drivers.count > 1 { ProviderStack(drivers: context.drivers) }
        }
      }
      .font(.scaled(11))
      .foregroundStyle(muted)
      .padding(.top, Zoom.px(2))
      .fixedSize()
  }

  @ViewBuilder private func dot(selected: Bool) -> some View {
    let size = Zoom.px(7)
    if thread.running {
      Circle().fill(selected ? .white : Theme.primary).frame(width: size, height: size)
        .background(Circle().fill((selected ? Color.white : Theme.primary).opacity(0.3)).frame(width: size + 5, height: size + 5))
        .accessibilityLabel("Working")
    } else if thread.needsAttention {
      Circle().fill(selected ? .white : Color.orange).frame(width: size, height: size).accessibilityLabel("Needs attention")
    } else if thread.unread {
      Circle().fill(selected ? .white : Theme.primary).frame(width: size, height: size).accessibilityLabel("Unread")
    }
  }
}

/// Tier 2's title row: the source's name and summary, then new thread, filter and more.
struct ThreadListHeader: View {
  let title: String
  let subtitle: String
  @Binding var filter: ThreadListFilter
  /// Servers are hidden, or several projects chosen.
  let narrowed: Bool
  let newThread: () -> Void
  @ViewBuilder let filters: () -> AnyView
  @ViewBuilder let more: () -> AnyView
  @Environment(\.threadListLeadingInset) private var leadingInset

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.scaled(15, weight: .bold)).lineLimit(1)
        Text(subtitle).font(.scaled(11)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        Button(action: newThread) { Image(systemName: "square.and.pencil") }
          .help("New thread").accessibilityLabel("New thread")
        Menu {
          Picker("Show", selection: $filter) {
            ForEach(ThreadListFilter.allCases, id: \.self) { Text($0.label).tag($0) }
          }
          .pickerStyle(.inline)
          filters()
        } label: {
          Image(systemName: filter == .all && !narrowed ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter threads").accessibilityLabel("Filter threads")
        Menu { more() } label: { Image(systemName: "ellipsis") }
          .help("More").accessibilityLabel("More")
      }
      .buttonStyle(.borderless).menuStyle(.borderlessButton).menuIndicator(.hidden)
      .font(.scaled(13)).foregroundStyle(.secondary)
      .frame(height: Zoom.px(26))
      .padding(.horizontal, Zoom.px(4))
      .overlay { Capsule().strokeBorder(.separator) }
      .fixedSize()
    }
    .padding(.leading, leadingInset ?? Zoom.px(16))
    .padding(.trailing, Zoom.px(12))
    .frame(height: TitleBar.height)
    .background { WindowDragArea() }
  }
}

enum ThreadListFilter: CaseIterable {
  case all, unread, attention

  var label: String {
    switch self {
    case .all: "All Threads"
    case .unread: "Unread"
    case .attention: "Needs Attention"
    }
  }

  func keeps(_ thread: ThreadRow) -> Bool {
    switch self {
    case .all: true
    case .unread: thread.unread
    case .attention: thread.needsAttention
    }
  }
}

extension EnvironmentValues {
  /// Set while tier 1 is hidden, so the list's title clears the traffic lights and toggle.
  @Entry var threadListLeadingInset: CGFloat?
}

/// Tier 2's search field: filters the list; ↑/↓ walk its threads.
struct ThreadSearchField: View {
  @Binding var query: String
  let arrow: (Int) -> Void
  @FocusState private var focused: Bool

  var body: some View {
    field
    if focused, query.isEmpty, !RecentSearches.shared.queries.isEmpty { RecentSearchList { query = $0 } }
  }

  private var field: some View {
    HStack(spacing: Zoom.px(6)) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Search threads", text: $query)
        .textFieldStyle(.plain)
        .focused($focused)
        .onSubmit { RecentSearches.shared.remember(query) }
        .onKeyPress(.downArrow) {
          arrow(1)
          return .handled
        }
        .onKeyPress(.upArrow) {
          arrow(-1)
          return .handled
        }
        .onKeyPress(.escape) {
          guard !query.isEmpty else { return .ignored }
          query = ""
          return .handled
        }
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
      }
    }
    .font(.scaled(12))
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(26))
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Zoom.px(7)))
    .padding(.horizontal, Zoom.px(12))
    .padding(.bottom, Zoom.px(6))
  }
}

/// Tier 2 beside the transcript, at a width the user drags and the app keeps.
struct ThreadListPane: View {
  let state: AppState
  @AppStorage("sidebar.listWidth") private var width = 340.0
  @State private var dragStart: Double?

  var body: some View {
    SidebarView(state: state)
      .frame(width: Zoom.px(width))
      .overlay(alignment: .trailing) {
        Rectangle().fill(.separator).frame(width: 1)
          .overlay {
            Color.clear.frame(width: 6).contentShape(Rectangle())
              .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
              .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                  .onChanged { drag in
                    let start = dragStart ?? width
                    dragStart = start
                    width = min(560, max(260, start + drag.translation.width / Zoom.shared.factor))
                  }
                  .onEnded { _ in dragStart = nil })
          }
          .accessibilityHidden(true)
      }
  }
}
