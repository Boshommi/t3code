import AppKit
import SwiftUI
import T3Core

extension AppModel {
  /// Settings that change which threads the sidebar lists, or how.
  static let sidebarSettings = ["threadGroupsEnabled", "hideTaggedThreads", "hiddenThreadTags"]

  func supports(_ capability: String) -> Bool {
    config["environment"]?["capabilities"]?[capability]?.bool == true
  }

  var environmentId: String? { config["environment"]?["environmentId"]?.string }
  var hasThreadGroups: Bool { supports("threadGroups") && serverSettings["threadGroupsEnabled"]?.bool == true }
  var canMoveThreads: Bool { supports("threadWorkspaceMoves") }
  var canOrganiseProjects: Bool { supports("projectOrganization") }
  var canOptOutOfAutoSettle: Bool { supports("threadAutoSettleOptOut") }
  var hiddenTags: [String] { serverSettings["hiddenThreadTags"]?.array?.compactMap(\.string) ?? [] }
  var hidesTaggedThreads: Bool { serverSettings["hideTaggedThreads"]?.bool == true && !hiddenTags.isEmpty }

  func shell(_ threadId: String) -> JSON? { snapshot?["threads"]?.array?.first { $0.id == threadId } }

  func isScratch(_ project: JSON?) -> Bool {
    ThreadOrganise.isScratch(project, scratchRoot: config["scratchWorkspaceRoot"]?.string)
  }

  /// Without the threads the tag filter hides, so none is named in a notification.
  func untagged(_ snapshot: JSON) -> [JSON] {
    let threads = snapshot["threads"]?.array ?? []
    guard hidesTaggedThreads else { return threads }
    var options = SidebarOptions()
    options.hiddenTags = [key: hiddenTags]
    let hidden = ThreadVisibility.hidden([(key, snapshot)], options: options)
    return threads.filter { !hidden.contains(ThreadVisibility.key(key, $0.id ?? "")) }
  }

  /// The menu's "Turn into project": a task in its own folder under the No project folder.
  func canTurnIntoProject(_ thread: ThreadRow) -> Bool {
    supports("threadProjectFromScratch") && thread.worktreePath != nil && thread.projectId.map { isScratch(project($0)) } == true
  }

  /// One RPC whose failure shows like any thread action's.
  @discardableResult func organise(_ method: String, _ payload: JSON) async -> JSON? {
    guard let connection = viewConnection else { return nil }
    do {
      let result = try await connection.call(method, payload: payload)
      actionError = nil
      return result
    } catch {
      actionError = "\(error)"
      return nil
    }
  }

  /// `projects.ensureScratch`, then a draft there.
  func startDraftWithoutProject() async {
    if let id = await organise("projects.ensureScratch", [:])?["projectId"]?.string { startDraft(projectId: id) }
  }
}

extension AppState {
  var sidebarOptions: SidebarOptions {
    var options = SidebarOptions()
    options.groupedEnvironments = Set(environments.filter(\.hasThreadGroups).map(\.key))
    for model in environments {
      if model.hidesTaggedThreads { options.hiddenTags[model.key] = model.hiddenTags }
      options.environmentIds[model.key] = model.environmentId
    }
    return options
  }

  /// Names the project that holds threads without one, as the web does.
  func organised(_ section: ProjectSection) -> ProjectSection {
    guard let model = environment(section.representative.environment),
      model.isScratch(model.project(section.representative.projectId))
    else { return section }
    var section = section
    section.isScratch = true
    section.title = "No project"
    return section
  }

  func row(_ tag: String?) -> ThreadRow? {
    guard let tag else { return nil }
    for section in sidebar { if let row = section.everyThread.first(where: { $0.id == tag }) { return row } }
    return nil
  }

  private var groupedShells: [(model: AppModel, thread: JSON)] {
    environments.filter(\.hasThreadGroups).flatMap { model in
      (model.snapshot?["threads"]?.array ?? []).map { (model, $0) }
    }
  }

  var joinableGroups: [ThreadGroup] { ThreadGroups.joinable(groupedShells.map(\.thread)) }

  /// Every unarchived member, including those a filter hides (`threadGroupEditTargets`).
  func members(of groupId: String) -> [ThreadRow] {
    groupedShells.filter { $0.thread["group"]?["id"]?.string == groupId && ($0.thread["archivedAt"] ?? .null).isNull }
      .map { ThreadRow($0.thread, environment: $0.model.key, group: ThreadGroup($0.thread["group"])) }
  }

  func setGroup(_ group: ThreadGroup?, for rows: [ThreadRow]) async {
    for row in rows where row.group != group {
      guard let model = environment(row.environment) else { continue }
      await model.perform(.setGroup(group, expected: row.group), threadId: row.threadId)
      // The next success would clear the message.
      if model.actionError != nil { return }
    }
  }

  func editGroup(_ original: ThreadGroup, to next: ThreadGroup) async {
    for model in environments where model.hasThreadGroups {
      for edit in ThreadGroups.edits(original, to: next, threads: model.snapshot?["threads"]?.array ?? []) {
        await model.perform(.setGroup(edit.to, expected: edit.from), threadId: edit.threadId)
        if model.actionError != nil { return }
      }
    }
  }

