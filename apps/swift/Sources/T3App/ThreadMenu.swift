import AppKit
import SwiftUI
import T3Core

/// One action on a thread, for its context menu and the command palette.
struct ThreadMenuItem: Identifiable {
  let id: String
  let title: String
  let icon: String
  var terms: [String] = []
  var shortcut: String?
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

  private func item(_ id: String, _ title: String, _ icon: String, _ action: ThreadAction) -> ThreadMenuItem {
    ThreadMenuItem(id: id, title: title, icon: icon) { organiser.run(action, [row], state: state) }
  }

  var groups: [[ThreadMenuItem]] {
    guard let model else { return [] }
    let shell = model.shell(row.threadId) ?? .null
    return [status(shell, model), edit(shell, model), handOff(model), copies, end(shell)].filter { !$0.isEmpty }
  }

  private func status(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    let pinned = !(shell["pinnedAt"] ?? .null).isNull
    var items = [
      pinned ? item("unpin", "Unpin Thread", "pin.slash", .unpin) : item("pin", "Pin Thread", "pin", .pin)
    ]
    items[0].shortcut = "thread.pin"
    if row.section == .snoozed {
      items.append(item("wake", "Wake Thread", "alarm", .unsnooze))
    } else if row.section != .settled, Sidebar.canSnooze(shell, now: Date()) {
      items.append(
        ThreadMenuItem(id: "snooze", title: "Snooze", icon: "moon.zzz", children: Self.snoozeItems(model) { until in
          organiser.run(.snooze(until: until), [row], state: state)
        } custom: {
          organiser.sheet = .snooze([row], title: row.title)
        }))
    }
    var settle =
      row.section == .settled
      ? item("unsettle", "Unsettle Thread", "arrow.uturn.backward", .unsettle)
      : item("settle", "Settle Thread", "checkmark.circle", .settle)
    settle.shortcut = "thread.settle"
    items.append(settle)
    if row.unread {
      items.append(item("mark-read", "Mark as Read", "envelope.open", .visit))
    } else if Sidebar.canMarkUnread(shell) {
      items.append(item("mark-unread", "Mark as Unread", "envelope.badge", .markUnread))
    }
    if model.canOptOutOfAutoSettle { items.append(autoSettle(shell, model)) }
    return items
  }

  /// threadActionMenu.logic.ts "Auto-settle behavior": follow the server's days, or never.
  private func autoSettle(_ shell: JSON, _ model: AppModel) -> ThreadMenuItem {
    let never = !(shell["autoSettleDisabledAt"] ?? .null).isNull
    // Absent on older servers, whose default was the same week; null turns it off.
    let setting = model.serverSettings["sidebarAutoSettleAfterDays"] ?? 7
    let follow = setting.int.map { "Follow Settings (after \($0) day\($0 == 1 ? "" : "s"))" } ?? "Follow Settings (never)"
    var on = item("auto-settle-on", follow, never ? "" : "checkmark", .setAutoSettle(true))
    var off = item("auto-settle-off", "Never", never ? "checkmark" : "", .setAutoSettle(false))
    on.disabled = !never
    off.disabled = never
    return ThreadMenuItem(id: "auto-settle", title: "Auto-Settle", icon: "timer", children: [on, off])
  }

  private func edit(_ shell: JSON, _ model: AppModel) -> [ThreadMenuItem] {
    var items = [ThreadMenuItem(id: "rename", title: "Rename Thread…", icon: "pencil") { organiser.rename(row) }]
    var regenerate = item("regenerate-title", row.regeneratingTitle ? "Regenerating Title…" : "Regenerate Title", "sparkles", .regenerateTitle)
    regenerate.disabled = row.regeneratingTitle
    regenerate.shortcut = "thread.regenerateTitle"
    items.append(regenerate)
    if model.hasThreadGroups {
      items.append(
        ThreadMenuItem(
          id: "group", title: row.group == nil ? "Add to Group…" : "Move to Group…", icon: "rectangle.stack.badge.plus",
          terms: ["group", "organize"]
        ) { organiser.sheet = .addToGroup([row]) })
      if row.group != nil {
        items.append(
          ThreadMenuItem(id: "ungroup", title: "Remove from Group", icon: "rectangle.stack.badge.minus") {
            Task { await state.setGroup(nil, for: [row]) }
          })
      }
    }
    if model.canMoveThreads {
      items.append(
        ThreadMenuItem(
          id: "move", title: "Move to Project…", icon: "folder", terms: ["move", "project"], disabled: Sidebar.isRunning(shell)
        ) { organiser.sheet = .move(row, first: nil) })
    }
    if model.canTurnIntoProject(row) {
      items.append(
        ThreadMenuItem(id: "turn-into-project", title: "Turn into Project…", icon: "folder.badge.plus", disabled: Sidebar.isRunning(shell)) {
          organiser.turnIntoProject(row, state: state)
        })
    }
    return items
  }

