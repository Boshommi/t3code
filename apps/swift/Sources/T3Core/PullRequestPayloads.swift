import Foundation

/// `PullRequestRef` and the pull request RPC inputs built on it
/// (packages/contracts/src/pullRequest.ts). `t3-parity pr-payloads` prints
/// one of each so `harness/check-commands.ts` can decode them.
public struct PullRequestRef: Hashable, Identifiable, Sendable {
  public let projectId: String
  public let host: String
  public let repository: String
  public let number: Int

  public var id: Self { self }

  public init(projectId: String, host: String, repository: String, number: Int) {
    self.projectId = projectId
    self.host = host
    self.repository = repository
    self.number = number
  }

  /// A list row or a stack layer's pull request. `host` is optional on the wire.
  public init?(entry: JSON) {
    guard let projectId = entry["projectId"]?.string, let repository = entry["repository"]?.string,
      let number = entry["number"]?.int
    else { return nil }
    self.init(projectId: projectId, host: entry["host"]?.string ?? "", repository: repository, number: number)
  }

  public func layer(_ number: Int) -> PullRequestRef {
    PullRequestRef(projectId: projectId, host: host, repository: repository, number: number)
  }

  /// The key drafts and viewed files are kept under: hosts and repositories ignore case.
  public var storageKey: String { "\(projectId)|\(host.lowercased())|\(repository.lowercased())|\(number)" }

  public var payload: [String: JSON] {
    var fields: [String: JSON] = [
      "projectId": .string(projectId), "repository": .string(repository), "number": .number(Double(number)),
    ]
    if !host.isEmpty { fields["host"] = .string(host) }
    return fields
  }

  func with(_ fields: [String: JSON]) -> JSON { .object(payload.merging(fields) { _, new in new }) }

  /// `pullRequests.list`: `state` is all, open, closed or merged.
  public static func list(
    projectIds: [String], state: String, involvement: String = "all", filters: PullRequestFilters = PullRequestFilters(),
    query: String? = nil, cursors: JSON? = nil
  ) -> JSON {
    var input: [String: JSON] = [
      "state": .string(state), "projectIds": .array(projectIds.prefix(100).map(JSON.string)), "limit": 100,
    ]
    if involvement != "all" { input["involvement"] = .string(involvement) }
    if let filters = filters.payload { input["filters"] = filters }
    if let query = trimmed(query, 200) { input["query"] = .string(query) }
    if let cursors, !cursors.isNull { input["cursors"] = cursors }
    return .object(input)
  }

  /// `pullRequests.listStats`: line counts the listing leaves at zero.
  public static func listStats(_ refs: [PullRequestRef]) -> JSON {
    ["refs": .array(refs.prefix(500).map { .object($0.payload) })]
  }

  /// `pullRequests.filterOptions`: `kind` is labels, authors or references.
  public static func filterOptions(
    kind: String, projectIds: [String], host: String? = nil, query: String?, sigil: String? = nil
  ) -> JSON {
    var input: [String: JSON] = ["kind": .string(kind), "projectIds": .array(projectIds.prefix(100).map(JSON.string))]
    if let host, !host.isEmpty { input["host"] = .string(host) }
    if let query = trimmed(query, 100) { input["query"] = .string(query) }
    if let sigil { input["sigil"] = .string(sigil) }
    return .object(input)
  }

  private static func trimmed(_ text: String?, _ limit: Int) -> String? {
    let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? nil : text.utf16Prefix(limit)
  }

  /// Both sides of one file, to show the lines around its hunks.
  public func diffFileContents(_ file: ReviewDiffFile, commit: String?) -> JSON {
    let change = switch file.change {
    case .added: "new"
    case .deleted: "deleted"
    case .renamed: file.rows.isEmpty ? "rename-pure" : "rename-changed"
    case .modified: "change"
    }
    var fields = payload
    fields["changeType"] = .string(change)
    fields["oldPath"] = .string(file.oldPath ?? file.path)
    fields["newPath"] = .string(file.path)
    if let commit { fields["commit"] = .string(commit) }
    return .object(fields)
  }

  /// `POST /api/pull-requests/diff`, one slice per cursor; `path` reads one withheld file.
  public func diff(cursor: String? = nil, commit: String? = nil, path: String? = nil) -> JSON {
    with(optional(["cursor": cursor, "commit": commit, "path": path]))
  }

  public func comment(_ body: String) -> JSON { with(["body": .string(body)]) }

