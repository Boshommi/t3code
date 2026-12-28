import AppKit
import SwiftUI
import T3Core

extension AppModel {
  /// Settings that change which threads the sidebar lists, or how.
  static let sidebarSettings = ["threadGroupsEnabled", "hideTaggedThreads", "hiddenThreadTags"]

  private func supports(_ capability: String) -> Bool {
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

  enum Sheet: Identifiable {
    case addToGroup([ThreadRow])
    case editGroup(ThreadGroup)
    case move(ThreadRow, first: String?)
    case snooze([ThreadRow], title: String)

    var id: String {
      switch self {
      case .addToGroup(let rows): "add-\(rows.first?.id ?? "")"
      case .editGroup(let group): "edit-\(group.id)"
      case .move(let row, _): "move-\(row.id)"
      case .snooze(let rows, _): "snooze-\(rows.first?.id ?? "")"
      }
    }
  }

  struct Confirmation {
    let title: String
    let message: String
    let verb: String
    var destructive = false
    let run: () -> Void
  }

  var sheet: Sheet?
  var confirmation: Confirmation?
  var renaming: ThreadRow?
  var title = ""

  func rename(_ row: ThreadRow) {
    title = row.title
    renaming = row
  }

  /// Runs an action, asking first where Settings → General says to.
  func run(_ action: ThreadAction, _ rows: [ThreadRow], state: AppState) {
    let perform = {
      Task { for row in rows { await state.environment(row.environment)?.perform(action, threadId: row.threadId) } }
    }
    let name = rows.count == 1 ? "“\(rows[0].title)”" : "\(rows.count) threads"
    switch action {
    case .archive where ClientSettings.confirmThreadArchive:
      confirmation = Confirmation(title: "Archive \(name)?", message: "", verb: "Archive") { _ = perform() }
    case .unpin where ClientSettings.confirmThreadUnpin:
      confirmation = Confirmation(title: "Unpin \(name)?", message: "", verb: "Unpin") { _ = perform() }
    case .delete where ClientSettings.confirmThreadDelete:
      confirmation = Confirmation(
        title: "Delete \(name)?", message: "The thread and its history are removed. This cannot be undone.", verb: "Delete",
        destructive: true
      ) { _ = perform() }
    default: _ = perform()
    }
  }

  func ungroup(_ group: ThreadGroup, state: AppState) {
    confirmation = Confirmation(
      title: "Ungroup “\(group.name)”?", message: "Threads stay in their current lists.", verb: "Ungroup"
    ) {
      Task { await state.setGroup(nil, for: state.members(of: group.id)) }
    }
  }

  func turnIntoProject(_ row: ThreadRow, state: AppState) {
    confirmation = Confirmation(
      title: "Turn “\(row.title)” into a project?", message: "Its folder becomes a new project, and the thread moves there.",
      verb: "Turn into Project"
    ) {
      Task {
        await state.environment(row.environment)?
          .organise("projects.createFromThread", ThreadOrganise.createProject(fromThread: row.threadId))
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
    case "move": organiser.sheet = .move(row, first: nil)
    case "snooze": organiser.sheet = .snooze([row], title: row.title)
    case "recent": RecentThreadSwitcher.shared.preview(state)
    default: break
    }
  }

  @MainActor private static var opened = false

  func body(content: Content) -> some View {
    let confirmation = organiser.confirmation
    content
      .task(id: state.selectionTag) { openForDebugging() }
      .sheet(item: $organiser.sheet) { sheet in
        let close = { organiser.sheet = nil }
        switch sheet {
        case .addToGroup(let rows): ThreadGroupPicker(state: state, rows: rows, close: close)
        case .editGroup(let group): ThreadGroupEditor(state: state, group: group, close: close)
        case .move(let row, let first): MoveThreadSheet(state: state, row: row, first: first, close: close)
        case .snooze(let rows, let title):
          CustomSnoozeSheet(
            title: title,
            snooze: { until in
              close()
              organiser.run(.snooze(until: until), rows, state: state)
            },
            cancel: close)
        }
      }
      .alert("Rename thread", isPresented: Binding(get: { organiser.renaming != nil }, set: { if !$0 { organiser.renaming = nil } })) {
        TextField("Title", text: $organiser.title)
        Button("Rename") {
          let title = organiser.title.trimmingCharacters(in: .whitespacesAndNewlines)
          if let row = organiser.renaming, !title.isEmpty { organiser.run(.rename(title), [row], state: state) }
          organiser.renaming = nil
        }
        Button("Cancel", role: .cancel) { organiser.renaming = nil }
      }
      .confirmationDialog(
        confirmation?.title ?? "",
        isPresented: Binding(get: { organiser.confirmation != nil }, set: { if !$0 { organiser.confirmation = nil } })
      ) {
        Button(confirmation?.verb ?? "Continue", role: confirmation?.destructive == true ? .destructive : nil) {
          confirmation?.run()
          organiser.confirmation = nil
        }
      } message: {
        if let message = confirmation?.message, !message.isEmpty { Text(message) }
      }
  }
}
