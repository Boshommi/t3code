import AppKit
import SwiftUI
import T3Core

/// A `modelSwitch`, as its note under the message reads.
@MainActor enum ModelSwitchNote {
  static func text(_ change: UserMessage.ModelSwitch, providers: [ProviderOption]) -> String {
    let model = { (selection: JSON) -> (name: String, effort: String?) in
      let slug = selection["model"]?.string ?? ""
      let known = providers.first { $0.id == selection["instanceId"]?.string }?.models.first { $0.id == slug }
      let option = selection["options"]?.array?.first { ThreadView.effortOptionIds.contains($0["id"]?.string ?? "") }
      let descriptor = known?.options.first { ThreadView.effortOptionIds.contains($0.id) }
      let value = option?["value"]?.string ?? descriptor?.defaultValue.string
      return (known?.name ?? slug, descriptor?.choices?.first { $0.id == value }?.label ?? value)
    }
    let (from, to) = (model(change.from), model(change.to))
    var parts: [String] = []
    if change.from["model"] != change.to["model"] { parts.append("\(from.name) → \(to.name)") }
    if from.effort != to.effort { parts.append("\(from.effort ?? "Default") → \(to.effort ?? "Default")") }
    return parts.joined(separator: " · ")
  }
}

extension TranscriptTextBuilder {
  /// A prompt's bubble: its Markdown, with references as chips and quoted file lines as cards.
  mutating func userBubble(_ message: UserMessage, joins: (above: Bool, below: Bool) = (false, false), cite: @escaping (AssistantCitation) -> Void) {
    let pad = style.px(12)
    let widest = min(Theme.chatContentMaxWidth, style.laneWidth) * 0.8 - 2 * pad
    let source = Self.source(message.text) { citation in link { cite(citation) } }
    var probe = TranscriptTextBuilder(style: style, id: id, inset: 0)
    probe.width = widest
    probe.markdown(source, look: .prompt)
    let bounds = probe.text.boundingRect(
      with: CGSize(width: max(widest, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
    // Boxes and grids measure as wide as they may be, so only plain text narrows the bubble.
    let boxed = probe.text.containsBlocks || !probe.embeds.isEmpty
    let width = boxed ? widest : min(widest, max(bounds.width.rounded(.up) + 1, message.quotes.isEmpty ? 0 : style.px(360)))
    let key = id + "#whole"
    let folds = !boxed && message.quotes.isEmpty && bounds.height > style.px(176 + 24)
    let folded = folds && !UnwrappedCode.keys.contains(key)

    // The spare point keeps the text from wrapping; it comes out of the right padding.
    let slack: CGFloat = boxed ? 0 : 1
    let padding = NSEdgeInsets(top: pad, left: pad, bottom: pad, right: pad - slack)
    let (box, inner) = box(
      .bubble(Theme.ns(.message), radius: Theme.Radius.xl2, topRight: joins.above ? Theme.Radius.md : Theme.Radius.xl2, bottomRight: joins.below ? Theme.Radius.md : Theme.Radius.xl2),
      padding: padding, width: width + 2 * pad - slack,
      x: style.laneWidth - width - 2 * pad + slack)
    let refresh = refresh
    inside(box, width: inner) { text in
      if !source.isEmpty { text.markdown(source, look: .prompt) }
      if folded { text.keepLines(7, width: inner) }
      for (index, quote) in message.quotes.enumerated() {
        if index > 0 || !source.isEmpty { text.margin(text.style.px(10)) }
        text.quote(quote)
      }
      guard folds else { return }
      text.dropMargin()
      text.space(text.style.px(6))
      let toggle = text.link {
        if UnwrappedCode.keys.remove(key) == nil { UnwrappedCode.keys.insert(key) }
        refresh()
      }
      let line = TranscriptLineBox(font: text.style.font(12, weight: .medium), height: text.style.px(24))
      text.append(
        NSAttributedString(
          string: folded ? "Show full message" : "Show less",
          attributes: [.font: line.font, .foregroundColor: text.muted, .link: toggle, .transcriptHoverInk: text.foreground, .transcriptSkip: true]), line
      ) { $0.alignment = .right }
    }
  }

  /// FoldedMessageHeader: a message nobody typed here, as one line that opens to the whole text.
  mutating func foldedBubble(
    icon glyph: Lucide, label: String, summary: String, body: String, expanded: Bool, openSender: (() -> Void)?, toggle: @escaping () -> Void
  ) {
    let pad = style.px(12)
    let most = min(Theme.chatContentMaxWidth, style.laneWidth) * 0.8
    let line = style.line(.sm)
    let size = style.px(16)
    let head = NSMutableAttributedString(
      attributedString: icon(Icon.image(glyph, size: size, color: muted, strokeWidth: 2), box: size, below: line.baseline - (line.height + size) / 2, trailing: style.px(6)))
    let name = head.length
    head.append(NSAttributedString(string: label, attributes: [.font: line.font, .foregroundColor: muted]))
    head.append(NSAttributedString(string: " ", attributes: [.font: line.font, .kern: style.px(1.5)]))
    let arrow = style.px(14)
    let chevron = icon(
      Icon.image(expanded ? .chevronUp : .chevronDown, size: arrow, color: muted), box: arrow, below: line.baseline - (line.height + arrow) / 2, leading: style.px(6))
    let room = most - 2 * pad - head.size().width - chevron.size().width - 1
    head.append(
      Self.truncated(NSAttributedString(string: summary, attributes: [.font: line.font, .foregroundColor: Theme.ns(.messageForeground)]), to: room))
    let headWidth = (head.size().width + chevron.size().width).rounded(.up) + 1
    let width = expanded ? most : min(most, headWidth + 2 * pad)
    head.append(NSAttributedString(string: "\t", attributes: [.font: line.font]))
    head.append(chevron)
    head.addAttribute(.link, value: link(toggle), range: NSRange(location: 0, length: head.length))
    if let openSender {
      head.addAttributes([.link: link(openSender), .transcriptHoverInk: foreground, .toolTip: "Open thread \(label)"], range: NSRange(location: name, length: label.utf16.count))
    }
    let (box, inner) = box(
      .box(fill: Theme.ns(.message), stroke: nil, radius: Theme.Radius.xl2),
      padding: NSEdgeInsets(top: style.px(8), left: pad, bottom: style.px(expanded ? 12 : 8), right: pad), width: width, x: style.laneWidth - width)
    inside(box, width: inner) { text in
      text.append(head, line) {
        $0.tabStops = [NSTextTab(textAlignment: .right, location: inner - 1)]
        $0.lineBreakMode = .byClipping
      }
      guard expanded else { return }
      text.space(text.style.px(8))
      text.markdown(Self.source(body) { _ in nil }, look: .prompt)
    }
  }

  /// UserMessageDeliveryMarker, over the bubble.
  mutating func delivery(_ delivery: MessageDelivery) {
    let line = TranscriptLineBox(font: style.font(12), height: style.px(12))
    let content = NSMutableAttributedString()
    if delivery.steer {
      let size = style.px(12)
      content.append(icon(Icon.image(.redo2, size: size, color: muted), box: size, below: line.baseline - (line.height + size) / 2, trailing: style.px(4)))
      content.append(NSAttributedString(string: delivery.state == .unread ? "Steer · waiting to be read" : "Steer", attributes: [.font: line.font, .foregroundColor: muted]))
    }
    if let problem = delivery.problem {
      if delivery.steer { content.append(NSAttributedString(string: " · ", attributes: [.font: line.font, .foregroundColor: muted])) }
      content.append(NSAttributedString(string: problem, attributes: [.font: line.font, .foregroundColor: Theme.ns(.destructive)]))
    }
    content.addAttributes([.toolTip: delivery.help, .transcriptSkip: true], range: NSRange(location: 0, length: content.length))
    let edge = style.px(4)
    append(content, line) {
      $0.alignment = .right
      $0.tailIndent = -edge
    }
    space(style.px(4))
  }

  /// Leaves the first lines of what is in the innermost box.
  private mutating func keepLines(_ count: Int, width: CGFloat) {
    guard let start = boxStart else { return }
    let range = NSRange(location: start, length: text.length - start)
    let storage = NSTextStorage(attributedString: text.attributedSubstring(from: range))
    storage.removeBlocks()
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    let glyph = layout.glyphIndex(for: NSPoint(x: width, y: style.prose.height * (CGFloat(count) - 0.5)), in: container)
    let end = min(layout.characterIndexForGlyph(at: glyph), storage.length - 1)
    truncate(to: start + end)
  }

  private mutating func quote(_ quote: UserMessage.Quote) {
    let line = style.line(.xs2, mono: true)
    let pad = style.px(8)
    let (box, inner) = box(
      .box(fill: Theme.ns(.background), stroke: Theme.ns(.border), radius: pad), padding: NSEdgeInsets(top: pad, left: pad, bottom: pad, right: pad))
    let size = style.px(12)
    let title = NSMutableAttributedString(
      attributedString: icon(Icon.image(.quote, size: size, color: muted), box: size, below: style.px(-2), trailing: style.px(6)))
    title.append(NSAttributedString(string: quote.path, attributes: [.font: line.font, .foregroundColor: foreground, .toolTip: quote.path]))
    title.append(NSAttributedString(string: "  " + quote.range, attributes: [.font: line.font, .foregroundColor: muted]))
    // Two lines say which code it is; the agent got all of it.
    let lines = quote.code.split(separator: "\n", omittingEmptySubsequences: false).prefix(2)
    inside(box, width: inner) { text in
      text.append(title, line)
      if !quote.code.isEmpty {
        text.append(lines.joined(separator: "\n"), line, color: text.muted) { $0.lineBreakMode = .byTruncatingTail }
      }
    }
  }

  /// The prompt's Markdown, with quotes of answers as links to them.
  private static func source(_ text: String, cite: (AssistantCitation) -> URL?) -> String {
    AssistantCitation.parts(of: text).map { part in
      switch part {
      case .text(let text): return text
      case .citation(let citation):
        let label = citation.label.replacing(/[\[\]\\`*_]/) { "\\" + $0.output }
        return cite(citation).map { "[\(label)](\($0.absoluteString))" } ?? label
      }
    }.joined()
  }
}

extension NSAttributedString {
  fileprivate var containsBlocks: Bool {
    var found = false
    enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, _, stop in
      guard (value as? NSParagraphStyle)?.textBlocks.isEmpty == false else { return }
      found = true
      stop.pointee = true
    }
    return found
  }
}

extension NSTextStorage {
  fileprivate func removeBlocks() {
    enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, range, _ in
      guard let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
      paragraph.textBlocks = []
      addAttribute(.paragraphStyle, value: paragraph, range: range)
    }
  }
}

extension TranscriptRow {
  var isSteer: Bool { inputIntent == "steer" || inputIntent == "promoted_queued_to_steer" }

  /// `timelineRowIsOwnUserMessage`: prompts of the user's own that follow each other sit together.
  var isOwnPrompt: Bool { kind == .user && user?.author == .user }

  /// `resolveUserMessageDelivery`. The first of several steers speaks for the rest.
  func delivery(continuesSteer: Bool) -> MessageDelivery? {
    let status = item["status"]?.string
    if status == "failed" { return MessageDelivery(steer: isSteer, state: .failed, promoted: false) }
    guard isSteer else { return nil }
    let promoted = inputIntent == "promoted_queued_to_steer"
    if status == "cancelled" { return MessageDelivery(steer: true, state: .cancelled, promoted: promoted) }
    return continuesSteer ? nil : MessageDelivery(steer: true, state: status == "pending" ? .unread : .delivered, promoted: promoted)
  }

  /// Messages nobody typed into this thread: their icon and sender.
  func foreignSender(threadTitle: (String) -> String?) -> (icon: Lucide, label: String, threadId: String?)? {
    switch user?.author {
    case .automation: (.calendarClock, "Automation", nil)
    case .agent(let threadId, let title): (.messagesSquare, title ?? threadId.flatMap(threadTitle) ?? "Agent", threadId)
    default: nil
    }
  }
}

struct MessageDelivery {
  enum State { case unread, cancelled, failed, delivered }
  let steer: Bool
  let state: State
  let promoted: Bool

  var problem: String? { state == .failed ? "Not sent" : state == .cancelled ? "Cancelled" : nil }

  var help: String {
    switch state {
    case .unread: "Waiting for the agent to read this. It reads steers between steps, after a running command finishes."
    case .cancelled: "Stopped before the agent confirmed reading this. It may not have been delivered."
    case .failed: "Not sent"
    case .delivered: promoted ? "Originally queued, then promoted to steer the active turn" : "Steered the active turn"
    }
  }
}
