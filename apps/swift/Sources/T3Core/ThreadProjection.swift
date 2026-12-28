import Foundation

/// Port of packages/shared/src/orchestrationV2Timeline.ts.
enum Timeline {
  static func isSupersededInterrupt(item: JSON, attempts: [JSON], items: [JSON]) -> Bool {
    guard item["type"]?.string == "run_interrupt_result",
      let runId = item["runId"], !runId.isNull,
      let nodeId = item["nodeId"], !nodeId.isNull
    else { return false }
    let superseded = attempts.contains {
      $0["runId"] == runId && $0["rootNodeId"] == nodeId && $0["status"]?.string == "superseded"
    }
    if !superseded { return false }
    let hasRequest = items.contains {
      $0["type"]?.string == "run_interrupt_request" && $0["status"]?.string != "cancelled" && $0["runId"] == runId
    }
    return !hasRequest
  }

  /// A run that started received its queued input, even if recovery cancelled it later.
  static func isHeld(_ run: JSON) -> Bool {
    let status = run["status"]?.string
    return status == "queued" || (status == "cancelled" && (run["startedAt"] ?? .null).isNull)
  }

  static func isQueuedInput(_ item: JSON) -> Bool {
    item["type"]?.string == "user_message" && item["inputIntent"]?.string == "queued_turn"
  }

  static func isVisible(item: JSON, runs: [JSON], attempts: [JSON], items: [JSON]) -> Bool {
    let run = item["runId"]?.string.flatMap { id in runs.last { $0.id == id } }
    if run?["status"]?.string == "rolled_back" { return false }
    if let run, isQueuedInput(item), isHeld(run) { return false }
    return !isSupersededInterrupt(item: item, attempts: attempts, items: items)
  }

  static func makeVisibility(runs: [JSON], attempts: [JSON], items: [JSON]) -> (JSON) -> Bool {
    // Run id to whether it was rolled back; false for one still holding its queued input.
    var hidden: [String: Bool] = [:]
    for run in runs {
      guard let id = run.id else { continue }
      hidden[id] = run["status"]?.string == "rolled_back" ? true : isHeld(run) ? false : nil
    }
    var supersededRoots: [JSON: Set<JSON>] = [:]
    for attempt in attempts where attempt["status"]?.string == "superseded" {
      supersededRoots[attempt["runId"] ?? .null, default: []].insert(attempt["rootNodeId"] ?? .null)
    }
    if hidden.isEmpty, supersededRoots.isEmpty { return { _ in true } }
    var interruptRuns = Set<JSON>()
    for item in items where item["type"]?.string == "run_interrupt_request" && item["status"]?.string != "cancelled" {
      interruptRuns.insert(item["runId"] ?? .null)
    }
    return { item in
      let runId = item["runId"] ?? .null
      if let rolledBack = runId.string.flatMap({ hidden[$0] }), rolledBack || isQueuedInput(item) { return false }
      let nodeId = item["nodeId"] ?? .null
      return !(item["type"]?.string == "run_interrupt_result" && !runId.isNull && !nodeId.isNull
        && supersededRoots[runId]?.contains(nodeId) == true && !interruptRuns.contains(runId))
    }
  }
}

extension JSON: Hashable {
  public func hash(into hasher: inout Hasher) {
    switch self {
    case .null: hasher.combine(0)
    case .bool(let value): hasher.combine(value)
    case .number(let value): hasher.combine(value)
    case .string(let value): hasher.combine(value)
    case .array(let values): hasher.combine(values)
    case .object(let fields): hasher.combine(fields)
    }
  }
}

/// Port of packages/client-runtime/src/state/orchestrationV2Projection.ts.
public enum ThreadProjection {
  public struct Options: Sendable {
    public var partialTimeline = false
    public var latestLocalTurnOrdinal: Double?
    public init(partialTimeline: Bool = false, latestLocalTurnOrdinal: Double? = nil) {
      self.partialTimeline = partialTimeline
      self.latestLocalTurnOrdinal = latestLocalTurnOrdinal
    }
  }

  static let unfinishedRunStatuses: Set<String> = [
    "preparing", "queued", "starting", "running", "waiting",
  ]

  static func upsertEntity(_ items: [JSON], _ item: JSON) -> [JSON] {
    guard let index = items.firstIndex(where: { $0["id"] == item["id"] }) else {
      return items + [item]
    }
    var next = items
    next[index] = item
    return next
  }

