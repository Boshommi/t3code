import Foundation

/// What each environment's settings change about the thread list.
public struct SidebarOptions: Sendable {
  /// Environments with Thread groups on (capability and `threadGroupsEnabled`); nil means all.
  public var groupedEnvironments: Set<String>?
  /// Tags hidden per environment while its `hideTaggedThreads` is on.
  public var hiddenTags: [String: [String]] = [:]
  /// Each environment's own id, which handoffs name instead of this app's key.
  public var environmentIds: [String: String] = [:]

  public init() {}
}

/// Ports of threadTagFilter.ts `hiddenThreadKeys` and threadShell.ts `movedThreadCopyKeys`.
public enum ThreadVisibility {
  public static func key(_ environment: String, _ threadId: String) -> String { "\(environment)|\(threadId)" }

  /// Subagents, side chats and delegated tasks follow their parent; while any environment
  /// hides tags, a child whose parent is not loaded stays hidden.
  public static func hidden(_ environments: [(key: String, snapshot: JSON)], options: SidebarOptions) -> Set<String> {
    guard !options.hiddenTags.isEmpty else { return [] }
    let keyOf = Dictionary(options.environmentIds.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
    var threads: [String: (environment: String, json: JSON)] = [:]
    for (environment, snapshot) in environments {
      for thread in snapshot["threads"]?.array ?? [] {
        if let id = thread.id { threads[key(environment, id)] = (environment, thread) }
      }
    }
    var known: [String: Bool] = [:]
    func isHidden(_ id: String) -> Bool {
      if let known = known[id] { return known }
      guard let (environment, thread) = threads[id] else { return false }
      var parent: String?
      if !Sidebar.isListed(thread), let parentId = thread["lineage"]?["parentThreadId"]?.string {
        parent = key(environment, parentId)
      } else if let from = thread["delegatedFrom"], let parentId = from["threadId"]?.string {
        parent = key(from["environmentId"]?.string.flatMap { keyOf[$0] } ?? "", parentId)
      }
      // Seeded before following the parent so a malformed cycle ends visible.
      known[id] = false
      let hidden: Bool
      if let parent {
        hidden = threads[parent] == nil || isHidden(parent)
      } else {
        let tags = thread["tags"]?.array?.compactMap(\.string) ?? []
        hidden = (options.hiddenTags[environment] ?? []).contains(where: tags.contains)
      }
      known[id] = hidden
      return hidden
    }
    return Set(threads.keys.filter(isHidden))
  }

  /// A thread that left for another machine is listed there instead, when that machine is connected.
  static func movedCopies(_ environments: [(key: String, snapshot: JSON)], options: SidebarOptions) -> Set<String> {
    var listed = Set<String>()
    var departed: [(key: String, to: String)] = []
    for (environment, snapshot) in environments {
      let own = options.environmentIds[environment] ?? environment
      for thread in snapshot["threads"]?.array ?? [] where Sidebar.isVisible(thread) {
        guard let id = thread.id else { continue }
        listed.insert(key(own, id))
        if let handoff = thread["handoff"], handoff["state"]?.string == "departed",
          let target = handoff["environmentId"]?.string, let threadId = handoff["threadId"]?.string
        {
          departed.append((key(environment, id), key(target, threadId)))
        }
      }
    }
    return Set(departed.filter { listed.contains($0.to) }.map(\.key))
  }
}
