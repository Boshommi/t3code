import SwiftUI
import T3Core

/// A thread row dragged over the list: where it would land and what that does to it (Sidebar.drag.ts).
@MainActor @Observable final class SidebarDrag {
  struct Spot {
    let item: SidebarItem
    let top: CGFloat
    let height: CGFloat
  }

  enum Target: Equatable {
    /// Between rows, before `before` or at the section's end, in `group` if any.
    case place(ThreadListSection, group: ThreadGroup?, before: String?)
    case join(ThreadGroup)
    case settle
  }

  struct Hint: Equatable {
    let y: CGFloat
    /// Set when the target is a whole row rather than the gap above `y`.
    var height: CGFloat = 0
    let verb: String?
    let icon: Lucide
  }

  private(set) var hint: Hint?
  @ObservationIgnored private(set) var target: Target?

  func clear() {
    target = nil
    if hint != nil { hint = nil }
  }

  func move(_ row: ThreadRow, y: CGFloat, spots: [Spot], state: AppState) {
    let next = resolve(row, y: y, spots: spots, state: state)
    target = next?.0
    if hint != next?.1 { hint = next?.1 }
  }

  private func resolve(_ row: ThreadRow, y: CGFloat, spots: [Spot], state: AppState) -> (Target, Hint)? {
    guard let index = spots.lastIndex(where: { $0.top <= y }) else { return nil }
    let spot = spots[index]
    let grouping = state.environment(row.environment)?.hasThreadGroups == true
    switch spot.item {
    case .draft, .draftDivider, .more: return nil
    case .shelf(.settled, _, _), .thread(_, .settled, _), .group(_, .settled, _, _):
      guard row.section != .settled else { return nil }
      return (.settle, Hint(y: spot.top, height: spot.height, verb: "Settle", icon: .circleCheck))
    case .shelf(_, _, _), .thread(_, .snoozed, _), .thread(_, .working, _), .group(_, .snoozed, _, _), .group(_, .working, _, _): return nil
    case .group(let group, let section, _, let collapsed):
      let inside = y > spot.top + spot.height / 3 && (collapsed || y < spot.top + spot.height)
      if inside {
        guard grouping, row.group?.id != group.id else { return nil }
        return (.join(group), Hint(y: spot.top, height: spot.height, verb: "Add to \(group.name)", icon: .folderPlus))
      }
      return place(row, section, group: nil, before: spots[safe: index].flatMap(Self.firstThread), y: spot.top)
    case .thread(let over, let section, let style):
      let after = y > spot.top + spot.height / 2
      var group: ThreadGroup?
      if case .member(let last, _) = style, !(after && last) { group = over.group }
      if group != nil, group?.id != row.group?.id, !grouping { return nil }
      let following = spots[(index + 1)...].lazy.map(\.item).first { if case .thread = $0 { true } else { false } }
      var before: String? = after ? nil : over.id
      if after, case .thread(let next, section, _)? = following { before = next.id }
      if before == row.id || over.id == row.id, group?.id == row.group?.id { return nil }
      return place(row, section, group: group, before: before, y: after ? spot.top + spot.height : spot.top)
    }
  }

  private static func firstThread(_ spot: Spot) -> String? {
    if case .group(_, _, let members, _) = spot.item { members.first?.id } else { nil }
  }

  private func place(_ row: ThreadRow, _ section: ThreadListSection, group: ThreadGroup?, before: String?, y: CGFloat) -> (Target, Hint) {
    let (verb, icon): (String?, Lucide) =
      switch (row.section, section) {
      case (.settled, _): ("Un-settle", .undo2)
      case (.snoozed, _): ("Wake", .alarmClockOff)
      case (.pinned, .active): ("Unpin", .pinOff)
      case (.active, .pinned), (.working, .pinned): ("Pin", .pin)
      default: (nil, .pin)
      }
    return (.place(section, group: group, before: before), Hint(y: y, verb: verb, icon: icon))
  }

