import Foundation

/// Port of `applyOrchestrationV2ThreadTextDelta` in
/// packages/client-runtime/src/state/orchestrationV2Projection.ts.
enum ThreadTextDelta {
  /// Nil when the delta's base record or offset does not match, so the caller can resync.
  static func apply(_ projection: JSON, _ delta: JSON, options: ThreadProjection.Options) -> JSON? {
    guard let id = delta.id, let offset = delta["offset"]?.int, let chunk = delta["chunk"]?.string else { return nil }
    let occurredAt = delta["occurredAt"]
    let updatedAt = delta["updatedAt"] ?? occurredAt
    let done = delta["done"]?.bool == true
    let list: String
    let field: String
    switch delta["target"]?.string {
    case "message": (list, field) = ("messages", "text")
    case "plan": (list, field) = ("plans", "markdown")
    case "turn-item":
      return item(
        projection, id: id, record: nil, offset: offset, chunk: chunk, occurredAt: occurredAt, updatedAt: updatedAt,
        done: done, options: options)
    default: return nil
    }
    var records = projection[list]?.array ?? []
    guard let index = records.lastIndex(where: { $0.id == id }), let text = records[index][field]?.string,
      text.utf16.count == offset
    else { return nil }
    if list == "messages" {
      guard records[index]["streaming"]?.bool == true else { return nil }
      records[index] = records[index].setting("updatedAt", updatedAt)
      if done { records[index] = records[index].setting("streaming", false) }
    } else {
      guard records[index]["kind"]?.string == "proposed_plan",
        ["draft", "active"].contains(records[index]["status"]?.string ?? "")
      else { return nil }
    }
    records[index] = records[index].setting(field, .string(text + chunk))
    let next = projection.setting("updatedAt", occurredAt).setting(list, .array(records))
    guard let mirror = delta["mirrorItemId"]?.string else { return next }
    return item(
      next, id: mirror, record: (list == "messages" ? "assistant_message" : "proposed_plan", id), offset: offset,
      chunk: chunk, occurredAt: occurredAt, updatedAt: delta["mirrorUpdatedAt"] ?? updatedAt, done: done,
      options: options)
  }

  private static func item(
    _ projection: JSON, id: String, record: (type: String, id: String)?, offset: Int, chunk: String,
    occurredAt: JSON?, updatedAt: JSON?, done: Bool, options: ThreadProjection.Options
  ) -> JSON? {
    var items = projection["turnItems"]?.array ?? []
    guard let index = items.lastIndex(where: { $0.id == id }) else { return nil }
    var item = items[index]
    let type = item["type"]?.string ?? ""
    guard ["assistant_message", "reasoning", "proposed_plan"].contains(type) else { return nil }
    if let record {
      let recordId = item[type == "proposed_plan" ? "planId" : "messageId"]?.string
      guard type == record.type, recordId == record.id else { return nil }
    }
    let field = type == "proposed_plan" ? "markdown" : "text"
    guard item["streaming"]?.bool == true, item["status"]?.string == "running", let text = item[field]?.string,
      text.utf16.count == offset
    else { return nil }
    item = item.setting(field, .string(text + chunk)).setting("updatedAt", updatedAt)
    if done {
      item = item.setting("status", "completed").setting("streaming", false).setting("completedAt", updatedAt)
    }
    items[index] = item
    let next = projection.setting("updatedAt", occurredAt).setting("turnItems", .array(items))
    let rows =
      ThreadProjection.shouldShowLocal(next, item)
      ? ThreadProjection.upsertVisibleTurnItem(next, item, options)
      : ThreadProjection.removeVisibleItem(next["visibleTurnItems"]?.array ?? [], sourceItemId: item["id"])
    return next.setting("visibleTurnItems", .array(rows))
  }
}
