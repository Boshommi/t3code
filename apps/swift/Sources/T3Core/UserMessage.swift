import Foundation

/// packages/client-runtime/src/userMessage.ts: who wrote a `user_message`
/// and what of it a reader should see.
public struct UserMessage: Equatable, Sendable {
  public enum Author: Equatable, Sendable {
    case user
    case guest(name: String)
    case automation
    case agent(threadId: String?, title: String?)
    /// Written by T3 Code itself.
    case server
  }

  /// Lines of a file quoted into the prompt.
  public struct Quote: Equatable, Sendable {
    public let path: String
    public let range: String
    public let code: String
  }

  public let author: Author
  public let text: String
  public let quotes: [Quote]
  public let modelSwitch: ModelSwitch?
  /// The provider started over without the earlier conversation.
  public let freshContext: Bool

  public struct ModelSwitch: Equatable, Sendable {
    public let from: JSON
    public let to: JSON
  }

  static let attachmentsOnly =
    "[User attached one or more files without additional text. Respond using the conversation context and the attached files.]"

  /// Reads a turn item, or a queued run's message, which has the same fields.
  public init(_ item: JSON) {
    var text = item["text"]?.string ?? ""
    let guest = item["context"]?["guest"]
    if let name = guest?["name"]?.string {
      author = .guest(name: name)
      text = guest?["text"]?.string ?? text
    } else if item["scheduledTaskId"]?.string != nil {
      author = .automation
    } else if let match = text.firstMatch(of: /^\[Triggered by schedule task: [^\r\n]+\]\r?\n\r?\n/) {
      author = .automation
      text = String(text[match.range.upperBound...])
    } else if item["createdBy"]?.string == "agent" {
      let linked = item["linkedSender"]
      author =
        item["creationSource"]?.string == "server"
        ? .server
        // A sender on a linked environment has no thread to open here.
        : .agent(threadId: linked?.object == nil ? item["senderThreadId"]?.string : nil, title: linked?["title"]?.string)
    } else {
      author = .user
    }
    if text.hasSuffix(Self.attachmentsOnly) {
      let rest = text.dropLast(Self.attachmentsOnly.count).trimmingCharacters(in: .whitespacesAndNewlines)
      if rest.isEmpty || rest.wholeMatch(of: /Ultrathink:/.ignoresCase()) != nil { text = rest }
    }
    let (body, quotes) = Self.splitQuotes(text, records: item["context"]?["records"]?.array ?? [])
    (self.text, self.quotes) = (body, quotes)
    modelSwitch = item["modelSwitch"].flatMap { change in
      guard let from = change["from"], let to = change["to"] else { return nil }
      return ModelSwitch(from: from, to: to)
    }
    freshContext = item["freshContext"]?.bool == true
  }

  /// `splitUserMessageFileQuotes`: references to file lines without a comment
  /// leave the prose and show as quotes under it.
  private static func splitQuotes(_ text: String, records: [JSON]) -> (String, [Quote]) {
    let quoted = records.filter {
      $0["kind"]?.string == "review-comment" && $0["pullRequest"] == nil
        && $0["sectionId"]?.string?.hasPrefix("file:") == true
        && ($0["text"]?.string ?? "").allSatisfy(\.isWhitespace)
    }
    guard !quoted.isEmpty else { return (text, []) }
    var quotes: [Quote] = []
    var body = ""
    var dropSpace = false
    for part in ContextReference.parts(of: text) {
      switch part {
      case .text(let value):
        body += dropSpace && value.hasPrefix(" ") && (body.isEmpty || body.hasSuffix(" ")) ? String(value.dropFirst()) : value
        dropSpace = false
      case .reference(let reference):
        guard reference.kind == "review-comment", let record = quoted.first(where: { $0["contextId"]?.string == reference.id })
        else {
          body += "[\(reference.label)](t3-context://v1/\(reference.kind)/\(reference.id))"
          dropSpace = false
          continue
        }
        quotes.append(
          Quote(
            path: record["filePath"]?.string ?? reference.label, range: record["rangeLabel"]?.string ?? "",
            code: record["diff"]?.string ?? ""))
        dropSpace = true
      }
    }
    return (body.trimmingCharacters(in: .whitespacesAndNewlines), quotes)
  }

  /// One line for a folded message or a queue entry.
  public var summary: String {
    let plain = ContextReference.parts(of: text).map {
      switch $0 {
      case .text(let text): text
      case .reference(let reference): reference.label
      }
    }.joined()
    return plain.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
  }
}

extension UserMessage.Author {
  /// Who sent it, when that was not the reader typing.
  public func label(threadTitle: (String) -> String?) -> String? {
    switch self {
    case .user: nil
    case .guest(let name): "\(name) (guest)"
    case .automation: "Automation"
    case .server: "Sent by T3 Code"
    case .agent(let threadId, let title): title ?? threadId.flatMap(threadTitle) ?? "Another agent"
    }
  }
}
