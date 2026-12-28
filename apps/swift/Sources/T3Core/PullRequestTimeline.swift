import Foundation

/// A remark on its own, or a line conversation with its opening remark first
/// (`pullRequestConversationItems` of pullRequestDetail.logic.ts).
public struct PullRequestConversationItem: Identifiable, Equatable, Sendable {
  public let id: String
  public let root: JSON
  public var replies: [JSON] = []
  public var thread: JSON?
  /// Replies the host counts but did not send.
  public var moreReplies = 0
  public var hasMoreReplies = false

  public var comments: [JSON] { [root] + replies }
  public var isResolved: Bool { thread?["isResolved"]?.bool == true }
  /// Where the rest of the conversation can be read.
  public var url: String? { comments.lazy.compactMap { $0["url"]?.string }.first }

  public static func all(_ activity: JSON?) -> [PullRequestConversationItem] {
    let comments = activity?["comments"]?.array ?? []
    let byId = Dictionary(comments.compactMap { comment in comment.id.map { ($0, comment) } }, uniquingKeysWith: { first, _ in first })
    var claimed: Set<String> = []
    var threads: [PullRequestConversationItem] = []
    for thread in (activity?["reviewThreads"]?.array ?? []) + (activity?["overviewThreads"]?.array ?? []) {
      let ordered = sorted(
        (thread["comments"]?.array ?? []).map { comment in
          comment.id.flatMap { byId[$0] }
            ?? comment.setting("kind", "review-comment").setting("path", thread["path"]).setting("reviewState", nil)
        })
      guard let root = ordered.first else { continue }
      claimed.formUnion(ordered.compactMap(\.id))
      let more = max(0, (thread["commentCount"]?.int ?? ordered.count) - ordered.count)
      threads.append(
        PullRequestConversationItem(
          id: "thread:\(thread.id ?? "")", root: root, replies: Array(ordered.dropFirst()), thread: thread, moreReplies: more,
          hasMoreReplies: more > 0 || thread["nextCommentsCursor"]?.string != nil))
    }
    threads = stable(threads) { time($0.root) < time($1.root) }
    var items: [PullRequestConversationItem] = []
    var next = threads[...]
    for comment in comments {
      guard let id = comment.id, !claimed.contains(id) else { continue }
      while let first = next.first, time(first.root) < time(comment) { items.append(next.removeFirst()) }
      items.append(PullRequestConversationItem(id: "comment:\(id)", root: comment))
    }
    return items + next
  }

  /// `filterPullRequestConversationItems`: a match on any member keeps the whole conversation.
  public func isShown(bots: Bool, resolved: Bool, provider: String?) -> Bool {
    if !resolved, isResolved { return false }
    return comments.contains { comment in
      let state = PullRequestRules.reviewState(comment)
      if provider == "gitlab", comment["kind"]?.string == "review", state == "DISMISSED" { return true }
      if !resolved, state == "DISMISSED" { return false }
      return bots || comment["author"]?["isBot"]?.bool != true || state == "APPROVED" || state == "CHANGES_REQUESTED"
    }
  }

  private static func sorted(_ comments: [JSON]) -> [JSON] { stable(comments) { time($0) < time($1) } }
  private static func time(_ comment: JSON) -> Double { PullRequestRules.time(comment["createdAt"]) }

  static func stable<T>(_ values: [T], by precedes: (T, T) -> Bool) -> [T] {
    values.enumerated().sorted { a, b in
      precedes(a.element, b.element) || (!precedes(b.element, a.element) && a.offset < b.offset)
    }.map(\.element)
  }
}

/// `buildPullRequestTimeline`, with loose comments that follow each other as one row.
public struct PullRequestTimelineRow: Identifiable, Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    /// "opened", "merged" or "closed".
    case state(String, actor: JSON?, at: String?)
    case commit(JSON)
    case verdict(JSON, outcome: String)
    case thread(PullRequestConversationItem)
    case comments([JSON])
  }

  public let id: String
  public let content: Content

  public static func all(_ detail: JSON, _ activity: JSON?, newestFirst: Bool) -> [PullRequestTimelineRow] {
    var events: [(time: Double, row: PullRequestTimelineRow)] = [
      (PullRequestRules.time(detail["createdAt"]),
        .init(id: "created", content: .state("opened", actor: detail["author"], at: detail["createdAt"]?.string)))
    ]
    for commit in activity?["commits"]?.array ?? [] {
      events.append((PullRequestRules.time(commit["committedDate"]), .init(id: "commit:\(commit["oid"]?.string ?? "")", content: .commit(commit))))
    }
    for item in PullRequestConversationItem.all(activity) {
      let content: Content =
        item.thread != nil
        ? .thread(item)
        : PullRequestRules.outcome(item.root).map { .verdict(item.root, outcome: $0) } ?? .comments([item.root])
      events.append((PullRequestRules.time(item.root["createdAt"]), .init(id: item.id, content: content)))
    }
    if let at = detail["mergedAt"]?.string {
      events.append((PullRequestRules.time(detail["mergedAt"]), .init(id: "merged", content: .state("merged", actor: nil, at: at))))
    } else if let at = detail["closedAt"]?.string {
      events.append((PullRequestRules.time(detail["closedAt"]), .init(id: "closed", content: .state("closed", actor: nil, at: at))))
    }
    var ordered = PullRequestConversationItem.stable(events) { $0.time < $1.time }.map(\.row)
    if newestFirst { ordered.reverse() }
    var rows: [PullRequestTimelineRow] = []
    for row in ordered {
      if case .comments(let more) = row.content, let last = rows.last, case .comments(let group) = last.content {
        // The oldest comment names the row, so one that joins keeps an open group open.
        rows[rows.count - 1] = .init(id: newestFirst ? row.id : last.id, content: .comments(group + more))
      } else {
        rows.append(row)
      }
    }
    return rows
  }
}

extension PullRequestRules {
  static func reviewState(_ comment: JSON) -> String? {
    comment["reviewState"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "-", with: "_")
  }

  /// approved, changes-requested or dismissed; nil for a review that only comments.
  public static func outcome(_ comment: JSON) -> String? {
    ["APPROVED": "approved", "CHANGES_REQUESTED": "changes-requested", "DISMISSED": "dismissed"][reviewState(comment) ?? ""]
  }

  /// `pullRequestReviewFreshness`: current, outdated, or historical for an approval the host no longer counts.
  public static func freshness(_ review: JSON, newestCommit: Double) -> String {
    switch review["approvalConfirmed"]?.bool {
    case false: "historical"
    case true: "current"
    default: time(review["createdAt"]) < newestCommit ? "outdated" : "current"
    }
  }

  public static func newestCommit(_ activity: JSON?) -> Double {
    (activity?["commits"]?.array ?? []).map { time($0["committedDate"]) }.max() ?? -.infinity
  }

  /// `canEditPullRequestChangeRequest`: the title and the description.
  public static func canEditChangeRequest(_ detail: JSON) -> Bool {
    guard detail["capabilities"]?["edit"]?["changeRequest"]?.bool == true else { return false }
    return detail["viewerPermissions"]?["editChangeRequest"]?.bool
      ?? (sameLogin(detail["viewer"]?.string, detail["author"]?["login"]?.string)
        || strings(detail["viewerPermissions"]?["actions"]).contains("merge"))
  }
}
