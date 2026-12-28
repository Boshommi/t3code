import Foundation

/// Where sidebar rows go within their shelf: ports of the order keys in
/// packages/client-runtime/src/state/threadSort.ts, the Working shelf's return
/// order in threadInbox.ts, and thread groups in threadGroups.ts.
extension Sidebar {
  static func groupId(_ thread: SidebarThread) -> String? { thread.group?.id }

  static func byIdentity(_ left: SidebarThread, _ right: SidebarThread) -> ComparisonResult {
    let ids = compare(left.id, right.id)
    return ids == .orderedSame ? compare(left.environment, right.environment) : ids
  }

  /// `adjacentGroupMembers`: a group's rows list together at its highest member's place.
  static func adjacent(_ threads: [SidebarThread], groupsFirst: Bool = false) -> [SidebarThread] {
    var order: [String] = []
    var groups: [String: [SidebarThread]] = [:]
    for thread in threads {
      guard let id = groupId(thread) else { continue }
      if groups[id] == nil { order.append(id) }
      groups[id, default: []].append(thread)
    }
    if groups.isEmpty { return threads }
    if groupsFirst { return order.flatMap { groups[$0]! } + threads.filter { groupId($0) == nil } }
    return threads.flatMap { thread -> [SidebarThread] in
      guard let id = groupId(thread) else { return [thread] }
      return groups.removeValue(forKey: id) ?? []
    }
  }

  /// `activeOrderKeyAt`: the key of a row nobody arranged, newest first and ahead of arranged ones.
  public static func orderKey(at timestamp: Double) -> String {
    let limit = 141_167_095_653_375.0  // 26^10 - 1
    var value = UInt64(limit - min(max(timestamp, 0), limit))
    var digits: [UInt8] = []
    for _ in 0..<10 {
      digits.append(UInt8(97 + value % 26))
      value /= 26
    }
    return "0" + String(decoding: digits.reversed(), as: UTF8.self) + "n"
  }

  static func activeAnchor(_ thread: JSON) -> Double {
    max(ms(thread["createdAt"]) ?? 0, ms(thread["unsettledAt"]) ?? 0)
  }

  /// `activeSortKeys`: the key each listed active row sorts by. A move plans against these, so it
  /// only has to write the moved thread.
  public static func activeSortKeys(_ threads: [JSON], context: [JSON], inbox: Bool, grouped: Bool = true) -> [String: String] {
    let entry = { (json: JSON) in SidebarThread(environment: "", json: json, grouped: grouped) }
    return Dictionary(
      keyedActive(threads.map(entry), context: context.map(entry), inbox: inbox).map { ($0.0.id ?? "", $0.1) },
      uniquingKeysWith: { first, _ in first })
  }

  static func activeSortKey(_ thread: JSON) -> String {
    thread["activeOrderKey"]?.string ?? orderKey(at: activeAnchor(thread))
  }

  private static func returnTimes(_ thread: JSON) -> (requested: Double, completed: Double) {
    guard present(thread["latestRunId"]) else { return (0, 0) }
    return (ms(thread["latestRunRequestedAt"]) ?? 0, latestRunCompletedAt(thread).flatMap(parse) ?? 0)
  }

  /// `arrangedInboxKey`: the user's place for a row, until it returns from work again.
  private static func arrangedInboxKey(_ thread: JSON, returnedAt: Double) -> String? {
    guard let key = thread["activeOrderKey"]?.string, let orderedAt = ms(thread["activeOrderAt"]), returnedAt <= orderedAt
    else { return nil }
    return max(key, orderKey(at: orderedAt + 60_000))
  }

  /// `inboxThreadSortKey` without returns this client only observed.
  private static func inboxKey(_ thread: JSON) -> String {
    let run = returnTimes(thread)
    let returnedAt = max(activeAnchor(thread), run.requested, run.completed)
    return arrangedInboxKey(thread, returnedAt: returnedAt) ?? orderKey(at: returnedAt)
  }

  /// `inboxOriginAt`: a run after the group formed hides the earlier return, which then counts as
  /// the formation time.
  private static func inboxOrigin(_ thread: JSON, formedAt: Double) -> Double {
    let run = returnTimes(thread)
    return max(run.requested, run.completed) > formedAt ? formedAt : max(run.requested, run.completed)
  }

  /// `sortActiveThreadsByOrderKey`, or `sortInboxThreadsByReturn` while the Working shelf is on.
  /// `context` adds visible rows of other shelves, whose groups keep their place.
  static func sortActive(_ threads: [SidebarThread], context: [SidebarThread], inbox: Bool) -> [SidebarThread] {
    keyedActive(threads, context: context, inbox: inbox).sorted { left, right in
      if left.1 != right.1 { return left.1 < right.1 }
      return byIdentity(left.0, right.0) == .orderedAscending
    }.map(\.0)
  }

