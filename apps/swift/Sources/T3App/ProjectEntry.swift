import AppKit
import SwiftUI
import T3Core

/// A host repositories are cloned from and published to (source-control-*/shared/definition.ts).
struct SourceHost: Identifiable, Equatable {
  let kind: String
  let label: String
  /// What to type for a repository there.
  let hint: String
  let clonesOverHTTPS: Bool
  let brand: Brand
  var id: String { kind }

  static let all = [
    SourceHost(kind: "github", label: "GitHub", hint: "owner/repo", clonesOverHTTPS: true, brand: .hostGithub),
    SourceHost(kind: "cursor-origin", label: "Cursor Origin", hint: "owner/repo", clonesOverHTTPS: true, brand: .hostCursorOrigin),
    SourceHost(kind: "gitlab", label: "GitLab", hint: "group/project", clonesOverHTTPS: false, brand: .hostGitlab),
    SourceHost(kind: "gitcafe", label: "GitCafe", hint: "owner/repo", clonesOverHTTPS: false, brand: .hostGitcafe),
    SourceHost(kind: "tanstack-source", label: "TanStack Source", hint: "owner/repo", clonesOverHTTPS: true, brand: .hostTanstackSource),
    SourceHost(kind: "forgejo", label: "Forgejo", hint: "owner/repo", clonesOverHTTPS: true, brand: .hostForgejo),
    SourceHost(kind: "bitbucket", label: "Bitbucket", hint: "workspace/repository", clonesOverHTTPS: false, brand: .hostBitbucket),
    SourceHost(
      kind: "bitbucket-data-center", label: "Bitbucket Data Center", hint: "PROJECT/repository", clonesOverHTTPS: false,
      brand: .hostBitbucketDataCenter),
    SourceHost(kind: "azure-devops", label: "Azure DevOps", hint: "project/repository", clonesOverHTTPS: false, brand: .hostAzureDevops),
  ]

  /// Whose name a new repository gets: `.some(nil)` is the signed-in account, nil means none can be made.
  func newOwner(_ account: String?) -> String?? {
    switch kind {
    case "azure-devops", "bitbucket": nil
    case "bitbucket-data-center": account.map { "~\($0.lowercased())" }
    case "forgejo", "gitcafe": account.map { $0 }
    default: .some(account)
    }
  }
}

/// What a server can reach of the source control hosts, asked once and again when the sources show.
@MainActor @Observable final class SourceHosts {
  static let shared = SourceHosts()
  private var found: [String: [String: JSON]] = [:]

