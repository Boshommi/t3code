import Foundation

/// Sidebar shelves, ported from apps/web/src/components/Sidebar.tsx
/// (`resolveSidebarThreadSection`, `sortSidebarV2ProjectGroups`) and
/// packages/client-runtime/src/state/{models,threadSettled,threadSort}.ts.
public struct ProjectShelves: Equatable, Sendable {
  /// The project id, or the group key when grouping.
  public let projectId: String
  public let title: String
  public var representative = ProjectRef(environment: "", projectId: "")
  public var members: [ProjectRef] = []
  public let pinned: [SidebarThread]
  /// Threads an agent is working on, when the working shelf is enabled.
  public var working: [SidebarThread] = []
  public let active: [SidebarThread]
  public let snoozed: [SidebarThread]
  public let settled: [SidebarThread]
  /// Any member is pinned; every member is archived (projectGrouping.ts `buildProjectGroups`).
  public var projectPinned = false
  public var projectArchived = false
}

/// A shell thread and the environment it lives on.
public struct SidebarThread: Equatable, Sendable {
  public let environment: String
  public let json: JSON
  /// Nil while the environment has Thread groups off.
  public let group: ThreadGroup?
  public var id: String? { json.id }

  public init(environment: String, json: JSON, grouped: Bool = true) {
    self.environment = environment
    self.json = json
    group = grouped ? ThreadGroup(json["group"]) : nil
  }
}

public enum Sidebar {
  /// One environment, one section per project (no grouping).
  public static func shelves(_ snapshot: JSON, now: Date, workingShelf: Bool = false) -> [ProjectShelves] {
    let groups = (snapshot["projects"]?.array ?? []).map { project in
      let ref = ProjectRef(environment: "", projectId: project.id ?? "")
      return ProjectGroup(
        key: project.id ?? "", label: project["title"]?.string ?? "", representative: ref,
        representativeProject: project, members: [ref])
    }
    return shelves(groups: groups, environments: [("", snapshot)], now: now, workingShelf: workingShelf)
  }

  /// Every environment's projects, grouped with `ProjectGrouping`.
  public static func shelves(
    environments: [(key: String, snapshot: JSON)], groupingMode: String, preferredEnvironment: String?, now: Date,
    workingShelf: Bool, sortOrder: String = "updated_at", options: SidebarOptions = SidebarOptions()
  ) -> [ProjectShelves] {
    let projects = environments.flatMap { environment in
      (environment.snapshot["projects"]?.array ?? []).map { (environment: environment.key, project: $0) }
    }
    let groups = ProjectGrouping.groups(projects, mode: groupingMode, preferredEnvironment: preferredEnvironment)
    return shelves(
      groups: groups, environments: environments, now: now, workingShelf: workingShelf, sortOrder: sortOrder, options: options)
  }

