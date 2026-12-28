import AppKit
import SwiftUI
import T3Core

/// Builds the palette's items from the app state (CommandPalette.tsx `OpenCommandPaletteDialog`).
@MainActor struct PaletteCatalog {
  let state: AppState

  /// Runs a command after the palette has closed and left the shortcut scopes.
  func perform(_ run: @escaping () -> Void) {
    Task { @MainActor in run() }
  }

  static let recentThreadLimit = 12

  private var model: AppModel? { state.current }

  /// The project a new thread goes to: the open thread's or draft's, else the first one.
  private var contextualProject: ProjectRef? {
    guard let model, let id = model.thread?.projectId ?? model.draftProjectId ?? model.sections.first?.id else { return nil }
    return ProjectRef(environment: model.key, projectId: id)
  }

  // MARK: Projects

  struct PickerProject {
    let section: ProjectSection
    let target: ProjectRef
    let preferred: Bool
  }

  /// sidebarProjectGrouping.ts `buildSidebarProjectPickerEntries`: the contextual project first.
  var projectEntries: [PickerProject] {
    let preferred = contextualProject
    let entries = state.sidebar.filter { !$0.isArchived }.compactMap { section -> PickerProject? in
      let isPreferred = preferred.map { ref in section.members.contains(ref) } ?? false
      let target =
        (isPreferred ? preferred : nil)
        ?? section.members.first { $0.environment == preferred?.environment }
        ?? (section.representative.projectId.isEmpty ? section.members.first : section.representative)
      return target.map { PickerProject(section: section, target: $0, preferred: isPreferred) }
    }
    guard let index = entries.firstIndex(where: \.preferred), index > 0 else { return entries }
    return [entries[index]] + entries[..<index] + entries[(index + 1)...]
  }

  private func project(_ ref: ProjectRef) -> JSON? { state.environment(ref.environment)?.project(ref.projectId) }

  /// `projectEnvironmentLocationById`: the local server is "Local"; others show their label.
  func location(_ environment: String) -> (remote: Bool, label: String) {
    guard let model = state.environment(environment) else { return (true, "Remote") }
    if environment == state.localBackend.server?.httpBase.absoluteString || Self.isLoopback(model.server.httpBase) {
      return (false, "Local")
    }
    return (true, state.label(model))
  }