  private static func keyedActive(_ threads: [SidebarThread], context: [SidebarThread], inbox: Bool)
    -> [(SidebarThread, String)]
  {
    func placedAt(_ thread: JSON, _ formedAt: Double?) -> Double {
      max(activeAnchor(thread), inbox ? formedAt.map { inboxOrigin(thread, formedAt: $0) } ?? 0 : 0)
    }
    func arranged(_ thread: JSON, _ formedAt: Double?) -> String? {
      inbox
        ? arrangedInboxKey(thread, returnedAt: placedAt(thread, formedAt)) : thread["activeOrderKey"]?.string
    }
    let grouped = groupKeys(
      threads, context: context, own: arranged,
      first: { arranged($0, $1) ?? orderKey(at: placedAt($0, $1)) },
      ownAt: { ms($0["activeOrderAt"]) ?? -.infinity })
    return threads.map { thread in
      (thread, (grouped[rowKey(thread)] ?? nil) ?? (inbox ? inboxKey(thread.json) : activeSortKey(thread.json)))
    }
  }

  /// `sortPinnedThreadsByOrderKey`.
  static func sortPinned(_ threads: [SidebarThread]) -> [SidebarThread] {
    let own = { (thread: JSON, _: Double?) in thread["pinOrderKey"]?.string }
    let grouped = groupKeys(threads, context: threads, own: own, first: { own($0, $1) }, ownAt: { _ in -.infinity })
    let entries = threads.map { thread in
      (thread: thread, key: (grouped[rowKey(thread)] ?? nil) ?? own(thread.json, nil), at: ms(thread.json["createdAt"]) ?? 0)
    }
    let keyed = entries.filter { $0.key != nil }.sorted { left, right in
      if left.key != right.key { return left.key! < right.key! }
      return byIdentity(left.thread, right.thread) == .orderedAscending
    }
    let keyless = entries.filter { $0.key == nil }
    // Newest first, but a group's rows list oldest first at its oldest member's place.
    var groupTimes: [String: Double] = [:]
    for entry in keyless {
      if let id = groupId(entry.thread) { groupTimes[id] = min(groupTimes[id] ?? .infinity, entry.at) }
    }
    let sorted = keyless.sorted { left, right in
      let (leftGroup, rightGroup) = (groupId(left.thread), groupId(right.thread))
      let (a, b) = (leftGroup.flatMap { groupTimes[$0] } ?? left.at, rightGroup.flatMap { groupTimes[$0] } ?? right.at)
      if a != b { return a > b }
      let byGroup = compare(leftGroup, rightGroup)
      if byGroup != .orderedSame { return byGroup == .orderedAscending }
      if left.at != right.at { return left.at < right.at }
      return byIdentity(left.thread, right.thread) == .orderedAscending
    }
    return (keyed + sorted).map(\.thread)
  }

  private static func rowKey(_ thread: SidebarThread) -> ProjectRef {
    ProjectRef(environment: thread.environment, projectId: thread.id ?? "")
  }

  /// `groupMemberKeys`: keys that hold each group at its first member's place. A member without its
  /// own key lists below members created before it. Ungrouped rows have no entry.
  private static func groupKeys(
    _ threads: [SidebarThread], context: [SidebarThread], own: (JSON, Double?) -> String?,
    first: (JSON, Double) -> String?, ownAt: (JSON) -> Double
  ) -> [ProjectRef: String?] {
    let listed = Set(threads.filter { groupId($0) != nil }.map(rowKey))
    if listed.isEmpty { return [:] }
    var groups: [String: [SidebarThread]] = [:]
    var seen = Set<ProjectRef>()
    for thread in threads + context {
      if let id = groupId(thread), seen.insert(rowKey(thread)).inserted { groups[id, default: []].append(thread) }
    }
    var keys: [ProjectRef: String?] = [:]
    for unsorted in groups.values where unsorted.contains(where: { listed.contains(rowKey($0)) }) {
      let members = unsorted.map { (thread: $0, at: ms($0.json["createdAt"]) ?? 0) }.sorted { left, right in
        left.at != right.at ? left.at < right.at : byIdentity(left.thread, right.thread) == .orderedAscending
      }
      let formedAt = members.count > 1 ? members[1].at : .infinity
      let ownKeys = members.enumerated().map { own($1.thread.json, $0 == 0 ? formedAt : nil) }
      let arranged = zip(members, ownKeys).compactMap { member, key in
        key.map { (key: $0, at: ownAt(member.thread.json)) }
      }
      let firstPlace = ownKeys[0] ?? first(members[0].thread.json, formedAt)
      var floor = firstPlace
      if ownKeys[0] != nil { floor = arranged.map(\.key).min() }
      for (index, member) in members.enumerated() {
        var key = index == 0 ? firstPlace : ownKeys[index]
        if key == nil {
          let base = ([floor] + arranged.filter { $0.at < member.at }.map(\.key)).compactMap { $0 }.max()
          // "n" sorts just after `base`, with room on both sides for a later drop.
          key = base.map { $0 + "n" }
          floor = key
        }
        if listed.contains(rowKey(member.thread)) { keys[rowKey(member.thread)] = .some(key) }
      }
    }
    return keys
  }
}
