import Foundation

/// A named set of threads (contracts `ThreadGroup`). Each member carries its own copy.
public struct ThreadGroup: Equatable, Sendable, Identifiable {
  public let id: String
  public let name: String
  /// `ProjectIconOverride` as the server sent it, so a kind this app does not know survives an edit.
  public let icon: JSON?

  public init(id: String, name: String, icon: JSON? = nil) {
    self.id = id
    self.name = name
    self.icon = icon
  }

  public init?(_ json: JSON?) {
    guard let id = json?["id"]?.string, let name = json?["name"]?.string else { return nil }
    self.init(id: id, name: name, icon: json?["icon"].flatMap { $0.isNull ? nil : $0 })
  }

  public var json: JSON {
    var fields: [String: JSON] = ["id": .string(id), "name": .string(name)]
    if let icon { fields["icon"] = icon }
    return .object(fields)
  }
}

/// The list a thread sits in (threadList.ts `ThreadListSection`).
public enum ThreadListSection: String, Sendable {
  case pinned, active, working, snoozed, settled
}

/// Port of packages/client-runtime/src/state/threadGroups.ts.
public enum ThreadGroups {
  /// `adjacentGroupMembers`: each group's members together, at the place of its first member,
  /// or before every ungrouped thread with `groupsFirst`.
  public static func adjacent<T>(_ threads: [T], groupsFirst: Bool = false, group: (T) -> ThreadGroup?) -> [T] {
    var members: [String: [T]] = [:]
    var order: [String] = []
    for thread in threads {
      guard let id = group(thread)?.id else { continue }
      if members[id] == nil { order.append(id) }
      members[id, default: []].append(thread)
    }
    if members.isEmpty { return threads }
    if groupsFirst { return order.flatMap { members[$0]! } + threads.filter { group($0) == nil } }
    var result: [T] = []
    for thread in threads {
      guard let id = group(thread)?.id else {
        result.append(thread)
        continue
      }
      if let block = members.removeValue(forKey: id) { result += block }
    }
    return result
  }

  /// `threadGroupCollapseKey`: Snoozed and Settled start collapsed under their own key.
  public static func collapseKey(_ section: ThreadListSection, _ groupId: String) -> String {
    startsCollapsed(section) ? "\(section.rawValue):\(groupId)" : groupId
  }

  static func startsCollapsed(_ section: ThreadListSection) -> Bool { section == .snoozed || section == .settled }

  public static func collapsed(_ section: ThreadListSection, _ groupId: String, toggled: [String]) -> Bool {
    toggled.contains(collapseKey(section, groupId)) != startsCollapsed(section)
  }

  public static func toggle(_ toggled: [String], _ section: ThreadListSection, _ groupId: String) -> [String] {
    let key = collapseKey(section, groupId)
    return toggled.contains(key) ? toggled.filter { $0 != key } : Array((toggled + [key]).suffix(200))
  }

  /// `listedThreadGroups`: groups with an unarchived member that is not settled, by name.
  public static func joinable(_ threads: [JSON]) -> [ThreadGroup] {
    var members: [String: [JSON]] = [:]
    for thread in threads where (thread["archivedAt"] ?? .null).isNull && Sidebar.isVisible(thread) {
      if let group = ThreadGroup(thread["group"]) { members[group.id, default: []].append(thread) }
    }
    return members.values
      .filter { $0.contains { $0["settledOverride"]?.string != "settled" } }
      .compactMap { threads in
        let groups = threads.compactMap { ThreadGroup($0["group"]) }
        return groups.first { $0.icon != nil } ?? groups.first
      }
      .sorted { Sidebar.compare($0.name, $1.name) == .orderedAscending }
  }

  /// `threadGroupName`: a typed name the contract accepts, or nil when nothing is left.
  public static func name(_ raw: String) -> String? {
    let spaced = String(String.UnicodeScalarView(raw.unicodeScalars.map {
      $0.properties.generalCategory == .control ? " " : $0
    })).trimmingCharacters(in: .whitespacesAndNewlines)
    // The contract counts UTF-16 units; whole characters are dropped so none is split.
    var name = spaced
    while name.utf16.count > 80 { name.removeLast() }
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  /// The commands one group edit takes: every unarchived member that differs, keeping
  /// its live icon or name when that field was not edited.
  public static func edits(_ original: ThreadGroup, to next: ThreadGroup, threads: [JSON]) -> [(threadId: String, from: ThreadGroup, to: ThreadGroup)] {
    threads.compactMap { thread in
      guard (thread["archivedAt"] ?? .null).isNull, let id = thread.id, let live = ThreadGroup(thread["group"]),
        live.id == original.id
      else { return nil }
      let group = ThreadGroup(
        id: live.id, name: next.name == original.name ? live.name : next.name,
        icon: next.icon == original.icon ? live.icon : next.icon)
      return group == live ? nil : (id, live, group)
    }
  }

  /// ThreadGroupDialog: letters, digits and their marks, at most two characters.
  public static func monogram(_ raw: String) -> String? {
    let text = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard !text.isEmpty, text.count <= 2, text.utf16.count <= 32,
      text.wholeMatch(of: #/[\p{L}\p{N}][\p{L}\p{N}\p{M}]*/#) != nil
    else { return nil }
    return text
  }

  /// One emoji, by its presentation: a digit is an emoji scalar too, but not shown as one.
  public static func emoji(_ raw: String) -> String? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.count == 1, text.utf16.count <= 32, let first = text.unicodeScalars.first,
      first.properties.isEmojiPresentation || (first.properties.isEmoji && text.unicodeScalars.count > 1)
    else { return nil }
    return text
  }
}
