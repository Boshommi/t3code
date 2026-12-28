import Foundation

/// One environment's answer to `issues.list` with the pages "Load more" laid over it
/// (packages/client-runtime/src/issueList.ts `HeldIssuePage`).
public struct IssueListPage: Sendable {
  public private(set) var trackers: [JSON]
  public private(set) var entries: [JSON]
  /// The scopes the answer covered; older servers leave them out and the rows stand in.
  public private(set) var scopes: [IssueScope]
  public private(set) var nextCursors: [String: String]
  /// Why "Load more" last failed, by the cursor it asked for.
  public private(set) var moreFailures: [String: String] = [:]
  private var firstErrors: [JSON]
  private var moreErrors: [(asked: [String], errors: [JSON])] = []

  public init(_ answer: JSON) {
    trackers = answer["trackers"]?.array ?? []
    entries = answer["entries"]?.array ?? []
    firstErrors = answer["errors"]?.array ?? []
    nextCursors = Self.cursors(answer)
    var seen = Set<IssueScope>()
    scopes = (answer["scopes"]?.array ?? answer["entries"]?.array ?? []).compactMap(IssueScope.init).filter { seen.insert($0).inserted }
  }

  private static func cursors(_ answer: JSON) -> [String: String] {
    (answer["nextCursors"]?.object ?? [:]).compactMapValues(\.string)
  }

  public var errors: [JSON] { firstErrors + moreErrors.flatMap(\.errors) }

  /// The cursors of one tracker host, so its "Load more" leaves the others where they are.
  public func cursors(host: String) -> [String: String] { nextCursors.filter { $0.key.hasPrefix("\(host) ") } }

  public func moreFailure(host: String) -> String? {
    moreFailures.filter { $0.key.hasPrefix("\(host) ") }.min { $0.key < $1.key }?.value
  }

  /// `continueIssuePage`: only the cursors asked for move, and a retry that works takes its error away.
  public mutating func carryOn(_ answer: JSON, asked: [String]) {
    moreErrors.removeAll { more in more.asked.contains(where: asked.contains) }
    if let errors = answer["errors"]?.array, !errors.isEmpty { moreErrors.append((asked, errors)) }
    entries = Self.merge(entries, answer["entries"]?.array ?? [])
    for key in asked {
      nextCursors[key] = nil
      moreFailures[key] = nil
    }
    nextCursors.merge(Self.cursors(answer)) { $1 }
  }

  public mutating func failMore(_ message: String, asked: [String]) {
    for key in asked { moreFailures[key] = message }
  }

  /// After a write, the row as the issue's detail now has it; nil takes it out of the list.
  public mutating func replace(_ ref: IssueRef, with summary: JSON?) {
    guard let index = entries.firstIndex(where: { IssueRef($0) == ref }) else { return }
    if let summary { entries[index] = summary } else { entries.remove(at: index) }
  }

  /// state/issues.ts `mergeIssueListPage`: the newer page's words win, newest update first.
  public static func merge(_ held: [JSON], _ page: [JSON]) -> [JSON] {
    guard !held.isEmpty else { return page }
    guard !page.isEmpty else { return held }
    var order: [[String]] = []
    var byKey: [[String]: JSON] = [:]
    for entry in held + page {
      let key = [
        entry["projectId"]?.string ?? "", (entry["host"]?.string ?? "").lowercased(),
        (entry["scope"]?.string ?? "").lowercased(), entry["key"]?.string ?? "",
      ]
      if byKey.updateValue(entry, forKey: key) == nil { order.append(key) }
    }
    return stablySorted(order.compactMap { byKey[$0] }, by: "updatedAt")
  }

  static func stablySorted(_ entries: [JSON], by field: String) -> [JSON] {
    order(entries, by: field).map { entries[$0] }
  }

  /// Newest first; rows of the same moment keep their places.
  static func order(_ entries: [JSON], by field: String) -> [Int] {
    let dates: [Double] = entries.map { $0[field]?.string.flatMap(Sidebar.parse) ?? 0 }
    return entries.indices.sorted { left, right in
      dates[left] == dates[right] ? left < right : dates[left] > dates[right]
    }
  }
}

