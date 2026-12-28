import Foundation

/// `PullRequestListFilters`.
public struct PullRequestFilters: Equatable, Sendable {
  /// only or hide.
  public var draft: String?
  /// approved, changes-requested, review-required or none.
  public var review: String?
  /// passing or failing.
  public var checks: String?
  /// Every group must match; any label in a group does.
  public var labels: [[String]] = []
  public var excludedLabels: [String] = []
  public var author: String?
  /// Two different logins were typed: the contract carries one, so none is named,
  /// but the typed ones still outrank the menu's.
  public var authorConflict = false

  public init() {}

  public init(draft: String? = nil, review: String? = nil, checks: String? = nil, author: String? = nil, labels: [String] = []) {
    self.draft = draft
    self.review = review
    self.checks = checks
    self.author = author
    self.labels = labels.map { [$0] }
  }

  public var isEmpty: Bool { payload == nil }

  /// Within the request's limits of ten label groups and ten exclusions.
  public var payload: JSON? {
    var fields: [String: JSON] = [:]
    if let draft { fields["draft"] = .string(draft) }
    if let review { fields["review"] = .string(review) }
    if let checks { fields["checks"] = .string(checks) }
    if let author { fields["author"] = .string(author) }
    if !labels.isEmpty { fields["labels"] = .array(labels.prefix(10).map { .array($0.map(JSON.string)) }) }
    if !excludedLabels.isEmpty { fields["excludedLabels"] = .array(excludedLabels.prefix(10).map(JSON.string)) }
    return fields.isEmpty ? nil : .object(fields)
  }

  /// `combinePullRequestFilters`: typed qualifiers outrank the menu's, and label groups from both apply.
  public func combined(typed: PullRequestFilters) -> PullRequestFilters {
    var result = self
    result.draft = typed.draft ?? draft
    result.review = typed.review ?? review
    result.checks = typed.checks ?? checks
    result.author = typed.authorConflict ? nil : typed.author ?? author
    result.authorConflict = typed.authorConflict
    result.labels = PullRequestQuery.unique(labels + typed.labels, by: PullRequestQuery.groupKey)
    result.excludedLabels = PullRequestQuery.unique(excludedLabels + typed.excludedLabels, by: PullRequestQuery.labelKey)
    return result
  }
}

/// packages/client-runtime/src/pullRequestQuery.ts `parsePullRequestQuery`,
/// checked against it by `harness/check-pull-request-logic.ts`.
public enum PullRequestQuery {
  private static let reviewValues = [
    "approved": "approved", "changes_requested": "changes-requested", "changes-requested": "changes-requested",
    "required": "review-required", "review-required": "review-required", "none": "none",
  ]
  private static let checksValues = ["success": "passing", "passing": "passing", "failure": "failing", "failing": "failing"]
  private static let ignored = Set(
    """
    archived assignee base closed commenter comments created head in interactions involves
    language linked mentions merged milestone no org project reactions repo review-involves
    review-requested reviewed-by sort state team team-review-requested
    team-review-requested-user updated user user-review-requested
    """.split(whereSeparator: \.isWhitespace).map(String.init))

