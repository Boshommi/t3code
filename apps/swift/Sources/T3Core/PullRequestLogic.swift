import Foundation

func strings(_ value: JSON?) -> [String] { (value?.array ?? []).compactMap(\.string) }

func sameLogin(_ one: String?, _ other: String?) -> Bool {
  guard let one, let other else { return false }
  return one.trimmingCharacters(in: .whitespaces).lowercased() == other.trimmingCharacters(in: .whitespaces).lowercased()
}

/// What a `pullRequests.detail` answer lets the viewer do: the rules of
/// client-runtime pullRequestActions.ts, pullRequestEditing.ts, pullRequestReviewers.ts
/// and apps/web pullRequestDetail.logic.ts, checked by `harness/check-pull-request-logic.ts`.
public enum PullRequestRules {
  public static let actions = [
    "merge", "enable-auto-merge", "disable-auto-merge", "ready", "draft", "update-branch", "approve-workflows",
    "close", "reopen", "revert", "delete-branch",
  ]

  public static func mergeMethods(_ detail: JSON) -> [String] {
    strings(detail["capabilities"]?["mergeMethods"]).filter { detail["mergeCapabilities"]?[$0]?.bool == true }
  }

  public static func updateMethods(_ detail: JSON) -> [String] {
    let allowed = strings(detail["viewerPermissions"]?["updateMethods"])
    return strings(detail["capabilities"]?["updateMethods"]).filter(allowed.contains)
  }

  public static func can(_ action: String, _ detail: JSON) -> Bool {
    guard strings(detail["capabilities"]?["actions"]).contains(action),
      strings(detail["viewerPermissions"]?["actions"]).contains(action)
    else { return false }
    let state = detail["state"]?.string
    let draft = detail["isDraft"]?.bool == true
    let mergeable = !draft && detail["mergeability"]?.string != "conflicting" && !mergeMethods(detail).isEmpty
    switch action {
    case "reopen": return state == "closed"
    case "revert": return state == "merged"
    case "delete-branch": return state != "open" && detail["capabilities"]?["deleteBranch"]?.bool == true
    case _ where state != "open": return false
    case "update-branch":
      return detail["baseComparison"]?.string == "behind" && detail["mergeability"]?.string == "mergeable"
        && !updateMethods(detail).isEmpty
    case "approve-workflows": return (detail["workflowApprovalsRequired"]?.number ?? 0) > 0
    case "ready": return draft
    case "draft": return !draft
    case "merge": return mergeable
    case "enable-auto-merge": return mergeable && detail["autoMergeEnabled"]?.bool == false
    case "disable-auto-merge": return detail["autoMergeEnabled"]?.bool == true
    case "close": return true
    default: return false
    }
  }

  /// passing, failing or pending; nil without checks.
  public static func checksState(_ checks: [JSON]) -> String? {
    let statuses = Set(checks.compactMap { $0["status"]?.string })
    if checks.isEmpty { return nil }
    if !statuses.isDisjoint(with: ["failure", "cancelled"]) { return "failing" }
    return statuses.isDisjoint(with: ["pending", "action-required"]) ? "passing" : "pending"
  }

  /// The header's leading control: merged, closed, resolve, ready, auto-merge-armed, enable-auto-merge or merge.
  public static func primaryControl(_ detail: JSON, stackOwnsMerge: Bool) -> String? {
    if detail["state"]?.string == "merged" { return "merged" }
    if detail["state"]?.string == "closed" { return "closed" }
    if detail["mergeability"]?.string == "conflicting" { return "resolve" }
    if detail["isDraft"]?.bool == true { return can("ready", detail) ? "ready" : nil }
    if detail["autoMergeEnabled"]?.bool == true { return "auto-merge-armed" }
    if mergeMethods(detail).isEmpty { return nil }
    if detail["autoMergeEnabled"]?.bool == false, let checks = checksState(detail["checks"]?.array ?? []),
      checks != "passing", !stackOwnsMerge, can("enable-auto-merge", detail)
    {
      return "enable-auto-merge"
    }
    return !stackOwnsMerge && can("merge", detail) ? "merge" : nil
  }