  func load(_ model: AppModel) async {
    guard let result = try? await model.viewConnection?.call("server.discoverSourceControl", payload: [:]) else { return }
    let providers = result["sourceControlProviders"]?.array ?? []
    found[model.key] = Dictionary(providers.map { ($0["kind"]?.string ?? "", $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// `isSourceControlProviderOffered`: only GitHub until Settings turns others on.
  static func offered(_ model: AppModel) -> [SourceHost] {
    let offered = model.serverSettings["offeredSourceControlProviders"]
    return SourceHost.all.filter { offered?[$0.kind]?.bool ?? ($0.kind == "github") }
  }

  /// Nil when it can be used, else what is missing.
  func problem(_ host: SourceHost, _ model: AppModel) -> String? {
    guard let provider = found[model.key]?[host.kind] else { return "Provider status unavailable. Open Source Control settings and rescan." }
    if provider["status"]?.string != "available" { return provider["installHint"]?.string ?? "" }
    if provider["auth"]?["status"]?.string == "unauthenticated" {
      return provider["auth"]?["detail"].flatMap(Self.option)
        ?? "\(provider["label"]?.string ?? host.label) is not authenticated. Open Source Control settings for setup guidance."
    }
    return nil
  }

  /// `getNewProjectPublishTargets`.
  func publishTargets(_ model: AppModel) -> [(host: SourceHost, owner: String?)] {
    Self.offered(model).compactMap { host in
      guard problem(host, model) == nil else { return nil }
      let account = found[model.key]?[host.kind]?["auth"]?["account"].flatMap(Self.option)
      return host.newOwner(account).map { (host, $0) }
    }
  }

  private static func option(_ json: JSON) -> String? { json.string ?? json["value"]?.string }
}

/// The palette's input while it adds a project: a folder to browse, a repository to clone or a
/// name to start from (CommandPalette.tsx, CommandPaletteAddProject.tsx).
@MainActor @Observable final class ProjectEntry {
  enum Step {
    case folder
    /// Nil for a Git URL.
    case repository(SourceHost?)
    case destination(SourceHost?, title: String, detail: String, remote: String)
    /// `sources` when it opened from the page that lists them.
    case name(sources: Bool)
  }

  private struct Listing {
    let parent: String
    let folders: [String]
  }

  let state: AppState
  private(set) var model: AppModel
  private(set) var step: Step
  /// A lookup, clone or creation under way.
  private(set) var busy = false
  private(set) var publishes = false
  private var publishHost: String?
  /// By the typed folder; an empty optional is one that cannot be read.
  private var listings: [String: Listing?] = [:]
  @ObservationIgnored private var generation = 0
  private var session: PaletteSession { CommandPalettePresenter.shared.session }

  init(_ step: Step, model: AppModel, state: AppState) { (self.step, self.model, self.state) = (step, model, state) }

  private var windows: Bool { model.config["environment"]?["platform"]?["os"]?.string == "windows" }

  /// Relative paths start at the open thread's project, on its own server.
  private var cwd: String? {
    guard state.current === model, let id = model.thread?.projectId ?? model.draftProjectId else { return nil }
    return model.project(id)?["workspaceRoot"]?.string
  }

  // MARK: What shows

  var isBrowsing: Bool {
    switch step {
    case .folder, .destination: ProjectPath.isBrowsable(session.query, windows: windows)
    case .repository, .name: false
    }
  }

  var clones: Bool { if case .destination = step { true } else { false } }

  var placeholder: String {
    switch step {
    case .folder, .destination: isBrowsing ? "Enter path (e.g. ~/projects/my-app)" : "Search..."
    case .repository(nil): "Enter Git clone URL"
    case .repository(let host?): "Enter \(host.label) repository (\(host.hint))"
    case .name: "Project name"
    }
  }

  var empty: String? {
    switch step {
    case .repository(let host): host == nil ? "Enter a Git clone URL and press Enter to continue." : "Enter a repository path and press Enter to look it up."
    case .destination: "Choose a destination path and press Enter to clone."
    case .folder where needsProject: "Relative paths require an active project."
    case .folder where creates(highlighted: nil): "Press Enter to create this folder and add it as a project."
    case .folder, .name: nil
    }
  }

  /// The button in the field, and the footer's word for Enter.
  func submitTitle(highlighted: String?) -> String {
    switch step {
    case .repository(let host): busy ? "Working" : host == nil ? "Continue" : "Lookup"
    case .name: busy ? "Creating" : "Create"
    case .destination: busy ? "Cloning" : creates(highlighted: highlighted) ? "Create & Clone" : "Clone"
    case .folder: creates(highlighted: highlighted) ? "Create & Add" : "Add"
    }
  }

  func footerVerb(highlighted: String?) -> String? {
    switch step {
    case .repository(let host): host == nil ? "Continue" : "Lookup"
    case .name: highlighted == nil ? "Create" : highlighted == "new-project:publish" ? "Toggle" : "Select"
    case .folder, .destination: canSubmit && highlighted == nil ? nil : "Select"
    }
  }

  var canSubmit: Bool {
    guard model.phase == .live, !busy else { return false }
    return switch step {
    case .repository, .name: !session.query.trimmingCharacters(in: .whitespaces).isEmpty
    case .folder, .destination: isBrowsing && !needsProject
    }
  }

  var needsProject: Bool { ProjectPath.isRelative(session.query) && cwd == nil }

  private var directory: String { ProjectPath.directory(session.query) }
  private var listing: Listing? { listings[directory] ?? nil }
  var isLoading: Bool { isBrowsing && !needsProject && listings[directory] == nil }

  /// The clone's own folder, which stays at the end of the destination.
  private var pinnedFolder: String? {
    if case .destination(_, let title, _, _) = step { ProjectPath.cloneFolder(title) } else { nil }
  }

  private var folders: [String] {
    let typed = ProjectPath.leaf(session.query)
    return ProjectPath.matches(listing?.folders ?? [], typed: typed == pinnedFolder ? "" : typed)
  }

  /// Whether the server would make the folder first.
  private func creates(highlighted: String?) -> Bool {
    guard canSubmit, !isLoading, highlighted == nil else { return false }
    return ProjectPath.isDirectory(session.query) ? listing == nil : listing?.folders.contains(ProjectPath.leaf(session.query)) != true
  }

  var groups: [PaletteGroup] {
    switch step {
    case .repository: return []
    case .name: return nameGroups
    case .folder, .destination:
      guard isBrowsing, !needsProject else { return [] }
      var items: [PaletteItem] = []
      if ProjectPath.isDirectory(session.query) || clones, ProjectPath.parent(directory) != nil {
        items.append(PaletteItem(id: "browse:up", title: "..", icon: .symbol(.cornerLeftUp), searchTerms: [], action: .stay { self.up() }))
      }
      items += folders.map { name in
        PaletteItem(id: "browse:\(name)", title: name, icon: .symbol(.folder), searchTerms: [], action: .stay { self.enter(name) })
      }
      return items.isEmpty ? [] : [PaletteGroup(id: "directories", label: clones ? "Select where to clone" : "Directories", items: items)]
    }
  }

  // MARK: Browsing

  /// Reads the typed folder; what was read before shows until then.
  func load() async {
    guard isBrowsing, !needsProject else { return }
    await load(directory)
  }

  private func load(_ directory: String) async {
    var payload: [String: JSON] = ["partialPath": .string(directory)]
    if ProjectPath.isRelative(directory) { payload["cwd"] = cwd.map(JSON.string) }
    let result = try? await model.viewConnection?.call("filesystem.browse", payload: .object(payload))
    if Task.isCancelled { return }
    listings[directory] = .some(
      result.map { Listing(parent: $0["parentPath"]?.string ?? directory, folders: ($0["entries"]?.array ?? []).compactMap { $0["name"]?.string }) })
  }

  private func enter(_ name: String) {
    var next = ProjectPath.appending(name, to: directory)
    if let pinnedFolder, name != pinnedFolder { next = ProjectPath.destination(next, pinnedFolder) }
    go(to: next, row: "browse:\(name)")
  }

  private func up() {
    guard let parent = ProjectPath.parent(directory) else { return }
    go(to: ProjectPath.destination(parent, pinnedFolder ?? ""), row: "browse:up")
  }

  /// The list changes once the folder has been read, so it does not flash empty.
  private func go(to path: String, row: String) {
    session.pending = row
    let from = session.query
    Task {
      await load(ProjectPath.directory(path))
      guard session.query == from, session.pending == row else { return }
      (session.pending, session.highlighted, session.query) = (nil, nil, path)
    }
  }

  /// Tab: completes the folder being typed, or opens the highlighted one.
  func complete() -> Bool {
    guard isBrowsing, !needsProject else { return false }
    if session.highlighted == "browse:up" {
      up()
      return true
    }
    if let name = session.highlighted?.dropFirst("browse:".count), folders.contains(String(name)) {
      enter(String(name))
      return true
    }
    guard let match = ProjectPath.completion(folders, typed: ProjectPath.leaf(session.query)) else { return isLoading }
    if match.whole { enter(match.name) } else if !clones { session.query = directory + match.name }
    return true
  }

  /// `resolvePastedPath`: a whole path pasted after the one in the field replaces it.
  static func pasted(_ previous: String, _ next: String) -> String {
    guard ProjectPath.isDirectory(previous), next.hasPrefix(previous) else { return next }
    let added = String(next.dropFirst(previous.count))
    return added.count > 1 && ProjectPath.isBrowsable(added, windows: true) && !ProjectPath.isRelative(added) ? added : next
  }

  // MARK: Finder

  /// The server's folders are this Mac's.
  var opensFinder: Bool { isBrowsing && model.serverIsLocal }

  func pickInFinder() {
    let panel = NSOpenPanel()
    (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
    let path = ProjectPath.resolve(directory, cwd: cwd)
    panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if clones, let pinnedFolder {
      session.query = url.lastPathComponent == pinnedFolder ? url.path : ProjectPath.destination(url.path, pinnedFolder)
    } else {
      Task { await add(url.path) }
    }
  }

  // MARK: Submitting

  func submit() {
    guard canSubmit else { return }
    let text = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let path = ProjectPath.isDirectory(text) ? listing?.parent ?? text : text
    switch step {
    case .folder: Task { await add(path) }
    case .repository(let host): Task { await look(up: text, on: host) }
    case .destination(_, _, _, let remote): Task { await clone(remote, to: path) }
    case .name: Task { await create(text) }
    }
  }

  private func fail(_ title: String, _ detail: String?) {
    WebToasts.show(.error, title, description: detail ?? "An error occurred.", stacked: true)
  }

  private func add(_ path: String) async {
    busy = true
    defer { busy = false }
    if await Self.add(ProjectPath.resolve(path, cwd: cwd), on: model, state: state) { CommandPalettePresenter.shared.close() }
  }

  /// Opens the folder's project, or makes one and starts a thread there.
  @discardableResult static func add(_ path: String, on model: AppModel, state: AppState) async -> Bool {
    let root = ProjectPath.resolve(path)
    if let known = model.snapshot?["projects"]?.array?.first(where: { $0["workspaceRoot"]?.string.map { ProjectPath.resolve($0) } == root }), let id = known.id {
      if !(known["archivedAt"] ?? .null).isNull {
        _ = await model.mutateProject(["type": "project.update", "projectId": .string(id), "archived": false])
      }
      let threads = state.sidebar.flatMap(\.everyThread).filter { $0.environment == model.key && $0.projectId == id && $0.section != .settled }
      if let latest = threads.max(by: { ($0.activityAt ?? 0) < ($1.activityAt ?? 0) }) {
        state.open(latest)
      } else {
        model.startDraft(projectId: id)
      }
      return true
    }
    let id = UUID().uuidString.lowercased()
    let made = await model.mutateProject([
      "type": "project.create", "projectId": .string(id), "title": .string(ProjectPath.title(root)), "workspaceRoot": .string(root),
      "createWorkspaceRootIfMissing": true, "defaultModelSelection": .null,
    ])
    guard made else {
      WebToasts.show(.error, "Failed to add project", description: model.actionError ?? "An error occurred.", stacked: true)
      model.actionError = nil
      return false
    }
    await open(id, on: model)
    return true
  }

  /// The project reaches this client a moment after the server has it.
  private static func open(_ id: String, on model: AppModel) async {
    for _ in 0..<60 where model.project(id) == nil { try? await Task.sleep(for: .milliseconds(50)) }
    model.startDraft(projectId: id)
  }

  /// Typing on during a lookup drops its answer.
  func edited() {
    generation += 1
    if case .repository = step { busy = false }
  }

  private func look(up text: String, on host: SourceHost?) async {
    if host?.kind == "github", text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,38}\/+/) != nil {
      return fail("Repository name incomplete", "Enter the full owner/repository name.")
    }
    let start = ProjectPath.start(model.serverSettings["addProjectBaseDirectory"]?.string)
    guard let host else {
      let remote = ProjectPath.cloneURL(text)
      step = .destination(nil, title: text, detail: remote, remote: remote)
      session.query = ProjectPath.destination(start, ProjectPath.cloneFolder(remote))
      return
    }
    busy = true
    let ticket = generation
    do {
      let found = try await model.viewConnection?.call(
        "sourceControl.lookupRepository", payload: ["provider": .string(host.kind), "repository": .string(text)])
      guard ticket == generation else { return }
      busy = false
      let name = found?["nameWithOwner"]?.string ?? text
      let url = found?["url"]?.string ?? ""
      step = .destination(host, title: name, detail: url, remote: host.clonesOverHTTPS ? url : found?["sshUrl"]?.string ?? url)
      session.query = ProjectPath.destination(start, ProjectPath.cloneFolder(name))
    } catch {
      guard ticket == generation else { return }
      busy = false
      fail("Repository lookup failed", FilesModel.describe(error))
    }
  }

  private func clone(_ remote: String, to path: String) async {
    busy = true
    defer { busy = false }
    let destination = ProjectPath.resolve(path, cwd: cwd)
    do {
      let result = try await model.viewConnection?.call(
        "projectClone.start",
        payload: [
          "projectId": .string(UUID().uuidString.lowercased()), "title": .string(ProjectPath.title(destination)),
          "createdAt": .string(Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))), "remoteUrl": .string(remote),
          "destinationPath": .string(destination),
        ])
      CommandPalettePresenter.shared.close()
      if let id = result?["projectId"]?.string { await Self.open(id, on: model) }
    } catch {
      fail("Clone failed", FilesModel.describe(error))
    }
  }

  // MARK: New project

  static func newProjectsRoot(_ model: AppModel) -> String? { model.phase == .live ? model.config["newProjectsRoot"]?.string : nil }

  private var name: String { session.query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var root: String { Self.newProjectsRoot(model) ?? "" }
  private var makers: [AppModel] { state.environments.filter { Self.newProjectsRoot($0) != nil } }

  /// The row over the list: what is cloned, or where the new project goes.
  var summary: (label: String?, title: String, detail: String, icon: PaletteItem.Icon)? {
    switch step {
    case .destination(let host, let title, let detail, _):
      return ("Repository", title, detail, host.map { .brand($0.brand) } ?? .symbol(.link))
    case .name:
      let place = name.isEmpty ? "Goes in \(root)" : "Creates \(ProjectPath.destination(root, ProjectPath.newFolder(name)))"
      return (nil, name.isEmpty ? "New project" : name, makers.count > 1 ? "\(place) on \(state.label(model))" : place, .symbol(.folderGit2))
    case .folder, .repository: return nil
    }
  }

  private var publishTarget: (host: SourceHost, owner: String?)? {
    let targets = SourceHosts.shared.publishTargets(model)
    return targets.first { $0.host.kind == publishHost } ?? targets.first
  }

  private func repository(_ owner: String?, _ folder: String) -> String { owner.map { "\($0)/\(folder)" } ?? folder }

  private var nameGroups: [PaletteGroup] {
    var groups: [PaletteGroup] = []
    if makers.count > 1 {
      groups.append(
        PaletteGroup(
          id: "machines", label: "Environments",
          items: makers.map { maker in
            PaletteItem(
              id: "new-project:environment:\(maker.key)", title: state.label(maker), subtitle: maker.serverIsLocal ? .text("This device") : nil,
              icon: .machine(maker.machineKind), searchTerms: [], trailing: maker === model ? .check : nil, disabled: busy,
              action: .stay {
                self.model = maker
                Task { await SourceHosts.shared.load(maker) }
              })
          }))
    }
    if let target = publishTarget {
      let hosts = SourceHosts.shared.publishTargets(model).map(\.host)
      groups.append(
        PaletteGroup(
          id: "options", label: "Options",
          items: [
            PaletteItem(
              id: "new-project:publish", title: hosts.count > 1 ? "Create private repository" : "Create private repository on \(target.host.label)",
              subtitle: .text(name.isEmpty ? target.owner ?? "Your \(target.host.label) account" : repository(target.owner, ProjectPath.newFolder(name))),
              icon: .brand(target.host.brand), searchTerms: [], trailing: .toggle(publishes, hosts: hosts) { self.publishHost = $0.kind },
              disabled: busy, action: .stay { self.publishes.toggle() })
          ]))
    }
    groups.append(
      PaletteGroup(
        id: "existing", label: "",
        items: [
          PaletteItem(
            id: "new-project:existing", title: "Add existing project", subtitle: .text("Open a folder or clone a repository"),
            icon: .symbol(.folderPlus), searchTerms: [], trailing: .chevron, action: .stay { self.showSources() })
        ]))
    return groups
  }

  private func showSources() {
    if case .name(sources: true) = step { session.pop() } else {
      session.pop()
      session.push(PaletteCatalog(state: state).sourcesPage(model))
    }
  }

  private func create(_ name: String) async {
    busy = true
    let target = publishes ? publishTarget : nil
    do {
      let result = try await model.viewConnection?.call("projects.createNew", payload: ["name": .string(name)])
      busy = false
      let root = result?["workspaceRoot"]?.string ?? ""
      if let problem = result?["commitError"]?.string {
        WebToasts.show(.warning, "Created \(name) without a first commit", description: "\(problem) The project is in \(root).", stacked: true)
      } else {
        WebToasts.show(.success, "Created \(name)", description: root, stacked: true)
      }
      if let target { Task { await publish(root, to: target) } }
      CommandPalettePresenter.shared.close()
      if let id = result?["projectId"]?.string { await Self.open(id, on: model) }
    } catch {
      busy = false
      fail("Could not create the project", FilesModel.describe(error))
    }
  }

  private func publish(_ root: String, to target: (host: SourceHost, owner: String?)) async {
    do {
      let result = try await model.viewConnection?.call(
        "sourceControl.publishRepository",
        payload: [
          "cwd": .string(root), "provider": .string(target.host.kind),
          "repository": .string(repository(target.owner, ProjectPath.title(root))), "visibility": "private",
        ])
      WebToasts.show(.success, "Published to \(target.host.label)", description: result?["repository"]?["nameWithOwner"]?.string, stacked: true)
    } catch {
      fail(
        "Could not create the \(target.host.label) repository",
        "\(FilesModel.describe(error)) Use Publish Repository in the Git menu to try again.")
    }
  }
}

extension PaletteCatalog {
  /// Opens on the sources with one server, on the servers with several.
  func addProjectPage(_ environment: String? = nil) -> PalettePage {
    if let model = environment.flatMap(state.environment) ?? (state.environments.count == 1 ? state.environments.first : nil), model.phase == .live {
      return sourcesPage(model)
    }
    if !state.environments.contains(where: { $0.phase == .live }) {
      return PalettePage(id: "add-project") {
        [
          PaletteGroup(
            id: "entry", label: "",
            items: [
              PaletteItem(
                id: "action:add-project:connect-environment", title: "Connect an environment",
                subtitle: .text("No connected environment can add a project"), icon: .symbol(.settings), searchTerms: ["connect", "environment"],
                action: .run { perform { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.connections) } })
            ])
        ]
      }
    }
    return PalettePage(id: "add-project") {
      [
        PaletteGroup(
          id: "environments", label: "Environments",
          items: state.environments.map { model in
            let host = model.serverIsLocal ? "This device" : model.server.httpBase.host() ?? ""
            return PaletteItem(
              id: "action:add-project:environment:\(model.key)", title: state.label(model),
              subtitle: .text(model.phase == .live ? host : "Not connected"),
              icon: .machine(model.machineKind), searchTerms: [state.label(model), model.serverIsLocal ? "this device" : ""],
              disabled: model.phase != .live, action: .stay { CommandPalettePresenter.shared.session.push(sourcesPage(model)) })
          })
      ]
    }
  }

  func sourcesPage(_ model: AppModel) -> PalettePage {
    Task { await SourceHosts.shared.load(model) }
    return PalettePage(id: "sources") {
      let hosts: [(host: SourceHost, problem: String?)] = SourceHosts.offered(model).map { ($0, SourceHosts.shared.problem($0, model)) }
        .sorted { left, right in
          if (left.problem == nil) != (right.problem == nil) { return left.problem == nil }
          return left.host.label < right.host.label
        }
      var items: [PaletteItem] = []
      if ProjectEntry.newProjectsRoot(model) != nil {
        items.append(
          PaletteItem(
            id: "source:new", title: "New project", subtitle: .text("Start a new Git repository from a name"), icon: .symbol(.folderGit2),
            searchTerms: ["new project", "create", "empty", "repository", "git init"], action: .stay { enter(.name(sources: true), model) }))
      }
      items.append(
        PaletteItem(
          id: "source:local", title: "Local folder", subtitle: .text("Browse a folder on disk"), icon: .symbol(.folderPlus),
          searchTerms: ["local", "folder", "directory", "browse"], action: .stay { enter(.folder, model) }))
      items.append(
        PaletteItem(
          id: "source:url", title: "Git URL", subtitle: .text("Clone from a remote URL"), icon: .symbol(.link),
          searchTerms: ["clone", "remote", "repository", "repo", "git", "url"], action: .stay { enter(.repository(nil), model) }))
      items += hosts.map { host, problem in
        PaletteItem(
          id: "source:\(host.kind)", title: "\(host.label) repository", subtitle: .text("Clone \(host.label) \(host.hint)"), icon: .brand(host.brand),
          searchTerms: ["clone", "remote", "repository", "repo", "git", host.label], trailing: problem.map { .setup($0) }, disabled: problem != nil,
          action: .stay { enter(.repository(host), model) })
      }
      return [PaletteGroup(id: "sources", label: "Sources", items: items)]
    }
  }

  func enter(_ step: ProjectEntry.Step, _ model: AppModel) {
    let entry = ProjectEntry(step, model: model, state: state)
    var query = ""
    if case .folder = step { query = ProjectPath.start(model.serverSettings["addProjectBaseDirectory"]?.string) }
    if case .name = step { Task { await SourceHosts.shared.load(model) } }
    CommandPalettePresenter.shared.session.push(PalettePage(id: "project-entry", groups: { entry.groups }, entry: entry), query: query)
  }
}

/// A folder path typed at the palette's root browses on the open server.
extension ProjectEntry {
  static func root(_ state: AppState) -> ProjectEntry? { state.current.map { ProjectEntry(.folder, model: $0, state: state) } }
}

struct AddProjectFlow: ViewModifier {
  let state: AppState

  /// `.addProject` from anywhere in the window; its object may name the server.
  func body(content: Content) -> some View {
    content.onReceive(NotificationCenter.default.publisher(for: .addProject)) { note in
      CommandPalettePresenter.shared.present(.addProject(environment: note.object as? String), state: state)
    }
  }
}
