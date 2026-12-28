import AppKit
import SwiftUI
import T3Core

/// One action on a thread, for its context menu and the command palette.
struct ThreadMenuItem: Identifiable {
  let id: String
  var title: String
  let icon: Lucide?
  var terms: [String] = []
  /// The keybinding command that does the same to the open thread.
  var shortcut: String?
  /// Dimmed after the title.
  var detail: String?
  var dividerBefore = false
  /// The choice in force.
  var checked = false
  var disabled = false
  var destructive = false
  var children: [ThreadMenuItem] = []
  var run: () -> Void = {}
}

/// threadActionMenu.logic.ts `buildSidebarThreadMenuItems`: the actions that apply to a
/// thread now, in its groups. Each has its reverse where the action has one.
@MainActor struct ThreadActions {
  let state: AppState
  let row: ThreadRow

  private var model: AppModel? { state.environment(row.environment) }
  private var organiser: ThreadOrganiser { .shared }

  private func item(_ id: String, _ title: String, _ icon: Lucide?, _ action: ThreadAction) -> ThreadMenuItem {
    ThreadMenuItem(id: id, title: title, icon: icon) { organiser.run(action, [row], state: state) }
  }

  /// The row's context menu, in the web's order: related items sit behind one submenu.
  var groups: [[ThreadMenuItem]] {
    guard let model else { return [] }
    let shell = model.shell(row.threadId) ?? .null
    let organize = organise(shell, model)
    var groups = [
      status(shell, model), edit(shell, model) + Self.nested("organize", "Organize", .folder, organize),
      Self.nested("hand-off", "Hand off", .gitFork, handOff(shell, model)) + copies, end(shell),
    ].filter { !$0.isEmpty }
    // Shortcuts act on the open thread, so only its menu names them.
    guard state.selectionTag == row.id else { return groups }
    for group in groups.indices {
      for index in groups[group].indices {
        groups[group][index].detail = groups[group][index].shortcut.flatMap { Shortcuts.shared.label($0) }
      }
    }
    return groups
  }