  static func renumber(_ rows: [JSON]) -> [JSON] {
    rows.enumerated().map { position, row in
      row["position"]?.number == Double(position) ? row : row.setting("position", .number(Double(position)))
    }
  }

  static func removeVisibleItem(_ rows: [JSON], sourceItemId: JSON?) -> [JSON] {
    guard let index = rows.firstIndex(where: { $0["sourceItemId"] == sourceItemId }) else {
      return rows
    }
    var next = rows
    next.remove(at: index)
    return renumber(next)
  }

  static func array(_ projection: JSON, _ key: String) -> [JSON] { projection[key]?.array ?? [] }

  static func shouldShowLocal(_ projection: JSON, _ item: JSON) -> Bool {
    Timeline.isVisible(
      item: item, runs: array(projection, "runs"), attempts: array(projection, "attempts"),
      items: array(projection, "turnItems"))
  }

  /// `restoringRun`: a run that just left the queue, whose queued input joins the timeline.
  static func activeVisibleTurnItems(_ projection: JSON, restoringRun: String? = nil) -> [JSON] {
    let rows = array(projection, "visibleTurnItems")
    let items = array(projection, "turnItems")
    let isVisible = Timeline.makeVisibility(
      runs: array(projection, "runs"), attempts: array(projection, "attempts"), items: items)
    var visible = rows
    let kept = rows.filter { $0["visibility"]?.string != "local" || isVisible($0["item"] ?? .null) }
    if kept.count != rows.count { visible = renumber(kept) }
    if let restoringRun {
      for item in items
      where item["runId"]?.string == restoringRun && Timeline.isQueuedInput(item) && isVisible(item) {
        visible = upsertVisibleTurnItem(
          projection.setting("visibleTurnItems", .array(visible)), item, Options())
      }
    }
    return visible
  }

  static func ordinal(_ item: JSON?) -> Double { item?["ordinal"]?.number ?? 0 }

  static func oldestLocalTurnOrdinal(_ rows: [JSON]) -> Double? {
    var oldest: Double?
    for row in rows where row["visibility"]?.string == "local" {
      let value = ordinal(row["item"])
      if oldest == nil || value < oldest! { oldest = value }
    }
    return oldest
  }

  static func isBelowPartialWindow(_ projection: JSON, _ item: JSON, _ latest: Double?) -> Bool {
    if let latest, ordinal(item) <= latest { return true }
    if let oldest = oldestLocalTurnOrdinal(array(projection, "visibleTurnItems")) {
      return ordinal(item) < oldest
    }
    return false
  }

  static func shouldDropMissingPartialTurnItem(_ projection: JSON, _ item: JSON, _ latest: Double?)
    -> Bool
  {
    // Items of an unfinished run are new, not unloaded history: a queued run keeps
    // the ordinal it got when queued, which a later steer can overtake.
    let runId = item["runId"] ?? .null
    if !runId.isNull, array(projection, "runs").contains(where: {
      $0["id"] == runId && unfinishedRunStatuses.contains($0["status"]?.string ?? "")
    }) {
      return false
    }
    let rows = array(projection, "visibleTurnItems")
    if rows.contains(where: { $0["sourceItemId"] == item["id"] }) { return false }
    if runId.isNull { return isBelowPartialWindow(projection, item, latest) }
    if rows.contains(where: {
      $0["visibility"]?.string == "local" && $0["item"]?["runId"] == runId
        && ordinal($0["item"]) <= ordinal(item)
    }) {
      return false
    }
    return isBelowPartialWindow(projection, item, latest)
  }

  /// JS `String.prototype.localeCompare` under Node's default ICU locale.
  static func localeCompare(_ left: String, _ right: String) -> ComparisonResult {
    left.compare(right, locale: Locale(identifier: "en_US"))
  }

