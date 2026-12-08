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
      $0["type"]?.string == "run_interrupt_request" && $0["runId"] == runId
    }
    return !hasRequest
  }

  static func isVisible(item: JSON, runs: [JSON], attempts: [JSON], items: [JSON]) -> Bool {
    let runId = item["runId"] ?? .null
    if !runId.isNull,
      runs.contains(where: { $0.id == runId.string && $0["status"]?.string == "rolled_back" })
    {
      return false
    }
    if item["type"]?.string == "user_message", item["inputIntent"]?.string == "queued_turn",
      !runId.isNull,
      runs.contains(where: { $0.id == runId.string && $0["status"]?.string == "cancelled" })
    {
      return false
    }
    return !isSupersededInterrupt(item: item, attempts: attempts, items: items)
  }

  static func makeVisibility(runs: [JSON], attempts: [JSON], items: [JSON]) -> (JSON) -> Bool {
    var statuses: [String: String] = [:]
    for run in runs { if let id = run.id { statuses[id] = run["status"]?.string } }
    var supersededRoots: [JSON: Set<JSON>] = [:]
    for attempt in attempts where attempt["status"]?.string == "superseded" {
      supersededRoots[attempt["runId"] ?? .null, default: []].insert(attempt["rootNodeId"] ?? .null)
    }
    var interruptRuns = Set<JSON>()
    for item in items where item["type"]?.string == "run_interrupt_request" {
      interruptRuns.insert(item["runId"] ?? .null)
    }
    return { item in
      let runId = item["runId"] ?? .null
      let status = runId.string.flatMap { statuses[$0] }
      if status == "rolled_back" { return false }
      if status == "cancelled", item["type"]?.string == "user_message",
        item["inputIntent"]?.string == "queued_turn"
      {
        return false
      }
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

  static func activeVisibleTurnItems(_ projection: JSON) -> [JSON] {
    let rows = array(projection, "visibleTurnItems")
    let isVisible = Timeline.makeVisibility(
      runs: array(projection, "runs"), attempts: array(projection, "attempts"),
      items: array(projection, "turnItems"))
    var next: [JSON]?
    for (index, row) in rows.enumerated() {
      let keep = row["visibility"]?.string != "local" || isVisible(row["item"] ?? .null)
      if !keep {
        if next == nil { next = Array(rows[..<index]) }
        continue
      }
      next?.append(row)
    }
    guard let next else { return rows }
    return renumber(next)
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
    let rows = array(projection, "visibleTurnItems")
    if rows.contains(where: { $0["sourceItemId"] == item["id"] }) { return false }
    let runId = item["runId"] ?? .null
    if runId.isNull { return isBelowPartialWindow(projection, item, latest) }
    if array(projection, "runs").contains(where: {
      $0["id"] == runId && unfinishedRunStatuses.contains($0["status"]?.string ?? "")
    }) {
      return false
    }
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
        previous["sourceItemId"] == next["sourceItemId"], previous["item"] == item
      {
        return rows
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
    let base = projection.setting("updatedAt", event["occurredAt"])

    switch event["type"]?.string ?? "" {
    case "thread.pull-request-link-updated":
      let thread = projection["thread"] ?? .null
      let key = pullRequestKey(payload)
      let links = (thread["pullRequests"]?.array ?? []).map {
        pullRequestKey($0) == key ? payload : $0
      }
      return base.setting("thread", thread.setting("pullRequests", .array(links)))
    case "thread.created", "thread.archived", "thread.unarchived", "thread.deleted",
      "thread.settled", "thread.unsettled", "thread.snoozed", "thread.unsnoozed",
      "thread.auto-settle-set", "thread.pinned", "thread.unpinned", "thread.pin-reordered",
      "thread.active-reordered", "thread.metadata-updated", "thread.pull-request-synced",
      "thread.runtime-mode-updated", "thread.interaction-mode-updated",
      "thread.model-selection-updated", "thread.provider-switched":
      return base.setting("thread", payload)
    case "thread.visited", "thread.marked-unread":
      return projection.setting("thread", payload)
    case "run.created", "run.updated":
      let next = base.setting("runs", .array(upsertEntity(array(base, "runs"), payload)))
      return next.setting("visibleTurnItems", .array(activeVisibleTurnItems(next)))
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
    case "provider-session.attached", "provider-session.updated":
      return upsert(base, "providerSessions", payload)
    case "provider-session.detached":
      let sessions = array(base, "providerSessions").filter {
        $0["id"] != payload["providerSessionId"]
      }
      return base.setting("providerSessions", .array(sessions))
    case "provider-thread.updated": return upsert(base, "providerThreads", payload)
    case "provider-turn.updated":
      let usage =
        payload["tokenUsage"]
        ?? array(base, "providerTurns").first(where: { $0["id"] == payload["id"] })?["tokenUsage"]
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
    case "side-message.updated": return upsert(projection, "sideMessages", payload)
    case "side-thread.deleted":
      let messages = array(projection, "sideMessages").filter {
        $0["sideThreadId"] != payload["sideThreadId"]
      }
      return projection.setting("sideMessages", .array(messages))
    default:
      // TS returns undefined for unknown types; the caller treats it like null.
      return nil
    }
  }

  static func upsert(_ projection: JSON, _ key: String, _ entity: JSON) -> JSON {
    projection.setting(key, .array(upsertEntity(array(projection, key), entity)))
  }
}

/// Port of packages/client-runtime/src/state/threadHistoryMerge.ts.
public enum ThreadHistory {
  static func key(_ row: JSON) -> String {
    "\(row["sourceThreadId"]?.string ?? ""):\(row["sourceItemId"]?.string ?? "")"
  }

  public static func mergeOlder(_ projection: JSON, olderItems: [JSON]) -> JSON {
    if olderItems.isEmpty { return projection }
    let threadId = projection["thread"]?["id"]
    let visibleRows = projection["visibleTurnItems"]?.array ?? []
    let turnItems = projection["turnItems"]?.array ?? []
    let currentByKey = Dictionary(visibleRows.map { (key($0), $0) }, uniquingKeysWith: { _, last in last })
    // JS Map keeps insertion order; mirror it with an index plus an array.
    var itemIndexById: [String: Int] = [:]
    var items: [JSON] = []
    for item in turnItems {
      let id = item["id"]?.string ?? ""
      if let index = itemIndexById[id] { items[index] = item } else {
        itemIndexById[id] = items.count
        items.append(item)
      }
    }
    let runs = projection["runs"]?.array ?? []
    let attempts = projection["attempts"]?.array ?? []
    var pageKeys = Set<String>()
    var page: [JSON] = []
    for pageRow in olderItems {
      let rowKey = key(pageRow)
      if pageKeys.contains(rowKey) { continue }
      var row = currentByKey[rowKey] ?? pageRow
      let local = row["visibility"]?.string == "local" || row["sourceThreadId"] == threadId
      if currentByKey[rowKey] == nil, local {
        let sourceId = row["sourceItemId"]?.string ?? ""
        if let index = itemIndexById[sourceId] {
          let current = items[index]
          if current["type"]?.string != "run_interrupt_request"
            || !Timeline.isVisible(item: current, runs: runs, attempts: attempts, items: turnItems)
          {
            continue
          }
          row = row.setting("item", current)
        }
      }
      pageKeys.insert(rowKey)
      page.append(row)
      let sourceId = row["sourceItemId"]?.string ?? ""
      if local, itemIndexById[sourceId] == nil, let item = row["item"] {
        itemIndexById[sourceId] = items.count
        items.append(item)
      }
    }
    if page.isEmpty { return projection }
    let visible = page + visibleRows.filter { !pageKeys.contains(key($0)) }
    if visible == visibleRows { return projection }
    return projection
      .setting("turnItems", .array(items))
      .setting("visibleTurnItems", .array(ThreadProjection.renumber(visible)))
  }
}
