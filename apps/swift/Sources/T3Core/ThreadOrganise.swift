import Foundation

/// RPC payloads that move threads and organise projects.
public enum ThreadOrganise {
  public enum Destination: Equatable, Sendable {
    case project(String)
    /// The server's folder for threads without a project.
    case scratch
  }

  public static func moveWorkspace(threadId: String, to destination: Destination) -> JSON {
    let target: JSON =
      switch destination {
      case .project(let id): ["type": "project", "projectId": .string(id)]
      case .scratch: ["type": "scratch"]
      }
    return ["threadId": .string(threadId), "target": target]
  }

  public static func createProject(fromThread threadId: String) -> JSON { ["threadId": .string(threadId)] }

  /// `projects.mutate` without its command id.
  public static func setProject(_ projectId: String, pinned: Bool) -> [String: JSON] {
    ["type": "project.update", "projectId": .string(projectId), "pinned": .bool(pinned)]
  }

  public static func setProject(_ projectId: String, archived: Bool) -> [String: JSON] {
    ["type": "project.update", "projectId": .string(projectId), "archived": .bool(archived)]
  }

  /// projects.ts `isScratchProject`: the project that holds threads without one.
  public static func isScratch(_ project: JSON?, scratchRoot: String?) -> Bool {
    if project?["isScratch"]?.bool == true { return true }
    guard let root = project?["workspaceRoot"]?.string, let scratchRoot, !scratchRoot.isEmpty else { return false }
    return ProjectGrouping.normalizePath(root) == ProjectGrouping.normalizePath(scratchRoot)
  }

  /// `isMoveThreadTarget`. The thread's own project counts only from a worktree.
  public static func canMove(_ thread: JSON, to project: JSON) -> Bool {
    guard (project["archivedAt"] ?? .null).isNull else { return false }
    return project.id != thread["projectId"]?.string || Sidebar.present(thread["worktreePath"])
  }

  /// `hostedThreadLink`: opens the thread in the hosted web app, which pairs by environment.
  public static func link(environmentId: String, threadId: String) -> String {
    var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
    allowed.insert(charactersIn: "-_")
    let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
    return "https://app.t3.codes/threads/\(encode(environmentId))/\(encode(threadId))"
  }
}

/// searchQueryHistory.ts: the last ten searches, newest first.
public enum SearchHistory {
  public static func remember(_ history: [String], _ value: String) -> [String] {
    let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty ? history : Array(([query] + history.filter { $0 != query }).prefix(10))
  }
}

/// A search query's words, and its "quoted phrases", which must appear as written.
public struct SearchQuery: Equatable, Sendable {
  public let phrases: [String]
  public let words: [String]

  /// Expects text already lowercased and folded.
  public init(_ text: String) {
    var phrases: [String] = []
    var words: [String] = []
    let parts = text.replacing(#/[“”]/#, with: "\"").split(separator: "\"", omittingEmptySubsequences: false)
    for (index, part) in parts.enumerated() {
      let tokens = part.split(whereSeparator: \.isWhitespace).map(String.init)
      // An odd part is inside quotes, unless its closing quote is still to be typed.
      if index % 2 == 1, index < parts.count - 1 {
        if !tokens.isEmpty { phrases.append(tokens.joined(separator: " ")) }
      } else {
        words += tokens
      }
    }
    self.phrases = phrases
    self.words = words
  }

  public var terms: [String] { phrases + words }
}