  static func upsertVisibleTurnItem(
    _ projection: JSON, _ item: JSON, _ options: Options
  ) -> [JSON] {
    let rows = array(projection, "visibleTurnItems")
    var index = rows.count - 1
    while index >= 0, rows[index]["sourceItemId"] != item["id"] { index -= 1 }
    let next: JSON = .object([
      "position": 0,
      "visibility": "local",
      "sourceThreadId": item["threadId"] ?? .null,
      "sourceItemId": item["id"] ?? .null,
      "item": item,
    ])
    if index >= 0 {
      let previous = rows[index]
      if previous["visibility"] == next["visibility"],
        previous["sourceThreadId"] == next["sourceThreadId"],
        previous["item"]?["ordinal"] == item["ordinal"]
      {
        var replaced = rows
        replaced[index] = next.setting("position", previous["position"])
        return replaced
      }
    }
    if index == -1, options.partialTimeline,
      shouldDropMissingPartialTurnItem(projection, item, options.latestLocalTurnOrdinal)
    {
      return rows
    }
    let itemOrdinal = ordinal(item)
    let itemId = item["id"]?.string ?? ""
    var insertion = rows.count
    for candidate in rows.indices where candidate != index {
      let row = rows[candidate]
      guard row["visibility"]?.string == "local" else { continue }
      let rowOrdinal = ordinal(row["item"])
      if rowOrdinal > itemOrdinal
        || (rowOrdinal == itemOrdinal
          && localeCompare(row["item"]?["id"]?.string ?? "", itemId) == .orderedDescending)
      {
        insertion = candidate
        break
      }
    }
    var updated: [JSON] = []
    updated.reserveCapacity(rows.count + 1)
    for source in rows.indices {
      if source == insertion { updated.append(next) }
      if source != index { updated.append(rows[source]) }
    }
    if insertion == rows.count { updated.append(next) }
    return renumber(updated)
  }

  static func pullRequestKey(_ link: JSON) -> String {
    let host = (link["authority"]?.string ?? link["host"]?.string ?? "")
      .trimmingCharacters(in: .whitespaces).lowercased()
    let repository = (link["repository"]?.string ?? "").trimmingCharacters(in: .whitespaces)
      .lowercased()
    return "\(host)/\(repository)#\(JSON.format(link["number"]?.number ?? 0))"
  }

  public static func restoreLocalVisibleTurnItems(_ projection: JSON) -> JSON {
    let threadId = projection["thread"]?["id"]
    let local = array(projection, "visibleTurnItems")
      .filter { $0["visibility"]?.string == "local" || $0["sourceThreadId"] == threadId }
      .compactMap { $0["item"] }
    if local.isEmpty { return projection }
    return projection.setting("turnItems", .array(local + array(projection, "turnItems")))
  }

