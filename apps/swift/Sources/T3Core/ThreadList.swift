import Foundation

/// Port of threadList.ts `partitionThreadList`: listed threads on their shelves, in order.
public struct ThreadList: Equatable, Sendable {
  public var pinned: [SidebarThread] = []
  public var active: [SidebarThread] = []
  public var working: [SidebarThread] = []
  public var snoozed: [SidebarThread] = []
  public var settled: [SidebarThread] = []

  /// `inbox`: the Working shelf is on, and active threads sort by when they came back from work.
  init(_ threads: [SidebarThread], now: Date, inbox: Bool) {
    let nowMs = now.timeIntervalSince1970 * 1000
    for entry in threads {
      let thread = entry.json
      if Sidebar.effectiveSnoozed(thread, nowMs: nowMs) {
        snoozed.append(entry)
      } else if thread["settledOverride"]?.string == "settled" {
        settled.append(entry)
      } else if Sidebar.present(thread["pinnedAt"]) {
        pinned.append(entry)
      } else if inbox, Sidebar.groupId(entry) == nil, Sidebar.isWorking(thread) {
        working.append(entry)
      } else {
        active.append(entry)
      }
    }
    // `placePinnedGroups`: a pinned member keeps its whole group in Pinned.
    let pinnedGroups = Set(pinned.compactMap(Sidebar.groupId))
    let isPinnedGroup = { (entry: SidebarThread) in Sidebar.groupId(entry).map(pinnedGroups.contains) ?? false }
    pinned += active.filter(isPinnedGroup)
    active.removeAll(where: isPinnedGroup)
    pinned = Sidebar.adjacent(Sidebar.sortPinned(pinned))
    active = Sidebar.adjacent(Sidebar.sortActive(active, context: threads, inbox: inbox), groupsFirst: true)
    working = Sidebar.sortBySend(working)
    snoozed = Sidebar.adjacent(
      snoozed.enumerated().sorted {
        let (left, right) = (Sidebar.ms($0.element.json["snoozedUntil"]) ?? 0, Sidebar.ms($1.element.json["snoozedUntil"]) ?? 0)
        return left != right ? left < right : $0.offset < $1.offset
      }.map(\.element), groupsFirst: true)
    settled = Sidebar.adjacent(Sidebar.sortSettled(settled))
  }

  /// Every project's threads as one list; `projects` narrows it to those the user filtered to.
  public init(
    environments: [(key: String, snapshot: JSON)], projects: Set<ProjectRef>?, now: Date, workingShelf: Bool,
    options: SidebarOptions = SidebarOptions()
  ) {
    let unlisted = ThreadVisibility.hidden(environments, options: options)
      .union(ThreadVisibility.movedCopies(environments, options: options))
    self.init(
      environments.flatMap { environment in
        let grouped = options.groupedEnvironments?.contains(environment.key) ?? true
        return (environment.snapshot["threads"]?.array ?? []).compactMap { thread -> SidebarThread? in
          guard Sidebar.isVisible(thread), !unlisted.contains(ThreadVisibility.key(environment.key, thread.id ?? "")) else { return nil }
          if let projects, let id = thread["projectId"]?.string,
            !projects.contains(ProjectRef(environment: environment.key, projectId: id))
          { return nil }
          return SidebarThread(environment: environment.key, json: thread, grouped: grouped)
        }
      }, now: now, inbox: workingShelf)
  }
}
