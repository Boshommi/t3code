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
  /// A prompt's bubble with its references as chips and quoted file lines as inset cards.
  mutating func userBubble(_ message: UserMessage, cite: @escaping (AssistantCitation) -> Void) {
    let pad = style.px(12)
    let widest = min(Theme.chatContentMaxWidth * 0.8, style.laneWidth) - 2 * pad
    let content = message.text.isEmpty ? nil : prose(message.text, cite: cite)
    let natural = (content?.boundingRect(
      with: CGSize(width: max(widest, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]
    ).width.rounded(.up) ?? 0) + 1
    let width = min(widest, message.quotes.isEmpty ? natural : max(natural, style.px(360)))
    let block = DecoratedBlock(.box(fill: NSColor(Theme.accent), stroke: nil, radius: style.px(16)))
    block.setValue(width, type: .absoluteValueType, for: .width)
    for edge in [NSRectEdge.minX, .maxX, .minY, .maxY] { block.setWidth(pad, type: .absoluteValueType, for: .padding, edge: edge) }
    block.setWidth(max(0, style.laneWidth - width - 2 * pad), type: .absoluteValueType, for: .margin, edge: .minX)
    if let content { append(content, paragraph(lineSpacing: style.px(5)) { $0.textBlocks = [block] }) }
    for (index, quote) in message.quotes.enumerated() { append(quote, in: block, first: index == 0 && content == nil) }
  }

  private mutating func append(_ quote: UserMessage.Quote, in bubble: NSTextBlock, first: Bool) {
    let card = DecoratedBlock(.box(fill: NSColor(Theme.background), stroke: NSColor(Theme.border), radius: style.px(8)))
    for edge in [NSRectEdge.minX, .maxX, .minY, .maxY] {
      card.setWidth(style.px(8), type: .absoluteValueType, for: .padding, edge: edge)
    }
    if !first { card.setWidth(style.px(8), type: .absoluteValueType, for: .margin, edge: .minY) }
    let small = style.font(11, mono: true)
    let title = NSMutableAttributedString(attributedString: symbol("text.quote", color: muted, size: 10))
    title.append(
      NSAttributedString(
        string: "\u{2002}" + quote.path, attributes: [.font: small, .foregroundColor: foreground, .toolTip: quote.path]))
    title.append(NSAttributedString(string: "  " + quote.range, attributes: [.font: small, .foregroundColor: muted]))
    append(title, paragraph(lineSpacing: style.px(2)) { $0.textBlocks = [bubble, card] })
    // Two lines say which code it is; the agent got all of it.
    let lines = quote.code.split(separator: "\n", omittingEmptySubsequences: false).prefix(2)
    guard !quote.code.isEmpty else { return }
    append(
      NSAttributedString(string: lines.joined(separator: "\n"), attributes: [.font: small, .foregroundColor: muted]),
      paragraph(lineSpacing: style.px(2)) { paragraph in
        paragraph.textBlocks = [bubble, card]
        paragraph.lineBreakMode = .byTruncatingTail
      })
  }

  /// The prompt's text, with quotes of answers and records sent along as chips.
  private mutating func prose(_ value: String, cite: @escaping (AssistantCitation) -> Void) -> NSAttributedString {
    let attributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: foreground]
    let content = NSMutableAttributedString()
    func chip(_ label: String, help: String, url: URL? = nil, action: (() -> Void)? = nil) {
      var chip: [NSAttributedString.Key: Any] = [
        .font: style.font(12, weight: .medium), .foregroundColor: muted,
        .backgroundColor: muted.withAlphaComponent(0.12), .toolTip: help,
      ]
      if let target = url ?? action.map({ link($0) }) { chip[.link] = target }
      content.append(NSAttributedString(string: "\u{00A0}\(label)\u{00A0}", attributes: chip))
    }
    for part in AssistantCitation.parts(of: value) {
      switch part {
      case .citation(let citation): chip("❝\u{00A0}\(citation.label)", help: citation.text) { cite(citation) }
      case .text(let text):
        for piece in ContextReference.parts(of: text) {
          switch piece {
          case .text(let text):
            var from = text.startIndex
            // Files the composer mentioned: `[app.ts](src/app.ts)`.
            for match in text.matches(of: /\[(?:\\.|[^\[\]\\\n])+\]\(([^()\s]+)\)/) {
              guard ChatFileLink(String(match.output.1), cwd: "/") != nil, let url = URL(string: String(match.output.1)) else { continue }
              content.append(NSAttributedString(string: String(text[from..<match.range.lowerBound]), attributes: attributes))
              chip(ComposerReferences.plain(String(match.output.0)), help: String(match.output.1).removingPercentEncoding ?? "", url: url)
              from = match.range.upperBound
            }
            content.append(NSAttributedString(string: String(text[from...]), attributes: attributes))
          case .reference(let reference): chip(reference.label, help: reference.kind.replacingOccurrences(of: "-", with: " "))
          }
        }
      }
    }
    return content
  }
}

extension TranscriptRow {
  /// Under a prompt that has not simply been read: where it stands.
  var deliveryNote: String? {
    let steer = inputIntent == "steer" || inputIntent == "promoted_queued_to_steer"
    switch item["status"]?.string {
    case "failed": return "Not sent"
    case "cancelled": return steer ? "Steer · cancelled" : "Cancelled"
    case "pending" where steer: return "Steer · waiting to be read"
    default: return steer ? "Steer" : nil
    }
  }

  /// Messages nobody typed into this thread: one line that opens to the whole text.
  func foreignLine(threadTitle: (String) -> String?) -> TranscriptLine? {
    guard let user else { return nil }
    let icon: String
    var thread: String?
    switch user.author {
    case .user, .guest: return nil
    case .automation: icon = "clock.arrow.circlepath"
    case .server: icon = "gearshape"
    case .agent(let threadId, _): (icon, thread) = ("bubble.left.and.bubble.right", threadId)
    }
    var line = TranscriptLine(
      icon: icon, text: user.author.label(threadTitle: threadTitle) ?? "", detail: String(user.summary.prefix(160)), threadId: thread)
    line.more = user.text
    return line
  }
}
