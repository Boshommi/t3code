import Foundation

extension ReviewDiffFile {
  /// `orderDiffFilesForReview`: source, then tests, then generated files, with every folder kept together.
  @concurrent public static func ordered(_ files: [ReviewDiffFile]) async -> [ReviewDiffFile] { inOrder(files) }

  static func inOrder(_ files: [ReviewDiffFile]) -> [ReviewDiffFile] {
    let ranked = files.map { file in
      let output = file.path.range(of: #"(^|/)(__snapshots__|dist|build|vendor)/|\.snap$"#, options: .regularExpression) != nil
      return (file: file, tier: output || ChangedFileKind.isGenerated(file.path) ? 2 : ChangedFileKind.isTest(file.path) ? 1 : 0)
    }.sorted { ($0.tier, $0.file.path) < ($1.tier, $1.file.path) }
    return grouped(ranked.map { ($0.file.path.split(separator: "/")[...], $0.file) })
  }

  private static func grouped(_ files: [(ArraySlice<Substring>, ReviewDiffFile)]) -> [ReviewDiffFile] {
    var keys: [String] = []
    var groups: [String: [(ArraySlice<Substring>, ReviewDiffFile)]] = [:]
    for (parts, file) in files {
      let key = String(parts.first ?? "") + (parts.count > 1 ? "/" : "")
      if groups[key] == nil { keys.append(key) }
      groups[key, default: []].append((parts.dropFirst(), file))
    }
    return keys.flatMap { key in key.hasSuffix("/") ? grouped(groups[key]!) : groups[key]!.map(\.1) }
  }

  /// Lines that only changed their spacing become unchanged ones.
  public func ignoringWhitespace() -> ReviewDiffFile {
    let bare = { (row: Row) in row.text.filter { !$0.isWhitespace } }
    var result = self
    result.rows = []
    var start = rows.startIndex
    while start < rows.endIndex {
      guard rows[start].kind == .removed || rows[start].kind == .added else {
        result.rows.append(rows[start])
        start += 1
        continue
      }
      let end = rows[start...].firstIndex { $0.kind != .removed && $0.kind != .added } ?? rows.endIndex
      let removed = rows[start..<end].filter { $0.kind == .removed }
      let added = rows[start..<end].filter { $0.kind == .added }
      var same: [(Row, Row)] = []
      var (old, new) = (removed[...], added[...])
      while let a = old.first, let b = new.first, bare(a) == bare(b) { same.append((old.removeFirst(), new.removeFirst())) }
      var tail: [(Row, Row)] = []
      while let a = old.last, let b = new.last, bare(a) == bare(b) { tail.insert((old.removeLast(), new.removeLast()), at: 0) }
      let kept = { (pair: (Row, Row)) in
        Row(id: 0, kind: .context, text: pair.1.text, old: pair.0.old, new: pair.1.new, hunk: pair.1.hunk)
      }
      result.rows += same.map(kept) + old + new + tail.map(kept)
      result.additions -= same.count + tail.count
      result.deletions -= same.count + tail.count
      start = end
    }
    result.number()
    return result
  }

  /// The unchanged lines the patch leaves out before a hunk row.
  public func gap(before hunk: Row) -> Int {
    let start = rows[(hunk.id + 1)...].prefix { $0.kind != .hunk }.first { $0.new != nil }?.new ?? (hunk.new ?? 0) + 1
    return max(0, start - 1 - (rows[..<hunk.id].last { $0.new != nil && $0.kind != .hunk }?.new ?? 0))
  }

  /// Shows up to 100 of the lines left out before a hunk row, or after the last hunk when nil.
  public func expanded(at hunk: Int?, contents: [String]) -> ReviewDiffFile {
    var result = self
    let line = { (new: Int, offset: Int, id: Int) in
      Row(id: 0, kind: .context, text: contents[new - 1], old: new - offset, new: new, hunk: id, isExpanded: true)
    }
    let last = { (rows: ArraySlice<Row>) -> (new: Int, offset: Int) in
      (rows.last { $0.new != nil && $0.kind != .hunk }?.new ?? 0,
        rows.reduce(0) { $0 + ($1.kind == .added ? 1 : $1.kind == .removed ? -1 : 0) })
    }
    if let hunk, rows.indices.contains(hunk) {
      let before = last(rows[..<hunk])
      let size = min(gap(before: rows[hunk]), max(0, contents.count - before.new))
      if before.new == 0 {
        // Above the first hunk the lines nearest to it come first.
        let shown = (max(1, size - 99)...max(1, size)).filter { $0 <= size }
        result.rows.insert(contentsOf: shown.map { line($0, 0, rows[hunk].hunk) }, at: hunk + 1)
      } else {
        result.rows.insert(contentsOf: (0..<min(100, size)).map { line(before.new + 1 + $0, before.offset, rows[hunk].hunk) }, at: hunk)
      }
    } else {
      let before = last(rows[...])
      let end = min(contents.count, before.new + 100)
      if before.new < end { result.rows += (before.new + 1...end).map { line($0, before.offset, rows.last?.hunk ?? 0) } }
      result.isComplete = end >= contents.count
    }
    result.number()
    return result
  }

  mutating func number() {
    rows = rows.enumerated().map { index, row in
      Row(id: index, kind: row.kind, text: row.text, old: row.old, new: row.new, hunk: row.hunk, isExpanded: row.isExpanded)
    }
  }
}

/// A diff line cut where its colour or emphasis changes.
public struct DiffPiece: Equatable, Sendable {
  public let text: String
  public let kind: SyntaxHighlighter.Kind
  public let emphasized: Bool
}

public enum DiffPaint {
  /// The pieces of every row, by row id.
  @concurrent public static func pieces(_ file: ReviewDiffFile, language: String) async -> [[DiffPiece]] { paint(file, language: language) }