  /// The first allowed of the candidates (current choice, project default, last used), else the host's first.
  public static func mergeMethod(_ allowed: [String], preferring candidates: [String?]) -> String {
    candidates.compactMap(\.self).first(where: allowed.contains) ?? allowed.first ?? "merge"
  }

  public static func canEdit(_ comment: JSON, _ detail: JSON) -> Bool {
    guard detail["capabilities"]?["edit"]?["comment"]?.bool == true,
      ["issue-comment", "review-comment"].contains(comment["kind"]?.string)
    else { return false }
    return comment["canEdit"]?.bool ?? sameLogin(detail["viewer"]?.string, comment["author"]?["login"]?.string)
  }

  public static func canEditMaintainerEdits(_ detail: JSON) -> Bool {
    detail["state"]?.string == "open" && detail["capabilities"]?["edit"]?["maintainerEdits"]?.bool == true
      && detail["viewerPermissions"]?["maintainerEdits"]?.bool == true && detail["maintainerCanModify"]?.bool != nil
  }

  public static func canComment(_ detail: JSON) -> Bool {
    detail["capabilities"]?["comment"]?.bool == true && detail["viewerPermissions"]?["comment"]?.bool == true
  }

  public static func canCommentInline(_ detail: JSON) -> Bool {
    detail["capabilities"]?["review"]?["inlineComment"]?.bool == true && detail["viewerPermissions"]?["comment"]?.bool == true
  }

  public static func canReply(_ detail: JSON) -> Bool {
    detail["capabilities"]?["review"]?["reply"]?.bool == true && detail["viewerPermissions"]?["comment"]?.bool == true
  }

  public static func canResolve(_ thread: JSON, _ detail: JSON) -> Bool {
    detail["capabilities"]?["review"]?["resolve"]?.bool == true && detail["viewerPermissions"]?["resolve"]?.bool == true
      && thread["canResolve"]?.bool != false
  }

  /// Verdicts the host takes and the viewer may give, approve first.
  public static func verdicts(_ detail: JSON) -> [String] {
    let allowed = strings(detail["viewerPermissions"]?["verdicts"])
    let supported = strings(detail["capabilities"]?["review"]?["verdicts"])
    return ["approve", "comment", "request-changes"].filter { allowed.contains($0) && supported.contains($0) }
  }

  public static func canSubmit(verdict: String, summary: String, comments: Int, provider: String?) -> Bool {
    let summary = !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if verdict == "request-changes", provider == "forgejo" { return summary }
    return verdict == "approve" || summary || comments > 0
  }

  public struct Reviewer: Equatable, Identifiable, Sendable {
    public let login: String?
    /// APPROVED, CHANGES_REQUESTED or COMMENTED.
    public let state: String
    /// Commits came after the review.
    public let outdated: Bool
    public let id: String
  }