  /// `verdict` is comment, approve or request-changes. `head` pins the commit that was read.
  public func review(verdict: String, body: String, comments: [ReviewCommentDraft] = [], head: String? = nil) -> JSON {
    with([
      "verdict": .string(verdict), "body": .string(body), "comments": .array(comments.map(\.payload)),
    ].merging(optional(["expectedHeadSha": head])) { a, _ in a })
  }

  /// `pullRequests.runAction`; merge and auto-merge take a method, update-branch an update method.
  public func action(
    _ action: String, mergeMethod: String? = nil, updateMethod: String? = nil, head: String? = nil,
    stack: (number: Int, heads: [PullRequestStack.Head])? = nil
  ) -> JSON {
    var fields = optional(["mergeMethod": mergeMethod, "updateMethod": updateMethod, "expectedHeadSha": head])
    fields["action"] = .string(action)
    if let stack {
      fields["stackNumber"] = .number(Double(stack.number))
      if !stack.heads.isEmpty {
        fields["expectedStackHeads"] = .array(
          stack.heads.map { ["number": .number(Double($0.number)), "headSha": .string($0.sha)] })
      }
    }
    return with(fields)
  }

  public func update(maintainerCanModify: Bool) -> JSON { with(["maintainerCanModify": .bool(maintainerCanModify)]) }
  public func update(title: String) -> JSON { with(["title": .string(title)]) }
  public func update(body: String) -> JSON { with(["body": .string(body)]) }

  /// `kind` is issue-comment or review-comment.
  public func updateComment(_ id: String, kind: String, body: String) -> JSON {
    with(["commentId": .string(id), "kind": .string(kind), "body": .string(body)])
  }

  public func threadComments(_ thread: String, cursor: String) -> JSON {
    with(["threadId": .string(thread), "cursor": .string(cursor)])
  }

  public func reply(thread: String, body: String) -> JSON { with(["threadId": .string(thread), "body": .string(body)]) }

  public func resolve(thread: String, resolved: Bool) -> JSON {
    with(["threadId": .string(thread), "resolved": .bool(resolved)])
  }

  /// No `subject` reacts to the pull request's own description.
  public func reaction(_ content: String, subject: String?, reacted: Bool) -> JSON {
    with(["content": .string(content), "reacted": .bool(reacted)].merging(optional(["subjectId": subject])) { a, _ in a })
  }

  public func reviewerCandidates(query: String? = nil) -> JSON { with(optional(["query": Self.trimmed(query, 100)])) }

  /// 1–25 reviewers, asked (`requested`) or taken off again.
  public func requestReviewers(_ reviewers: [(id: String, kind: String)], requested: Bool) -> JSON {
    with([
      "reviewers": .array(reviewers.prefix(25).map { ["id": .string($0.id), "kind": .string($0.kind)] }),
      "requested": .bool(requested),
    ])
  }

  public func setLabels(_ labels: [String], applied: Bool) -> JSON {
    with(["labels": .array(labels.prefix(25).map(JSON.string)), "applied": .bool(applied)])
  }

  /// `revision` is the file's blob in the diff that was read, so a later change shows as unviewed.
  public func setFilesViewed(_ files: [(path: String, revision: String?)], viewed: Bool) -> JSON {
    with([
      "files": .array(
        files.prefix(500).map { file in
          .object(["path": .string(file.path), "viewed": .bool(viewed)].merging(optional(["revision": file.revision])) { a, _ in a })
        })
    ])
  }

  public func artifacts(page: Int, head: String?) -> JSON {
    with(["page": .number(Double(page))].merging(optional(["headSha": head])) { a, _ in a })
  }

  /// `pullRequests.invalidate`: the next read asks the host again.
  public var invalidate: JSON { ["reference": .object(payload)] }

  private func optional(_ fields: [String: String?]) -> [String: JSON] {
    fields.compactMapValues { $0.map(JSON.string) }
  }