/// One tracker's section: its rows from every environment, and what could not be read.
public struct IssueGroup: Identifiable, Sendable {
  public struct Row: Identifiable, Sendable {
    public let environment: String
    public let entry: JSON
    public var id: String { "\(environment)|\(entry["url"]?.string ?? "")" }
    public var ref: IssueRef? { IssueRef(entry) }
  }

  public let id: String
  public fileprivate(set) var tracker: JSON
  public fileprivate(set) var rows: [Row] = []
  public fileprivate(set) var errors: [(project: String, message: String)] = []
  /// Environments that hold more of this tracker's issues.
  public fileprivate(set) var more: [String] = []

  public var kind: String { tracker["tracker"]?.string ?? "" }
  public var host: String { tracker["host"]?.string ?? "" }

  static func key(_ json: JSON) -> String { "\(json["tracker"]?.string ?? "") \((json["host"]?.string ?? "").lowercased())" }

  /// issueList.ts `groupIssues`. `host` is where a project's repository lives, to file its error under.
  public static func groups(
    _ pages: [(environment: String, page: IssueListPage)], query: String, sort: String,
    host: (_ environment: String, _ projectId: String) -> String? = { _, _ in nil }
  ) -> [IssueGroup] {
    var groups: [IssueGroup] = []
    let needle = query.lowercased()
    var listed = Set<String>()
    var reported: [String: String] = [:]
    for (environment, page) in pages {
      for tracker in page.trackers {
        let id = key(tracker)
        let index = groups.firstIndex { $0.id == id } ?? groups.endIndex
        if index == groups.endIndex { groups.append(IssueGroup(id: id, tracker: tracker)) }
        if groups[index].tracker["configured"]?.bool != true, tracker["configured"]?.bool == true { groups[index].tracker = tracker }
        if !page.cursors(host: tracker["host"]?.string ?? "").isEmpty { groups[index].more.append(environment) }
      }
      for entry in page.entries {
        guard let index = groups.firstIndex(where: { $0.id == key(entry) }) else { continue }
        // A tracker that cannot search is narrowed here instead.
        if !needle.isEmpty, groups[index].tracker["capabilities"]?["search"]?.bool != true,
          !(entry["title"]?.string ?? "").lowercased().contains(needle),
          !(entry["displayKey"]?.string ?? "").lowercased().contains(needle)
        { continue }
        // Environments holding the same repository answer the same issue; the first one keeps it.
        guard listed.insert(entry["url"]?.string ?? "").inserted else { continue }
        groups[index].rows.append(Row(environment: environment, entry: entry))
      }
      for error in page.errors {
        let host = error["projectId"]?.string.flatMap { host(environment, $0) }?.lowercased()
        let (title, message) = (error["projectTitle"]?.string ?? "", error["message"]?.string ?? "")
        guard let index = groups.firstIndex(where: { host != nil && $0.host.lowercased() == host }) ?? groups.indices.first,
          reported["\(title)\n\(message)", default: environment] == environment
        else { continue }
        reported["\(title)\n\(message)"] = environment
        groups[index].errors.append((title, message))
      }
    }
    let field = sort == "created" ? "createdAt" : "updatedAt"
    for index in groups.indices {
      let rows = groups[index].rows
      groups[index].rows = IssueListPage.order(rows.map(\.entry), by: field).map { rows[$0] }
    }
    return groups.sorted { $0.id < $1.id }
  }
}

/// packages/client-runtime/src/issuePresentation.ts.
public enum IssuePresentation {
  /// A team key already includes its scope, while an issue number needs its repository.
  public static func displayKey(_ issue: JSON) -> String {
    let (scope, key) = (issue["scope"]?.string ?? "", issue["displayKey"]?.string ?? "")
    return key.hasPrefix("\(scope)-") ? key : "\(scope) \(key)"
  }