  /// `buildThreadActionMenuItems`: the same actions as the thread header lists them, for the palette.
  /// It has no field to rename in, and rows of its own for the link and the project's settings.
  var palette: [ThreadMenuItem] {
    guard let model else { return [] }
    let shell = model.shell(row.threadId) ?? .null
    var items = Dictionary(
      (status(shell, model) + edit(shell, model) + organise(shell, model) + handOff(shell, model) + copies + end(shell)).map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    if row.unread { items["mark-read"] = item("mark-read", "Mark read", .mailOpen, .visit) }
    if model.canOptOutOfAutoSettle { items["auto-settle"] = autoSettle(shell, model) }
    let titles = [
      "pin": "Pin thread", "unpin": "Unpin thread", "settle": "Settle thread", "unsettle": "Un-settle thread", "wake": "Wake thread",
      "archive": "Archive thread", "delete": "Delete",
    ]
    let order = [
      "fork", "pin", "unpin", "settle", "unsettle", "snooze", "wake", "group", "ungroup", "regenerate-title", "mark-unread", "mark-read", "move",
      "continue-elsewhere", "turn-into-project", "auto-settle", "copy", "archive", "delete",
    ]
    return order.compactMap { id in
      guard var item = items[id] else { return nil }
      if let title = titles[id] { item.title = title }
      return item
    }
  }

  /// One item stands alone; several share a submenu.
  private static func nested(_ id: String, _ title: String, _ icon: Lucide?, _ items: [ThreadMenuItem]) -> [ThreadMenuItem] {
    items.count > 1 ? [ThreadMenuItem(id: id, title: title, icon: icon, children: items)] : items
  }

  private func status(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    let pinned = !(shell["pinnedAt"] ?? .null).isNull
    var items = [
      pinned ? item("unpin", "Unpin", .pinOff, .unpin) : item("pin", "Pin", .pin, .pin)
    ]
    items[0].shortcut = "thread.pin"
    if row.section == .snoozed {
      items.append(item("wake", "Wake", .clock, .unsnooze))
    } else {
      items.append(
        ThreadMenuItem(id: "snooze", title: "Snooze", icon: .clock, disabled: !Sidebar.canSnooze(shell, now: Date()), children: Self.snoozeItems(model) { until in
          organiser.run(.snooze(until: until), [row], state: state)
        } custom: {
          organiser.sheet = .snooze([row])
        }))
    }
    var settle =
      row.section == .settled
      ? item("unsettle", "Un-settle", .circleCheck, .unsettle)
      : item("settle", "Settle", .circleCheck, .settle)
    settle.shortcut = "thread.settle"
    items.append(settle)
    if !row.unread, Sidebar.canMarkUnread(shell) { items.append(item("mark-unread", "Mark unread", .mailOpen, .markUnread)) }
    return items
  }

  /// threadActionMenu.logic.ts "Auto-settle behavior": follow the server's days, or never.
  private func autoSettle(_ shell: JSON, _ model: AppModel) -> ThreadMenuItem {
    let never = !(shell["autoSettleDisabledAt"] ?? .null).isNull
    var on = item("auto-settle-on", "Follow settings", nil, .setAutoSettle(true))
    var off = item("auto-settle-off", "Never", nil, .setAutoSettle(false))
    (on.checked, off.checked) = (!never, never)
    on.disabled = !never
    off.disabled = never
    return ThreadMenuItem(id: "auto-settle", title: "Auto-settle behavior", icon: .timer, children: [on, off])
  }

  private func edit(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    var items = [ThreadMenuItem(id: "rename", title: "Rename…", icon: .pencil) { organiser.rename(row) }]
    var regenerate = item("regenerate-title", row.regeneratingTitle ? "Regenerating…" : "Regenerate title", .refreshCw, .regenerateTitle)
    regenerate.disabled = row.regeneratingTitle
    regenerate.shortcut = "thread.regenerateTitle"
    items.append(regenerate)
    return items
  }

  private func organise(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    var items: [ThreadMenuItem] = []
    if model.hasThreadGroups {
      items.append(
        ThreadMenuItem(
          id: "group", title: row.group == nil ? "Add to group…" : "Move to group…", icon: .listTree,
          terms: ["group", "organize"]
        ) { organiser.sheet = .addToGroup([row]) })
      if row.group != nil {
        items.append(
          ThreadMenuItem(id: "ungroup", title: "Remove from group", icon: .ungroup) {
            Task { await state.setGroup(nil, for: [row]) }
          })
      }
    }
    if model.canMoveThreads {
      items.append(
        ThreadMenuItem(
          id: "move", title: "Move to project…", icon: .folder, terms: ["move", "project"], disabled: Sidebar.isRunning(shell)
        ) { CommandPalettePresenter.shared.present(.moveThread(row), state: state) })
    }
    if model.canTurnIntoProject(row) {
      items.append(
        ThreadMenuItem(id: "turn-into-project", title: "Turn into project", icon: .folderPlus, disabled: Sidebar.isRunning(shell)) {
          organiser.turnIntoProject(row, state: state)
        })
    }
    return items
  }

  private func handOff(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    var items: [ThreadMenuItem] = []
    let targets = model.forkTargets(row)
    if !targets.isEmpty {
      items.append(ThreadMenuItem(id: "fork", title: "Fork to", icon: .gitFork, children: targets.enumerated().map { index, target in
        ThreadMenuItem(id: "fork-\(index)", title: target.label, icon: .gitFork) {
          Task { await model.fork(threadId: row.threadId, to: target.selection) }
        }
      }))
    }
    if model.offersLinkedEnvironments, (shell["handoff"] ?? .null).isNull || shell["handoff"]?["state"]?.string == "failed" {
      items.append(
        ThreadMenuItem(
          id: "continue-elsewhere", title: "Continue on another machine…", icon: .monitorUp,
          disabled: Sidebar.isRunning(shell)
        ) {
          organiser.handingOff = row.threadId
          state.open(row)
        })
    }
    return items
  }

  private var copies: [ThreadMenuItem] {
    let copy = { (id: String, title: String, text: String) in
      ThreadMenuItem(id: id, title: title, icon: .copy) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
    }
    var items: [ThreadMenuItem] = []
    if let environmentId = model?.environmentId {
      var link = copy("copy-link", "Copy link", ThreadOrganise.link(environmentId: environmentId, threadId: row.threadId))
      link = ThreadMenuItem(id: link.id, title: link.title, icon: .link, terms: ["copy", "url", "share"], run: link.run)
      items.append(link)
    }
    var other = [copy("copy-id", "Thread ID", row.threadId)]
    if let branch = row.branch { other.append(copy("copy-branch", "Branch", branch)) }
    if let path = row.worktreePath ?? row.projectId.flatMap({ model?.project($0)?["workspaceRoot"]?.string }) {
      other.append(copy("copy-path", "Path", path))
    }
    if other.count > 1 { other[1].dividerBefore = true }
    items.append(ThreadMenuItem(id: "copy", title: "Copy other", icon: .copy, children: other))
    return items
  }

  private func end(_ shell: JSON) -> [ThreadMenuItem] {
    var archive = item("archive", "Archive", .archive, .archive)
    archive.disabled = Sidebar.isRunning(shell)
    var delete = item("delete", ClientSettings.confirmThreadDelete ? "Delete…" : "Delete", .trash2, .delete)
    delete.destructive = true
    return [archive, delete]
  }

  /// The server's own snooze options, then "Custom…".
  static func snoozeItems(_ model: AppModel, snooze: @escaping (Date) -> Void, custom: @escaping () -> Void) -> [ThreadMenuItem] {
    SnoozePreset.all(model.serverSettings["snoozePresets"], now: Date(), time: ClientSettings.formatTime).map { preset in
      ThreadMenuItem(
        id: "snooze-\(preset.id)", title: preset.label, icon: .clock, detail: preset.when.isEmpty ? nil : preset.when
      ) { snooze(preset.picked(at: Date())) }
    } + [ThreadMenuItem(id: "snooze-custom", title: "Custom…", icon: .calendar, dividerBefore: true, run: custom)]
  }
}

/// The menu over several picked threads (Sidebar.tsx's bulk actions).
@MainActor struct PickedThreadActions {
  let state: AppState
  let rows: [ThreadRow]

