import AppKit
import SwiftUI
import T3Core

/// A row that is one line of status: a tinted symbol, a label and its detail.
struct TranscriptLine: Equatable {
  enum Tone { case quiet, warning, error }

  /// `.line` stands on its own, `.tool` folds with its turn's work, `.card` waits for the reader.
  var kind = TranscriptRow.Kind.line
  let icon: String
  let text: String
  var detail = ""
  var tone = Tone.quiet
  /// The thread its link opens.
  var threadId: String?
  var linkLabel = "Open chat"
  /// Shown under the line once the reader opens it.
  var more = ""

  /// Nil for items with a row of their own.
  init?(_ item: JSON) {
    let text = { (key: String) in item[key]?.string ?? "" }
    switch item["type"]?.string {
    case "notification":
      let source = item["source"] ?? .null
      let failed = item["outcome"]?.string == "failed"
      let first = item["threads"]?.array?.first
      self.init(
        icon: Self.sourceIcon(source["kind"]?.string), text: text("summary"), tone: failed ? .error : .quiet,
        threadId: source["childThreadId"]?.string ?? source["launchedThreadId"]?.string
          ?? ((first?["environmentId"] ?? .null).isNull ? first?["threadId"]?.string : nil),
        more: text("detail"))
    case "thread_created":
      self.init(
        icon: "plus.bubble", text: "Created thread", detail: item["title"]?.string ?? text("targetModel"),
        threadId: item["targetThreadId"]?.string)
    case "system_notice":
      let quiet = item["level"]?.string == "info"
      self.init(
        kind: item["mcpSignIn"]?["requested"]?.bool == true ? .card : .line,
        icon: quiet ? "info.circle" : "exclamationmark.triangle", text: text("message"), tone: quiet ? .quiet : .warning)
    case "error":
      let failure = TimelineNotice.failure(item) { UsageFormat.date($0).map(Self.resetTime) }
      let tone: Tone = failure.tone == .error ? .error : failure.tone == .warning ? .warning : .quiet
      // A retry that worked out folds away with the turn's other steps.
      self.init(
        kind: tone == .quiet ? .tool : .line, icon: tone == .quiet ? "arrow.clockwise" : "exclamationmark.triangle", text: failure.title, detail: failure.message,
        tone: tone)
    case "file_search":
      self.init(kind: .tool, icon: "magnifyingglass", text: "Searched files", detail: text("pattern"))
    case "web_search":
      let patterns = item["patterns"]?.array?.compactMap(\.string).joined(separator: ", ") ?? ""
      self.init(kind: .tool, icon: "globe", text: "Searched the web", detail: patterns)
    case "secret_request":
      let request = SecretRequest(item)
      self.init(
        kind: request.status == "pending" ? .card : .line, icon: "key", text: request.label, detail: request.outcome)
    case "link_request":
      self.init(link: item)
    case "handoff_request":
      self.init(handoff: item)
    case "feedback_request":
      let outcome =
        switch item["feedbackStatus"]?.string {
        case "sent": "Sent"
        case "declined": "Not sent"
        case "pending": "Waiting for an answer in the original thread"
        default: "Closed without sending"
        }
      self.init(
        kind: item["feedbackStatus"]?.string == "pending" ? .card : .line, icon: "paperplane",
        text: "Feedback for the T3 team", detail: outcome)
    default:
      return nil
    }
  }

  /// An item type newer than this app, in words rather than its wire name.
  init(unknown item: JSON) {
    let type = (item["type"]?.string ?? "update").replacingOccurrences(of: "_", with: " ")
    let label = item["title"]?.string ?? type.prefix(1).uppercased() + type.dropFirst()
    self.init(icon: "circle.dotted", text: label, detail: item["message"]?.string ?? item["summary"]?.string ?? "")
  }

  init(
    kind: TranscriptRow.Kind = .line, icon: String, text: String, detail: String = "", tone: Tone = .quiet,
    threadId: String? = nil, more: String = ""
  ) {
    (self.kind, self.icon, self.text, self.detail) = (kind, icon, text, detail)
    (self.tone, self.threadId, self.more) = (tone, threadId, more)
  }

  private init(link item: JSON) {
    let status = item["linkStatus"]?.string
    let label = item["linkedLabel"]?.string ?? item["label"]?.string
    let access = item["linkedAccess"]?.string.map { " · \($0.replacingOccurrences(of: "-", with: " "))" } ?? ""
    let outcome =
      switch status {
      case "linked": "Linked\(label.map { " \($0)" } ?? "")\(access)"
      case "declined": "Declined"
      case "failed": "Could not link\(item["failure"]?.string.map { ": \($0)" } ?? "")"
      case "pending": "Waiting for an answer in the original thread"
      default: "Request ended"
      }
    self.init(
      kind: status == "pending" ? .card : .line, icon: "link", text: "Machine link", detail: outcome,
      tone: status == "failed" ? .error : .quiet)
  }

  private init(handoff item: JSON) {
    let status = item["handoffStatus"]?.string
    let failure = item["failure"]?.string
    let outcome =
      switch status {
      case "accepted": item["acceptedLabel"]?.string.map { "Accepted for \($0)" } ?? "Accepted"
      case "declined": "Declined"
      case "pending": "Waiting in the original thread"
      default: "Closed"
      }
    self.init(
      kind: status == "pending" ? .card : .line, icon: "arrow.right.arrow.left", text: "Move to another machine",
      detail: failure.map { "\(outcome) · \($0)" } ?? outcome, tone: failure == nil ? .quiet : .error)
  }