  /// An event kind this app does not know reads as its own name.
  public static func eventSentence(_ event: JSON) -> String {
    let detail = event["detail"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    switch event["kind"]?.string {
    case "closed":
      guard let detail else { return "closed this" }
      let words = detail.replacing(/[-_]+/, with: " ").trimmingCharacters(in: .whitespaces)
      return "closed this as \(words.lowercased())"
    case "reopened": return "reopened this"
    case "labeled": return detail.map { "added the \($0) label" } ?? "added a label"
    case "unlabeled": return detail.map { "removed the \($0) label" } ?? "removed a label"
    case "assigned": return detail.map { "assigned \($0)" } ?? "assigned someone"
    case "unassigned": return detail.map { "unassigned \($0)" } ?? "unassigned someone"
    case "renamed": return detail.map { "renamed this to “\($0)”" } ?? "renamed this"
    case "referenced": return detail.map { "referenced this from \($0)" } ?? "referenced this"
    case "state-changed": return detail.map { "moved this to \($0)" } ?? "changed the state"
    case let kind: return (kind ?? "changed this").replacingOccurrences(of: "-", with: " ")
    }
  }

  /// `issueWriteAccess`: the session's write scope, the issue being in a project's own scope, what
  /// the tracker can do at all, and what it grants this account.
  public struct Access: Equatable, Sendable {
    public var blocked: String?
    public var comment = false
    public var edit = false
    public var labels = false
    public var assignees = false
    public var react = false
    /// The states the issue can move to; empty when the viewer may not move it.
    public var states: [String] = []

    public init() {}
  }

  public static func access(_ detail: JSON, canWrite: Bool) -> Access {
    var access = Access()
    guard canWrite else {
      access.blocked = "Writing to this tracker needs the source-control write scope."
      return access
    }
    guard detail["writable"]?.bool == true else {
      access.blocked = "This issue is outside every project's own scope, so it is read-only here."
      return access
    }
    let may = { (action: String) in
      detail["capabilities"]?[action]?.bool == true && detail["viewerPermissions"]?[action]?.bool == true
    }
    access.comment = may("comment")
    access.edit = may("edit")
    access.labels = may("labels")
    access.assignees = may("assignees")
    access.react = detail["capabilities"]?["reactions"]?.bool == true
    if detail["viewerPermissions"]?["setState"]?.bool == true {
      let current = detail["state"]?["name"]?.string
      access.states = (detail["states"]?.array ?? []).compactMap { $0["name"]?.string }.filter { $0 != current }
    }
    return access
  }
}

/// packages/client-runtime/src/issueSelection.ts. A write replaces the whole set, so a picker's
/// picks become one write when it closes; nil when they leave the issue as it is.
public enum IssueSelection {
  public static func labels(_ detail: JSON, picked: Set<String>, offered: [String]) -> [String]? {
    let held = (detail["labels"]?.array ?? []).compactMap { $0["name"]?.string }
    let next = held.filter(picked.contains) + offered.filter { picked.contains($0) && !held.contains($0) }
    return next == held ? nil : next
  }

  /// `picked` holds lowercased logins. People already assigned are written by login, the newly
  /// picked by the tracker's own id.
  public static func assignees(_ detail: JSON, picked: Set<String>, offered: [JSON]) -> [String]? {
    let held = (detail["assignees"]?.array ?? []).compactMap { $0["login"]?.string }
    let known = Set(held.map { $0.lowercased() })
    let added = offered.compactMap { person -> String? in
      guard let login = person["login"]?.string?.lowercased(), picked.contains(login), !known.contains(login) else { return nil }
      return person["id"]?.string
    }
    let next = held.filter { picked.contains($0.lowercased()) } + added
    return next == held ? nil : next
  }
}

/// contracts auth.ts `sessionGrantsScope`, over `GET /api/auth/session`.
public enum SessionGrant {
  private static let legacyParents = [
    "filesystem:read": "orchestration:read", "diagnostics:read": "orchestration:read",
    "settings:write": "orchestration:operate", "providers:manage": "orchestration:operate",
    "environment:maintain": "orchestration:operate", "preview:operate": "orchestration:operate",
    "source-control:write": "orchestration:operate", "filesystem:write": "orchestration:operate",
    "terminal:read": "terminal:operate",
  ]

  public static func allows(_ session: JSON, scope: String) -> Bool {
    guard session["authenticated"]?.bool == true else { return false }
    if let permissions = session["permissions"]?.array { return permissions.contains(.string(scope)) }
    let scopes = session["scopes"]?.array ?? []
    if scopes.contains(.string(scope)) { return true }
    if session["auth"]?["serverUpdateScope"]?.string != nil { return false }
    return legacyParents[scope].map { scopes.contains(.string($0)) } ?? false
  }
}