  private static func isLoopback(_ url: URL) -> Bool {
    ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "")
  }

  private func startThread(in entry: PickerProject) {
    let target = contextualProject.flatMap { entry.section.members.contains($0) ? $0 : nil } ?? entry.target
    state.environment(target.environment)?.startDraft(projectId: target.projectId)
  }

  private func icon(_ ref: ProjectRef, _ title: String) -> PaletteItem.Icon {
    .project(ProjectIconInfo(ref.projectId, title: title, model: state.environment(ref.environment)))
  }

  private func subtitle(_ ref: ProjectRef, current: Bool = false) -> PaletteItem.Subtitle {
    let place = location(ref.environment)
    return .location(
      machine: place.remote ? state.environment(ref.environment)?.machineKind ?? "server" : nil, label: place.label,
      path: project(ref)?["workspaceRoot"]?.string ?? "", current: current)
  }

  private func pin(_ section: ProjectSection) -> PaletteItem.Pin? {
    guard state.owner(of: section)?.canOrganiseProjects == true else { return nil }
    return PaletteItem.Pin(name: section.title, pinned: section.isPinned) {
      Task { await state.setProject(section) { ThreadOrganise.setProject($0, pinned: !section.isPinned) } }
    }
  }

  /// The "New thread in..." page's rows, with ⌘1…⌘9 on the first nine.
  private var newThreadItems: [PaletteItem] {
    var items = projectEntries.enumerated().map { index, entry in
      let root = project(entry.target)?["workspaceRoot"]?.string ?? ""
      let members = entry.section.members.flatMap { [project($0)?["title"]?.string ?? "", project($0)?["workspaceRoot"]?.string ?? ""] }
      return PaletteItem(
        id: "new-thread-in:\(entry.target.environment):\(entry.target.projectId)", title: entry.section.title,
        subtitle: subtitle(entry.target, current: entry.preferred), icon: icon(entry.target, entry.section.title),
        searchTerms: [entry.section.title, project(entry.target)?["title"]?.string ?? "", root] + members + [location(entry.target.environment).label],
        shortcut: index < 9 ? "thread.jump.\(index + 1)" : nil, pin: pin(entry.section),
        action: .run { perform { startThread(in: entry) } })
    }
    if let scratch { items.append(scratch("new-thread-in:none", "No project")) }
    return items
  }

  /// A row that starts a thread in no project; nil when the server has no place for one.
  private var scratch: ((_ id: String, _ title: String) -> PaletteItem)? {
    guard let model, model.phase == .live, model.config["scratchWorkspaceRoot"]?.string != nil else { return nil }
    return { id, title in
      PaletteItem(
        id: id, title: title, icon: .symbol(.messageSquareDashed), searchTerms: ["new thread", "no project", "without project", "none", "chat"],
        shortcut: "chat.newWithoutProject", action: .run { perform { Task { await model.startDraftWithoutProject() } } })
    }
  }

  var newThreadPage: PalettePage {
    PalettePage(id: "new-thread-in") { [PaletteGroup(id: "projects", label: "Projects", items: newThreadItems)] }
  }

  /// Every other project on the thread's machine, and "No project".
  func movePage(_ row: ThreadRow) -> PalettePage {
    let model = state.environment(row.environment)
    let shell = model?.shell(row.threadId) ?? .null
    let move = { (target: ThreadOrganise.Destination, title: String) in
      PaletteItem.Action.run {
        perform {
          Task {
            guard let model else { return }
            if await model.organise("threads.moveWorkspace", ThreadOrganise.moveWorkspace(threadId: row.threadId, to: target)) != nil {
              WebToasts.show(.success, "Thread moved", description: title)
            } else {
              WebToasts.show(.error, "Could not change the workspace.", description: model.actionError, stacked: true)
            }
          }
        }
      }
    }
    let projects = state.sidebar.flatMap(\.members).filter { $0.environment == row.environment }.compactMap { project($0) }
      .filter { model?.isScratch($0) != true && ThreadOrganise.canMove(shell, to: $0) }
    var items = projects.map { project in
      let title = project["title"]?.string ?? ""
      let root = project["workspaceRoot"]?.string ?? ""
      return PaletteItem(
        id: "move:\(project.id ?? "")", title: title, subtitle: subtitle(ProjectRef(environment: row.environment, projectId: project.id ?? "")),
        icon: icon(ProjectRef(environment: row.environment, projectId: project.id ?? ""), title), searchTerms: [title, root], action: move(.project(project.id ?? ""), title))
    }
    if let model, !(row.projectId.map { model.isScratch(model.project($0)) } ?? false) {
      items.append(PaletteItem(id: "move:none", title: "No project", icon: .symbol(.messageSquareDashed), searchTerms: ["no project", "without project", "none"], action: move(.scratch, "No project")))
    }
    let rows = items
    return PalettePage(
      id: "move-thread", groups: { rows.isEmpty ? [] : [PaletteGroup(id: "projects", label: "Projects", items: rows)] },
      placeholder: "Move to project…", verb: "Move", note: "Files don't move", empty: "No matching projects.")
  }

  /// Search results for projects: open the latest thread, else start one.
  var projectSearchItems: [PaletteItem] {
    projectEntries.map { entry in
      let root = project(entry.target)?["workspaceRoot"]?.string ?? ""
      let labels = entry.section.members.map { location($0.environment).label }
      let place: PaletteItem.Subtitle =
        entry.section.members.count > 1
        ? .below(Array(NSOrderedSet(array: labels)).compactMap { $0 as? String }.joined(separator: " · "))
        : subtitle(entry.target)
      let terms = entry.section.members.flatMap { member in
        [project(member)?["title"]?.string ?? "", project(member)?["workspaceRoot"]?.string ?? "", location(member.environment).label]
      }
      return PaletteItem(
        id: "project:\(entry.target.environment):\(entry.target.projectId)", title: entry.section.title, subtitle: place,
        icon: icon(entry.target, entry.section.title), searchTerms: [entry.section.title, project(entry.target)?["title"]?.string ?? "", root] + terms,
        action: .run {
          perform {
            let threads = entry.section.pinned + entry.section.working + entry.section.active + entry.section.snoozed + entry.section.settled
            if let latest = threads.max(by: { ($0.activityAt ?? 0) < ($1.activityAt ?? 0) }) {
              state.open(latest)
            } else {
              startThread(in: entry)
            }
          }
        })
    }
  }

  // MARK: Threads

  /// Every non-archived thread, most recent first (`buildThreadActionItems`).
  func threadItems(matches: [String: AppModel.SearchMatch], query: String) -> [PaletteItem] {
    let now = Date()
    let currentTag = state.selectionTag
    var rows: [ThreadRow] = []
    for section in state.sidebar {
      rows += section.pinned + section.working + section.active + section.snoozed + section.settled
    }
    rows.sort { ($0.activityAt ?? -.infinity) > ($1.activityAt ?? -.infinity) }
    let lookup = SidebarLookup(state)
    return rows.map { threadItem($0, lookup.context($0), match: matches[$0.id], query: query, now: now, currentTag: currentTag) }
  }

  private func threadItem(
    _ row: ThreadRow, _ context: RowContext, match: AppModel.SearchMatch?, query: String, now: Date, currentTag: String?
  ) -> PaletteItem {
    let projectTitle: String? = row.projectId.flatMap { state.environment(row.environment)?.project($0)?["title"]?.string }
    let content: AppModel.SearchMatch? = match.flatMap { $0.source == "user" || $0.source == "assistant" ? $0 : nil }
    var terms: [String] = [row.title]
    if let pr = row.pullRequest { terms += ["#\(pr.text)", pr.text] }
    terms += [projectTitle ?? "", row.branch ?? "", row.group?.name ?? "", row.threadId]
    let worktree = !(row.worktreePath ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    let subtitle = PaletteItem.Subtitle.thread(
      project: projectTitle == nil ? nil : context.project, environment: location(row.environment).label, branch: row.branch, worktree: worktree,
      driver: context.drivers.last, current: row.id == currentTag)
    var item = PaletteItem(
      id: "thread:\(row.id)", title: row.title, subtitle: subtitle, icon: .symbol(.messageSquare), searchTerms: terms,
      action: .run { perform { state.open(row) } })
    item.timestamp = PaletteSearch.relativeTime(row.activityAt, now: now)
    item.recency = row.activityAt
    item.status = RowStatus.glyph(row)
    if let content {
      item.contentMatch = PaletteItem.ContentMatch(fromUser: content.source == "user", snippet: content.snippet, query: query, quality: content.quality)
    }
    // ThreadSearchPullRequestNumber: the badge shows when the query names the PR.
    if let pr = row.pullRequest, !query.isEmpty, query.contains(pr.text.trimmingCharacters(in: ["+"])) {
      item.pullRequest = pr
    }
    return item
  }

  /// The threads whose messages match, best first (`rankMessageMatches`).
  static func messageItems(_ items: [PaletteItem]) -> [PaletteItem] {
    items.filter { $0.contentMatch != nil }.enumerated().sorted { left, right in
      // Older servers send no quality; their matches count as words.
      let (a, b) = (left.element.contentMatch?.quality ?? 1, right.element.contentMatch?.quality ?? 1)
      return a != b ? a > b : left.offset < right.offset
    }
    .map(\.element)
  }

  /// CommandPaletteThreadActions.tsx: the open thread's menu, submenus as pages.
  private var threadActions: [PaletteItem] {
    guard let row = state.row(state.selectionTag) else { return [] }
    return ThreadActions(state: state, row: row).palette.map(threadAction)
  }

  private func threadAction(_ item: ThreadMenuItem) -> PaletteItem {
    let action: PaletteItem.Action
    if item.children.isEmpty {
      action = .run { perform(item.run) }
    } else {
      let children = item.children.map { child in
        var child = child
        child.disabled = child.disabled || item.disabled
        return threadAction(child)
      }
      action = .page(PalettePage(id: "thread-action:\(item.id)") { [PaletteGroup(id: item.id, label: item.title, items: children)] })
    }
    return PaletteItem(
      id: "thread-action:\(item.id)", title: item.title, subtitle: item.shortcut == nil ? item.detail.map { .text($0) } : nil,
      icon: item.icon.map { .symbol($0) } ?? .none, searchTerms: [item.title] + item.terms, shortcut: item.shortcut,
      trailing: item.checked ? .check : nil, disabled: item.disabled, action: action)
  }

  // MARK: Settings

  /// Every setting by name; its page is the text beside it.
  var settingsItems: [PaletteItem] {
    let hidden = SettingsSearchLimits.hidden(state)
    return SettingsCatalog.searchItems.filter { !hidden.contains($0.id) }.compactMap { item in
      guard let page = SettingsPage(named: item.page) else { return nil }
      return PaletteItem(
        id: "setting:\(item.id)", title: item.title, subtitle: .text(page.title), icon: .symbol(.settings), searchTerms: [item.title, page.title] + item.fields,
        action: .run { perform { SettingsModel.shared.open(page, target: item.target) } })
    }
  }

  // MARK: Actions

  var themePage: PalettePage {
    PalettePage(id: "themes") {
      let store = ThemeStore.shared
      return [
        PaletteGroup(
          id: "themes", label: "Change theme",
          items: store.all.map { palette in
            PaletteItem(
              id: "theme:\(palette.id)", title: palette.label, subtitle: palette.onlyAppearance.map { .text("For \($0) mode") },
              icon: .symbol(.palette), searchTerms: [palette.label, "theme", "appearance"],
              trailing: .theme(palette, current: store.selectedId == palette.id), action: .run { perform { store.select(palette.id) } })
          })
      ]
    }
  }

  var appearancePage: PalettePage {
    PalettePage(id: "appearance") {
      let current = UserDefaults.standard.string(forKey: "appearance") ?? "system"
      let modes = [("system", "System", Lucide.monitor), ("light", "Light", .sun), ("dark", "Dark", .moon)]
      return [
        PaletteGroup(
          id: "appearance", label: "Change appearance",
          items: modes.map { mode, label, icon in
            PaletteItem(
              id: "appearance:\(mode)", title: label, icon: .symbol(icon), searchTerms: [label, "appearance", "mode"],
              trailing: current == mode ? .text("Current") : nil, action: .run { perform { ThemeStore.shared.setAppearance(mode) } })
          })
      ]
    }
  }

  private func settings(_ page: SettingsPage?) {
    NotificationCenter.default.post(name: .showSettings, object: page)
  }

  private func action(
    _ id: String, _ title: String, _ icon: Lucide, _ terms: [String], detail: String? = nil, shortcut: String? = nil, disabled: Bool = false,
    _ run: @escaping () -> Void
  ) -> PaletteItem {
    PaletteItem(
      id: "action:\(id)", title: title, subtitle: detail.map { .text($0) }, icon: .symbol(icon), searchTerms: [title] + terms, shortcut: shortcut,
      disabled: disabled, action: .run { perform(run) })
  }

  /// What the window's own handler for `command` does.
  private func command(_ command: String) -> () -> Void { { Shortcuts.shared.run(command) } }

  private func post(_ name: Notification.Name) -> () -> Void { { NotificationCenter.default.post(name: name, object: nil) } }

  /// In the web's order; what only this app has comes last.
  var actionItems: [PaletteItem] {
    let entries = projectEntries
    var items: [PaletteItem] = []
    if !entries.isEmpty {
      if let active = entries.first(where: \.preferred) {
        items.append(
          PaletteItem(
            id: "action:new-thread", title: "New thread in", emphasis: active.section.title, icon: .symbol(.squarePen),
            searchTerms: ["New thread in \(active.section.title)", "new thread", "chat", "create", "draft"], shortcut: "chat.newLocal",
            action: .run { perform { startThread(in: active) } }))
      }
      items.append(
        PaletteItem(
          id: "action:new-thread-in", title: "New thread in...", icon: .symbol(.squarePen),
          searchTerms: ["New thread in...", "project", "pick", "choose", "select"], action: .page(newThreadPage)))
    }
    if let scratch { items.append(scratch("action:new-thread-without-project", "New thread without a project")) }
    if let thread = model?.thread { items += threadItems(thread) }
    if let maker = state.environments.first(where: { ProjectEntry.newProjectsRoot($0) != nil }) {
      let maker = model.flatMap { ProjectEntry.newProjectsRoot($0) == nil ? nil : $0 } ?? maker
      items.append(
        PaletteItem(
          id: "action:new-project", title: "New project", icon: .symbol(.folderGit2),
          searchTerms: ["new project", "create project", "empty", "repository", "repo", "git init"],
          action: .stay { enter(.name(sources: false), maker) }))
    }
    items += [
      PaletteItem(
        id: "action:add-project", title: "Add project", icon: .symbol(.folderPlus),
        searchTerms: ["add project", "folder", "directory", "browse", "clone", "remote", "repository", "repo", "git"]
          + SourceHost.all.flatMap { $0.label.lowercased().split(separator: " ").map(String.init) } + ["url", "environment"],
        action: .stay { CommandPalettePresenter.shared.session.push(addProjectPage()) }),
      PaletteItem(
        id: "action:change-theme", title: "Change theme", icon: .symbol(.palette),
        searchTerms: ["change theme", "appearance", "colors", "palette"], shortcut: "theme.select", action: .page(themePage)),
      action(
        "theme-editor", "Toggle theme editor", .palette, ["theme", "appearance", "colors", "palette", "customize"], shortcut: "themeEditor.toggle"
      ) { ThemeEditorModel.shared.toggle() },
      PaletteItem(
        id: "action:change-appearance", title: "Change appearance", icon: .symbol(.monitor),
        searchTerms: ["change appearance", "light", "dark", "system", "mode", "toggle"], shortcut: "appearance.cycle",
        action: .page(appearancePage)),
    ]
    if state.environments.contains(where: { $0.capabilities["pullRequests"]?.bool == true }) {
      items.append(
        action(
          "pull-requests", "Open pull requests", .gitPullRequestArrow, ["pull requests", "prs", "pr", "github", "review", "merge", "branch"],
          post(.showPullRequests)))
    }
    if state.environments.contains(where: \.servesIssues) {
      items.append(action("issues", "Open issues", .circleDot, ["issues", "issue", "bugs", "tracker", "github", "triage"], post(.showIssues)))
    }
    items += [
      action(
        "usage", "Open usage", .chartNoAxesColumn, ["usage", "use", "tokens", "cost", "spend", "limits", "stats", "analytics"], shortcut: "usage.open"
      ) { settings(.usage) },
      action("settings", "Open settings", .settings, ["settings", "preferences", "configuration", "keybindings"]) { settings(nil) },
    ]
    if let section = entries.first(where: \.preferred)?.section, let pin = pin(section) {
      items.append(
        action(
          "project-pin", pin.pinned ? "Unpin project" : "Pin project", pin.pinned ? .pinOff : .pin, ["pin", "unpin", "project", "favorite"],
          detail: section.title, pin.toggle))
    }
    if let group = entries.first(where: \.preferred) ?? entries.first {
      items.append(
        action(
          "project-settings", "Project settings", .folder,
          ["project", "settings", "name", "icon", "scripts", "model", "workspace", "grouping", "checkout", "remove", "t3.json"],
          detail: group.section.title
        ) { settings(.projects) })
    }
    return items + nativeItems
  }

  /// What acts on the open thread.
  private func threadItems(_ thread: ThreadModel) -> [PaletteItem] {
    let find = PaletteItem(
      id: "find-current-thread", title: "Find in current thread", icon: .symbol(.textSearch),
      searchTerms: ["find", "search", "messages", "plans"], shortcut: "chat.find", action: .run { perform(command("chat.find")) })
    // threadReference.ts: the pull request's URL, else the thread itself.
    let pullRequest = thread.pullRequestLinks.first?.url
    let link = model?.environmentId.map { ThreadOrganise.link(environmentId: $0, threadId: thread.threadId) } ?? thread.threadId
    let copy = { (text: String) in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
    var items = [
      find,
      action(
        "copy-thread-reference", pullRequest == nil ? "Copy thread" : "Copy PR link", .link, ["copy", "pull request", "pr link", "thread id", "reference"],
        detail: pullRequest ?? thread.title, shortcut: "thread.copyReference") { copy(pullRequest ?? link) },
    ]
    if pullRequest != nil {
      items.append(action("copy-thread-link", "Copy thread", .link, ["copy", "thread link", "share", "url"], detail: thread.title) { copy(link) })
    }
    items += [
      action(
        "open-thread-subagents", "Show subagents", .bot, ["subagents", "agents", "lineage", "delegated", "children", "panel"],
        disabled: !thread.details.hasSubagents && thread.overview.rows.isEmpty, command(SideCommand.subagents)),
      action(
        "restart-agent-session", "Restart agent session", .rotateCcw,
        ["restart", "reset", "reload", "agent", "session", "skills", "plugins", "mcp"]
      ) {
        Task {
          await thread.disconnectSessions()
          WebToasts.show(
            .success, "Agent session will restart", description: "Your next message restarts the agent. This conversation is kept.")
        }
      },
    ]
    return items + threadActions + [
      action(
        "open-file-picker", "Go to file", .fileSearch, ["go to file", "open file", "file picker", "find file", "quick open"],
        shortcut: "filePicker.toggle", command("filePicker.toggle")),
      action(
        "search-project-contents", "Search project contents", .textSearch,
        ["search project", "find in files", "grep", "content search", "text search"], shortcut: "projectSearch.toggle",
        command("projectSearch.toggle")),
    ]
  }

  /// Actions the web keeps elsewhere, such as in the composer or a menu.
  private var nativeItems: [PaletteItem] {
    var items: [PaletteItem] = []
    if let model, let thread = model.thread {
      items.append(action("toggle-files", "Toggle files panel", .folderTree, ["files", "file tree", "explorer", "right panel"], command("files.toggle")))
      if thread.composer.forkRunId != nil {
        items.append(
          action("fork-last-response", "Fork from the last response", .gitFork, ["fork", "branch", "copy", "duplicate"]) {
            Task { await thread.forkLastResponse() }
          })
      }
      if thread.composer.hasMessages, model.capabilities["freshContext"]?.bool == true {
        items.append(
          action("fresh-session", "Start a fresh session in this thread", .rotateCcw, ["clear", "fresh", "reset", "context", "session"]) {
            thread.freshSession = true
          })
      }
      if thread.canSideChat {
        items.append(
          action("new-side-chat", "New side chat", .messagesSquare, ["side chat", "side question", "btw", "ask", "fork"], command(SideCommand.sideChat)))
      }
      if model.servesIssues {
        items.append(
          action("link-issue", "Link or unlink an issue", .link2, ["issue", "link", "unlink", "attach", "tracker", "ticket"], post(.linkIssue)))
      }
    }
    if model?.storesPastedKeys == true, model?.thread != nil || model?.draftProjectId != nil {
      items.append(
        action(
          "add-secret", "Add a secret to the message", .keyRound, ["secret", "api key", "password", "token"], command("composer.addSecret")))
    }
    if model?.thread != nil || model?.draftProjectId != nil {
      items.append(
        action("toggle-plan", "Toggle plan mode", .listTodo, ["plan", "build", "interaction mode"], command("composer.togglePlan")))
    }
    if state.environments.contains(where: \.runsWorkflows) {
      items.append(
        action("workflows", "Open workflows", .workflow, ["workflows", "workflow", "runs", "automation", "definitions", "schedule"], post(.showWorkflows)))
    }
    items.append(
      action(
        "scheduled-tasks", "Open scheduled tasks", .calendarClock,
        ["scheduled tasks", "schedule", "cron", "automation", "webhook", "once"]
      ) { settings(.scheduledTasks) })
    return items
  }
}