  public static var catalog: [(method: String, payload: JSON)] {
    let ref = PullRequestRef(projectId: "p1", host: "github.com", repository: "acme/app", number: 7)
    let bare = PullRequestRef(projectId: "p1", host: "", repository: "acme/app", number: 7)
    let typed = PullRequestQuery.parse("fix label:bug,ui -label:wip author:@octo draft:false review:approved checks:failing")
    let positions: [ReviewPosition] = [.added(new: 4), .deleted(old: 3), .context(old: 3, new: 4)]
    let comments = positions.enumerated().map { index, position in
      ReviewCommentDraft(
        path: "a.swift", oldPath: index == 0 ? "b.swift" : nil, position: position,
        start: index == 0 ? .context(old: 1, new: 1) : nil, body: "Why?")
    }
    return [
      ("pullRequests.list", list(projectIds: ["p1"], state: "open", query: "fix")),
      ("pullRequests.list", list(projectIds: ["p1", "p2"], state: "all")),
      (
        "pullRequests.list",
        list(
          projectIds: ["p1"], state: "open", involvement: "reviewing", filters: typed.filters, query: typed.text,
          cursors: ["github.com": "c1"])
      ),
      ("pullRequests.listStats", listStats([ref, bare])),
      ("pullRequests.filterOptions", filterOptions(kind: "labels", projectIds: ["p1"], query: nil)),
      ("pullRequests.filterOptions", filterOptions(kind: "authors", projectIds: ["p1"], host: "github.com", query: "oc")),
      ("pullRequests.filterOptions", filterOptions(kind: "references", projectIds: ["p1"], query: "12", sigil: "#")),
      ("pullRequests.detail", .object(ref.payload)), ("pullRequests.detail", .object(bare.payload)),
      ("pullRequests.activity", .object(ref.payload)), ("pullRequests.checks", .object(ref.payload)),
      ("pullRequests.stack", .object(ref.payload)), ("pullRequests.filesViewed", .object(ref.payload)),
      ("pullRequests.labelCandidates", .object(ref.payload)), ("pullRequests.reviewGuide", .object(ref.payload)),
      ("pullRequests.generateReviewGuide", .object(ref.payload)),
      ("pullRequests.diff", ref.diff()), ("pullRequests.diff", ref.diff(cursor: "c2")),
      ("pullRequests.diff", ref.diff(commit: "abcdef1234567")), ("pullRequests.diff", ref.diff(path: "big.json")),
      ("pullRequests.diffFileContents", ref.diffFileContents(ReviewDiffFile(path: "a.ts"), commit: nil)),
      ("pullRequests.comment", ref.comment("Looks good")),
      ("pullRequests.update", ref.update(maintainerCanModify: false)),
      ("pullRequests.updateComment", ref.updateComment("c1", kind: "issue-comment", body: "Edited")),
      ("pullRequests.submitReview", ref.review(verdict: "approve", body: "", head: "abcdef1")),
      ("pullRequests.submitReview", ref.review(verdict: "request-changes", body: "Please fix", comments: comments)),
      ("pullRequests.threadComments", ref.threadComments("t1", cursor: "c1")),
      ("pullRequests.replyToThread", ref.reply(thread: "t1", body: "Done")),
      ("pullRequests.setThreadResolution", ref.resolve(thread: "t1", resolved: true)),
      ("pullRequests.setReaction", ref.reaction("rocket", subject: nil, reacted: true)),
      ("pullRequests.setReaction", ref.reaction("thumbs-up", subject: "c1", reacted: false)),
      ("pullRequests.reviewerCandidates", ref.reviewerCandidates()),
      ("pullRequests.reviewerCandidates", ref.reviewerCandidates(query: "oc")),
      ("pullRequests.requestReviewers", ref.requestReviewers([(id: "u1", kind: "user"), (id: "t1", kind: "team")], requested: true)),
      ("pullRequests.setLabels", ref.setLabels(["bug"], applied: false)),
      ("pullRequests.setFilesViewed", ref.setFilesViewed([(path: "a.swift", revision: "abc123"), (path: "b.swift", revision: nil)], viewed: true)),
      ("pullRequests.artifacts", ref.artifacts(page: 1, head: "abcdef1")),
      ("pullRequests.invalidate", ref.invalidate),
      ("pullRequests.runAction", ref.action("merge", mergeMethod: "squash", head: "abcdef1")),
      ("pullRequests.runAction", ref.action("enable-auto-merge", mergeMethod: "fast-forward")),
      ("pullRequests.runAction", ref.action("update-branch", updateMethod: "rebase")),
      (
        "pullRequests.runAction",
        ref.action(
          "merge", mergeMethod: "squash", head: "abcdef2",
          stack: (3, [PullRequestStack.Head(number: 6, sha: "abcdef1"), PullRequestStack.Head(number: 7, sha: "abcdef2")]))
      ),
      ("pullRequests.runAction", ref.action("disable-auto-merge", stack: (3, []))),
    ] + ["ready", "draft", "close", "reopen", "delete-branch", "revert", "approve-workflows"].map {
      ("pullRequests.runAction", ref.action($0))
    } + ReviewDiffPayload.catalog + GitPayload.catalog
  }
}

