import Foundation

/// `IssueRef` and the issue RPC inputs built on it (packages/contracts/src/issue.ts).
/// `t3-parity issue-payloads` prints one of each so `harness/check-commands.ts` can decode them.
public struct IssueRef: Hashable, Identifiable, Sendable {
  /// The project whose credentials serve the read; it need not own the issue.
  public let projectId: String
  public let tracker: String
  /// Absent for the tracker's public host.
  public let host: String?
  public let scope: String
  public let key: String

  public var id: Self { self }

  public init(projectId: String, tracker: String, host: String?, scope: String, key: String) {
    self.projectId = projectId
    self.tracker = tracker
    self.host = host
    self.scope = scope
    self.key = key
  }

  /// A listed issue, or a thread's issue link.
  public init?(_ json: JSON) {
    guard let projectId = json["projectId"]?.string, let tracker = json["tracker"]?.string,
      let scope = json["scope"]?.string, let key = json["key"]?.string
    else { return nil }
    self.init(projectId: projectId, tracker: tracker, host: json["host"]?.string, scope: scope, key: key)
  }

  /// The issue a tracker address names, in one of the scopes a project reads. A lookalike host or
  /// another repository names none.
  public init?(address: String, scopes: [IssueScope]) {
    guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
      let host = url.host()?.lowercased()
    else { return nil }
    let path = url.path().lowercased()
    let keys = url.pathComponents.filter { $0.wholeMatch(of: /[1-9]\d*|[A-Za-z][A-Za-z0-9_]*-[1-9]\d*/) != nil }
    for scope in scopes where scope.host?.lowercased() == host {
      let name = scope.scope.lowercased()
      let key =
        keys.first { $0.lowercased().hasPrefix("\(name)-") }
        ?? (path.hasPrefix("/\(name)/") ? keys.last { $0.allSatisfy(\.isNumber) } : nil)
      if let key {
        self.init(projectId: scope.projectId, tracker: scope.tracker, host: scope.host, scope: scope.scope, key: key)
        return
      }
    }
    return nil
  }

  public var scopeRef: IssueScope { IssueScope(projectId: projectId, tracker: tracker, host: host, scope: scope) }

  public var payload: [String: JSON] { scopeRef.payload.merging(["key": .string(key)]) { $1 } }

  func with(_ fields: [String: JSON]) -> JSON { .object(payload.merging(fields) { $1 }) }

  /// contracts issue.ts `threadIssueKeysEqual`: hosts and trackers differ only in case.
  public func matches(link: JSON) -> Bool {
    let same = { (left: String?, right: String?) in (left ?? "").lowercased() == (right ?? "").lowercased() }
    return same(tracker, link["tracker"]?.string) && same(host, link["host"]?.string)
      && same(scope, link["scope"]?.string) && same(key, link["key"]?.string)
  }

  public func detail(refresh: Bool = false) -> JSON { with(refresh ? ["refresh": true] : [:]) }
  public func comments(cursor: String) -> JSON { with(["cursor": .string(cursor)]) }

  /// `audience` is sent only where the issue has a customer (`commentAudiences`).
  public func comment(_ body: String, audience: String? = nil) -> JSON {
    with(["body": .string(body)].merging(audience.map { ["audience": .string($0)] } ?? [:]) { $1 })
  }

  public func update(title: String? = nil, body: String? = nil) -> JSON {
    var fields: [String: JSON] = [:]
    if let title { fields["title"] = .string(title) }
    if let body { fields["body"] = .string(body) }
    return with(fields)
  }

  /// Both writes replace the whole set.
  public func update(labels: [String]) -> JSON { with(["labels": .array(labels.map(JSON.string))]) }
  public func update(assignees: [String]) -> JSON { with(["assignees": .array(assignees.map(JSON.string))]) }

  public func setState(_ name: String) -> JSON { with(["state": .string(name)]) }

  /// `subjectId` is a comment's id; without it the reaction is on the issue.
  public func react(_ content: String, reacted: Bool, subjectId: String? = nil) -> JSON {
    with(["content": .string(content), "reacted": .bool(reacted)]
      .merging(subjectId.map { ["subjectId": .string($0)] } ?? [:]) { $1 })
  }

  private var linkKey: [String: JSON] {
    ["tracker": .string(tracker), "host": .string(host ?? ""), "scope": .string(scope), "key": .string(key)]
  }

  /// `issues.linkedThreads`, for servers with `issueLinkedThreads`.
  public var linkedThreads: JSON { .object(linkKey) }

  /// `thread.issue.link`, sent through `orchestration.dispatchCommand`.
  public func link(threadId: String, url: String, displayKey: String, title: String) -> [String: JSON] {
    linkKey.merging([
      "type": "thread.issue.link", "threadId": .string(threadId), "projectId": .string(projectId), "url": .string(url),
      "displayKey": .string(displayKey), "title": .string(title), "source": "manual",
    ]) { $1 }
  }

