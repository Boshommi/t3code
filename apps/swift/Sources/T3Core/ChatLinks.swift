import Foundation

/// A link in an answer that names a file on the environment's host, such as
/// `src/app.ts:12`, `/repo/a.md#L3` or `file:///repo/a.md`.
public struct ChatFileLink: Equatable, Sendable {
  /// Absolute on the host.
  public let path: String
  public let line: Int?
  public let column: Int?
  let cwd: String

  public init?(_ href: String, cwd: String) {
    var text = href
    if text.lowercased().hasPrefix("file://") {
      text = String(text.dropFirst(7))
      if text.hasPrefix("localhost/") { text = String(text.dropFirst(9)) }
      guard text.hasPrefix("/") else { return nil }
      // file:///C:/repo names the drive, not a folder called "C:".
      if text.firstMatch(of: /^\/[A-Za-z]:[\\\/]/) != nil { text.removeFirst() }
    } else if text.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:\/\//) != nil
      || text.firstMatch(of: /^(?:mailto|tel|data|javascript|about|blob|sms):/.ignoresCase()) != nil
    {
      return nil
    }
    guard !text.isEmpty, !text.hasPrefix("#"), !text.hasPrefix("//") else { return nil }
    var (line, column): (Int?, Int?) = (nil, nil)
    if let match = text.firstMatch(of: /#L(\d+)(?:C(\d+))?(?:-L?\d+(?:C\d+)?)?$/) {
      (line, column) = (Int(match.1), match.2.flatMap { Int($0) })
      text = String(text[..<match.range.lowerBound])
    } else if let match = text.firstMatch(of: /:(\d+)(?::(\d+))?(?:-\d+)?$/) {
      (line, column) = (Int(match.1), match.2.flatMap { Int($0) })
      text = String(text[..<match.range.lowerBound])
    }
    text = text.removingPercentEncoding ?? text
    // A bare word is a broken web link more often than a file without an extension.
    guard !text.isEmpty, text.contains("/") || text.contains("\\") || text.contains(".") else { return nil }
    let absolute = text.hasPrefix("/") || text.hasPrefix("~/") || text.firstMatch(of: /^[A-Za-z]:[\\\/]/) != nil
    guard absolute || !cwd.isEmpty else { return nil }
    path = absolute ? text : Self.join(cwd, text)
    (self.line, self.column, self.cwd) = (line, column, cwd)
  }

  /// What `shell.openInEditor` takes: the path with its position.
  public var target: String {
    guard let line else { return path }
    return column.map { "\(path):\(line):\($0)" } ?? "\(path):\(line)"
  }

  /// Nil outside the thread's folder.
  public var relativePath: String? {
    let root = cwd.hasSuffix("/") ? cwd : cwd + "/"
    return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : nil
  }

  private static func join(_ cwd: String, _ relative: String) -> String {
    var parts = cwd.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    if parts.last == "" { parts.removeLast() }
    for part in relative.split(separator: "/") where part != "." {
      if part == "..", parts.count > 1 { parts.removeLast() } else { parts.append(String(part)) }
    }
    return parts.joined(separator: "/")
  }
}

/// packages/shared/src/threadLinks.ts: a link that opens a thread from anywhere.
public enum ThreadLink {
  static let hosted = "https://app.t3.codes/threads/"
  private static let allowed = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

  /// `hostedThreadLink`.
  public static func url(environmentId: String, threadId: String) -> String {
    hosted + [environmentId, threadId].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
  }

  /// `parseThreadLinkHref`: no environment means the message's own.
  public static func parse(_ href: String) -> (environmentId: String?, threadId: String)? {
    if href.hasPrefix("t3-thread://v1/") {
      let id = String(href.dropFirst(15))
      return id.isEmpty ? nil : (nil, id)
    }
    guard let prefix = [hosted, "t3-thread://v2/"].first(where: href.hasPrefix) else { return nil }
    let ids = href.dropFirst(prefix.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    guard ids.count == 2, ids.allSatisfy({ !$0.isEmpty }) else { return nil }
    guard prefix == hosted else { return (ids[0], ids[1]) }
    guard let environment = ids[0].removingPercentEncoding, let thread = ids[1].removingPercentEncoding else { return nil }
    return (environment, thread)
  }
}

/// packages/shared/src/composerContextReferences.ts: `[label](t3-context://v1/kind/id)`
/// in a prompt stands for a record sent with it.
public struct ContextReference: Equatable, Sendable {
  public let kind: String
  public let id: String
  public let label: String

  public enum Part: Equatable, Sendable {
    case text(String)
    case reference(ContextReference)
  }

  public static func parts(of prompt: String) -> [Part] {
    guard prompt.contains("](t3-context://v1/") else { return prompt.isEmpty ? [] : [.text(prompt)] }
    var parts: [Part] = []
    var from = prompt.startIndex
    for match in prompt.matches(of: /!?\[([^\[\]\n]{0,512})\]\(t3-context:\/\/v1\/([a-z][a-z0-9-]{0,39})\/([A-Za-z0-9_-]{1,128})\)/) {
      if match.range.lowerBound > from { parts.append(.text(String(prompt[from..<match.range.lowerBound]))) }
      parts.append(.reference(ContextReference(kind: String(match.2), id: String(match.3), label: String(match.1))))
      from = match.range.upperBound
    }
    if from < prompt.endIndex { parts.append(.text(String(prompt[from...]))) }
    return parts
  }
}
