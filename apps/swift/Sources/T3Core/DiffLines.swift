import Foundation

/// One line of a diff as it is drawn.
public struct DiffLine: Sendable {
  public let kind: ReviewDiffFile.Kind
  /// As in the file.
  public let text: String
  /// Tabs become spaces up to the next even column.
  public let shown: String
  public let old: Int?
  public let new: Int?
  /// The line this one replaces, or is replaced by.
  public internal(set) var mate: Int?
  /// Every character is one column wide, so columns are offsets.
  public let isPlain: Bool
  /// UTF-16 length of `shown`.
  public let columns: Int

  init(kind: ReviewDiffFile.Kind, text: String, old: Int?, new: Int?) {
    (self.kind, self.text, self.old, self.new) = (kind, text, old, new)
    shown = Self.expandingTabs(text)
    isPlain = shown.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    columns = shown.utf16.count
  }

  static func expandingTabs(_ text: String) -> String {
    guard text.utf8.contains(0x09) else { return text }
    var result = ""
    var column = 0
    for character in text {
      if character == "\t" {
        let step = 2 - column % 2
        result += step == 2 ? "  " : " "
        column += step
      } else {
        result.append(character)
        column += 1
      }
    }
    return result
  }

  /// The part of `text` behind UTF-16 offsets into `shown`.
  public func original(_ range: Range<Int>) -> String {
    let source = shown == text ? shown : text
    if source.utf16.count == columns {
      let units = source.utf16
      let from = units.index(units.startIndex, offsetBy: min(range.lowerBound, columns))
      let to = units.index(units.startIndex, offsetBy: min(range.upperBound, columns))
      return String(source[from..<to])
    }
    var (result, column, offset) = ("", 0, 0)
    for character in text {
      let width = character == "\t" ? 2 - column % 2 : character.utf16.count
      if offset < range.upperBound, offset + width > range.lowerBound { result.append(character) }
      offset += width
      column += character == "\t" ? width : 1
    }
    return result
  }

  /// Where each row starts when at most `width` columns fit, as `pre-wrap` with `overflow-wrap: anywhere`
  /// breaks a plain line: after spaces, hyphens and question marks, else inside the word.
  public func rows(width: Int) -> [Int] {
    guard isPlain, columns > width, width > 0 else { return [0] }
    var starts = [0]
    var (start, chance, index) = (0, 0, 0)
    var previous: UInt8 = 0
    for byte in shown.utf8 {
      if byte != 0x20 {
        if index > start, previous == 0x20 || previous == 0x3F || (previous == 0x2D && (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A) {
          chance = index
        }
        if index - start >= width {
          start = chance > start ? chance : index
          starts.append(start)
        }
      }
      previous = byte
      index += 1
    }
    return starts
  }
}

/// The lines of one file, with the unchanged stretches a patch leaves out.
public struct DiffLines: Sendable {
  public struct Gap: Hashable, Sendable {
    /// The hunk below it; the last gap's is the number of hunks.
    public let id: Int
    /// nil when only the file itself could tell.
    public let hidden: Int?
    public let isFirst: Bool
    public let isLast: Bool
  }

  public enum Item: Sendable {
    case gap(Gap)
    case line(Int)
    /// Split view: what stands left and right.
    case pair(Int?, Int?)
    case note(String)
  }

  /// How many lines a gap has given up at its upper and lower end.
  public struct Expansion: Equatable, Sendable {
    public var above = 0
    public var below = 0
    public init() {}
  }

  /// `expansionLineCount`.
  public static let step = 100

  public private(set) var lines: [DiffLine] = []
  public private(set) var stacked: [Item] = []
  public private(set) var split: [Item] = []
  /// Digits of the highest line number.
  public private(set) var digits = 1