  static func paint(_ file: ReviewDiffFile, language: String) -> [[DiffPiece]] {
    var spans = Array(repeating: [SyntaxHighlighter.Span](), count: file.rows.count)
    var start = 0
    while start < file.rows.count {
      let end = file.rows[(start + 1)...].firstIndex { $0.kind == .hunk } ?? file.rows.count
      let rows = file.rows[start..<end].filter { $0.kind != .hunk && $0.kind != .note }
      highlight(rows.filter { $0.kind != .added }, language, into: &spans)
      highlight(rows.filter { $0.kind != .removed }, language, into: &spans)
      start = end
    }
    let marks = emphasis(file.rows)
    return file.rows.map { row in cut(row.text, spans[row.id], marks[row.id] ?? []) }
  }

  private static func highlight(_ rows: [ReviewDiffFile.Row], _ language: String, into spans: inout [[SyntaxHighlighter.Span]]) {
    guard let all = SyntaxHighlighter.highlight(rows.map(\.text).joined(separator: "\n"), language: language) else { return }
    var (offset, next) = (0, all.startIndex)
    for row in rows {
      let length = row.text.utf8.count
      var line: [SyntaxHighlighter.Span] = []
      while next < all.endIndex {
        let end = min(all[next].end - offset, length)
        if end > (line.last?.end ?? 0) { line.append(.init(kind: all[next].kind, end: end)) }
        if all[next].end > offset + length { break }
        next += 1
      }
      spans[row.id] = line
      offset += length + 1
    }
  }

