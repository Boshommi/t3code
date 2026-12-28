import Foundation

/// The timeline minimap's geometry and navigation rules
/// (MessagesTimeline.logic.ts `resolveTimelineMinimap*`, timelineMinimapItems.ts).
/// Lengths are CSS pixels.
public enum PromptRail {
  public static let itemSpacing = 8.0
  public static let minItems = 2
  static let hitStripLeft = 32.0
  static let hitStripMaxWidth = 40.0
  static let navigationReach = 14.0
  static let persistentGutter = 48.0
  /// Ticks closer than this merge into one bar once their positions are rounded.
  static let minMarkSpacing = 5.0

  /// `min((count - 1) * 8px, max(4rem, 100% - 14.75rem))` of the pane, its header included.
  public static func height(itemCount: Int, paneHeight: Double) -> Double {
    min(max(1, Double(itemCount - 1) * itemSpacing), max(64, paneHeight - 236))
  }

  /// The ticks that fit the rail; past that, neighbouring items share one.
  public static func markCount(itemCount: Int, railHeight: Double) -> Int {
    guard railHeight > 0 else { return itemCount }
    return min(itemCount, max(2, Int(railHeight / minMarkSpacing) + 1))
  }

  /// The tick nearest the item's own place on the rail.
  public static func markIndex(_ index: Int, itemCount: Int, markCount: Int) -> Int {
    guard markCount < itemCount else { return index }
    return Int((Double(index) / Double(itemCount - 1) * Double(markCount - 1)).rounded(.toNearestOrAwayFromZero))
  }

  /// Where item `index` sits along the rail, 0 at the top and 1 at the bottom.
  public static func topFraction(_ index: Int, itemCount: Int) -> Double {
    guard itemCount > 1 else { return 0 }
    return Double(max(0, min(index, itemCount - 1))) / Double(itemCount - 1)
  }

  public static func index(pointerY: Double, railTop: Double, railHeight: Double, itemCount: Int) -> Int? {
    guard itemCount > 0, railHeight > 0 else { return nil }
    if itemCount == 1 { return 0 }
    let progress = max(0, min(1, (pointerY - railTop) / railHeight))
    return max(0, min(itemCount - 1, Int((progress * Double(itemCount - 1)).rounded(.toNearestOrAwayFromZero))))
  }

  /// The first prompt in view, otherwise the prompt of the turn being read.
  /// `rowIndices` are the prompts' rows, ascending; the range is the visible rows.
  public static func currentIndex(visible: ClosedRange<Int>?, rowIndices: [Int]) -> Int? {
    guard let visible else { return nil }
    var preceding: Int?
    for (index, row) in rowIndices.enumerated() {
      if row >= visible.lowerBound { return row <= visible.upperBound ? index : preceding }
      preceding = index
    }
    return preceding
  }

  /// Where the pointer finds the rail in the gutter left of the lane.
  public static func hitStrip(sideGutter: Double) -> (left: Double, width: Double) {
    let gutter = sideGutter.isFinite ? max(0, sideGutter.rounded(.down)) : 0
    guard gutter >= hitStripLeft + navigationReach else { return (0, min(8, gutter)) }
    return (hitStripLeft, min(hitStripMaxWidth, gutter - hitStripLeft))
  }

  /// A narrower gutter shows the rail only under the pointer.
  public static func hasPersistentGutter(_ sideGutter: Double) -> Bool { sideGutter.rounded() >= persistentGutter }

  public static func navigationInteractive(hitStripWidth: Double) -> Bool { hitStripWidth >= navigationReach }

  /// The tick's length as a fraction of its full 24px, by distance from the hovered tick.
  public static func tickScale(distanceFromActive distance: Int?) -> Double {
    switch distance {
    case 0: 1
    case 1: 0.667
    case 2: 0.417
    default: 0.333
    }
  }

  /// `compactMinimapPreview`: whitespace runs become one space; empty is nil.
  public static func compact(_ text: String?) -> String? {
    let compact = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return compact.isEmpty ? nil : compact
  }

  /// The reply's text without markdown syntax, for the three-line preview.
  /// Parsing stops at 1,500 characters, as on the web, so a long reply streaming
  /// in costs the same each time.
  public static func replyPreview(_ markdown: String?) -> String? {
    guard let markdown else { return nil }
    let text = MarkdownBlock.parse(String(markdown.prefix(1_500))).map(plain)
    return compact(text.joined(separator: " "))
  }

  private static func plain(_ block: MarkdownBlock) -> String {
    switch block {
    case .nested(_, let inner): return plain(inner)
    case .code(_, let code): return code
    case .table(let table): return (table.header + table.rows.joined()).joined(separator: " ")
    case .rule: return ""
    case .heading(_, let text), .paragraph(let text), .listItem(_, _, let text, _), .quote(let text):
      let inline = try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible))
      return inline.map { String($0.characters) } ?? text
    }
  }
}