  // `\"` escapes a quote unless a space, comma or the end follows.
  private static let quoted = #""((?:[^"\\]|\\"(?![\s,]|\z)|\\)*)""#
  private static let token = regex(#"(?:[^\s"]|\#(quoted))+"#)
  private static let phrase = regex(#"\A\#(quoted)\z"#)
  private static let quotedOrStray = regex(#"\#(quoted)|""#)
  private static let listItem = regex(#"(?:[^,"]|\#(quoted))+"#)
  private static let qualifier = regex(#"\A(-?)([A-Za-z][A-Za-z0-9_-]*):([^\n\r\u2028\u2029]*)\z"#)

  private static func regex(_ pattern: String) -> NSRegularExpression {
    // The patterns are literals, checked by the harness.
    try! NSRegularExpression(pattern: pattern)
  }

  private static func matches(_ regex: NSRegularExpression, _ text: String) -> [NSTextCheckingResult] {
    regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
  }

  private static func bounded(_ value: String) -> String {
    value.utf16Prefix(200).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func value(_ raw: String) -> String {
    let source = raw as NSString
    var result = ""
    var end = 0
    for match in matches(quotedOrStray, raw) {
      result += source.substring(with: NSRange(location: end, length: match.range.location - end))
      let inner = match.range(at: 1)
      if inner.location != NSNotFound {
        result += source.substring(with: inner).replacingOccurrences(of: #"\""#, with: "\"")
      }
      end = NSMaxRange(match.range)
    }
    return (result + source.substring(from: end)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func list(_ raw: String) -> [String] {
    matches(listItem, raw).map { value((raw as NSString).substring(with: $0.range)) }.filter { !$0.isEmpty }
  }

  private static func names(_ values: [String]) -> [String] {
    Array(unique(values.map(bounded).filter { !$0.isEmpty }, by: labelKey).prefix(10))
  }

  static func labelKey(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
  static func groupKey(_ group: [String]) -> [String] { Set(group.map(labelKey)).sorted() }

  static func unique<T, Key: Hashable>(_ values: [T], by key: (T) -> Key) -> [T] {
    var seen = Set<Key>()
    return values.filter { seen.insert(key($0)).inserted }
  }

  private static func authorKey(_ login: String) -> String {
    let login = login.lowercased()
    return login == "@me" ? "me" : login
  }

  /// The search text left once the qualifiers it names are taken out.
  public static func parse(_ raw: String) -> (text: String, filters: PullRequestFilters) {
    var text: [String] = []
    var filters = PullRequestFilters()
    for match in matches(token, raw) {
      let word = (raw as NSString).substring(with: match.range)
      if !take(word, &filters) {
        let words = matches(phrase, word).isEmpty ? word : value(word)
        if !words.isEmpty { text.append(words) }
      }
    }
    filters.labels = Array(unique(filters.labels, by: groupKey).prefix(10))
    filters.excludedLabels = Array(unique(filters.excludedLabels, by: labelKey).prefix(10))
    return (bounded(text.joined(separator: " ")), filters)
  }

  private static func keepLabels(_ values: [String], _ negated: Bool, _ filters: inout PullRequestFilters) -> Bool {
    let found = names(values)
    if found.isEmpty { return false }
    if negated { filters.excludedLabels += found } else { filters.labels.append(found) }
    return true
  }

  /// True when `word` is a qualifier, applied or knowingly dropped; false searches it as text.
  private static func take(_ word: String, _ filters: inout PullRequestFilters) -> Bool {
    guard let match = matches(qualifier, word).first else { return false }
    let part = { (index: Int) in (word as NSString).substring(with: match.range(at: index)) }
    let (negated, name, raw) = (part(1) == "-", part(2), part(3))
    let value = value(raw)
    guard !value.isEmpty else { return false }
    let lowered = value.lowercased()
    switch name.lowercased() {
    case "label": return keepLabels(list(raw), negated, &filters)
    case "author":
      if negated { return true }
      var login = value
      // `@me` stays as typed: without a known viewer it reaches the host, which reads it as you.
      if lowered.hasPrefix("@"), lowered != "@me", let next = lowered.dropFirst().first, !next.isWhitespace, next != "@" {
        login.removeFirst()
      }
      login = bounded(login)
      if filters.authorConflict { return true }
      if let author = filters.author, authorKey(author) != authorKey(login) {
        filters.author = nil
        filters.authorConflict = true
      } else if filters.author == nil {
        filters.author = login
      }
      return true
    case "draft":
      guard lowered == "true" || lowered == "false" else { return false }
      filters.draft = (lowered == "true") != negated ? "only" : "hide"
      return true
    case "review":
      guard let review = reviewValues[lowered] else { return false }
      if !negated { filters.review = review }
      return true
    case let key where key == "status" || key == "checks":
      if key == "status", lowered == "pending" { return true }
      guard let checks = checksValues[lowered] else { return false }
      if !negated { filters.checks = checks }
      return true
    case "is":
      if lowered == "draft" { filters.draft = negated ? "hide" : "only" }
      return true
    case let key:
      if ignored.contains(key) || (!negated && key == "type" && lowered == "pr") { return true }
      if value.hasPrefix("/") || word.range(of: #"^[A-Za-z]:\\"#, options: .regularExpression) != nil { return false }
      let namespace = "\(name):"
      let labels = list(namespace + raw).enumerated()
        .map { $0 == 0 || $1.contains(":") ? $1 : namespace + $1 }.enumerated()
        .filter { $0 > 0 || $1 != namespace }.map(\.element)
      return keepLabels(labels, negated, &filters)
    }
  }
}

/// The list's remembered scope and filters, and what a saved view holds
/// (apps/web pullRequestListPreferences.ts, pullRequestSavedViews.ts).
public struct PullRequestListPreferences: Codable, Equatable, Sendable {
  /// all, reviewing or authored.
  public var involvement = "all"
  public var state = "open"
  public var projectId: String?
  public var host: String?
  public var q: String?
  public var draft: String?
  public var review: String?
  public var checks: String?
  public var author: String?
  public var labels: [String]?
  /// ready (absent), blocked, updated, newest, oldest, largest or smallest.
  public var sort: String?

  public init() {}

  public var filters: PullRequestFilters {
    PullRequestFilters(draft: draft, review: review, checks: checks, author: author, labels: labels ?? [])
  }

  public var filterCount: Int {
    [draft, review, checks, author, projectId].compactMap(\.self).count + (labels?.count ?? 0)
  }

  /// Empty values dropped and text cut to what a saved view may hold.
  public var normalized: PullRequestListPreferences {
    let text = { (value: String?) in value.flatMap { $0.isEmpty ? nil : $0.utf16Prefix(200) } }
    var result = self
    result.host = text(host)
    result.q = text(q)
    result.author = text(author)
    result.labels = labels.flatMap { $0.isEmpty ? nil : $0.prefix(10).map { $0.utf16Prefix(200) } }
    if sort == "ready" { result.sort = nil }
    return result
  }

  /// `pullRequestViewMatches`: label order does not matter.
  public func matches(_ other: PullRequestListPreferences) -> Bool {
    var (left, right) = (normalized, other.normalized)
    left.labels?.sort()
    right.labels?.sort()
    return left == right
  }
}

public struct PullRequestSavedView: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public var name: String
  public var preferences: PullRequestListPreferences

  public init(id: String = UUID().uuidString.lowercased(), name: String, preferences: PullRequestListPreferences) {
    self.id = id
    self.name = name
    self.preferences = preferences
  }

  /// Why `name` cannot be used, or nil. `id` is the view being renamed.
  public static func nameError(_ name: String, in views: [PullRequestSavedView], id: String? = nil) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return "Enter a name for this view." }
    if views.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) {
      return "A view with this name already exists."
    }
    return nil
  }
}
