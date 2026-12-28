import Foundation

/// Sidebar thread actions, each with its reverse (see AGENTS.md "Reverse states").
public enum ThreadAction: Sendable {
  case pin, unpin, settle, unsettle, unsnooze, archive, unarchive, delete, visit, markUnread
  case reorderPinned(orderKey: String), reorderActive(orderKey: String)
  case snooze(until: Date)
  case rename(String)
  case regenerateTitle
  /// Puts the thread in a group, or takes it out. `expected` is the group it was seen in,
  /// so a change made elsewhere since is refused.
  case setGroup(ThreadGroup?, expected: ThreadGroup?)
  case setAutoSettle(Bool)
  case setTag(String, Bool)

  /// The action `thread.undo` runs afterwards (showThreadUndoNotice.ts), if any.
  public var undo: ThreadAction? {
    switch self {
    case .settle: .unsettle
    case .snooze: .unsnooze
    case .unpin: .pin
    case .archive: .unarchive
    default: nil
    }
  }

  public func command(threadId: String) -> [String: JSON] {
    var command: [String: JSON] = ["threadId": .string(threadId)]
    switch self {
    case .pin: command["type"] = "thread.pin"
    case .unpin: command["type"] = "thread.unpin"
    case .settle: command["type"] = "thread.settle"
    case .unsettle:
      command["type"] = "thread.unsettle"
      command["reason"] = "user"
    case .snooze(let until):
      command["type"] = "thread.snooze"
      // The web compares the exact text it writes for "Indefinitely".
      command["snoozedUntil"] = .string(
        until >= SnoozePreset.indefinite ? "9999-12-31T23:59:59.000Z" : ISO8601DateFormatter().string(from: until))
    case .unsnooze:
      command["type"] = "thread.unsnooze"
      command["reason"] = "user"
    case .archive: command["type"] = "thread.archive"
    case .unarchive: command["type"] = "thread.unarchive"
    case .delete: command["type"] = "thread.delete"
    case .reorderPinned(let key):
      command["type"] = "thread.pin.reorder"
      command["orderKey"] = .string(key)
    case .reorderActive(let key):
      command["type"] = "thread.active.reorder"
      command["orderKey"] = .string(key)
    case .visit:
      command["type"] = "thread.visit"
      command["visitedAt"] = .string(ISO8601DateFormatter().string(from: Date()))
    case .rename(let title):
      command["type"] = "thread.metadata.update"
      command["title"] = .string(title)
    case .markUnread: command["type"] = "thread.mark-unread"
    case .regenerateTitle:
      command["type"] = "thread.metadata.update"
      command["regenerateTitle"] = true
    case .setGroup(let group, let expected):
      command["type"] = "thread.group.set"
      command["group"] = group?.json ?? .null
      command["expectedGroup"] = expected?.json ?? .null
    case .setAutoSettle(let enabled):
      command["type"] = "thread.auto-settle.set"
      command["enabled"] = .bool(enabled)
    case .setTag(let tag, let tagged):
      command["type"] = "thread.tag.set"
      command["tag"] = .string(tag)
      command["tagged"] = .bool(tagged)
    }
    return command
  }
}

