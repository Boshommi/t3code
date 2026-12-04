import Foundation

/// Port of packages/client-runtime/src/state/shellReducer.ts and the stream
/// fold in state/shell.ts. A shell snapshot is
/// `{ projects, threads, archivedThreads, snapshotSequence, ... }`.
public enum ShellReducer {
  public static func upsertById(_ items: [JSON], _ item: JSON) -> [JSON] {
    guard let index = items.firstIndex(where: { $0.id == item.id }) else { return items + [item] }
    var next = items
    next[index] = item
    return next
  }

  static func retainRepositoryIdentity(previous: JSON?, next: JSON) -> JSON {
    let nextIdentity = next["repositoryIdentity"] ?? .null
    let previousIdentity = previous?["repositoryIdentity"] ?? .null
    if nextIdentity.isNull, !previousIdentity.isNull,
      previous?["workspaceRoot"] == next["workspaceRoot"]
    {
      return next.setting("repositoryIdentity", previousIdentity)
    }
    return next
  }

  public static func mergeProjects(
    previous: JSON?, next: JSON, resolvedRepositoryIdentityRoots: [String]?
  ) -> JSON {
    guard let previous else { return next }
    let previousProjects = previous["projects"]?.array ?? []
    let nextProjects = next["projects"]?.array ?? []

    if let roots = resolvedRepositoryIdentityRoots {
      let resolved = Set(roots)
      let nextById = Dictionary(nextProjects.map { ($0.id ?? "", $0) }, uniquingKeysWith: { $1 })
      let projects = previousProjects.map { project -> JSON in
        guard let candidate = nextById[project.id ?? ""],
          candidate["workspaceRoot"] == project["workspaceRoot"]
        else { return project }
        let root = project["workspaceRoot"]?.string ?? ""
        if resolved.contains(root) {
          // TS distinguishes a missing key from null here; JSON keeps that.
          if project["repositoryIdentity"] == candidate["repositoryIdentity"] { return project }
          return project.setting("repositoryIdentity", candidate["repositoryIdentity"])
        }
        let own = project["repositoryIdentity"] ?? .null
        let theirs = candidate["repositoryIdentity"] ?? .null
        if own.isNull, !theirs.isNull { return project.setting("repositoryIdentity", theirs) }
        return project
      }
      return previous.setting("projects", .array(projects))
    }

    let previousById = Dictionary(
      previousProjects.map { ($0.id ?? "", $0) }, uniquingKeysWith: { $1 })
    let projects = nextProjects.map {
      retainRepositoryIdentity(previous: previousById[$0.id ?? ""], next: $0)
    }
    return next.setting("projects", .array(projects))
  }

  public static func apply(_ snapshot: JSON, event: JSON) -> JSON {
    let sequence = event["sequence"]?.number ?? 0
    let current = snapshot["snapshotSequence"]?.number ?? 0
    if sequence <= current { return snapshot }
    let sequenceValue = JSON.number(sequence)

    switch event["kind"]?.string {
    case "project.updated":
      guard let incoming = event["project"] else { return snapshot }
      let projects = snapshot["projects"]?.array ?? []
      let previous = projects.first { $0.id == incoming.id }
      let project = retainRepositoryIdentity(previous: previous, next: incoming)
      return snapshot
        .setting("projects", .array(upsertById(projects, project)))
        .setting("snapshotSequence", sequenceValue)
    case "project.removed":
      let projectId = event["projectId"]?.string
      let projects = (snapshot["projects"]?.array ?? []).filter { $0.id != projectId }
      return snapshot.setting("projects", .array(projects)).setting(
        "snapshotSequence", sequenceValue)
    case "thread.updated":
      guard let thread = event["thread"] else { return snapshot }
      let active = event["location"]?.string == "active"
      let threads = snapshot["threads"]?.array ?? []
      if active, let existing = threads.first(where: { $0.id == thread.id }), existing == thread {
        return snapshot.setting("snapshotSequence", sequenceValue)
      }
      let archived = (snapshot["archivedThreads"]?.array ?? []).filter { $0.id != thread.id }
      return
        snapshot
        .setting(
          "threads",
          .array(active ? upsertById(threads, thread) : threads.filter { $0.id != thread.id })
        )
        .setting("archivedThreads", .array(archived))
        .setting("snapshotSequence", sequenceValue)
    case "thread.removed":
      let threadId = event["threadId"]?.string
      return
        snapshot
        .setting("threads", .array((snapshot["threads"]?.array ?? []).filter { $0.id != threadId }))
        .setting(
          "archivedThreads",
          .array((snapshot["archivedThreads"]?.array ?? []).filter { $0.id != threadId })
        )
        .setting("snapshotSequence", sequenceValue)
    default:
      return snapshot
    }
  }
}

/// The per-environment shell state that `EnvironmentShellState` keeps.
public struct ShellState: Sendable {
  public enum Status: String, Sendable { case empty, cached, synchronizing, live }

  public var snapshot: JSON?
  public var status: Status = .empty
  public var awaitingCompletion = false

  public init(snapshot: JSON? = nil) {
    self.snapshot = snapshot
    status = snapshot == nil ? .empty : .cached
  }

  /// Folds one batch of `orchestration.subscribeShell` items (state/shell.ts).
  public mutating func apply(items: [JSON]) {
    for item in items {
      switch item["kind"]?.string {
      case "synchronized":
        awaitingCompletion = false
        if snapshot != nil { status = .live }
        continue
      case "snapshot":
        guard let incoming = item["snapshot"] else { continue }
        let roots = item["resolvedRepositoryIdentityRoots"]?.array?.compactMap(\.string)
        snapshot = ShellReducer.mergeProjects(
          previous: snapshot, next: incoming, resolvedRepositoryIdentityRoots: roots)
      default:
        guard let current = snapshot else { continue }
        snapshot = ShellReducer.apply(current, event: item)
      }
      status = awaitingCompletion ? .synchronizing : .live
    }
  }
}