  /// `sortOrder` is ClientSettings `sidebarProjectSortOrder`: `updated_at`
  /// (latest user message), `created_at`, or `manual`, which keeps the
  /// projection's order because this client has no project drag order yet.
  static func shelves(
    groups: [ProjectGroup], environments: [(key: String, snapshot: JSON)], now: Date, workingShelf: Bool,
    sortOrder: String = "updated_at", options: SidebarOptions = SidebarOptions()
  ) -> [ProjectShelves] {
    let nowMs = now.timeIntervalSince1970 * 1000
    var groupOf: [ProjectRef: String] = [:]
    for group in groups {
      for member in group.members where groupOf[member] == nil { groupOf[member] = group.key }
    }
    var byGroup: [String: [SidebarThread]] = [:]
    let unlisted = ThreadVisibility.hidden(environments, options: options)
      .union(ThreadVisibility.movedCopies(environments, options: options))
    var projectOf: [ProjectRef: JSON] = [:]
    for environment in environments {
      for project in environment.snapshot["projects"]?.array ?? [] {
        projectOf[ProjectRef(environment: environment.key, projectId: project.id ?? "")] = project
      }
      let grouped = options.groupedEnvironments?.contains(environment.key) ?? true
      // threadList.ts `filterVisibleThreadListThreads`: subagents and side chats have no row.
      for thread in environment.snapshot["threads"]?.array ?? [] where isVisible(thread) {
        let ref = ProjectRef(environment: environment.key, projectId: thread["projectId"]?.string ?? "")
        guard let key = groupOf[ref], !unlisted.contains(ThreadVisibility.key(environment.key, thread.id ?? "")) else { continue }
        byGroup[key, default: []].append(SidebarThread(environment: environment.key, json: thread, grouped: grouped))
      }
    }
    let keyed = groups.map { group -> (ProjectGroup, Double) in
      let threads = byGroup[group.key] ?? []
      let project = group.representativeProject
      let byCreation = sortOrder == "created_at"
      let timestamp =
        threads.isEmpty
        ? (byCreation ? ms(project["createdAt"]) : ms(project["updatedAt"]) ?? ms(project["createdAt"])) ?? -.infinity
        : threads.map {
          byCreation
            ? ms($0.json["createdAt"]) ?? ms($0.json["updatedAt"]) ?? -.infinity
            : latestUserMessageTimestamp($0.json)
        }.max()!
      return (group, timestamp)
    }
    let sorted = sortOrder == "manual" ? keyed : keyed.sorted { left, right in
      if left.1 != right.1 { return left.1 > right.1 }
      let byTitle = compare(left.0.label, right.0.label)
      if byTitle != .orderedSame { return byTitle == .orderedAscending }
      return compare(left.0.key, right.0.key) == .orderedAscending
    }

    return sorted.map { group, _ in
      var pinned: [SidebarThread] = [], active: [SidebarThread] = [], working: [SidebarThread] = []
      var snoozed: [SidebarThread] = [], settled: [SidebarThread] = []
      for entry in byGroup[group.key] ?? [] {
        let thread = entry.json
        if effectiveSnoozed(thread, nowMs: nowMs) {
          snoozed.append(entry)
        } else if thread["settledOverride"]?.string == "settled" {
          settled.append(entry)
        } else if present(thread["pinnedAt"]) {
          pinned.append(entry)
        } else if workingShelf, groupId(entry) == nil, isWorking(thread) {
          working.append(entry)
        } else {
          active.append(entry)
        }
      }
      // `placePinnedGroups`: a pinned member keeps its whole group in Pinned.
      let pinnedGroups = Set(pinned.compactMap(groupId))
      let isPinnedGroup = { (entry: SidebarThread) in groupId(entry).map(pinnedGroups.contains) ?? false }
      pinned += active.filter(isPinnedGroup)
      active.removeAll(where: isPinnedGroup)
      var shelves = ProjectShelves(
        projectId: group.key,
        title: group.label,
        representative: group.representative,
        members: group.members,
        pinned: adjacent(sortPinned(pinned)),
        active: adjacent(
          sortActive(active, context: byGroup[group.key] ?? [], inbox: workingShelf), groupsFirst: true),
        snoozed: adjacent(
          snoozed.enumerated().sorted {
            let (left, right) = (ms($0.element.json["snoozedUntil"]) ?? 0, ms($1.element.json["snoozedUntil"]) ?? 0)
            return left != right ? left < right : $0.offset < $1.offset
          }.map(\.element), groupsFirst: true),
        settled: adjacent(sortSettled(settled)))
      shelves.working = sortBySend(working)
      let projects = group.members.compactMap { projectOf[$0] }
      shelves.projectPinned = projects.contains { present($0["pinnedAt"]) }
      shelves.projectArchived = !projects.isEmpty && projects.allSatisfy { present($0["archivedAt"]) }
      return shelves
    }
  }

  // MARK: - Snooze (threadSettled.ts)

  static func effectiveSnoozed(_ thread: JSON, nowMs: Double) -> Bool {
    guard let wake = ms(thread["snoozedUntil"]), wake > nowMs else { return false }
    return !raisedHandWhileSnoozed(thread)
  }

  static func raisedHandWhileSnoozed(_ thread: JSON) -> Bool {
    let request = thread["pendingRuntimeRequest"] ?? .null
    if !request.isNull, request["kind"]?.string != "user_input" { return true }
    if hasPendingUserInput(thread) {
      // Snoozing a question means "ask me later"; only a newer one wakes the thread.
      guard let snoozedAt = ms(thread["snoozedAt"]), let asked = pendingUserInputAt(thread), asked <= snoozedAt
      else { return true }
    }
    if hasGuestMessages(thread) { return true }
    guard let failedAt = failureEdge(thread) else { return false }
    guard let snoozedAt = ms(thread["snoozedAt"]) else { return true }
    guard let failed = failedAt, let failedMs = parse(failed) else { return false }
    return failedMs > snoozedAt
  }