  private static func sourceIcon(_ kind: String?) -> String {
    switch kind {
    case "delegated_task", "subagent": "arrow.triangle.branch"
    case "command": "terminal"
    case "monitor": "eye"
    default: "bell"
    }
  }

  /// Today's resets need only the time.
  private static func resetTime(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
      ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
  }

  var color: NSColor {
    switch tone {
    case .quiet: NSColor(Theme.mutedForeground)
    case .warning: NSColor(Theme.warning)
    case .error: NSColor(Theme.error)
    }
  }
}

extension TranscriptRow {
  /// The rows of `visibleTurnItems` the web shows, with what a row needs from its neighbors:
  /// a request's live state, and why T3 Code compacted unasked.
  static func visible(_ entries: [JSON], requests: [PendingRequest]) -> [TranscriptRow] {
    let pending = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    var idle: [String: String] = [:]
    var rows: [TranscriptRow] = []
    rows.reserveCapacity(entries.count)
    for entry in entries {
      guard let item = entry["item"], !isHidden(item) else { continue }
      let type = item["type"]?.string
      if type == "user_message", let reason = item["idleCompaction"]?.string {
        if let run = item["runId"]?.string { idle[run] = reason }
        continue
      }
      var row = TranscriptRow(item: item)
      if type == "compaction" {
        // Several in a row are one event to the reader; the latest has the final size.
        if let last = rows.last, last.item["type"]?.string == "compaction", last.runId == row.runId { rows.removeLast() }
        if let reason = row.runId.flatMap({ idle[$0] }) { row.title = TimelineNotice.compaction(item, idle: reason).label }
      }
      if let request = item["requestId"]?.string.flatMap({ pending[$0] }) {
        (row.request, row.kind) = (request, .card)
        var hasher = Hasher()
        hasher.combine(row.revision)
        hasher.combine(request.gone)
        row.revision = hasher.finalize()
      } else if row.kind == .card, entry["visibility"]?.string == "inherited" {
        // A fork copies the card, but only the original thread can answer it.
        row.kind = .line
      }
      rows.append(row)
    }
    return rows
  }

  private static func isHidden(_ item: JSON) -> Bool {
    switch item["type"]?.string {
    case "run_interrupt_request": true
    case "checkpoint": (item["files"]?.array ?? []).isEmpty
    case "command_execution": item["input"]?.string == "Preparing workspace"
    case "assistant_message":
      // Withdrawn before it said anything.
      item["status"]?.string == "cancelled" && (item["text"]?.string ?? "").isEmpty
        && (item["attachments"]?.array ?? []).isEmpty
    case "user_message": item["inputIntent"]?.string == "queued_turn" && item["status"]?.string == "pending"
    default: false
    }
  }
}

extension TranscriptTextBuilder {
  /// One quiet line: symbol, label, detail, and a link to the thread it is about.
  mutating func line(_ line: TranscriptLine, open: (() -> Void)? = nil, expanded: Bool = false, toggle: (() -> Void)? = nil) {
    let font = style.font(13)
    let strong = line.tone == .quiet ? muted : line.color
    let text = NSMutableAttributedString(attributedString: symbol(line.icon, color: line.color))
    text.append(
      NSAttributedString(
        string: "\u{2002}" + line.text, attributes: [.font: style.font(13, weight: .medium), .foregroundColor: strong]))
    if !line.detail.isEmpty {
      text.append(NSAttributedString(string: " · " + line.detail, attributes: [.font: font, .foregroundColor: muted]))
    }
    if let toggle {
      text.append(NSAttributedString(string: expanded ? "  ⌄" : "  ›", attributes: [.font: font, .foregroundColor: muted]))
      text.addAttribute(.link, value: link(toggle), range: NSRange(location: 0, length: text.length))
    }
    if let open {
      text.append(NSAttributedString(string: "   ", attributes: [.font: font]))
      text.append(
        NSAttributedString(
          string: line.linkLabel,
          attributes: [.font: style.font(12, weight: .medium), .foregroundColor: NSColor(Theme.primary), .link: link(open)]))
    }
    append(text, paragraph(lineSpacing: style.px(2)) { $0.headIndent = style.px(20) })
    if expanded, !line.more.isEmpty {
      space(style.px(4))
      append(line.more, font: font, color: muted, inset())
    }
  }

  /// Under a line's label, past its symbol.
  func inset() -> NSParagraphStyle {
    paragraph(lineSpacing: style.px(3)) { paragraph in
      paragraph.firstLineHeadIndent = style.px(20)
      paragraph.headIndent = style.px(20)
    }
  }

  func symbol(_ name: String, color: NSColor, size: CGFloat = 12) -> NSAttributedString {
    let attachment = NSTextAttachment()
    let configuration = NSImage.SymbolConfiguration(pointSize: size * style.zoom, weight: .medium)
      .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    else { return NSAttributedString() }
    attachment.image = image
    attachment.bounds = NSRect(x: 0, y: -style.px(2), width: image.size.width, height: image.size.height)
    let text = NSMutableAttributedString(attachment: attachment)
    text.addAttribute(.font, value: style.font(13), range: NSRange(location: 0, length: text.length))
    return text
  }
}