/// `review.getDiffPreview` / `review.getBranchCommits` (contracts/src/review.ts),
/// the Diff pane's scopes.
public enum ReviewDiffPayload {
  /// `source` is working-tree or branch-range; a commit reads that commit alone.
  public static func preview(
    cwd: String, source: String?, commit: String? = nil, baseRef: String? = nil, ignoreWhitespace: Bool = false
  ) -> JSON {
    var input: [String: JSON] = ["cwd": .string(cwd)]
    if let baseRef { input["baseRef"] = .string(baseRef) }
    if let commit { input["commitSha"] = .string(commit) } else if let source { input["sourceKind"] = .string(source) }
    if ignoreWhitespace { input["ignoreWhitespace"] = true }
    return .object(input)
  }

  public static func branchCommits(cwd: String) -> JSON { ["cwd": .string(cwd)] }

  /// Both sides of one changed file; `source` and the refs are the preview's.
  public static func fileContents(cwd: String, source: String, file: ReviewDiffFile, baseRef: String?, headRef: String?) -> JSON {
    let change =
      switch file.change {
      case .added: "new"
      case .deleted: "deleted"
      case .renamed: file.rows.isEmpty ? "rename-pure" : "rename-changed"
      case .modified: "change"
      }
    return [
      "cwd": .string(cwd), "sourceKind": .string(source), "changeType": .string(change),
      "baseRef": baseRef.map(JSON.string) ?? .null, "headRef": headRef.map(JSON.string) ?? .null,
      "oldPath": .string(file.oldPath ?? file.path), "newPath": .string(file.path),
    ]
  }

  /// `vcs.listRefs`: branches a diff can be compared against; `kind` is local or remote.
  public static func refs(cwd: String, kind: String, query: String) -> JSON {
    var input: [String: JSON] = ["cwd": .string(cwd), "includeMatchingRemoteRefs": true, "refKind": .string(kind), "limit": 100]
    if !query.isEmpty { input["query"] = .string(query) }
    return .object(input)
  }

  static var catalog: [(method: String, payload: JSON)] {
    [
      ("review.getDiffPreview", preview(cwd: "/repo", source: "working-tree")),
      ("review.getDiffPreview", preview(cwd: "/repo", source: "branch-range", ignoreWhitespace: true)),
      ("review.getDiffPreview", preview(cwd: "/repo", source: nil, commit: "abcdef1234567")),
      ("review.getDiffPreview", preview(cwd: "/repo", source: "branch-range", baseRef: "origin/main")),
      ("review.getBranchCommits", branchCommits(cwd: "/repo")),
      ("review.getDiffFileContents", fileContents(cwd: "/repo", source: "branch-range", file: ReviewDiffFile(path: "a.ts"), baseRef: "main", headRef: nil)),
      ("vcs.listRefs", refs(cwd: "/repo", kind: "remote", query: "main")),
    ]
  }
}

/// One line comment of a review that has not been submitted yet.
public struct ReviewCommentDraft: Codable, Equatable, Identifiable, Sendable {
  public var id = UUID()
  public let path: String
  /// Set when the file was renamed; hosts anchor deleted lines on it.
  public let oldPath: String?
  public let position: ReviewPosition
  public let start: ReviewPosition?
  public var body: String

  public init(path: String, oldPath: String?, position: ReviewPosition, start: ReviewPosition?, body: String) {
    self.path = path
    self.oldPath = oldPath
    self.position = position
    self.start = start
    self.body = body
  }

  public var payload: JSON {
    var fields: [String: JSON] = ["path": .string(path), "position": position.payload, "body": .string(body)]
    if let oldPath { fields["oldPath"] = .string(oldPath) }
    if let start { fields["startPosition"] = start.payload }
    return .object(fields)
  }

  /// "line 4" or "lines 1 to 4".
  public var lineLabel: String {
    guard let start, start.line != position.line else { return "line \(position.line)" }
    return "lines \(start.line) to \(position.line)"
  }
}

extension String {
  /// JS `slice(0, limit)` that never splits a surrogate pair: contract limits count UTF-16 units.
  func utf16Prefix(_ limit: Int) -> String {
    guard utf16.count > limit else { return self }
    var result = String.UnicodeScalarView()
    var units = 0
    for scalar in unicodeScalars {
      units += UTF16.width(scalar)
      if units > limit { break }
      result.append(scalar)
    }
    return String(result)
  }
}