  private static func cut(_ text: String, _ spans: [SyntaxHighlighter.Span], _ marks: [Range<Int>]) -> [DiffPiece] {
    let bytes = Array(text.utf8)
    guard !bytes.isEmpty else { return [] }
    let edges = Set(spans.map(\.end) + marks.flatMap { [$0.lowerBound, $0.upperBound] } + [bytes.count]).filter { $0 > 0 && $0 <= bytes.count }.sorted()
    var (start, span) = (0, 0)
    return edges.map { end in
      while span < spans.count, spans[span].end <= start { span += 1 }
      defer { start = end }
      return DiffPiece(
        text: String(decoding: bytes[start..<end], as: UTF8.self), kind: span < spans.count ? spans[span].kind : .plain,
        emphasized: marks.contains { $0.contains(start) })
    }
  }

  /// The words that differ between a removed line and the added one in its place, as UTF-8 ranges.
  static func emphasis(_ rows: [ReviewDiffFile.Row]) -> [Int: [Range<Int>]] {
    var marks: [Int: [Range<Int>]] = [:]
    var start = 0
    while start < rows.count {
      guard rows[start].kind == .removed else {
        start += 1
        continue
      }
      let added = rows[start...].firstIndex { $0.kind != .removed } ?? rows.count
      let end = rows[added...].firstIndex { $0.kind != .added } ?? rows.count
      for (old, new) in zip(rows[start..<added], rows[added..<end]) where max(old.text.utf8.count, new.text.utf8.count) < 1000 {
        let (a, b) = (words(old.text), words(new.text))
        let change = b.map(\.text).difference(from: a.map(\.text))
        let removed = change.removals.compactMap { if case .remove(let offset, _, _) = $0 { a[offset].range } else { nil } }
        let inserted = change.insertions.compactMap { if case .insert(let offset, _, _) = $0 { b[offset].range } else { nil } }
        marks[old.id] = joined(removed, old.text)
        marks[new.id] = joined(inserted, new.text)
      }
      start = max(end, start + 1)
    }
    return marks
  }

  private static func words(_ text: String) -> [(text: Substring, range: Range<Int>)] {
    var result: [(text: Substring, range: Range<Int>)] = []
    var (index, offset) = (text.startIndex, 0)
    while index < text.endIndex {
      let isWord = { (character: Character) in character.isLetter || character.isNumber || character == "_" }
      let first = text[index]
      var end = text.index(after: index)
      while end < text.endIndex, isWord(first) ? isWord(text[end]) : first == " " && text[end] == " " { end = text.index(after: end) }
      let word = text[index..<end]
      result.append((word, offset..<offset + word.utf8.count))
      (index, offset) = (end, offset + word.utf8.count)
    }
    return result
  }

  /// Marks with a single character between them read as one.
  private static func joined(_ ranges: [Range<Int>], _ text: String) -> [Range<Int>] {
    ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { result, range in
      if let last = result.last, range.lowerBound - last.upperBound <= 1 {
        result[result.count - 1] = last.lowerBound..<range.upperBound
      } else {
        result.append(range)
      }
    }
  }
}

extension ReviewDiffFile {
  /// `excerptRows`: only the lines a review guide points at, with the other half of a change at its edge.
  public func excerpt(old: Bool, _ lines: ClosedRange<Int>) -> ReviewDiffFile? {
    let code = rows.filter { $0.kind != .hunk && $0.kind != .note }
    let inside = { (row: Row) in ((old ? row.kind == .added ? nil : row.old : row.kind == .removed ? nil : row.new)).map(lines.contains) == true }
    guard var first = code.firstIndex(where: inside), var last = code.lastIndex(where: inside) else { return nil }
    if !old, code[first].kind == .added {
      while first > 0, code[first - 1].kind == .removed, code[first - 1].hunk == code[first].hunk { first -= 1 }
    }
    if old, code[last].kind == .removed {
      while last < code.count - 1, code[last + 1].kind == .added, code[last + 1].hunk == code[last].hunk { last += 1 }
    }
    var result = self
    result.rows = Array(code[first...last])
    result.isComplete = true
    result.number()
    result.additions = result.rows.count { $0.kind == .added }
    result.deletions = result.rows.count { $0.kind == .removed }
    return result
  }
}
