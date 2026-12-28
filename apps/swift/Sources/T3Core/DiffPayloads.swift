import Foundation

/// The thread's Git writes and turn diffs (contracts/src/git.ts, checkpointDiff.ts).
public enum GitPayload {
  /// commit, push, create_pr, commit_push, commit_push_pr.
  public static func stackedAction(
    _ action: String, id: String, cwd: String, message: String? = nil, threadId: String? = nil, projectId: String? = nil,
    paths: [String]? = nil, onNewBranch: Bool = false, expecting: String? = nil
  ) -> JSON {
    var input: [String: JSON] = ["actionId": .string(id), "cwd": .string(cwd), "action": .string(action)]
    if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty { input["commitMessage"] = .string(message) }
    if let threadId { input["threadId"] = .string(threadId) }
    if let projectId { input["projectId"] = .string(projectId) }
    if let paths { input["filePaths"] = .array(paths.map(JSON.string)) }
    if onNewBranch { input["featureBranch"] = true }
    if let expecting { input["expectedBranch"] = .string(expecting) }
    return .object(input)
  }

  /// vcsAction.ts `canCancel`: only a push may be stopped midway.
  public static func canStop(_ action: String) -> Bool { action == "push" || action == "commit_push" }

  /// `ignoreWhitespace` is always sent: the server takes a missing one as true.
  public static func turnDiff(threadId: String, turnCount: Int, ignoreWhitespace: Bool) -> JSON {
    [
      "threadId": .string(threadId), "fromTurnCount": .number(Double(max(0, turnCount - 1))),
      "toTurnCount": .number(Double(turnCount)), "ignoreWhitespace": .bool(ignoreWhitespace),
    ]
  }

  public static func threadDiff(threadId: String, turnCount: Int, ignoreWhitespace: Bool) -> JSON {
    ["threadId": .string(threadId), "toTurnCount": .number(Double(turnCount)), "ignoreWhitespace": .bool(ignoreWhitespace)]
  }

  static var catalog: [(method: String, payload: JSON)] {
    ["commit", "push", "create_pr", "commit_push", "commit_push_pr"].map { action in
      ("git.runStackedAction", stackedAction(action, id: "action", cwd: "/repo", message: " Fix it ", threadId: "thread", projectId: "project"))
    } + [
      ("git.runStackedAction", stackedAction("push", id: "action", cwd: "/repo", message: "  ")),
      ("git.runStackedAction", stackedAction("commit", id: "action", cwd: "/repo", paths: ["a.ts"], onNewBranch: true, expecting: "main")),
      ("orchestration.getTurnDiff", turnDiff(threadId: "thread", turnCount: 3, ignoreWhitespace: false)),
      ("orchestration.getFullThreadDiff", threadDiff(threadId: "thread", turnCount: 3, ignoreWhitespace: true)),
    ]
  }
}

/// Which turn's diff a chat file link opens.
public enum DiffLink {
  /// A link's file relative to the thread's folder, less its line; nil for web links and files elsewhere.
  public static func path(_ href: String, cwd: String?) -> String? {
    var path = href.hasPrefix("file://") ? String(href.dropFirst(7)) : href
    if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }
    path = path.replacing(/:\d+(?::\d+)?(?:-\d+)?$/, with: "")
    guard path.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) == nil else { return nil }
    path = path.removingPercentEncoding ?? path
    if path.hasPrefix("/") {
      guard let cwd, path.hasPrefix(cwd + "/") else { return nil }
      path = String(path.dropFirst(cwd.count + 1))
    }
    return path.isEmpty ? nil : path
  }

  /// threadCheckpoints.ts `findLatestTurnChangingFile` over a projection's `checkpoints`.
  public static func latestTurn(changing written: String, in checkpoints: [JSON]) -> (checkpointId: String, path: String)? {
    let link = String(written.trimmingPrefix(/(?:\.\/)+/))
    let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
    let isBareName = !["", ".", ".."].contains(trimmed) && !trimmed.contains("/") && !trimmed.contains("\\")
    for checkpoint in checkpoints.reversed() {
      guard let id = checkpoint.id, checkpoint["appRunOrdinal"]?.number != nil, checkpoint["runId"]?.string != nil,
        checkpoint["status"]?.string != "stale"
      else { continue }
      let paths = Set((checkpoint["files"]?.array ?? []).compactMap { $0["path"]?.string })
      let truncated = !(checkpoint["filesTotal"] ?? .null).isNull
      let found = paths.contains(link) ? [link] : isBareName ? paths.filter { $0.hasSuffix("/" + link) } : []
      if found.count == 1, let path = found.first, path == link || !truncated { return (id, path) }
      // Never past an ambiguous or incomplete turn.
      if !found.isEmpty || truncated { return nil }
    }
    return nil
  }
}
