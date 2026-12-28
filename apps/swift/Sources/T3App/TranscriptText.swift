import AppKit
import SwiftUI
import T3Core

/// What a transcript text segment's look depends on besides its own data.
struct TranscriptStyle: Equatable {
  var laneWidth: CGFloat
  var zoom: CGFloat
  var theme: String
  var dark: Bool

  /// CSS pixels as points, unrounded: the web's spacing adds up in fractions.
  func px(_ value: CGFloat) -> CGFloat { value * zoom }

  func font(_ size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
    FontSettings.shared.nsFont(size * zoom, weight: weight, mono: mono)
  }

  func line(_ text: TextStyle, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> TranscriptLineBox {
    TranscriptLineBox(font: font(text.size, weight: weight, mono: mono), height: text.lineHeight * zoom)
  }

  /// `text-sm leading-relaxed`, the size of prose and of work rows.
  var prose: TranscriptLineBox { line(.sm.leading(times: TextStyle.relaxed)) }
}

/// A CSS line box: every line of the paragraph is `height` tall with its baseline where the browser puts it.
struct TranscriptLineBox {
  let font: NSFont
  let height: CGFloat
  let baseline: CGFloat

  init(font: NSFont, height: CGFloat, baseline: CGFloat? = nil) {
    (self.font, self.height, self.baseline) = (font, height, baseline ?? cssBaseline(font, lineHeight: height))
  }
}

/// A context menu item on a transcript segment.
struct TranscriptMenuItem {
  let title: String
  let run: () -> Void
}

/// Builds one segment's attributed text. Action links get the `t3doc` scheme
/// and a key into `links`; the document runs them on click.
@MainActor struct TranscriptTextBuilder {
  /// A view of its own inside the text, for what must scroll or play.
  struct Embed {
    let key: String
    let offset: Int
    let width: CGFloat
    let content: () -> AnyView
  }

  let style: TranscriptStyle
  let id: String
  /// Renders the segment again, after an action changed how it looks.
  var refresh: () -> Void = {}
  private(set) var text = NSMutableAttributedString()
  private(set) var links: [String: () -> Void] = [:]
  private(set) var embeds: [Embed] = []
  /// The boxes around what is appended next, and its insets inside the innermost one.
  var blocks: [NSTextBlock] = []
  var leading: CGFloat
  var trailing: CGFloat
  /// The room inside the innermost box, or the lane.
  var width: CGFloat
  /// Space owed before the next line. Adjoining CSS margins collapse to the larger one; padding adds up.
  private var owed: (margin: CGFloat, padding: CGFloat) = (0, 0)
  private var blockCount = 0
  /// Where the innermost box's text starts.
  private(set) var boxStart: Int?

  init(style: TranscriptStyle, id: String, inset: CGFloat = 4) {
    self.style = style
    self.id = id
    leading = style.px(inset)
    trailing = style.px(inset)
    width = style.laneWidth
  }

  static let scheme = "t3doc"

  var foreground: NSColor { Theme.ns(.foreground) }
  var muted: NSColor { Theme.ns(.mutedForeground) }
  /// The room for text between the insets.
  var measure: CGFloat { max(1, width - leading - trailing) }

  mutating func link(_ action: @escaping () -> Void) -> URL {
    let key = "\(links.count)"
    links[key] = action
    let segment = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
    return URL(string: "\(Self.scheme)://link/\(segment)/\(key)")!
  }

  /// Appends one paragraph; `content` must not end with a newline.
  mutating func append(
    _ content: NSAttributedString, _ line: TranscriptLineBox, _ change: (NSMutableParagraphStyle) -> Void = { _ in }
  ) {
    flushGap()
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = line.height
    paragraph.maximumLineHeight = line.height
    paragraph.lineBreakStrategy = []
    paragraph.firstLineHeadIndent = leading
    paragraph.headIndent = leading
    // Native glyph runs measure a hair wider than the browser's; a full line must not lose its last word to that.
    paragraph.tailIndent = -max(0, trailing - 1)
    paragraph.textBlocks = blocks
    change(paragraph)
    let start = text.length
    text.append(content)
    text.append(NSAttributedString(string: "\n", attributes: [.font: line.font]))
    text.addAttributes(
      [.paragraphStyle: paragraph, .transcriptBaseline: line.baseline], range: NSRange(location: start, length: text.length - start))
  }