  private func handOff(_ model: AppModel) -> [ThreadMenuItem] {
    let targets = model.forkTargets(row)
    if targets.isEmpty { return [] }
    return [
      ThreadMenuItem(id: "fork", title: "Fork To", icon: "arrow.triangle.branch", children: targets.enumerated().map { index, target in
        ThreadMenuItem(id: "fork-\(index)", title: target.label, icon: "arrow.triangle.branch") {
          Task { await model.fork(threadId: row.threadId, to: target.selection) }
        }
      })
    ]
  }

  private var copies: [ThreadMenuItem] {
    let copy = { (id: String, title: String, text: String) in
      ThreadMenuItem(id: id, title: title, icon: "doc.on.doc") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
    }
    var items: [ThreadMenuItem] = []
    if let environmentId = model?.environmentId {
      var link = copy("copy-link", "Copy Thread Link", ThreadOrganise.link(environmentId: environmentId, threadId: row.threadId))
      link = ThreadMenuItem(id: link.id, title: link.title, icon: "link", terms: ["copy", "url", "share"], run: link.run)
      items.append(link)
    }
    var other: [ThreadMenuItem] = []
    if let path = row.worktreePath ?? row.projectId.flatMap({ model?.project($0)?["workspaceRoot"]?.string }) {
      other.append(copy("copy-path", "Path", path))
    }
    if let branch = row.branch { other.append(copy("copy-branch", "Branch", branch)) }
    other.append(copy("copy-id", "Thread ID", row.threadId))
    items.append(ThreadMenuItem(id: "copy", title: "Copy", icon: "doc.on.doc", children: other))
    return items
  }

  private func end(_ shell: JSON) -> [ThreadMenuItem] {
    var archive = item("archive", "Archive Thread", "archivebox", .archive)
    archive.disabled = Sidebar.isRunning(shell)
    var delete = item("delete", ClientSettings.confirmThreadDelete ? "Delete Thread…" : "Delete Thread", "trash", .delete)
    delete.destructive = true
    return [archive, delete]
  }

  /// The server's own snooze options, then "Custom…".
  static func snoozeItems(_ model: AppModel, snooze: @escaping (Date) -> Void, custom: @escaping () -> Void) -> [ThreadMenuItem] {
    SnoozePreset.all(model.serverSettings["snoozePresets"], now: Date(), time: ClientSettings.formatTime).map { preset in
      ThreadMenuItem(
        id: "snooze-\(preset.id)", title: preset.when.isEmpty ? preset.label : "\(preset.label) (\(preset.when))", icon: "moon.zzz"
      ) { snooze(preset.picked(at: Date())) }
    } + [ThreadMenuItem(id: "snooze-custom", title: "Custom…", icon: "calendar", run: custom)]
  }
}

/// A native menu of `ThreadMenuItem`s; built when the menu opens.
struct ThreadMenu: View {
  let items: () -> [[ThreadMenuItem]]

  var body: some View {
    let groups = items()
    ForEach(groups.indices, id: \.self) { index in
      if index > 0 { Divider() }
      ForEach(groups[index]) { ThreadMenuRow(item: $0) }
    }
  }
}

private struct ThreadMenuRow: View {
  let item: ThreadMenuItem

  var body: some View {
    if item.children.isEmpty {
      Button(role: item.destructive ? .destructive : nil, action: item.run) {
        if item.icon == "checkmark" { Label(item.title, systemImage: "checkmark") } else { Text(item.title) }
      }
      .disabled(item.disabled && item.icon != "checkmark")
    } else {
      Menu(item.title) { ForEach(item.children) { ThreadMenuRow(item: $0) } }
    }
  }
}