  /// presentThreadShell `pendingUserInputAt`: the newest open question or wait on the user.
  static func pendingUserInputAt(_ thread: JSON) -> Double? {
    var times = tasks(thread).filter { $0["needsUserAction"]?.bool == true }.map { ms($0["needsUserActionAt"]) }
    if thread["pendingRuntimeRequest"]?["kind"]?.string == "user_input" {
      times.append(ms(thread["pendingRuntimeRequest"]?["createdAt"]))
    }
    return times.compactMap { $0 }.max()
  }

  static func tasks(_ thread: JSON) -> [JSON] { thread["pendingBackgroundTasks"]?.array ?? [] }

  static func hasGuestMessages(_ thread: JSON) -> Bool { (thread["pendingGuestMessageCount"]?.number ?? 0) > 0 }

  /// `nil` when the runtime has not failed; `.some(nil)` when it failed at an unknown time.
  static func failureEdge(_ thread: JSON) -> String?? {
    let status = runtimeStatus(thread)
    guard status == "error" || status == "failed" else { return nil }
    if latestRunStatus(thread) == "failed" { return .some(latestRunCompletedAt(thread)) }
    return .some(thread["updatedAt"]?.string)
  }

  /// `shellRuntime(thread)?.status` in models.ts.
  static func runtimeStatus(_ thread: JSON) -> String? {
    // Commands and monitors left running, such as a dev server, hold only when marked awaited.
    let parkAtIdle =
      tasks(thread).contains {
        $0["awaited"]?.bool == true || ["subagent", "background_task"].contains($0["kind"]?.string ?? "")
      }
      && thread["status"]?.string != "failed" && !hasUnseenPermissionDenial(thread)
    if !present(thread["latestRunId"]), !parkAtIdle, !present(thread["activityRunStatus"]) { return nil }
    if parkAtIdle { return "idle" }
    return thread["activityRunStatus"]?.string ?? thread["status"]?.string
  }

  public static func latestRunStatus(_ thread: JSON) -> String? {
    guard present(thread["latestRunId"]) else { return nil }
    let status = thread["status"]?.string
    return status == "idle" ? "completed" : status
  }

  static let terminal: Set<String> = ["completed", "interrupted", "failed", "cancelled", "rolled_back"]

  public static func latestRunCompletedAt(_ thread: JSON) -> String? {
    guard present(thread["latestRunId"]) else { return nil }
    guard let completed = thread["latestRunCompletedAt"] else {
      let status = thread["status"]?.string ?? ""
      return status == "idle" || terminal.contains(status) ? thread["updatedAt"]?.string : nil
    }
    return completed.string
  }

  public static func isVisible(_ thread: JSON) -> Bool {
    (thread["archivedAt"] ?? .null).isNull && isListed(thread)
  }

  /// `isListedThreadLineage`: subagents, side chats and workflow steps show under their parent instead.
  public static func isListed(_ thread: JSON) -> Bool {
    let lineage = thread["lineage"]
    return lineage?["relationshipToParent"]?.string != "subagent" && lineage?["sideChat"]?.bool != true
      && lineage?["workflowStep"]?.bool != true
  }

  /// A thread's side chats, oldest first; `nil` for threads that cannot start one: side chats,
  /// subagents and threads without a run.
  public static func sideChats(_ snapshot: JSON?, of threadId: String) -> [JSON]? {
    let threads = snapshot?["threads"]?.array ?? []
    guard let own = threads.first(where: { $0.id == threadId }), isListed(own), present(own["latestRunId"]) else { return nil }
    return threads.filter {
      $0["lineage"]?["sideChat"]?.bool == true && $0["lineage"]?["parentThreadId"]?.string == threadId
        && ($0["archivedAt"] ?? .null).isNull
    }.sorted { (ms($0["createdAt"]) ?? 0) < (ms($1["createdAt"]) ?? 0) }
  }

