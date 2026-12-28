import Foundation

/// Port of the stream fold in packages/client-runtime/src/state/threads.ts
/// (`applyItems`, `applyEventsLocked`, `applyItemLocked`).
public struct ThreadState: Sendable {
  public enum Status: String, Sendable { case empty, synchronizing, live, deleted }

  public struct History: Equatable, Sendable {
    public var historyCursor: String?
    public var hasMoreHistory = false
    public var latestLocalTurnOrdinal: Double?
    var isPartial: Bool { hasMoreHistory || historyCursor != nil }
  }

  public var projection: JSON?
  public var status: Status = .empty
  public var history = History()
  public var lastSequence: Double = 0
  public var awaitingCompletion = false
  /// The server's event log, sent back with `afterSequence` so a replaced database is noticed.
  public var eventLogId: String?
  /// A text delta did not fit what is held: later items are ignored until a new snapshot.
  public private(set) var needsSnapshot = false

  public init() {}

  /// `afterSequence` and `eventLogId` for a subscription that continues this state.
  public var resumeFields: [String: JSON] {
    guard projection != nil, !needsSnapshot else { return [:] }
    var fields: [String: JSON] = ["afterSequence": .number(lastSequence)]
    if let eventLogId { fields["eventLogId"] = .string(eventLogId) }
    return fields
  }

  /// What the client keeps on disk: enough to show the thread and resume after `lastSequence`.
  public var cached: JSON? {
    guard let projection, status != .deleted else { return nil }
    return .object([
      "projection": projection, "lastSequence": .number(lastSequence),
      "historyCursor": history.historyCursor.map(JSON.string) ?? .null,
      "hasMoreHistory": .bool(history.hasMoreHistory),
      "latestLocalTurnOrdinal": history.latestLocalTurnOrdinal.map(JSON.number) ?? .null,
      "eventLogId": eventLogId.map(JSON.string) ?? .null,
    ])
  }

  public init?(cached: JSON) {
    guard let projection = cached["projection"], !projection.isNull else { return nil }
    self.projection = projection
    lastSequence = cached["lastSequence"]?.number ?? 0
    eventLogId = cached["eventLogId"]?.string
    history = History(
      historyCursor: cached["historyCursor"]?.string, hasMoreHistory: cached["hasMoreHistory"]?.bool ?? false,
      latestLocalTurnOrdinal: cached["latestLocalTurnOrdinal"]?.number)
    status = .live
  }

  public mutating func apply(items: [JSON]) {
    var events: [JSON] = []
    for item in items {
      let kind = item["kind"]?.string
      if kind == "text-delta" || (kind == "event" && item["event"]?["type"]?.string != "thread.deleted") {
        events.append(item)
        continue
      }
      applyEvents(events)
      events = []
      applyItem(item)
    }
    applyEvents(events)
  }

  mutating func applyItem(_ item: JSON) {
    switch item["kind"]?.string {
    case "synchronized":
      if needsSnapshot { return }
      awaitingCompletion = false
      eventLogId = item["eventLogId"]?.string ?? eventLogId
      if projection != nil, status != .deleted { status = .live }
    case "snapshot":
      needsSnapshot = false
      lastSequence = item["snapshotSequence"]?.number ?? 0
      guard var next = item["projection"] else { return }
      if item["turnItemsOmitLocalVisible"]?.bool == true {
        next = ThreadProjection.restoreLocalVisibleTurnItems(next)
      }
      let progressive =
        item["historyCursor"] != nil || item["hasMoreHistory"] != nil
        || item["latestLocalTurnOrdinal"] != nil
      history =
        progressive
        ? History(
          historyCursor: item["historyCursor"]?.string,
          hasMoreHistory: item["hasMoreHistory"]?.bool ?? false,
          latestLocalTurnOrdinal: item["latestLocalTurnOrdinal"]?.number)
        : History()
      projection = next
      if status != .deleted { status = awaitingCompletion ? .synchronizing : .live }
    default:
      applyEvents([item])
    }
  }

  mutating func applyEvents(_ items: [JSON]) {
    for item in items {
      let sequence = item["sequence"]?.number ?? 0
      if needsSnapshot || sequence <= lastSequence { continue }
      let options =
        history.isPartial
        ? ThreadProjection.Options(
          partialTimeline: true, latestLocalTurnOrdinal: history.latestLocalTurnOrdinal)
        : ThreadProjection.Options()
      if item["kind"]?.string == "text-delta" {
        if let current = projection, status != .deleted {
          guard let next = ThreadTextDelta.apply(current, item, options: options) else {
            needsSnapshot = true
            return
          }
          projection = next
          status = awaitingCompletion ? .synchronizing : .live
        }
        lastSequence = sequence
        continue
      }
      // Events this build cannot decode still advance the cursor.
      lastSequence = sequence
      guard let event = item["event"], Self.isKnown(event), status != .deleted else { continue }
      if event["type"]?.string == "thread.deleted" {
        status = .deleted
        projection = nil
        continue
      }
      guard let current = projection,
        let next = ThreadProjection.apply(current, event: event, options: options)
      else { continue }
      if history.isPartial, event["type"]?.string == "turn-item.updated",
        let ordinal = event["payload"]?["ordinal"]?.number,
        ordinal > history.latestLocalTurnOrdinal ?? -.infinity
      {
        history.latestLocalTurnOrdinal = ordinal
      }
      projection = next
      status = awaitingCompletion ? .synchronizing : .live
    }
  }

  /// Applies one `OrchestrationV2ThreadHistoryPage` (threads.ts `loadEarlier`).
  public mutating func applyHistoryPage(_ page: JSON) {
    guard let current = projection else { return }
    projection = ThreadHistory.mergeOlder(
      ThreadHistory.mergeOlder(current, olderItems: page["items"]?.array ?? []),
      subagents: page["subagents"]?.array ?? [])
    history.historyCursor = page["nextCursor"]?.string
    history.hasMoreHistory = page["hasMoreHistory"]?.bool ?? false
  }

  /// Mirrors the `unknown-event` arm of OrchestrationV2ThreadStreamItem.
  static func isKnown(_ event: JSON) -> Bool {
    guard let type = event["type"]?.string, knownEventTypes.contains(type) else { return false }
    if type == "turn-item.updated" {
      return knownTurnItemTypes.contains(event["payload"]?["type"]?.string ?? "")
    }
    return true
  }

  // Generated from packages/contracts/src/orchestrationV2.ts; see scripts/gen-known-types.ts.
  public static let knownEventTypes: Set<String> = KnownTypes.events
  public static let knownTurnItemTypes: Set<String> = KnownTypes.turnItems
}