  public static func apply(_ projection: JSON?, event: JSON, options: Options = Options()) -> JSON? {
    guard let projection, event["threadId"] == projection["thread"]?["id"] else {
      return projection
    }
    let payload = event["payload"] ?? .null
    let base =
      event["cleanup"]?.bool == true ? projection : projection.setting("updatedAt", event["occurredAt"])

    switch event["type"]?.string ?? "" {
    case "thread.pull-request-link-updated":
      let thread = projection["thread"] ?? .null
      let key = pullRequestKey(payload)
      // Links stored before a forge's keys were canonicalized can name one pull request twice.
      var replaced = false
      let links = (thread["pullRequests"]?.array ?? []).compactMap { link -> JSON? in
        guard pullRequestKey(link) == key else { return link }
        defer { replaced = true }
        return replaced ? nil : payload
      }
      return projection.setting("thread", thread.setting("pullRequests", .array(links)))
    case "thread.created", "thread.archived", "thread.unarchived", "thread.deleted",
      "thread.settled", "thread.unsettled", "thread.snoozed", "thread.unsnoozed",
      "thread.auto-settle-set", "thread.pinned", "thread.unpinned", "thread.pin-reordered",
      "thread.metadata-updated", "thread.guest-share-updated",
      "thread.runtime-mode-updated", "thread.interaction-mode-updated",
      "thread.model-selection-updated", "thread.provider-switched":
      return base.setting("thread", payload)
    case "thread.active-reordered", "thread.pull-request-synced", "thread.issue-synced":
      return projection.setting("thread", payload).setting("updatedAt", payload["updatedAt"])
    case "thread.visited", "thread.marked-unread", "thread.tags-updated", "thread.tool-overrides-updated":
      return projection.setting("thread", payload)
    case "thread.visit-recorded":
      var thread = projection["thread"] ?? .null
      for key in ["lastVisitedAt", "opens"] {
        if let value = payload[key] { thread = thread.setting(key, value) }
      }
      return projection.setting("thread", thread)
    case "run.created", "run.updated":
      let known = array(base, "runs").first { $0["id"] == payload["id"] }
      // What the run returned arrives in its own event; a lifecycle update without it keeps it.
      let run = payload["output"] == nil && known?["output"] != nil
        ? payload.setting("output", known?["output"]) : payload
      let next = base.setting("runs", .array(upsertEntity(array(base, "runs"), run)))
      let leftQueue = known?["status"]?.string == "queued" && run["status"]?.string != "queued"
      return next.setting(
        "visibleTurnItems", .array(activeVisibleTurnItems(next, restoringRun: leftQueue ? run.id : nil)))
    case "run.output-submitted":
      let runs = array(base, "runs").map {
        $0["id"] == payload["runId"] ? $0.setting("output", payload["output"]) : $0
      }
      return base.setting("runs", .array(runs))
    case "run.background-work-cancelled":
      let runs = array(base, "runs").map {
        $0["id"] == payload["runId"]
          ? $0.setting("restartCancelledBackgroundWork", payload["restartCancelledBackgroundWork"])
          : $0
      }
      return base.setting("runs", .array(runs))
    case "run-attempt.created", "run-attempt.updated":
      let next = base.setting("attempts", .array(upsertEntity(array(base, "attempts"), payload)))
      return next.setting("visibleTurnItems", .array(activeVisibleTurnItems(next)))
    case "node.updated": return upsert(base, "nodes", payload)
    case "subagent.updated": return upsert(base, "subagents", payload)
    // Session lifecycle is not activity.
    case "provider-session.attached", "provider-session.updated":
      return upsert(projection, "providerSessions", payload)
    case "provider-session.detached":
      let sessions = array(projection, "providerSessions").filter {
        $0["id"] != payload["providerSessionId"]
      }
      return projection.setting("providerSessions", .array(sessions))
    case "provider-thread.updated":
      let next = upsert(base, "providerThreads", payload)
      guard let thread = base["thread"], payload["appThreadId"] == thread["id"], !isQueuedPlaceholder(payload)
      else { return next }
      return next.setting("thread", thread.setting("activeProviderThreadId", payload["id"]))
    case "provider-turn.updated":
      // OpenCode's final report omits the context size if the session compacted after that step.
      let compacted =
        payload["nativeTurnRef"]?["driver"]?.string == "opencode" && payload["turnTokenUsage"] != nil
        && payload["completedAt"]?.isNull == false
      let usage =
        payload["tokenUsage"] ?? (compacted ? nil : array(base, "providerTurns")
          .first(where: { $0["id"] == payload["id"] })?["tokenUsage"])
      return upsert(base, "providerTurns", usage == nil ? payload : payload.setting("tokenUsage", usage))
    case "runtime-request.updated": return upsert(base, "runtimeRequests", payload)
    case "message.updated": return upsert(base, "messages", payload)
    case "plan.updated": return upsert(base, "plans", payload)
    case "turn-item.updated":
      let items = array(projection, "turnItems")
      var itemIndex = items.count - 1
      while itemIndex >= 0, items[itemIndex]["id"] != payload["id"] { itemIndex -= 1 }
      if options.partialTimeline, itemIndex == -1,
        shouldDropMissingPartialTurnItem(projection, payload, options.latestLocalTurnOrdinal)
      {
        return projection
      }
      var turnItems = items
      if itemIndex == -1 { turnItems.append(payload) } else { turnItems[itemIndex] = payload }
      let next = base.setting("turnItems", .array(turnItems))
      let previous: JSON? = itemIndex == -1 ? nil : items[itemIndex]
      let visible =
        payload["type"]?.string == "run_interrupt_request"
          || previous?["type"]?.string == "run_interrupt_request"
        ? next.setting("visibleTurnItems", .array(activeVisibleTurnItems(next)))
        : next
      let rows =
        shouldShowLocal(next, payload)
        ? upsertVisibleTurnItem(visible, payload, options)
        : removeVisibleItem(array(visible, "visibleTurnItems"), sourceItemId: payload["id"])
      return next.setting("visibleTurnItems", .array(rows))
    case "checkpoint-scope.created": return upsert(base, "checkpointScopes", payload)
    case "checkpoint.captured": return upsert(base, "checkpoints", payload)
    case "checkpoint.rollback-requested": return base
    case "context-handoff.updated": return upsert(base, "contextHandoffs", payload)
    case "context-transfer.created", "context-transfer.updated":
      return upsert(base, "contextTransfers", payload)
    default:
      // TS returns undefined for unknown types; the caller treats it like null.
      return nil
    }
  }

  /// `isQueuedProviderThreadPlaceholder`: a seat reserved for the next run, not the thread's owner yet.
  static func isQueuedPlaceholder(_ thread: JSON) -> Bool {
    thread["status"]?.string == "not_loaded"
      && ["firstRunOrdinal", "nativeThreadRef", "providerSessionId"].allSatisfy { thread[$0]?.isNull == true }
  }

