import SwiftUI
import T3Core

/// Parsed blocks by message text. Rows re-render when scrolled back into a
/// lazy stack or when another row streams; only changed text is re-parsed.
@MainActor enum MarkdownCache {
  // Swift dictionaries, not NSCache: bridging a Swift string to an NSString key
  // hashes and compares it a character at a time through a callback, which
  // dominated zoom (every row re-renders) on long replies. Swift compares a
  // string to itself by storage identity, so a row's repeat lookup is cheap.
  private static var cache: [String: [MarkdownBlock]] = [:]
  private static var inlineCache: [String: AttributedString] = [:]

  private static var codeCache: [String: (language: String, value: AttributedString)] = [:]

  static func inline(_ text: String) -> AttributedString {
    if let hit = inlineCache[text] { return hit }
    var value =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    // `Text` draws no inline images; their alt text links to the image instead.
    for (url, range) in value.runs[\.imageURL] {
      if let url { value[range].link = url }
    }
    if inlineCache.count >= 10_000 { inlineCache.removeAll(keepingCapacity: true) }
    inlineCache[text] = value
    return value
  }

  /// Highlighted once per distinct code text; a streaming reply re-highlights
  /// only its growing last block, since finished blocks keep their text.
  static func code(_ text: String, language: String) -> AttributedString {
    if let hit = codeCache[text], hit.language == language { return hit.value }
    let value = SyntaxColors.attributed(text, language: language)
    if codeCache.count >= 500 { codeCache.removeAll(keepingCapacity: true) }
    codeCache[text] = (language, value)
    return value
  }

  /// Recent parses of growing (streaming) texts, newest last.
  private static var recent: [(text: String, checkpoint: MarkdownBlock.Checkpoint)] = []

  static func blocks(_ text: String) -> [MarkdownBlock] {
    if let hit = cache[text] { return hit }
    let resume = recent.last { entry in
      entry.checkpoint.utf8Offset <= text.utf8.count
        && text.utf8.starts(with: entry.text.utf8.prefix(entry.checkpoint.utf8Offset))
    }?.checkpoint
    let (blocks, checkpoint) = MarkdownBlock.parse(text, resume: resume)
    if cache.count >= 2_000 { cache.removeAll(keepingCapacity: true) }
    cache[text] = blocks
    recent.removeAll { text.utf8.starts(with: $0.text.utf8) }
    recent.append((text, checkpoint))
    if recent.count > 8 { recent.removeFirst() }
    return blocks
  }
}

/// `.chat-markdown` as SwiftUI views, for pages and cards. The transcript lays the same blocks out as text.
struct MarkdownView: View {
  let text: String
  var prose = TextStyle.sm.leading(times: TextStyle.relaxed)
  @Environment(\.findMark) private var findMark

  var body: some View {
    let blocks = MarkdownCache.blocks(text)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        BlockView(block: block, prose: prose, inline: inline)
          .padding(.top, index == 0 ? 0 : Zoom.px(Self.gap(blocks[index - 1], block)))
      }
    }
    .foregroundStyle(Theme.foreground.opacity(0.9))
    .selectableInTranscript()
  }

  /// The larger of the two margins, as CSS collapses them.
  private static func gap(_ before: MarkdownBlock, _ block: MarkdownBlock) -> CGFloat {
    if case .listItem(_, _, _, let loose) = block, case .listItem = before, !loose { return 4 }
    if case .heading = block { return 20 }
    return 10.4
  }

  private func inline(_ text: String) -> AttributedString { Self.inline(text, marking: findMark) }

  static func inline(_ text: String, marking mark: FindMark? = nil) -> AttributedString {
    var value = MarkdownCache.inline(text)
    for run in value.runs {
      if run.link != nil { value[run.range].foregroundColor = Theme.infoForeground }
      guard run.inlinePresentationIntent?.contains(.code) == true else { continue }
      value[run.range].font = .scaled(12, design: .monospaced)
      value[run.range].backgroundColor = Theme.foreground.opacity(0.1)
      value[run.range].foregroundColor = Theme.foreground
    }
    return mark?.highlighting(value) ?? value
  }

  private struct BlockView: View {
    let block: MarkdownBlock
    let prose: TextStyle
    let inline: (String) -> AttributedString

    var body: some View {
      switch block {
      case .heading(let level, let text):
        let size: CGFloat = level == 1 ? 20 : level == 2 ? 18 : level == 3 ? 16 : 14
        Text(inline(text)).textStyle(TextStyle(size: size, lineHeight: size * 1.3), .semibold)
          .foregroundStyle(level == 6 ? Theme.mutedForeground : Theme.foreground)
      case .paragraph(let text):
        Text(inline(text)).textStyle(prose)
      case .listItem(let marker, let indent, let text, _):
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Group {
            if marker == "[ ]" || marker == "[x]" {
              Icon(marker == "[x]" ? Lucide("square-check") : .square, size: 14)
                .foregroundStyle(marker == "[x]" ? Theme.primary : Theme.mutedForeground)
                .accessibilityLabel(marker == "[x]" ? "Done" : "Not done")
            } else {
              Text(indent > 0 && marker == "•" ? "◦" : marker).textStyle(prose)
            }
          }
          .frame(minWidth: Zoom.px(20), alignment: .leading)
          Text(inline(text)).textStyle(prose)
        }
        .padding(.leading, Zoom.px(CGFloat(indent) * 20))
      case .nested(let depth, let inner):
        BlockView(block: inner, prose: prose, inline: inline).padding(.leading, Zoom.px(CGFloat(depth) * 20))
      case .quote(let text):
        MarkdownView(text: text, prose: prose)
          .padding(.leading, Zoom.px(14.8))
          .overlay(alignment: .leading) { Rectangle().fill(Theme.foreground.opacity(0.35)).frame(width: Zoom.px(2)) }
      case .code(let language, let text):
        MarkdownCodeBlock(language: language, code: text)
      case .table(let table):
        MarkdownTableView(table: table)
      case .rule:
        Rectangle().fill(Theme.border).frame(height: 1)
      }
    }
  }
}

extension EnvironmentValues {
  /// Each selectable text is a native overlay view, and with the window in
  /// front AppKit re-walks all of them on every scrolled frame. The transcript
  /// turns selection on only for the row under the pointer.
  @Entry var transcriptSelectable = true
  /// Whether the pointer is over this transcript row; outside the transcript, always.
  @Entry var transcriptRowHovered = true
}

/// A tooltip registered only while the pointer is over the row. Every view
/// with a tooltip costs AppKit a synchronous WindowServer query on each
/// scrolled frame, and a tooltip only shows under the pointer anyway.
private struct RowHelp: ViewModifier {
  @Environment(\.transcriptRowHovered) private var hovered
  let text: String
  func body(content: Content) -> some View {
    if hovered { content.webTooltip(text) } else { content }
  }
}

extension View {
  func rowHelp(_ text: String) -> some View { modifier(RowHelp(text: text)) }
}

private struct SelectableInTranscript: ViewModifier {
  @Environment(\.transcriptSelectable) private var selectable
  func body(content: Content) -> some View {
    if selectable { content.textSelection(.enabled) } else { content }
  }
}

extension View {
  func selectableInTranscript() -> some View { modifier(SelectableInTranscript()) }
}