  /// Subagent threads under each parent, for the parent row's badge.
  public static func subagentCounts(_ snapshot: JSON) -> [String: Int] {
    var counts: [String: Int] = [:]
    for thread in snapshot["threads"]?.array ?? []
    where thread["lineage"]?["relationshipToParent"]?.string == "subagent" {
      if let parent = thread["lineage"]?["parentThreadId"]?.string { counts[parent, default: 0] += 1 }
    }
    return counts
  }

  // MARK: - Status (apps/web Sidebar.logic.ts)

  static let activeRunStatuses: Set<String> = ["preparing", "queued", "starting", "running", "waiting"]

  /// presentThreadShell `hasPendingApprovals`.
  public static func hasPendingApprovals(_ thread: JSON) -> Bool {
    let request = thread["pendingRuntimeRequest"] ?? .null
    guard !request.isNull else { return false }
    let kind = request["kind"]?.string
    return kind != "user_input" && kind != "auth_refresh"
  }

  /// presentThreadShell `hasPendingUserInput`: a question, or work only the user can finish.
  public static func hasPendingUserInput(_ thread: JSON) -> Bool {
    thread["pendingRuntimeRequest"]?["kind"]?.string == "user_input"
      || tasks(thread).contains { $0["needsUserAction"]?.bool == true }
  }

  /// threadInbox.ts `isThreadWorking`.
  public static func isWorking(_ thread: JSON) -> Bool {
    if hasGuestMessages(thread) || hasPendingApprovals(thread) || hasPendingUserInput(thread) { return false }
    let runtime = runtimeStatus(thread)
    if !(runtime.map(activeRunStatuses.contains) ?? false), runtime != "idle" { return false }
    let runSettled =
      present(thread["latestRunId"]) && !activeRunStatuses.contains(latestRunStatus(thread) ?? "")
      && thread["activeRunId"]?.string != thread["latestRunId"]?.string
    return !(thread["interactionMode"]?.string == "plan" && thread["hasActionableProposedPlan"]?.bool == true && runSettled)
  }

  static func newestFirst(_ threads: [SidebarThread], _ timestamp: (JSON) -> Double) -> [SidebarThread] {
    threads.map { ($0, timestamp($0.json)) }.sorted { left, right in
      if left.1 != right.1 { return left.1 > right.1 }
      return compare(left.0.id, right.0.id) == .orderedAscending
    }.map(\.0)
  }

  /// threadInbox.ts `sortWorkingThreadsBySend`.
  static func sortBySend(_ threads: [SidebarThread]) -> [SidebarThread] {
    newestFirst(threads) { thread in
      let sent: Double? =
        thread["latestUserAuthoredMessageAt"] == nil
        ? (present(thread["latestRunId"]) ? ms(thread["latestRunRequestedAt"]) : nil)
        : ms(thread["latestUserAuthoredMessageAt"])
      return max(ms(thread["createdAt"]) ?? 0, sent ?? 0)
    }
  }

  /// threadStatus.ts `resolveThreadListRowStatus` on `presentThreadShell(thread)`: approval, input,
  /// action, request, preparing, working, waiting, failed, limited or ready.
  public static func status(_ thread: JSON) -> String {
    let status = listStatus(thread)
    if status == "ready", hasUnseenPermissionDenial(thread) { return "action" }
    // A failure the user has already opened settles, like Done.
    if status == "failed", latestRunStatus(thread) == "failed", !hasUnseenRunFailure(thread) { return "ready" }
    return status
  }

  private static func listStatus(_ thread: JSON) -> String {
    if hasPendingApprovals(thread) { return "approval" }
    if hasPendingUserInput(thread) {
      return thread["pendingRuntimeRequest"]?["kind"]?.string == "user_input" ? "input" : "action"
    }
    if hasGuestMessages(thread) { return "request" }
    let runtime = runtimeStatus(thread)
    if runtime == "running", thread["blockedOnThreadWait"]?.bool == true { return "waiting" }
    if runtime == "preparing" { return "preparing" }
    if let runtime, ["queued", "starting", "running", "waiting"].contains(runtime) { return "working" }
    if runtime == "idle" { return "waiting" }
    if runtime == "failed" { return thread["lastErrorClass"]?.string == "usage_limit" ? "limited" : "failed" }
    return "ready"
  }