  func setProject(_ section: ProjectSection, _ fields: (String) -> [String: JSON]) async {
    // Clients write every member together, so the project does not look half pinned.
    for member in section.members {
      guard let model = environment(member.environment), model.canOrganiseProjects,
        await model.mutateProject(fields(member.projectId))
      else { continue }
    }
  }
}

/// The dialogs thread and group menus open, wherever the menu was: the list, a group
/// heading or the command palette.
@MainActor @Observable final class ThreadOrganiser {
  static let shared = ThreadOrganiser()

  /// The thread to offer other machines for, once it is open.
  var handingOff: String?

  enum Sheet: Identifiable {
    case addToGroup([ThreadRow])
    case editGroup(ThreadGroup)
    case ungroup(ThreadGroup)
    case snooze([ThreadRow])

    var width: CGFloat {
      switch self {
      case .editGroup: 544
      default: 448
      }
    }

    var id: String {
      switch self {
      case .addToGroup(let rows): "add-\(rows.first?.id ?? "")"
      case .editGroup(let group): "edit-\(group.id)"
      case .ungroup(let group): "ungroup-\(group.id)"
      case .snooze(let rows): "snooze-\(rows.first?.id ?? "")"
      }
    }
  }

  var sheet: Sheet?

  /// Edits the title in the sidebar's row, which shows even in a closed shelf meanwhile.
  func rename(_ row: ThreadRow) {
    let sidebar = SidebarModel.shared
    if sidebar.narrow { sidebar.sheet = true } else { sidebar.open = true }
    sidebar.query = ""
    sidebar.renaming = row.id
  }

  /// Runs an action, asking first where Settings → General says to. `group` names the group all `rows` belong to.
  func run(_ action: ThreadAction, _ rows: [ThreadRow], group: ThreadGroup? = nil, state: AppState) {
    Task {
      if let question = Self.question(action, rows, group: group) {
        let destructive = if case .delete = action { true } else { false }
        guard await WebConfirm.ask(question, variant: destructive ? .destructive : .default) else { return }
      }
      for row in rows { await state.environment(row.environment)?.perform(action, threadId: row.threadId) }
    }
  }

  private static func question(_ action: ThreadAction, _ rows: [ThreadRow], group: ThreadGroup?) -> String? {
    let many = "\(rows.count) threads"
    let one = rows.count == 1 ? "thread \"\(rows[0].title)\"" : nil
    switch action {
    case .archive where ClientSettings.confirmThreadArchive: return "Archive \(one ?? many)?"
    case .unpin where ClientSettings.confirmThreadUnpin:
      if let group { return "Unpin group \"\(group.name)\"?\nThis will move the group's threads out of your pinned section." }
      return "Unpin \(one ?? many)?\nThis will move \(one == nil ? "these threads" : "the thread") out of your pinned section."
    case .delete where ClientSettings.confirmThreadDelete:
      return "Delete \(one ?? many)?\nThis permanently clears conversation history for \(one == nil ? "these threads" : "this thread")."
    default: return nil
    }
  }

  func turnIntoProject(_ row: ThreadRow, state: AppState) {
    Task {
      guard let model = state.environment(row.environment) else { return }
      if await model.organise("projects.createFromThread", ThreadOrganise.createProject(fromThread: row.threadId)) != nil {
        WebToasts.show(.success, "Project created", description: row.title)
      } else {
        WebToasts.show(.error, "Could not turn thread into a project", description: model.actionError, stacked: true)
      }
    }
  }
}

struct ThreadOrganiserDialogs: ViewModifier {
  let state: AppState
  @Bindable private var organiser = ThreadOrganiser.shared

  init(state: AppState) { self.state = state }

  /// `T3_OPEN_ORGANISER=group|edit-group|move|snooze|recent` opens that dialog on the thread
  /// `T3_OPEN_THREAD` names; `T3_OPEN_PALETTE=<query>` opens ⌘K with a query. For screenshots.
  private func openForDebugging() {
    guard let row = state.row(state.selectionTag), !Self.opened else { return }
    if let query = Debug.environment["T3_OPEN_PALETTE"] {
      Self.opened = true
      CommandPalettePresenter.shared.present(.root, state: state)
      CommandPalettePresenter.shared.session.query = query
    }
    guard let name = Debug.environment["T3_OPEN_ORGANISER"] else { return }
    Self.opened = true
    switch name {
    case "group": organiser.sheet = .addToGroup([row])
    case "edit-group": organiser.sheet = (row.group ?? state.joinableGroups.first).map { .editGroup($0) }
    case "move": CommandPalettePresenter.shared.present(.moveThread(row), state: state)
    case "snooze": organiser.sheet = .snooze([row])
    case "recent": RecentThreadSwitcher.shared.preview(state)
    default: break
    }
  }

  @MainActor private static var opened = false

  func body(content: Content) -> some View {
    content
      .task(id: state.selectionTag) { openForDebugging() }
      .webDialog(item: $organiser.sheet, width: organiser.sheet?.width ?? 512) { sheet in
        switch sheet {
        case .addToGroup(let rows): AddToGroupDialog(state: state, rows: rows)
        case .editGroup(let group): EditGroupDialog(state: state, group: group)
        case .ungroup(let group): UngroupDialog(state: state, group: group)
        case .snooze(let rows): CustomSnoozeDialog { until in organiser.run(.snooze(until: until), rows, state: state) }
        }
      }
  }
}