  mutating func append(
    _ string: String, _ line: TranscriptLineBox, color: NSColor, _ change: (NSMutableParagraphStyle) -> Void = { _ in }
  ) {
    append(NSAttributedString(string: string, attributes: [.font: line.font, .foregroundColor: color]), line, change)
  }

  /// A margin: collapses with the one before it.
  mutating func margin(_ height: CGFloat) { owed.margin = max(owed.margin, height) }
  /// Padding: always added.
  mutating func space(_ height: CGFloat) { owed.padding += height }

  /// Numbers the code blocks and tables, which keep state under their number.
  mutating func nextBlock() -> Int {
    blockCount += 1
    return blockCount
  }

  /// Sets an attribute on everything appended since `start`.
  mutating func mark(_ key: NSAttributedString.Key, _ value: Any, from start: Int) {
    text.addAttribute(key, value: value, range: NSRange(location: start, length: text.length - start))
  }

  /// Space under the paragraph before, which stays one line break in copied text.
  mutating func spaceAfterLast(_ height: CGFloat) {
    owed = (0, 0)
    guard text.length > 0 else { return }
    var range = NSRange()
    guard let style = text.attribute(
      .paragraphStyle, at: text.length - 1, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length)) as? NSParagraphStyle,
      let paragraph = style.mutableCopy() as? NSMutableParagraphStyle
    else { return }
    paragraph.paragraphSpacing = height
    text.addAttribute(.paragraphStyle, value: paragraph, range: range)
  }

  /// Cuts the paragraph at `end` short there, and all after it.
  mutating func truncate(to end: Int) {
    owed = (0, 0)
    guard end > 0, end < text.length else { return }
    let newline = text.attributedSubstring(from: NSRange(location: text.length - 1, length: 1)).attributes(at: 0, effectiveRange: nil)
    let last = text.attributes(at: end - 1, effectiveRange: nil)
    text.deleteCharacters(in: NSRange(location: end, length: text.length - end))
    var attributes = newline
    for key in [NSAttributedString.Key.paragraphStyle, .transcriptBaseline] { attributes[key] = last[key] }
    text.append(NSAttributedString(string: "\n", attributes: attributes))
  }

  /// Drops margins at the start and end of a box, where the web resets them.
  mutating func dropMargin() { owed.margin = 0 }

  /// Puts the space owed into the text.
  mutating func flushGap() {
    let height = owed.margin + owed.padding
    owed = (0, 0)
    guard height > 0 else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = height
    paragraph.maximumLineHeight = height
    paragraph.textBlocks = blocks
    text.append(NSAttributedString(string: "\n", attributes: [.font: style.font(1), .paragraphStyle: paragraph, .transcriptBaseline: height, .transcriptGap: true]))
  }

  /// Runs `build` inside `box`, whose padding is on the box itself.
  mutating func inside(_ box: DecoratedBlock, width inner: CGFloat, _ build: (inout TranscriptTextBuilder) -> Void) {
    flushGap()
    let outer = (blocks, leading, trailing, width, boxStart)
    boxStart = text.length
    blocks.append(box)
    (leading, trailing, width) = (0, 0, inner)
    build(&self)
    dropMargin()
    flushGap()
    (blocks, leading, trailing, width, boxStart) = outer
  }

  /// A box from the left inset, `measure` wide by default, with the given padding.
  func box(
    _ decoration: DecoratedBlock.Decoration, padding: NSEdgeInsets, width full: CGFloat? = nil, x: CGFloat? = nil
  ) -> (box: DecoratedBlock, inner: CGFloat) {
    let block = DecoratedBlock(decoration)
    let inner = max(1, (full ?? measure) - padding.left - padding.right)
    block.setValue(inner, type: .absoluteValueType, for: .width)
    block.setWidth(padding.left, type: .absoluteValueType, for: .padding, edge: .minX)
    block.setWidth(padding.right, type: .absoluteValueType, for: .padding, edge: .maxX)
    block.setWidth(padding.top, type: .absoluteValueType, for: .padding, edge: .minY)
    block.setWidth(padding.bottom, type: .absoluteValueType, for: .padding, edge: .maxY)
    block.setWidth(x ?? leading, type: .absoluteValueType, for: .margin, edge: .minX)
    return (block, inner)
  }

