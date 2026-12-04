import SwiftUI
import T3Core

/// Parsed blocks by message text. Rows re-render when scrolled back into a
/// lazy stack or when another row streams; only changed text is re-parsed.
@MainActor enum MarkdownCache {
  private final class Entry { let blocks: [MarkdownBlock]; init(_ blocks: [MarkdownBlock]) { self.blocks = blocks } }
  private static let cache: NSCache<NSString, Entry> = {
    let cache = NSCache<NSString, Entry>()
    cache.countLimit = 2_000
    return cache
  }()

  private final class Inline { let value: AttributedString; init(_ value: AttributedString) { self.value = value } }
  private static let inlineCache: NSCache<NSString, Inline> = {
    let cache = NSCache<NSString, Inline>()
    cache.countLimit = 10_000
    return cache
  }()

  static func inline(_ text: String) -> AttributedString {
    if let hit = inlineCache.object(forKey: text as NSString) { return hit.value }
    let value =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    inlineCache.setObject(Inline(value), forKey: text as NSString)
    return value
  }

  /// Recent parses of growing (streaming) texts, newest last.
  private static var recent: [(text: String, checkpoint: MarkdownBlock.Checkpoint)] = []

  static func blocks(_ text: String) -> [MarkdownBlock] {
    if let hit = cache.object(forKey: text as NSString) { return hit.blocks }
    let resume = recent.last { entry in
      entry.checkpoint.utf8Offset <= text.utf8.count
        && text.utf8.starts(with: entry.text.utf8.prefix(entry.checkpoint.utf8Offset))
    }?.checkpoint
    let (blocks, checkpoint) = MarkdownBlock.parse(text, resume: resume)
    cache.setObject(Entry(blocks), forKey: text as NSString)
    recent.removeAll { text.utf8.starts(with: $0.text.utf8) }
    recent.append((text, checkpoint))
    if recent.count > 8 { recent.removeFirst() }
    return blocks
  }
}

struct MarkdownView: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(MarkdownCache.blocks(text).enumerated()), id: \.offset) { _, block in
        switch block {
        case .heading(let level, let text):
          Text(Self.inline(text)).font(level <= 2 ? .title3.bold() : .headline)
        case .paragraph(let text):
          Text(Self.inline(text))
        case .listItem(let marker, let indent, let text):
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(marker).foregroundStyle(.secondary)
            Text(Self.inline(text))
          }
          .padding(.leading, CGFloat(indent) * 16)
        case .quote(let text):
          Text(Self.inline(text)).foregroundStyle(.secondary)
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .code(let text):
          Text(text).font(.callout.monospaced())
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
      }
    }
    .textSelection(.enabled)
  }

  static func inline(_ text: String) -> AttributedString { MarkdownCache.inline(text) }
}