  /// `contents`: the file's new side, once somebody asked for the lines between hunks.
  public init(_ file: ReviewDiffFile, contents: [String]? = nil, expanded: [Int: Expansion] = [:], expandable: Bool = false) {
    var (nextOld, nextNew, hunk) = (1, 1, 0)
    var (removed, added): ([Int], [Int]) = ([], [])
    var trailing = 0

    func flush() {
      stacked += (removed + added).map(Item.line)
      for index in 0..<max(removed.count, added.count) {
        let (left, right) = (index < removed.count ? removed[index] : nil, index < added.count ? added[index] : nil)
        if let left, let right {
          lines[left].mate = right
          lines[right].mate = left
        }
        split.append(.pair(left, right))
      }
      (removed, added) = ([], [])
    }
    func context(_ text: String, _ old: Int, _ new: Int) {
      lines.append(DiffLine(kind: .context, text: text, old: old, new: new))
      stacked.append(.line(lines.count - 1))
      split.append(.pair(lines.count - 1, lines.count - 1))
    }
    func gap(_ count: Int?, isLast: Bool) {
      var hidden = count
      let open = expanded[hunk] ?? Expansion()
      var below: Range<Int> = 0..<0
      if let count, let contents, nextNew + count - 1 <= contents.count {
        let above = min(open.above, count)
        for step in 0..<above { context(contents[nextNew + step - 1], nextOld + step, nextNew + step) }
        below = max(above, count - open.below)..<count
        hidden = below.lowerBound - above
      }
      if hidden != 0 {
        let item = Item.gap(Gap(id: hunk, hidden: hidden, isFirst: hunk == 0, isLast: isLast))
        stacked.append(item)
        split.append(item)
      }
      for step in below { context(contents![nextNew + step - 1], nextOld + step, nextNew + step) }
    }

    for row in file.rows {
      switch row.kind {
      case .hunk:
        flush()
        // A side without lines starts at the line before it.
        let new = max(row.new ?? 1, 1)
        if file.change != .added, file.change != .deleted, new > nextNew { gap(new - nextNew, isLast: false) }
        (nextOld, nextNew, trailing) = (max(row.old ?? 1, 1), new, 0)
        hunk += 1
      case .context:
        flush()
        context(row.text, row.old ?? 0, row.new ?? 0)
        (nextOld, nextNew, trailing) = ((row.old ?? 0) + 1, (row.new ?? 0) + 1, trailing + 1)
      case .removed:
        if !added.isEmpty { flush() }
        lines.append(DiffLine(kind: .removed, text: row.text, old: row.old, new: nil))
        removed.append(lines.count - 1)
        (nextOld, trailing) = ((row.old ?? 0) + 1, 0)
      case .added:
        lines.append(DiffLine(kind: .added, text: row.text, old: nil, new: row.new))
        added.append(lines.count - 1)
        (nextNew, trailing) = ((row.new ?? 0) + 1, 0)
      case .note:
        flush()
        stacked.append(.note(row.text))
        split.append(.note(row.text))
        trailing = -.max / 2
      }
    }
    flush()
    if hunk > 0, file.change != .added, file.change != .deleted {
      if let contents {
        let rest = contents.count - nextNew + 1
        if rest > 0 { gap(rest, isLast: true) }
      } else if expandable, trailing >= 3 {
        gap(nil, isLast: true)
      }
    }
    digits = String(lines.reduce(1) { max($0, $1.old ?? 0, $1.new ?? 0) }).count
  }

  /// The file's lines as its numbers count them.
  public static func contents(_ text: String) -> [String] {
    var lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { bytes in
      String(Substring(bytes.last == 0x0D ? bytes.dropLast() : bytes))
    }
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines
  }

  /// The words that differ between a line and its replacement, as UTF-16 ranges into `shown`; changes a single
  /// character apart count as one (Pierre's `word-alt`).
  public static func changed(_ old: DiffLine, _ new: DiffLine) -> (old: [Range<Int>], new: [Range<Int>]) {
    guard old.columns <= 1000, new.columns <= 1000 else { return ([], []) }
    let (left, right) = (words(old.shown), words(new.shown))
    var (head, tail) = (0, 0)
    while head < min(left.count, right.count), left[head] == right[head] { head += 1 }
    while tail < min(left.count, right.count) - head, left[left.count - 1 - tail] == right[right.count - 1 - tail] { tail += 1 }
    let (a, b) = (Array(left[head..<left.count - tail]), Array(right[head..<right.count - tail]))
    var keepA = [Bool](repeating: false, count: a.count)
    var keepB = [Bool](repeating: false, count: b.count)
    if !a.isEmpty, !b.isEmpty, a.count * b.count <= 250_000 {
      let width = b.count + 1
      var lengths = [Int32](repeating: 0, count: (a.count + 1) * width)
      for i in stride(from: a.count - 1, through: 0, by: -1) {
        for j in stride(from: b.count - 1, through: 0, by: -1) {
          lengths[i * width + j] =
            a[i] == b[j] ? lengths[(i + 1) * width + j + 1] + 1 : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
        }
      }
      var (i, j) = (0, 0)
      while i < a.count, j < b.count {
        if a[i] == b[j] {
          (keepA[i], keepB[j]) = (true, true)
          (i, j) = (i + 1, j + 1)
        } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
          i += 1
        } else {
          j += 1
        }
      }
    }
    func ranges(_ all: [Substring], _ kept: [Bool]) -> [Range<Int>] {
      var result: [Range<Int>] = []
      var offset = 0
      for (index, word) in all.enumerated() {
        let end = offset + word.utf16.count
        if index >= head, index < all.count - tail, !kept[index - head] {
          if let last = result.last, offset - last.upperBound <= 1 {
            result[result.count - 1] = last.lowerBound..<end
          } else {
            result.append(offset..<end)
          }
        }
        offset = end
      }
      return result
    }
    return (ranges(left, keepA), ranges(right, keepB))
  }

  private static func words(_ text: String) -> [Substring] {
    func kind(_ character: Character) -> Int {
      character.isLetter || character.isNumber || character == "_" ? 0 : character.isWhitespace ? 1 : 2
    }
    var result: [Substring] = []
    var start = text.startIndex
    while start < text.endIndex {
      let first = kind(text[start])
      var end = text.index(after: start)
      while first != 2, end < text.endIndex, kind(text[end]) == first { end = text.index(after: end) }
      result.append(text[start..<end])
      start = end
    }
    return result
  }
}