  /// The latest run ended on tool calls the provider blocked, and nobody opened the thread since.
  static func hasUnseenPermissionDenial(_ thread: JSON) -> Bool {
    guard thread["latestRunPermissionDenied"]?.bool == true else { return false }
    guard let visited = ms(thread["lastVisitedAt"]), let ended = latestRunCompletedAt(thread).flatMap(parse)
    else { return true }
    return visited < ended
  }

  static func hasUnseenRunFailure(_ thread: JSON) -> Bool {
    let failed = latestRunCompletedAt(thread) ?? thread["latestRunStartedAt"]?.string
      ?? thread["latestRunRequestedAt"]?.string
    guard let visited = ms(thread["lastVisitedAt"]), let failedMs = failed.flatMap(parse) else { return true }
    return failedMs > visited
  }

  /// `hasUnseenCompletion`: the latest run finished after the last visit.
  public static func isUnread(_ thread: JSON) -> Bool {
    // A scheduled check that said nothing has no result to mark Done, but the one before it may.
    let quiet = thread["latestRunQuiet"]?.bool == true
    let completed = quiet ? thread["lastResultAt"]?.string : latestRunCompletedAt(thread)
    guard let completedMs = completed.flatMap(parse) else { return false }
    if ["interrupted", "cancelled"].contains(latestRunStatus(thread) ?? "") { return false }
    guard let visited = thread["lastVisitedAt"]?.string, !visited.isEmpty else { return false }
    guard let visitedMs = parse(visited) else { return true }
    return completedMs > visitedMs
  }

  // MARK: - Sorting (threadSort.ts)

  static func latestUserMessageTimestamp(_ thread: JSON) -> Double {
    // Agents also post in the user role; only what the user wrote counts. Older servers omit the field.
    if let authored = thread["latestUserAuthoredMessageAt"] {
      return ms(authored) ?? ms(thread["createdAt"]) ?? ms(thread["updatedAt"]) ?? -.infinity
    }
    if let value = ms(thread["latestUserMessageAt"]) { return value }
    return ms(thread["updatedAt"]) ?? ms(thread["createdAt"]) ?? -.infinity
  }

  static func sortSettled(_ threads: [SidebarThread]) -> [SidebarThread] {
    func timestamp(_ thread: JSON) -> Double {
      if let settled = ms(thread["settledAt"]) { return settled }
      var latest: Double?
      let candidates: [String?] = [
        thread["latestUserMessageAt"]?.string,
        present(thread["latestRunId"]) ? thread["latestRunRequestedAt"]?.string : nil,
        present(thread["latestRunId"]) ? thread["latestRunStartedAt"]?.string : nil,
        latestRunCompletedAt(thread),
      ]
      for candidate in candidates {
        if let value = candidate.flatMap(parse), value > (latest ?? -.infinity) { latest = value }
      }
      return latest ?? ms(thread["updatedAt"]) ?? 0
    }
    return threads.map { ($0, timestamp($0.json)) }.sorted { left, right in
      if left.1 != right.1 { return left.1 > right.1 }
      return (left.0.id ?? "").utf16.lexicographicallyPrecedes((right.0.id ?? "").utf16)
    }.map(\.0)
  }

  // MARK: - Helpers

  static func present(_ value: JSON?) -> Bool { value != nil && value != .null }

  static func compare(_ left: String?, _ right: String?) -> ComparisonResult {
    ThreadProjection.localeCompare(left ?? "", right ?? "")
  }

  static func ms(_ value: JSON?) -> Double? { value?.string.flatMap(parse) }

  nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  nonisolated(unsafe) static let whole = ISO8601DateFormatter()

  /// The shell re-sends the same timestamps on every update, and the sidebar
  /// re-sorts on every update; formatter parsing was the sort's main cost.
  nonisolated(unsafe) static var parsed: [String: Double?] = [:]
  static let parsedLock = NSLock()

  public static func parse(_ text: String) -> Double? {
    if let hit = parsedLock.withLock({ parsed[text] }) { return hit }
    let value = (fractional.date(from: text) ?? whole.date(from: text))
      .map { $0.timeIntervalSince1970 * 1000 }
    parsedLock.withLock {
      if parsed.count > 50_000 { parsed.removeAll(keepingCapacity: true) }
      parsed[text] = value
    }
    return value
  }
}
