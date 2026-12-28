import AppKit
import SwiftUI
import T3Core

/// Builds the palette's items from the app state (CommandPalette.tsx `OpenCommandPaletteDialog`).
/// Items for features the Swift app lacks are left out: "Copy prompt link",
/// "Link pull request", "Show linked pull requests", "Restart agent session",
/// "Forward ports", "New project",
/// "Open WSL folder", "Toggle theme editor" and the Settings search results.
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

  struct ProjectEntry {
    let section: ProjectSection
    let target: ProjectRef
    let preferred: Bool
  }

  /// sidebarProjectGrouping.ts `buildSidebarProjectPickerEntries`: the contextual project first.
  var projectEntries: [ProjectEntry] {
    let preferred = contextualProject
    let entries = state.sidebar.filter { !$0.isArchived }.compactMap { section -> ProjectEntry? in
      let isPreferred = preferred.map { ref in section.members.contains(ref) } ?? false
      let target =
        (isPreferred ? preferred : nil)
        ?? section.members.first { $0.environment == preferred?.environment }
        ?? (section.representative.projectId.isEmpty ? section.members.first : section.representative)
      return target.map { ProjectEntry(section: section, target: $0, preferred: isPreferred) }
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

  private func startThread(in entry: ProjectEntry) {
    let target = contextualProject.flatMap { entry.section.members.contains($0) ? $0 : nil } ?? entry.target
    state.environment(target.environment)?.startDraft(projectId: target.projectId)
  }

  /// The "New thread in..." page's rows, with ⌘1…⌘9 on the first nine.
  var newThreadItems: [PaletteItem] {
    projectEntries.enumerated().map { index, entry in
      let root = project(entry.target)?["workspaceRoot"]?.string ?? ""
      let place = location(entry.target.environment)
      let members = entry.section.members.flatMap { [project($0)?["title"]?.string ?? "", project($0)?["workspaceRoot"]?.string ?? ""] }
      return PaletteItem(
        id: "new-thread-in:\(entry.target.environment):\(entry.target.projectId)", title: entry.section.title,
        subtitle: .location(remote: place.remote, label: place.label, path: root),
        icon: .project(entry.section.title),
        searchTerms: [entry.section.title, project(entry.target)?["title"]?.string ?? "", root] + members + [place.label],
        shortcut: index < 9 ? "thread.jump.\(index + 1)" : nil,
        action: .run { perform { startThread(in: entry) } })
    }
  }

  var newThreadPage: PalettePage {
    PalettePage(id: "new-thread-in", icon: .squarePen, groups: [PaletteGroup(id: "projects", label: "Projects", items: newThreadItems)])
  }

  /// Every other project on the thread's machine, and "No project".
  func movePage(_ row: ThreadRow) -> PalettePage {
    let model = state.environment(row.environment)
    let shell = model?.shell(row.threadId) ?? .null
    let place = location(row.environment)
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
        id: "move:\(project.id ?? "")", title: title, subtitle: .location(remote: place.remote, label: place.label, path: root),
        icon: .project(title), searchTerms: [title, root], action: move(.project(project.id ?? ""), title))
    }
    if let model, !(row.projectId.map { model.isScratch(model.project($0)) } ?? false) {
      items.append(PaletteItem(id: "move:none", title: "No project", icon: .symbol(.messageSquareDashed), searchTerms: ["no project", "without project", "none"], action: move(.scratch, "No project")))
    }
    return PalettePage(
      id: "move-thread", icon: .folder, groups: items.isEmpty ? [] : [PaletteGroup(id: "projects", label: "Projects", items: items)],
      placeholder: "Move to project…", verb: "Move", note: "Files don't move", empty: "No matching projects.")
  }

  /// Search results for projects: open the latest thread, else start one.
  var projectSearchItems: [PaletteItem] {
    projectEntries.map { entry in
      let root = project(entry.target)?["workspaceRoot"]?.string ?? ""
      let place = location(entry.target.environment)
      let labels = entry.section.members.map { location($0.environment).label }
      let subtitle: PaletteItem.Subtitle =
        entry.section.members.count > 1
        ? .text(Array(NSOrderedSet(array: labels)).compactMap { $0 as? String }.joined(separator: " · "))
        : .location(remote: place.remote, label: place.label, path: root)
      let terms = entry.section.members.flatMap { member in
        [project(member)?["title"]?.string ?? "", project(member)?["workspaceRoot"]?.string ?? "", location(member.environment).label]
      }
      return PaletteItem(
        id: "project:\(entry.target.environment):\(entry.target.projectId)", title: entry.section.title, subtitle: subtitle,
        icon: .project(entry.section.title), searchTerms: [entry.section.title, project(entry.target)?["title"]?.string ?? "", root] + terms,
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
    return rows.map { threadItem($0, match: matches[$0.id], query: query, now: now, currentTag: currentTag) }
  }

  private func threadItem(
    _ row: ThreadRow, match: AppModel.SearchMatch?, query: String, now: Date, currentTag: String?
  ) -> PaletteItem {
    let projectTitle: String? = row.projectId.flatMap { state.environment(row.environment)?.project($0)?["title"]?.string }
    let content: AppModel.SearchMatch? = match.flatMap { $0.source == "user" || $0.source == "assistant" ? $0 : nil }
    var terms: [String] = [row.title]
    if let pr = row.pullRequest { terms += ["#\(pr.text)", pr.text] }
    terms += [projectTitle ?? "", row.branch ?? "", row.group?.name ?? "", row.threadId]
    let worktree = !(row.worktreePath ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    let subtitle = PaletteItem.Subtitle.thread(
      project: projectTitle, environment: location(row.environment).label, branch: row.branch, worktree: worktree,
      current: row.id == currentTag)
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
    return ThreadActions(state: state, row: row).all.flatMap { $0 }.map(threadAction)
  }

  private func threadAction(_ item: ThreadMenuItem) -> PaletteItem {
    let icon = item.icon ?? .circle
    let action: PaletteItem.Action
    if item.children.isEmpty {
      action = .run { perform(item.run) }
    } else {
      let children = item.children.map { child in
        var child = child
        child.disabled = child.disabled || item.disabled
        return threadAction(child)
      }
      action = .page(
        PalettePage(id: "thread-action:\(item.id)", icon: icon, groups: [PaletteGroup(id: item.id, label: item.title, items: children)]))
    }
    return PaletteItem(
      id: "thread-action:\(item.id)", title: item.title, icon: .symbol(icon), searchTerms: [item.title, "thread"] + item.terms,
      shortcut: item.shortcut, trailing: item.checked ? "Current" : item.shortcut == nil ? item.detail : nil, disabled: item.disabled, action: action)
  }

  var recentSearches: [PaletteItem] {
    RecentSearches.shared.queries.prefix(3).map { query in
      PaletteItem(id: "search:\(query)", title: query, icon: .symbol(.clock), searchTerms: [query], action: .search(query))
    }
  }

  // MARK: Actions

  var themePage: PalettePage {
    let store = ThemeStore.shared
    let items = store.all.map { palette in
      PaletteItem(
        id: "theme:\(palette.id)", title: palette.label,
        subtitle: palette.onlyAppearance.map { .text("For \($0) mode") }, icon: .theme(palette),
        searchTerms: [palette.label, "theme", "appearance"], trailing: store.selectedId == palette.id ? "Current" : nil,
        action: .run { perform { store.select(palette.id) } })
    }
    return PalettePage(id: "themes", icon: .palette, groups: [PaletteGroup(id: "themes", label: "Change theme", items: items)])
  }

  var appearancePage: PalettePage {
    let current = UserDefaults.standard.string(forKey: "appearance") ?? "system"
    let items = [("system", "System", Lucide.monitor), ("light", "Light", .sun), ("dark", "Dark", .moon)].map {
      mode, label, icon in
      PaletteItem(
        id: "appearance:\(mode)", title: label, icon: .symbol(icon), searchTerms: [label, "appearance", "mode"],
        trailing: current == mode ? "Current" : nil, action: .run { perform { ThemeStore.shared.setAppearance(mode) } })
    }
    return PalettePage(
      id: "appearance", icon: .monitor, groups: [PaletteGroup(id: "appearance", label: "Change appearance", items: items)])
  }

  private func settings(_ page: SettingsPage?) {
    NotificationCenter.default.post(name: .showSettings, object: page)
  }

  var actionItems: [PaletteItem] {
    var items: [PaletteItem] = []
    let entries = projectEntries
    if !entries.isEmpty {
      if let active = entries.first(where: \.preferred) {
        items.append(
          PaletteItem(
            id: "action:new-thread", title: "New thread in", emphasis: active.section.title, icon: .symbol(.squarePen),
            searchTerms: ["new thread", "chat", "create", "draft"], shortcut: "chat.newLocal",
            action: .run { perform { startThread(in: active) } }))
      }
      items.append(
        PaletteItem(
          id: "action:new-thread-in", title: "New thread in...", icon: .symbol(.squarePen),
          searchTerms: ["new thread", "project", "pick", "choose", "select"], action: .page(newThreadPage)))
    }
    if let model, model.phase == .live, model.config["scratchWorkspaceRoot"]?.string != nil {
      items.append(
        PaletteItem(
          id: "action:new-thread-no-project", title: "New thread without a project", icon: .symbol(.messageSquareDashed),
          searchTerms: ["new thread", "no project", "scratch", "chat"], shortcut: "chat.newWithoutProject",
          action: .run { perform { Task { await model.startDraftWithoutProject() } } }))
    }
    if let model, let thread = model.thread {
      items.append(
        PaletteItem(
          id: "find-current-thread", title: "Find in current thread", icon: .symbol(.textSearch),
          searchTerms: ["find", "search", "messages", "plans"], shortcut: "chat.find",
          action: .run { perform { Shortcuts.shared.run("chat.find") } }))
      items += [
        PaletteItem(
          id: "action:go-to-file", title: "Go to file", icon: .symbol(.fileSearch),
          searchTerms: ["go to file", "open file", "file picker", "find file", "quick open"], shortcut: "filePicker.toggle",
          action: .run { perform { Shortcuts.shared.run("filePicker.toggle") } }),
        PaletteItem(
          id: "action:search-project", title: "Search project contents", icon: .symbol(.textSearch),
          searchTerms: ["search project", "find in files", "grep", "content search", "text search"], shortcut: "projectSearch.toggle",
          action: .run { perform { Shortcuts.shared.run("projectSearch.toggle") } }),
        PaletteItem(
          id: "action:toggle-files", title: "Toggle files panel", icon: .symbol(.folderTree),
          searchTerms: ["files", "file tree", "explorer", "right panel"],
          action: .run { perform { Shortcuts.shared.run("files.toggle") } }),
      ]
      items.append(
        PaletteItem(
          id: "action:copy-thread-link", title: "Copy link to thread", icon: .symbol(.link),
          searchTerms: ["copy", "thread link", "share", "url"],
          action: .run { perform { Shortcuts.shared.run("thread.copyLink") } }))
        // threadReference.ts: the pull request's URL, else the thread ID.
      let pullRequest = thread.pullRequestLinks.first?.url
      let reference = pullRequest ?? thread.threadId
      items.append(
        PaletteItem(
          id: "action:copy-thread-reference", title: pullRequest == nil ? "Copy thread ID" : "Copy PR link",
          subtitle: .text(reference), icon: .symbol(.link),
          searchTerms: ["copy", "pull request", "pr link", "thread id", "reference"], shortcut: "thread.copyReference",
          action: .run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(reference, forType: .string)
          }))
      if thread.composer.forkRunId != nil {
        items.append(
          PaletteItem(
            id: "action:fork-last-response", title: "Fork from the last response", icon: .symbol(.gitFork),
            searchTerms: ["fork", "branch", "copy", "duplicate"], action: .run { perform { Task { await thread.forkLastResponse() } } }))
      }
      if thread.composer.hasMessages, model.capabilities["freshContext"]?.bool == true {
        items.append(
          PaletteItem(
            id: "action:fresh-session", title: "Start a fresh session in this thread", icon: .symbol(.rotateCcw),
            searchTerms: ["clear", "fresh", "reset", "context", "session"], action: .run { perform { thread.freshSession = true } }))
      }
    }
    if model?.storesPastedKeys == true, model?.thread != nil || model?.draftProjectId != nil {
      items.append(
        PaletteItem(
          id: "action:add-secret", title: "Add a secret to the message", icon: .symbol(.keyRound),
          searchTerms: ["secret", "api key", "password", "token"], action: .run { perform { Shortcuts.shared.run("composer.addSecret") } }))
    }
    if model?.thread != nil || model?.draftProjectId != nil {
      items.append(
        PaletteItem(
          id: "action:toggle-plan", title: "Toggle plan mode", icon: .symbol(.listTodo), searchTerms: ["plan", "build", "interaction mode"],
          action: .run { perform { Shortcuts.shared.run("composer.togglePlan") } }))
    }
    items += threadActions
    items += sideThreadItems
    items.append(
      PaletteItem(
        id: "action:add-project", title: "Add project", icon: .symbol(.folderPlus),
        searchTerms: ["add project", "folder", "directory", "browse", "clone", "remote", "repository", "repo", "git", "url", "environment"],
        action: .run { perform { NotificationCenter.default.post(name: .addProject, object: nil) } }))
    items.append(
      PaletteItem(
        id: "action:change-theme", title: "Change theme", icon: .symbol(.palette),
        searchTerms: ["change theme", "appearance", "colors", "palette"], shortcut: "theme.select", action: .page(themePage)))
    items.append(
      PaletteItem(
        id: "action:change-appearance", title: "Change appearance", icon: .symbol(.monitor),
        searchTerms: ["change appearance", "light", "dark", "system", "mode", "toggle"], shortcut: "appearance.cycle",
        action: .page(appearancePage)))
    if state.environments.contains(where: { $0.capabilities["pullRequests"]?.bool == true }) {
      items.append(
        PaletteItem(
          id: "action:pull-requests", title: "Open pull requests", icon: .symbol(.gitPullRequestArrow),
          searchTerms: ["pull requests", "prs", "pr", "github", "review", "merge", "branch"],
          action: .run { perform { NotificationCenter.default.post(name: .showPullRequests, object: nil) } }))
    }
    if state.environments.contains(where: \.servesIssues) {
      items.append(
        PaletteItem(
          id: "action:issues", title: "Open issues", icon: .symbol(.circleDot),
          searchTerms: ["issues", "issue", "bugs", "tracker", "github", "triage"],
          action: .run { perform { NotificationCenter.default.post(name: .showIssues, object: nil) } }))
    }
    if let model, model.servesIssues, let thread = model.thread {
      items.append(
        PaletteItem(
          id: "action:link-issue", title: "Link or unlink an issue", subtitle: .text(thread.title),
          icon: .symbol(.link2), searchTerms: ["issue", "link", "unlink", "attach", "tracker", "ticket"],
          action: .run { perform { NotificationCenter.default.post(name: .linkIssue, object: nil) } }))
    }
    items.append(
      PaletteItem(
        id: "action:scheduled-tasks", title: "Open scheduled tasks", icon: .symbol(.calendarClock),
        searchTerms: ["scheduled tasks", "schedule", "cron", "automation", "webhook", "once", "workflows", "runs"],
        action: .run { perform { settings(.scheduledTasks) } }))
    items.append(
      PaletteItem(
        id: "action:usage", title: "Open usage", icon: .symbol(.chartNoAxesColumn),
        searchTerms: ["usage", "use", "tokens", "cost", "spend", "limits", "stats", "analytics"], shortcut: "usage.open",
        action: .run { perform { settings(.usage) } }))
    items.append(
      PaletteItem(
        id: "action:settings", title: "Open settings", icon: .symbol(.settings),
        searchTerms: ["settings", "preferences", "configuration", "keybindings"], action: .run { perform { settings(nil) } }))
    if let group = entries.first(where: \.preferred) ?? entries.first {
      items.append(
        PaletteItem(
          id: "action:project-settings", title: "Project settings", subtitle: .text(group.section.title), icon: .symbol(.folder),
          searchTerms: [
            "project", "settings", "name", "icon", "scripts", "model", "workspace", "grouping", "checkout", "remove", "t3.json",
          ],
          action: .run { perform { settings(.projects) } }))
    }
    return items
  }
}