  public func unlink(threadId: String) -> [String: JSON] {
    linkKey.merging(["type": "thread.issue.unlink", "threadId": .string(threadId)]) { $1 }
  }
}

/// `IssueScopeRef`: a repository, team or tracker project that issues live in.
public struct IssueScope: Hashable, Sendable {
  public let projectId: String
  public let tracker: String
  public let host: String?
  public let scope: String

  public init(projectId: String, tracker: String, host: String?, scope: String) {
    self.projectId = projectId
    self.tracker = tracker
    self.host = host
    self.scope = scope
  }

  public init?(_ json: JSON) {
    guard let projectId = json["projectId"]?.string, let tracker = json["tracker"]?.string,
      let scope = json["scope"]?.string
    else { return nil }
    self.init(projectId: projectId, tracker: tracker, host: json["host"]?.string, scope: scope)
  }

  public var payload: [String: JSON] {
    ["projectId": .string(projectId), "tracker": .string(tracker), "scope": .string(scope)]
      .merging(host.map { ["host": .string($0)] } ?? [:]) { $1 }
  }

  /// `issues.summaries`: at most 64 keys a call.
  public func summaries(keys: [String]) -> JSON {
    .object(payload.merging(["keys": .array(keys.prefix(64).map(JSON.string))]) { $1 })
  }

  public func candidates(query: String? = nil) -> JSON {
    .object(payload.merging(query.map { ["query": .string(String($0.prefix(320)))] } ?? [:]) { $1 })
  }

  /// `issues.create`: labels by name, assignees by the candidate's id.
  public func create(title: String, body: String, labels: [String], assignees: [String]) -> JSON {
    .object(payload.merging([
      "title": .string(title), "body": .string(body), "labels": .array(labels.map(JSON.string)),
      "assignees": .array(assignees.map(JSON.string)),
    ]) { $1 })
  }
}

/// What the issues page filters by; remembered between visits and kept in saved views.
public struct IssueListFilters: Codable, Equatable, Sendable {
  public var state = "open"
  public var involvement = "all"
  /// Projects left out per environment, so a project added later shows.
  public var hiddenProjects: [String: [String]] = [:]
  public var host: String?
  public var query = ""
  public var labels: [String] = []
  public var assignee: String?
  /// `updated` or `created`.
  public var sort = "updated"

  public init() {}

  public static let pageSize = 50

  /// `issues.list` for one environment. `cursors` carries on a page; `refresh` skips the server's cache.
  public func list(environment: String, cursors: [String: String]? = nil, refresh: Bool = false) -> JSON {
    var input: [String: JSON] = [
      "state": .string(state), "involvement": .string(involvement), "limit": .number(Double(Self.pageSize)),
      "sort": .string(sort),
    ]
    let hidden = hiddenProjects[environment] ?? []
    if !hidden.isEmpty { input["excludeProjectIds"] = .array(hidden.prefix(1000).map(JSON.string)) }
    let query = Self.searchText(query)
    if !query.isEmpty { input["query"] = .string(query) }
    if !labels.isEmpty { input["labels"] = .array(labels.prefix(20).map(JSON.string)) }
    if let assignee { input["assignee"] = .string(assignee) }
    if let cursors { input["cursors"] = .object(cursors.mapValues(JSON.string)) }
    if refresh { input["refresh"] = true }
    return .object(input)
  }