  /// `pullRequestReviewerEntries`: each reviewer's standing verdict.
  public static func reviewers(_ activity: JSON?) -> [Reviewer] {
    var verdicts: [(key: String, review: JSON, state: String)] = []
    var comments: [(key: String, review: JSON, state: String)] = []
    func keep(_ list: inout [(key: String, review: JSON, state: String)], _ entry: (key: String, review: JSON, state: String)) {
      guard let index = list.firstIndex(where: { $0.key == entry.key }) else { return list.append(entry) }
      if time(entry.review["createdAt"]) >= time(list[index].review["createdAt"]) { list[index] = entry }
    }
    for review in activity?["comments"]?.array ?? [] where review["kind"]?.string == "review" {
      let state = (review["reviewState"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        .replacingOccurrences(of: "-", with: "_")
      guard ["APPROVED", "CHANGES_REQUESTED", "DISMISSED", "COMMENTED"].contains(state) else { continue }
      let key = review["author"]?["login"]?.string?.lowercased() ?? "ghost:\(review.id ?? "")"
      if state == "COMMENTED" { keep(&comments, (key, review, state)) } else { keep(&verdicts, (key, review, state)) }
    }
    let newest = (activity?["commits"]?.array ?? []).map { time($0["committedDate"]) }.max() ?? -.infinity
    var entries: [(key: String, reviewer: Reviewer)] = []
    for (key, review, state) in verdicts where state != "DISMISSED" {
      let confirmed = review["approvalConfirmed"]?.bool
      if confirmed == false { continue }
      entries.append((key, Reviewer(
        login: review["author"]?["login"]?.string, state: state,
        outdated: confirmed == nil && time(review["createdAt"]) < newest, id: review.id ?? key)))
    }
    for login in (activity?["currentApprovers"]?.array ?? []).compactMap({ $0["login"]?.string }) {
      let entry = (key: login.lowercased(), reviewer: Reviewer(login: login, state: "APPROVED", outdated: false, id: "approver:\(login)"))
      if let index = entries.firstIndex(where: { $0.key == entry.key }) { entries[index] = entry } else { entries.append(entry) }
    }
    for (key, review, state) in comments
    where !verdicts.contains(where: { $0.key == key }) && !entries.contains(where: { $0.key == key }) {
      entries.append((key, Reviewer(login: review["author"]?["login"]?.string, state: state, outdated: false, id: review.id ?? key)))
    }
    return entries.map(\.reviewer)
  }

  /// approve, approved, or nil when the header offers no approval.
  public static func viewerReview(_ detail: JSON, _ activity: JSON?) -> String? {
    guard let activity, activity["commentsTruncated"]?.bool != true || activity["currentApprovers"] != nil,
      detail["state"]?.string == "open", detail["isDraft"]?.bool != true, verdicts(detail).contains("approve"),
      let viewer = detail["viewer"]?.string, !sameLogin(viewer, detail["author"]?["login"]?.string)
    else { return nil }
    let own = reviewers(activity).first { sameLogin($0.login, viewer) && $0.state != "COMMENTED" }
    return own?.state == "APPROVED" && own?.outdated == false ? "approved" : "approve"
  }

  static func time(_ iso: JSON?) -> Double { iso?.string.flatMap(Sidebar.parse) ?? 0 }

  // MARK: Checks

  public static func groupedChecks(_ checks: [JSON]) -> (attention: [JSON], running: [JSON], completed: [JSON]) {
    let with = { (statuses: Set<String>) in checks.filter { statuses.contains($0["status"]?.string ?? "") } }
    let known: Set<String> = ["failure", "cancelled", "action-required", "pending", "success", "skipped", "neutral"]
    return (
      with(["failure", "cancelled", "action-required"]), with(["pending"]),
      // A status this version does not know still has to show somewhere.
      with(["success", "skipped", "neutral"]) + checks.filter { !known.contains($0["status"]?.string ?? "") }
    )
  }

  /// `describePullRequestChecks`.
  public static func describe(_ checks: [JSON]) -> String {
    if checks.isEmpty { return "No checks reported" }
    let count = { (statuses: Set<String>) in checks.count { statuses.contains($0["status"]?.string ?? "") } }
    let (failed, pending) = (count(["failure", "cancelled"]), count(["pending"]))
    let (action, passed, total) = (count(["action-required"]), count(["success"]), checks.count)
    var parts: [String] = []
    if pending > 0 { parts.append("\(pending) of \(total) running") }
    if action > 0 { parts.append("\(action) of \(total) awaiting action") }
    if failed > 0 { parts.append(parts.isEmpty ? "\(failed) of \(total) failing" : "\(failed) failed") }
    if parts.isEmpty { return passed == total ? "All checks passed" : "\(passed) of \(total) passing" }
    return parts.joined(separator: " · ")
  }

  // MARK: Reactions

  public static let reactions: [(content: String, emoji: String, name: String)] = [
    ("thumbs-up", "👍", "thumbs up"), ("thumbs-down", "👎", "thumbs down"), ("laugh", "😄", "laugh"),
    ("hooray", "🎉", "hooray"), ("confused", "😕", "confused"), ("heart", "❤️", "heart"),
    ("rocket", "🚀", "rocket"), ("eyes", "👀", "eyes"),
  ]

  public static func canReact(_ detail: JSON, commentKind: String?) -> Bool {
    guard detail["capabilities"]?["reactions"]?.bool == true else { return false }
    let provider = detail["provider"]?.string ?? ""
    guard let commentKind else { return provider != "bitbucket-data-center" }
    return commentKind != "review" || !["gitcafe", "gitlab", "bitbucket-data-center"].contains(provider)
  }

  /// "You, ana and 2 others reacted with rocket emoji".
  public static func reactionTooltip(_ reaction: JSON) -> String {
    let count = reaction["count"]?.int ?? 0
    var names = strings(reaction["actors"])
    if reaction["viewerHasReacted"]?.bool == true, names.count < count { names.insert("You", at: 0) }
    var parts = Array(names.prefix(min(3, count)))
    let others = max(0, count - parts.count)
    if others > 0 { parts.append(parts.isEmpty ? "\(others) \(others == 1 ? "person" : "people")" : "\(others) other\(others == 1 ? "" : "s")") }
    let joined = parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + (parts.count > 2 ? ", and " : " and ") + parts[parts.count - 1]
    let content = reaction["content"]?.string ?? ""
    return "\(joined) reacted with \(reactions.first { $0.content == content }?.name ?? content) emoji"
  }

  // MARK: Failures

  /// The host's own words without the operation prefix, short enough for a line or two.
  public static func failure(_ message: String, hint: String) -> String {
    let text = message.replacingOccurrences(
      of: #"^(?:Pull request|Issue) operation \w+ failed:\s*"#, with: "", options: .regularExpression
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let noise = #"(?i)^(?:(?:GitHub|GitLab|Bitbucket Data Center|Bitbucket|Azure DevOps|Forgejo|Gitea)?\s*(?:cli|api)?\s*(?:command\s*)?failed\.?|exited? with (?:code|status) \d+\.?|unknown error\.?)?$"#
    if text.range(of: noise, options: .regularExpression) != nil { return hint }
    return text.count > 320 ? String(text.prefix(319)) + "…" : text
  }
}

/// A native stack (`pullRequests.stack`) and what acting on one layer covers
/// (client-runtime pullRequestStack.ts, PullRequestStackMenu.tsx).
public struct PullRequestStack: Equatable, Sendable {
  public struct Head: Equatable, Sendable {
    public let number: Int
    public let sha: String
    public init(number: Int, sha: String) {
      self.number = number
      self.sha = sha
    }
  }

  public struct Layer: Equatable, Identifiable, Sendable {
    public let number: Int
    public let title: String?
    public let isDraft: Bool
    public let headSha: String?
    public let headBranch: String
    public let state: String
    public var id: Int { number }
  }

  public let number: Int
  public let base: String
  public let layers: [Layer]

  public init?(_ json: JSON) {
    guard let number = json["number"]?.int, let layers = json["layers"]?.array else { return nil }
    self.number = number
    base = json["base"]?.string ?? ""
    self.layers = layers.compactMap { layer in
      layer["number"]?.int.map {
        Layer(
          number: $0, title: layer["title"]?.string, isDraft: layer["isDraft"]?.bool == true,
          headSha: layer["headSha"]?.string, headBranch: layer["headBranch"]?.string ?? "", state: layer["state"]?.string ?? "")
      }
    }
  }

  private static func heads(_ layers: [Layer]) -> [Head] { layers.compactMap { layer in layer.headSha.map { Head(number: layer.number, sha: $0) } } }

  /// The unmerged layers a merge through `number` lands, and why it cannot
  /// (not-in-stack, no-open-layers, closed-layers, draft-layers, missing-revisions).
  public func mergeScope(_ number: Int) -> (layers: [Layer], heads: [Head], blocker: String?) {
    guard let index = layers.firstIndex(where: { $0.number == number }) else { return ([], [], "not-in-stack") }
    let scope = layers[...index].filter { $0.state != "merged" }
    let heads = Self.heads(scope)
    let blocker =
      layers[index].state != "open" || scope.isEmpty
      ? "no-open-layers"
      : scope.contains { $0.state != "open" }
        ? "closed-layers"
        : scope.contains(where: \.isDraft) ? "draft-layers" : heads.count != scope.count ? "missing-revisions" : nil
    return (scope, heads, blocker)
  }

  /// A rebase runs from the top layer over every unmerged one; nil when it cannot.
  public var rebase: (target: Int, heads: [Head])? {
    let unmerged = layers.filter { $0.state != "merged" }
    let heads = Self.heads(unmerged)
    guard let top = layers.last, top.headSha != nil, !unmerged.isEmpty, heads.count == unmerged.count,
      !unmerged.contains(where: { $0.state != "open" })
    else { return nil }
    return (top.number, heads)
  }
}

/// How a pull request list is grouped, narrowed and ordered (apps/web pullRequestList.logic.ts).
public enum PullRequestRows {
  /// `scorePullRequestMatch` at its lowest: nothing in the title, number, branch, author or repository matches.
  public static func matchedElsewhere(_ entry: JSON, _ query: String) -> Bool {
    func fold(_ text: String?) -> String {
      (text ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
    }
    let needle = fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty, "\(entry["number"]?.int ?? 0)" != (needle.hasPrefix("#") ? String(needle.dropFirst()) : needle) else { return false }
    let title = fold(entry["title"]?.string)
    if needle.split(whereSeparator: \.isWhitespace).contains(where: title.contains) { return false }
    return ![entry["headBranch"]?.string, entry["author"]?["login"]?.string, entry["repository"]?.string]
      .contains { fold($0).contains(needle) }
  }

  public struct Group: Identifiable, Sendable {
    public let id: String
    public let title: String
    public var entries: [JSON]
  }

  public static func key(_ entry: JSON) -> String {
    "\(entry["host"]?.string?.lowercased() ?? "")/\(entry["repository"]?.string?.lowercased() ?? "")#\(entry["number"]?.int ?? 0)"
  }

  static func viewer(_ entry: JSON, _ viewers: JSON?) -> String? {
    entry["viewer"]?.string ?? viewers?[entry["host"]?.string ?? ""]?.string
  }

  public static func authored(_ entry: JSON, viewers: JSON?) -> Bool {
    sameLogin(viewer(entry, viewers), entry["author"]?["login"]?.string)
  }

  /// Authored, review requested and others; one untitled group when the list is already one of them.
  public static func groups(_ entries: [JSON], viewers: JSON?, involvement: String) -> [Group] {
    if involvement != "all" { return [Group(id: "others", title: "", entries: entries)] }
    var buckets: [String: [JSON]] = [:]
    for entry in entries {
      let bucket =
        authored(entry, viewers: viewers) ? "authored" : entry["viewerReviewRequested"]?.bool == true ? "reviewRequested" : "others"
      buckets[bucket, default: []].append(entry)
    }
    return [("authored", "Authored"), ("reviewRequested", "Review requested"), ("others", "Others")].compactMap { id, title in
      buckets[id].map { Group(id: id, title: title, entries: $0) }
    }
  }

  public static func matches(_ entry: JSON, _ filters: PullRequestFilters, viewers: JSON?) -> Bool {
    let labels = Set((entry["labels"]?.array ?? []).compactMap { $0["name"]?.string }.map(PullRequestQuery.labelKey))
    let holds = { (label: String) in labels.contains(PullRequestQuery.labelKey(label)) }
    if let draft = filters.draft, (entry["isDraft"]?.bool == true) != (draft == "only") { return false }
    if let review = filters.review, (entry["reviewDecision"]?.string ?? "none") != review { return false }
    if let checks = filters.checks, let state = entry["checksState"]?.string, state != checks { return false }
    if !filters.labels.allSatisfy({ $0.contains(where: holds) }) || filters.excludedLabels.contains(where: holds) { return false }
    if let author = filters.author {
      let isViewer = ["me", "@me"].contains(author.lowercased())
      guard let wanted = isViewer ? viewer(entry, viewers) : author else { return true }
      return sameLogin(wanted, entry["author"]?["login"]?.string)
    }
    return true
  }

  static func readinessTier(_ entry: JSON) -> Int {
    if entry["mergeability"]?.string == "conflicting" { return 4 }
    if entry["state"]?.string != "open" { return 3 }
    if entry["isDraft"]?.bool == true || entry["checksState"]?.string != "passing" { return 2 }
    return entry["reviewDecision"]?.string == "approved" ? 0 : 1
  }

  static func authorPriority(_ entry: JSON) -> Int {
    if entry["state"]?.string != "open" { return 6 }
    if entry["mergeability"]?.string == "conflicting" { return 0 }
    if entry["reviewDecision"]?.string == "changes-requested" { return 1 }
    if entry["checksState"]?.string == "failing" { return 2 }
    if entry["isDraft"]?.bool == true { return 3 }
    return entry["checksState"]?.string == "passing" && entry["reviewDecision"]?.string == "approved" ? 5 : 4
  }

  /// `sort`: ready, blocked, updated, newest, oldest, largest or smallest. A search keeps the host's own ranking
  /// for the modes that judge status.
  public static func sorted(_ groups: [Group], by sort: String, searching: Bool, involvement: String = "all") -> [Group] {
    if sort == "updated" || (searching && (sort == "ready" || sort == "blocked")) { return groups }
    return groups.map { group in
      let role = group.id == "others" ? involvement : group.id == "authored" ? "authored" : "reviewing"
      if sort == "blocked", role == "all" { return group }
      // Lower keys first; the index keeps equal rows in place.
      let ranked = group.entries.enumerated().map { index, entry -> (keys: [Double], index: Int, entry: JSON) in
        let size = (entry["additions"]?.number ?? 0) + (entry["deletions"]?.number ?? 0)
        let (updated, created) = (PullRequestRules.time(entry["updatedAt"]), PullRequestRules.time(entry["createdAt"]))
        let keys: [Double] =
          switch sort {
          case "ready": [Double(readinessTier(entry)), size > 0 ? 0 : 1, size, -updated]
          case "blocked": [role == "authored" ? Double(authorPriority(entry)) : entry["state"]?.string == "open" ? 0 : 1, -updated]
          case "newest": [created > 0 ? 0 : 1, -created, -updated]
          case "oldest": [created > 0 ? 0 : 1, created, -updated]
          case "largest": [size > 0 ? 0 : 1, -size, -updated]
          case "smallest": [size > 0 ? 0 : 1, size, -updated]
          default: []
          }
        return (keys, index, entry)
      }.sorted { left, right in
        for (a, b) in zip(left.keys, right.keys) where a != b { return a < b }
        return left.index < right.index
      }
      var result = group
      result.entries = ranked.map(\.entry)
      return result
    }
  }
}

/// The `@login`, `#123` or `!123` being typed in a pull request composer
/// (packages/shared/src/pullRequestComposerTrigger.ts). Ranges count UTF-16 units, as `NSTextView` does.
public struct PullRequestTrigger: Equatable, Sendable {
  public let sigil: String
  public let query: String
  public let range: NSRange

  private static let token = try! NSRegularExpression(
    pattern: #"\A(?:(\(*)@([\p{L}\p{N}_][\p{L}\p{M}\p{N}_.-]*)?|([#!])([\p{L}\p{N}_-][\p{L}\p{M}\p{N}_-]*)?)\z"#)
  private static let boundary = try! NSRegularExpression(
    pattern: #"[\s\x{FEFF}]|(?=[\x{3000}-\x{303F}\x{FF00}-\x{FFEF}\x{060C}\x{061B}\x{061F}\x{06D4}])[\p{P}\p{S}]"#)

  private static func isBoundary(_ unit: unichar) -> Bool {
    let text = NSString(characters: [unit], length: 1) as String
    return boundary.firstMatch(in: text, range: NSRange(location: 0, length: 1)) != nil
  }

  /// `sigils` are the ones this host completes ("@", "#", "!").
  public static func detect(_ text: String, cursor: Int, sigils: Set<String>) -> PullRequestTrigger? {
    let source = text as NSString
    let end = max(0, min(source.length, cursor))
    let next = end < source.length ? source.character(at: end) : nil
    let closes = next == 0x29
    if let next, !closes, !isBoundary(next) { return nil }
    var start = end
    while start > 0, !isBoundary(source.character(at: start - 1)) { start -= 1 }
    let word = source.substring(with: NSRange(location: start, length: end - start))
    guard let match = token.firstMatch(in: word, range: NSRange(location: 0, length: end - start)) else { return nil }
    let part = { (index: Int) -> String in
      let range = match.range(at: index)
      return range.location == NSNotFound ? "" : (word as NSString).substring(with: range)
    }
    if case let sigil = part(3), !sigil.isEmpty {
      guard !closes, sigils.contains(sigil) else { return nil }
      return PullRequestTrigger(sigil: sigil, query: part(4), range: NSRange(location: start, length: end - start))
    }
    guard sigils.contains("@") else { return nil }
    let opened = part(1).utf16.count
    return PullRequestTrigger(sigil: "@", query: part(2), range: NSRange(location: start + opened, length: end - start - opened))
  }

  /// `text` with the trigger replaced, and where the caret goes.
  public func inserting(_ replacement: String, into text: String) -> (text: String, cursor: Int) {
    let source = text as NSString
    let end = NSMaxRange(range)
    let next = end < source.length ? source.character(at: end) : nil
    let spaced = next == 0x20 || next == 0x09
    let punctuated = next.map { $0 == 0x29 || (Self.isBoundary($0) && !CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar($0) ?? " ")) } ?? false
    let inserted = spaced || punctuated ? replacement : replacement + " "
    return (
      source.replacingCharacters(in: range, with: inserted),
      range.location + (inserted as NSString).length + (spaced ? 1 : 0)
    )
  }

  /// Up to eight host answers still matching what is typed now.
  public func completions(_ options: JSON) -> [(token: String, title: String)] {
    func fold(_ text: String) -> String {
      text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
    }
    let needle = fold(query)
    if sigil == "@" {
      return (options["authors"]?.array ?? []).compactMap { actor in
        guard let login = actor["login"]?.string else { return nil }
        let name = actor["name"]?.string
        guard needle.isEmpty || fold(login).contains(needle) || fold(name ?? "").contains(needle) else { return nil }
        return (token: "@\(login)", title: name == nil || name == login ? "" : name ?? "")
      }.prefix(8).map(\.self)
    }
    let digits = needle.allSatisfy(\.isNumber) ? String(needle.drop { $0 == "0" }) : needle
    return (options["references"]?.array ?? []).compactMap { candidate in
      guard let reference = candidate["reference"]?.string, reference.hasPrefix(sigil) else { return nil }
      let title = candidate["title"]?.string ?? ""
      guard needle.isEmpty || "\(candidate["number"]?.int ?? 0)".hasPrefix(digits) || fold(title).contains(needle) else { return nil }
      return (token: reference, title: title)
    }.prefix(8).map(\.self)
  }
}