  var groups: [[ThreadMenuItem]] {
    let organiser = ThreadOrganiser.shared
    let count = rows.count
    let run = { (id: String, title: String, icon: Lucide?, action: ThreadAction, rows: [ThreadRow]) in
      ThreadMenuItem(id: id, title: title, icon: icon) {
        SidebarModel.shared.picked = []
        organiser.run(action, rows, state: state)
      }
    }
    let shell = { (row: ThreadRow) in state.environment(row.environment)?.shell(row.threadId) ?? .null }
    var status: [ThreadMenuItem] = []
    let pinned = rows.filter { $0.section == .pinned }
    if !pinned.isEmpty { status.append(run("unpin", "Unpin (\(pinned.count))", .pinOff, .unpin, pinned)) }
    let able = rows.filter { $0.section != .settled && $0.section != .snoozed && Sidebar.canSnooze(shell($0), now: Date()) }
    if let model = able.first.flatMap({ state.environment($0.environment) }) {
      status.append(ThreadMenuItem(id: "snooze", title: "Snooze (\(able.count))", icon: .clock, children: ThreadActions.snoozeItems(model) {
        SidebarModel.shared.picked = []
        organiser.run(.snooze(until: $0), able, state: state)
      } custom: {
        organiser.sheet = .snooze(able)
      }))
    }
    let open = rows.filter { $0.section != .settled }
    if !open.isEmpty { status.append(run("settle", "Settle (\(open.count))", .circleCheck, .settle, open)) }
    let read = rows.filter { !$0.unread && Sidebar.canMarkUnread(shell($0)) }
    if !read.isEmpty { status.append(run("mark-unread", "Mark unread (\(read.count))", .mailOpen, .markUnread, read)) }
    var edit = [run("regenerate-title", "Regenerate title (\(count))", .refreshCw, .regenerateTitle, rows)]
    if rows.allSatisfy({ state.environment($0.environment)?.hasThreadGroups == true }) {
      edit.append(ThreadMenuItem(id: "group", title: "Add to group…", icon: .listTree) { organiser.sheet = .addToGroup(rows) })
      let grouped = rows.filter { $0.group != nil }
      if !grouped.isEmpty {
        edit.append(ThreadMenuItem(id: "ungroup", title: "Remove from group", icon: .ungroup) {
          Task { await state.setGroup(nil, for: grouped) }
        })
      }
    }
    var delete = run("delete", "Delete (\(count))", .trash2, .delete, rows)
    delete.destructive = true
    return [status, edit, [delete]].filter { !$0.isEmpty }
  }
}

extension WebMenuBuilder {
  /// `ThreadMenuItem` groups, with a line between them.
  static func buildExpression(_ groups: [[ThreadMenuItem]]) -> [WebMenuEntry] {
    groups.enumerated().flatMap { index, group in
      (index > 0 ? WebMenuDivider().entries : []) + group.flatMap(entry)
    }
  }

  private static func entry(_ item: ThreadMenuItem) -> [WebMenuEntry] {
    let divider = item.dividerBefore ? WebMenuDivider().entries : []
    if !item.children.isEmpty {
      return divider + WebMenuSub(item.title, disabled: item.disabled) { item.children.flatMap(entry) }.entries
    }
    return divider + WebMenuItem(
      item.title, detail: item.detail, role: item.destructive ? .destructive : nil, disabled: item.disabled
    ) { item.run() }.entries
  }
}