  /// A view `width` wide at the left inset, as tall as it measures.
  mutating func embed(_ key: String, width: CGFloat? = nil, _ content: @escaping () -> some View) {
    flushGap()
    let paragraph = NSMutableParagraphStyle()
    paragraph.firstLineHeadIndent = leading
    paragraph.textBlocks = blocks
    embeds.append(Embed(key: key, offset: text.length, width: width ?? measure) { AnyView(content()) })
    text.append(NSAttributedString(string: "\u{FFFC}\n", attributes: [.font: style.font(1), .paragraphStyle: paragraph, .transcriptGap: true]))
  }

  // MARK: Pieces

  /// An icon in a box of its own, its bottom `below` the baseline.
  func icon(
    _ image: NSImage, box: CGFloat, below: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0, opacity: CGFloat = 1
  ) -> NSAttributedString {
    let cell = TranscriptIconCell(image: image, box: box, below: below, opacity: opacity)
    (cell.leading, cell.trailing) = (leading, trailing)
    return attachment(cell)
  }

  /// A `ghost-muted` `icon-xs` button drawn by the text, with a `size-3` icon.
  mutating func button(
    _ icon: Lucide, label: String, pressed: Bool = false, filled: Bool = false, below: CGFloat, trailing: CGFloat = 0,
    confirms: Bool = false, reveals: Bool = false, _ action: @escaping () -> Void
  ) -> NSAttributedString {
    let color = pressed || filled ? Theme.ns(.secondaryForeground) : muted
    let cell = TranscriptButtonCell(
      image: Icon.image(icon, size: style.px(12), color: color, strokeWidth: 2, filled: filled),
      hoverImage: Icon.image(icon, size: style.px(12), color: foreground, strokeWidth: 2, filled: filled),
      confirmation: confirms ? Icon.image(.check, size: style.px(12), color: foreground, strokeWidth: 2) : nil,
      box: style.px(24), below: below, radius: style.px(8), pressed: pressed)
    cell.trailing = trailing
    cell.reveals = reveals
    let result = NSMutableAttributedString(attributedString: attachment(cell))
    result.addAttributes([.transcriptSkip: true, .link: link(action), .toolTip: label], range: NSRange(location: 0, length: 1))
    return result
  }

  private func attachment(_ cell: NSTextAttachmentCell) -> NSAttributedString {
    let attachment = NSTextAttachment()
    attachment.attachmentCell = cell
    let text = NSMutableAttributedString(attachment: attachment)
    text.addAttributes([.font: style.font(1), .transcriptSkip: true], range: NSRange(location: 0, length: text.length))
    return text
  }

  /// A line under a prompt's bubble.
  mutating func note(_ value: String, action: (() -> Void)? = nil) {
    space(style.px(4))
    caption(value, action: action)
  }

  /// A right-aligned line of small print.
  mutating func caption(_ value: String, small: Bool = false, action: (() -> Void)? = nil) {
    let line = style.line(small ? .xs2 : .xs)
    var attributes: [NSAttributedString.Key: Any] = [.font: line.font, .foregroundColor: small ? muted.opacity(0.7) : muted]
    if let action { attributes[.link] = link(action) }
    append(NSAttributedString(string: value, attributes: attributes), line) { $0.alignment = .right }
  }

  /// TurnFoldRow: "Worked for 28s ›" over a hairline across the whole lane.
  mutating func fold(_ label: String, time: String?, expanded: Bool, toggle: @escaping () -> Void) {
    let padding = NSEdgeInsets(top: style.px(4), left: leading, bottom: style.px(9), right: trailing)
    let (box, inner) = box(.bottomLine(Theme.ns(.border).opacity(0.6)), padding: padding, width: width, x: 0)
    let target = link(toggle)
    let line = style.prose
    let size = style.px(14)
    let content = NSMutableAttributedString(string: label, attributes: [.font: line.font, .foregroundColor: muted])
    content.append(NSAttributedString(string: " ", attributes: [.font: style.font(1), .kern: style.px(4) - style.font(1).advancement(forGlyph: 3).width]))
    content.append(icon(Icon.image(expanded ? .chevronDown : .chevronRight, size: size, color: muted), box: size, below: line.baseline - (line.height + size) / 2))
    content.addAttributes([.link: target, .transcriptHoverInk: foreground], range: NSRange(location: 0, length: content.length))
    if let time {
      content.append(
        NSAttributedString(
          string: "\t" + time,
          attributes: [.font: style.font(12), .foregroundColor: NSColor.clear, .transcriptReveal: muted, .transcriptSkip: true]))
    }
    let end = inner - style.px(2)
    inside(box, width: inner) { $0.append(content, line) { $0.tabStops = [NSTextTab(textAlignment: .right, location: end)] } }
  }
}