  /// issueList.ts `issueSearchQuery`: the server refuses more than 200 UTF-16 units.
  public static func searchText(_ typed: String) -> String {
    let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.utf16.count > 200 else { return trimmed }
    var text = ""
    var units = 0
    for character in trimmed.unicodeScalars {
      units += character.utf16.count
      if units > 200 { break }
      text.unicodeScalars.append(character)
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The same listing whatever order the labels and projects were picked in.
  public func isSame(as other: IssueListFilters) -> Bool {
    func normalized(_ filters: IssueListFilters) -> IssueListFilters {
      var filters = filters
      filters.labels.sort()
      filters.hiddenProjects = filters.hiddenProjects.mapValues { $0.sorted() }.filter { !$0.value.isEmpty }
      filters.query = Self.searchText(filters.query)
      return filters
    }
    return normalized(self) == normalized(other)
  }
}

/// `issueTrackers.*` inputs: Linear and Jira are connected here, git hosts elsewhere.
public enum IssueTrackerPayload {
  /// contracts issue.ts `MAX_ISSUE_TRACKER_ADDITIONAL_SCOPES`.
  public static let maxAdditionalScopes = 250

  /// `token` nil disconnects the account.
  public static func connect(tracker: String, accountId: String?, addAccount: Bool, token: String?, fields: [String: String]) -> JSON {
    var input: [String: JSON] = ["tracker": .string(tracker), "token": token.map(JSON.string) ?? .null]
    if let accountId { input["accountId"] = .string(accountId) }
    if addAccount { input["addAccount"] = true }
    if !fields.isEmpty { input["fields"] = .object(fields.mapValues(JSON.string)) }
    return .object(input)
  }

  /// state/issueTrackers.ts `issueTrackerBindingFor` and `issueTrackerBindInput`: scopes already
  /// bound keep their order, the first is the project's own; none unbinds.
  public static func bind(
    projectId: String, tracker: String, accountId: String?, current: [String], scopes: [String]
  ) -> JSON {
    let kept = current.filter(scopes.contains)
    let ordered = kept + scopes.filter { !kept.contains($0) }
    guard let first = ordered.first else {
      return .object(["projectId": .string(projectId), "binding": .null]
        .merging(accountId.map { ["accountId": .string($0)] } ?? [:]) { $1 })
    }
    var binding: [String: JSON] = ["tracker": .string(tracker), "scope": .string(first)]
    if let accountId { binding["accountId"] = .string(accountId) }
    if ordered.count > 1 { binding["additionalScopes"] = .array(ordered.dropFirst().map(JSON.string)) }
    return ["projectId": .string(projectId), "binding": .object(binding)]
  }
}

extension IssueRef {
  static let sample = IssueRef(projectId: "p1", tracker: "github", host: "github.com", scope: "acme/app", key: "7")

  public static var catalog: [(method: String, payload: JSON)] {
    let hostless = IssueRef(projectId: "p1", tracker: "linear", host: nil, scope: "ENG", key: "ENG-7")
    var filters = IssueListFilters()
    filters.query = " crash "
    filters.labels = ["bug"]
    filters.assignee = "octocat"
    filters.sort = "created"
    filters.hiddenProjects = ["e1": ["p2"]]
    return [
      ("issues.list", IssueListFilters().list(environment: "e1")),
      ("issues.list", filters.list(environment: "e1", refresh: true)),
      ("issues.list", filters.list(environment: "e1", cursors: ["github.com acme/app": "c2"])),
      ("issues.detail", sample.detail()), ("issues.detail", hostless.detail(refresh: true)),
      ("issues.comments", sample.comments(cursor: "c1")),
      ("issues.comment", sample.comment("Looks right")), ("issues.comment", sample.comment("Note", audience: "internal")),
      ("issues.update", sample.update(title: "New title")), ("issues.update", sample.update(body: "")),
      ("issues.update", sample.update(labels: ["bug", "p1"])), ("issues.update", sample.update(assignees: [])),
      ("issues.setState", sample.setState("Closed as not planned")),
      ("issues.react", sample.react("thumbs-up", reacted: true)),
      ("issues.react", sample.react("eyes", reacted: false, subjectId: "c1")),
      ("issues.linkedThreads", sample.linkedThreads),
      ("issues.candidates", sample.scopeRef.candidates()), ("issues.candidates", sample.scopeRef.candidates(query: "mo")),
      ("issues.summaries", sample.scopeRef.summaries(keys: ["7"])),
      ("issues.templates", .object(sample.scopeRef.payload)),
      ("issues.create", sample.scopeRef.create(title: "Crash", body: "", labels: ["bug"], assignees: ["u1"])),
      ("issueTrackers.list", [:]),
      ("issueTrackers.connect", IssueTrackerPayload.connect(tracker: "linear", accountId: nil, addAccount: false, token: "t", fields: [:])),
      ("issueTrackers.connect",
        IssueTrackerPayload.connect(tracker: "jira", accountId: nil, addAccount: true, token: "t", fields: ["site": "acme"])),
      ("issueTrackers.connect", IssueTrackerPayload.connect(tracker: "jira", accountId: "a1", addAccount: false, token: nil, fields: [:])),
      ("issueTrackers.bindProject",
        IssueTrackerPayload.bind(projectId: "p1", tracker: "linear", accountId: nil, current: ["ENG"], scopes: ["OPS", "ENG"])),
      ("issueTrackers.bindProject", IssueTrackerPayload.bind(projectId: "p1", tracker: "linear", accountId: "a1", current: ["ENG"], scopes: [])),
      ("issueTrackers.bindProject", IssueTrackerPayload.bind(projectId: "p1", tracker: "linear", accountId: nil, current: [], scopes: [])),
    ]
  }

  /// Orchestration commands, printed by `t3-parity commands`.
  public static var commands: [[String: JSON]] {
    [
      sample.link(threadId: "thread-1", url: "https://github.com/acme/app/issues/7", displayKey: "#7", title: "Crash"),
      sample.unlink(threadId: "thread-1"),
    ]
  }
}