  static func upsert(_ projection: JSON, _ key: String, _ entity: JSON) -> JSON {
    projection.setting(key, .array(upsertEntity(array(projection, key), entity)))
  }
}

/// Port of packages/client-runtime/src/state/threadHistoryMerge.ts, without the
/// deferred-work, history-gap and pruned-message pages this client does not opt into.
public enum ThreadHistory {
  /// Older subagent records; one already held is newer and stays.
  public static func mergeOlder(_ projection: JSON, subagents: [JSON]) -> JSON {
    let current = projection["subagents"]?.array ?? []
    let held = Set(current.map(\.id))
    let added = subagents.filter { !held.contains($0.id) }
    return added.isEmpty ? projection : projection.setting("subagents", .array(added + current))
  }

  public static func mergeOlder(_ projection: JSON, olderItems: [JSON]) -> JSON {
    if olderItems.isEmpty { return projection }
    let threadId = projection["thread"]?["id"]
    let visibleRows = projection["visibleTurnItems"]?.array ?? []
    let turnItems = projection["turnItems"]?.array ?? []
    let isOwn = { (row: JSON) in row["sourceThreadId"] == threadId }
    // When every row comes from this thread, its item id alone identifies it.
    let allOwn = olderItems.allSatisfy(isOwn) && visibleRows.allSatisfy(isOwn)
    let key = { (row: JSON) -> String in
      let item = row["sourceItemId"]?.string ?? ""
      return allOwn ? item : "\(row["sourceThreadId"]?.string ?? ""):\(item)"
    }
    let requested = Set(olderItems.map(key))
    var currentIndex: [String: Int] = [:]
    var shared = Set<Int>()
    for (index, row) in visibleRows.enumerated() where requested.contains(key(row)) {
      currentIndex[key(row)] = index
      shared.insert(index)
    }
    var items = turnItems
    var itemIndexById: [String: Int] = [:]
    for (index, item) in items.enumerated() { itemIndexById[item.id ?? ""] = index }
    let runs = projection["runs"]?.array ?? []
    let attempts = projection["attempts"]?.array ?? []
    let rolledBack = Set(runs.filter { $0["status"]?.string == "rolled_back" }.compactMap(\.id))
    var pageKeys = Set<String>()
    var page: [JSON] = []
    for pageRow in olderItems {
      let rowKey = key(pageRow)
      if pageKeys.contains(rowKey) { continue }
      var row = pageRow
      let sourceId = pageRow["sourceItemId"]?.string ?? ""
      if let held = currentIndex[rowKey] {
        row = visibleRows[held]
      } else if row["visibility"]?.string == "local" || isOwn(row) {
        if let index = itemIndexById[sourceId] {
          // Snapshots keep interrupt and pending request cards from outside the
          // window; their history page shows them. Other hidden items stay hidden.
          let current = items[index]
          let kinds = ["run_interrupt_request", "approval_request", "user_input_request"]
          guard kinds.contains(current["type"]?.string ?? ""),
            Timeline.isVisible(item: current, runs: runs, attempts: attempts, items: turnItems)
          else { continue }
          row = row.setting("item", current)
        }
        if let runId = row["item"]?["runId"]?.string, rolledBack.contains(runId) { continue }
      }
      pageKeys.insert(rowKey)
      page.append(row)
      if row["visibility"]?.string == "local" || isOwn(row), itemIndexById[sourceId] == nil, let item = row["item"] {
        itemIndexById[sourceId] = items.count
        items.append(item)
      }
    }
    if page.isEmpty { return projection }
    let visible = interleave(visibleRows, page: page, shared: shared) { currentIndex[key($0)] }
    if visible == visibleRows { return projection }
    return projection
      .setting("turnItems", .array(items))
      .setting("visibleTurnItems", .array(ThreadProjection.renumber(visible)))
  }

  /// `interleavePage`: new page rows sit just before the next row both lists
  /// share; with none shared the whole page goes first.
  static func interleave(_ current: [JSON], page: [JSON], shared: Set<Int>, index: (JSON) -> Int?) -> [JSON] {
    if shared.isEmpty { return page + current }
    var merged: [JSON] = []
    var pending: [JSON] = []
    var next = 0
    func emit(through end: Int) {
      while next < end {
        if !shared.contains(next) { merged.append(current[next]) }
        next += 1
      }
    }
    for row in page {
      guard let at = index(row) else {
        pending.append(row)
        continue
      }
      emit(through: at + 1)
      merged += pending + [row]
      pending = []
    }
    merged += pending
    emit(through: current.count)
    return merged
  }
}