  func drop(_ row: ThreadRow, state: AppState) {
    guard let target else { return }
    let organiser = ThreadOrganiser.shared
    switch target {
    case .settle: organiser.run(.settle, [row], state: state)
    case .join(let group): Task { await state.setGroup(group, for: [row]) }
    case .place(let section, let group, let before):
      let listed = section == .pinned ? state.list.pinned : state.list.active
      Task {
        guard let model = state.environment(row.environment) else { return }
        if row.section == .settled { await model.perform(.unsettle, threadId: row.threadId) }
        if row.section == .snoozed { await model.perform(.unsnooze, threadId: row.threadId) }
        let pinned = model.shell(row.threadId)?["pinnedAt"].map { !$0.isNull } == true
        if section == .pinned, !pinned, group == nil { await model.perform(.pin, threadId: row.threadId) }
        if section == .active, pinned { await model.perform(.unpin, threadId: row.threadId) }
        if group?.id != row.group?.id, model.hasThreadGroups { await state.setGroup(group, for: [row]) }
        guard section == .pinned || model.canReorderActive else { return }
        var ordered = listed.filter { $0.id != row.id }
        ordered.insert(row, at: before.flatMap { id in ordered.firstIndex { $0.id == id } } ?? ordered.count)
        await state.reorder(ordered, pinned: section == .pinned, moved: row)
      }
    }
  }
}

extension AppState {
  /// Sidebar.logic.ts `planPinnedReorder` over the whole section: keys are planned across every
  /// environment, and only the moved thread's own environment is written.
  func reorder(_ rows: [ThreadRow], pinned: Bool, moved: ThreadRow) async {
    guard let model = environment(moved.environment) else { return }
    let field = pinned ? "pinOrderKey" : "activeOrderKey"
    let threads = environments.flatMap { $0.snapshot?["threads"]?.array ?? [] }
    let ordered = rows.map(\.threadId)
    let listed = Set(ordered)
    let placed = pinned
      ? [:]
      : Sidebar.activeSortKeys(
        threads.filter { listed.contains($0.id ?? "") }, context: threads.filter(Sidebar.isVisible), inbox: ClientSettings.workingShelf,
        grouped: model.hasThreadGroups)
    let keys = threads.compactMap { thread -> (id: String, key: String?)? in
      guard let id = thread.id else { return nil }
      let key = placed[id] ?? thread[field]?.string
      return listed.contains(id) || key != nil ? (id, key) : nil
    }
    let plan = ThreadOrder.plan(
      orderedIds: ordered, keysById: keys, movedId: moved.threadId,
      writableIds: Set(rows.filter { $0.environment == moved.environment }.map(\.threadId)),
      topKey: pinned ? nil : Sidebar.orderKey(at: Date().timeIntervalSince1970 * 1000))
    for write in plan {
      await model.perform(pinned ? .reorderPinned(orderKey: write.orderKey) : .reorderActive(orderKey: write.orderKey), threadId: write.id)
    }
  }
}

struct SidebarDropDelegate: DropDelegate {
  let drag: SidebarDrag
  let state: AppState
  let spots: () -> [SidebarDrag.Spot]

  func validateDrop(info: DropInfo) -> Bool { ThreadDrag.row != nil }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    if let row = ThreadDrag.row { drag.move(row, y: info.location.y, spots: spots(), state: state) }
    return DropProposal(operation: drag.target == nil ? .cancel : .move)
  }

  func dropExited(info: DropInfo) { drag.clear() }

  func performDrop(info: DropInfo) -> Bool {
    defer { drag.clear() }
    guard let row = ThreadDrag.row, drag.target != nil else { return false }
    drag.drop(row, state: state)
    return true
  }
}

/// Where the row lands, with what else the drop does ("Pin", "Settle").
struct DropLine: View {
  let hint: SidebarDrag.Hint

  var body: some View {
    ZStack(alignment: .trailing) {
      if hint.height > 0 {
        RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primary.opacity(0.05))
          .strokeBorder(Theme.primary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          .frame(height: hint.height)
      } else {
        Capsule().fill(Theme.primary).frame(height: 2)
      }
      if let verb = hint.verb {
        HStack(spacing: Zoom.px(4)) {
          Icon(hint.icon, size: 12)
          Text(verb).lineLimit(1)
        }
        .font(.scaled(11, weight: .medium)).foregroundStyle(Theme.primary)
        .padding(.horizontal, Zoom.px(6)).frame(height: Zoom.px(20))
        .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
        .background(Theme.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: Zoom.px(4)))
        .overlay { RoundedRectangle(cornerRadius: Zoom.px(4)).strokeBorder(Theme.primary.opacity(0.4)) }
        .padding(.trailing, Zoom.px(4))
      }
    }
    .frame(height: max(hint.height, Zoom.px(20)))
    .padding(.horizontal, Zoom.px(8))
    .offset(y: hint.height > 0 ? hint.y : hint.y - Zoom.px(10))
    .allowsHitTesting(false)
  }
}
