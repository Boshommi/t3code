import Foundation

/// Port of packages/shared/src/terminalOutput.ts: command output as chat shows
/// it, colours plus lines that redraw in place. Counts UTF-16 code units, as the
/// server that ran the same model over the same bytes does.
public struct TerminalOutputState: Equatable, Sendable {
  /// Text whose only escapes are colours and styles (SGR).
  public var text: [UInt16] = []
  /// The cursor's place in a redrawn last line, and any unfinished escape.
  public var pending: [UInt16] = []
  public var truncated = false
  /// The style in effect where the last line starts.
  var linePen = TerminalPen()

  public static let empty = TerminalOutputState()

  public var string: String { String(decoding: text, as: UTF16.self) }

  /// `linePen` without unset attributes, for parity checks.
  public var debugPen: JSON {
    var fields: [String: JSON] = [:]
    if linePen.bold { fields["bold"] = true }
    if linePen.dim { fields["dim"] = true }
    if linePen.italic { fields["italic"] = true }
    if linePen.underline { fields["underline"] = true }
    if linePen.strike { fields["strike"] = true }
    if linePen.inverse { fields["inverse"] = true }
    if let color = linePen.color { fields["color"] = .string(color) }
    if let color = linePen.backgroundColor { fields["backgroundColor"] = .string(color) }
    return .object(fields)
  }
}

struct TerminalPen: Equatable, Sendable {
  var bold = false, dim = false, italic = false, underline = false, strike = false, inverse = false
  /// SGR parameters that select each colour as a foreground.
  var color: String?
  var backgroundColor: String?

  /// One sequence that sets exactly this pen, whatever was active before.
  var sgr: [UInt16] {
    var codes = ["0"]
    if bold { codes.append("1") }
    if dim { codes.append("2") }
    if italic { codes.append("3") }
    if underline { codes.append("4") }
    if inverse { codes.append("7") }
    if strike { codes.append("9") }
    if let color { codes.append(color) }
    if let backgroundColor {
      let parts = backgroundColor.split(separator: ";", maxSplits: 1)
      codes.append("\((Int(parts[0]) ?? 0) + 10)" + (parts.count > 1 ? ";\(parts[1])" : ""))
    }
    return Array("\u{1b}[\(codes.joined(separator: ";"))m".utf16)
  }

  /// One code per entry; a colon colour's colour space is dropped.
  private static func codes(_ sequence: ArraySlice<UInt16>) -> [Int] {
    // Every code that means something fits; longer numbers only need to stay out of range.
    let number = { (part: Substring) in part.isEmpty ? 0 : Int(part) ?? .max }
    return String(decoding: sequence.dropFirst(2).dropLast(), as: UTF16.self)
      .split(separator: ";", omittingEmptySubsequences: false).flatMap { param -> [Int] in
        var parts = param.split(separator: ":", omittingEmptySubsequences: false)
        if parts[0] == "4", parts.count > 1 { return [parts[1] == "0" ? 24 : 4] }
        if parts.count > 5, parts[1] == "2" { parts.remove(at: 2) }
        return parts.map(number)
      }
  }

  mutating func apply(_ sequence: ArraySlice<UInt16>) {
    let codes = Self.codes(sequence)
    var index = 0
    while index < codes.count {
      let code = codes[index]
      switch code {
      case 0: self = TerminalPen()
      case 1: bold = true
      case 2: dim = true
      case 3: italic = true
      case 4: underline = true
      case 7: inverse = true
      case 9: strike = true
      case 22: (bold, dim) = (false, false)
      case 23: italic = false
      case 24: underline = false
      case 27: inverse = false
      case 29: strike = false
      case 30...37, 90...97: color = String(code)
      case 40...47, 100...107: backgroundColor = String(code - 10)
      case 39: color = nil
      case 49: backgroundColor = nil
      case 38, 48, 58:
        let rgb = index + 1 < codes.count && codes[index + 1] == 2
        let start = min(codes.count, index + 2)
        let values = codes[start..<min(codes.count, max(start, index + (rgb ? 5 : 3)))]
        index += rgb ? 4 : 2
        if values.count == (rgb ? 3 : 1), values.allSatisfy({ $0 <= 255 }) {
          let selected = "38;\(rgb ? 2 : 5);\(values.map(String.init).joined(separator: ";"))"
          // Nothing renders 58, the underline colour.
          if code == 38 { color = selected }
          if code == 48 { backgroundColor = selected }
        }
      default: break
      }
      index += 1
    }
  }
}

public enum TerminalOutput {
  public static let tailChars = 64 * 1024
  static let esc: UInt16 = 0x1b
  static let newline: UInt16 = 0x0a
  static let backslash: UInt16 = 0x5c
  static let bracket: UInt16 = 0x5b
  static let bell: UInt16 = 0x07
  /// How far past a line's end a cursor escape can move.
  static let maxColumn = 256
  static let tabWidth = 8
  static let plainSgr = TerminalPen().sgr
  /// Pending on a redrawn line whose cursor is at its end: erasing there changes
  /// nothing, but keeps later tabs moving the cursor.
  static let redrawn = Array("\u{1b}[K".utf16)

  static func isPrintable(_ unit: UInt16) -> Bool { unit >= 0x20 && unit <= 0x7e }
  static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
  /// `]`, `P`, `X`, `^`, `_`: the openers of a control string.
  static func opensString(_ unit: UInt16) -> Bool {
    unit == 0x5d || unit == 0x50 || unit == 0x58 || unit == 0x5e || unit == 0x5f
  }
  /// `C`, `D`, `G`, `K`: cursor moves within a line, and its erase.
  static func movesCursor(_ unit: UInt16) -> Bool {
    unit == 0x43 || unit == 0x44 || unit == 0x47 || unit == 0x4b
  }

  /// The end of the colour sequence that starts at `index`.
  static func sgrEnd(_ text: ArraySlice<UInt16>, _ index: Int) -> Int? {
    guard text[index] == esc, index + 1 < text.endIndex, text[index + 1] == bracket else { return nil }
    var end = index + 2
    while end < text.endIndex, text[end] >= 0x30, text[end] <= 0x3b { end += 1 }
    return end < text.endIndex && text[end] == 0x6d ? end + 1 : nil
  }

  static func applyStyles(of text: ArraySlice<UInt16>, to pen: inout TerminalPen) -> Int {
    var styleChars = 0
    var index = text.startIndex
    while let next = text[index...].firstIndex(of: esc) {
      if let end = sgrEnd(text, next) {
        pen.apply(text[next..<end])
        styleChars += end - next
        index = end
      } else {
        index = next + 1
      }
    }
    return styleChars
  }

  /// The end and replacement of the control that starts with the escape at
  /// `index`, or nil when it is unfinished (the TS `CONTROLS` alternatives, in order).
  private static func control(_ text: [UInt16], _ index: Int) -> (end: Int, kept: ArraySlice<UInt16>)? {
    let count = text.count
    guard index + 1 < count else { return nil }
    let next = text[index + 1]
    if opensString(next) {
      // A complete image may span lines.
      if next == 0x50, let end = text[(index + 2)...].firstIndex(of: esc), end + 1 < count, text[end + 1] == backslash {
        return (end + 2, [])
      }
      var end = index + 2
      while end < count, text[end] != bell, text[end] != esc, text[end] != newline { end += 1 }
      if end == count { return (count, text[index..<(index + 2)]) }
      if text[end] == bell { return (end + 1, []) }
      if text[end] == newline { return (end, []) }
      if end + 1 == count { return (count, text[index..<(index + 2)] + [esc]) }
      return (text[end + 1] == backslash ? end + 2 : end, [])
    }
    if next == bracket {
      var end = index + 2
      while end < count, text[end] >= 0x20, text[end] <= 0x3f { end += 1 }
      if end == count { return end - index - 2 >= 65 ? (count, []) : nil }
      guard isPrintable(text[end]) else { return (end, []) }
      let parameters = text[(index + 2)..<end]
      let final = text[end]
      end += 1
      if final == 0x6d, parameters.allSatisfy({ $0 >= 0x30 && $0 <= 0x3b }) { return (end, text[index..<end]) }
      if movesCursor(final), parameters.allSatisfy(isDigit) { return (end, text[index..<end]) }
      // Erasing the screen below the cursor still erases the rest of its line.
      if final == 0x4a, parameters.isEmpty || Array(parameters) == [0x30] { return (end, redrawn[...]) }
      return (end, [])
    }
    var end = index + 1
    while end < count, text[end] >= 0x20, text[end] <= 0x2f { end += 1 }
    if end == count {
      return end - index - 1 >= 65 ? (count, []) : nil
    }
    if end > index + 1, text[end] >= 0x30, text[end] <= 0x7e { return (end + 1, []) }
    if !isPrintable(text[end]) { return (end, []) }
    return (index + 2, [])
  }

  /// Broken escapes end at the first character outside their grammar, so they
  /// cannot hide what follows.
  private static func simplifyControls(_ raw: [UInt16]) -> [UInt16] {
    var out: [UInt16] = []
    out.reserveCapacity(raw.count)
    var index = 0
    while index < raw.count {
      let unit = raw[index]
      if unit == esc {
        if let (end, kept) = control(raw, index) {
          out += kept
          index = end
          continue
        }
        // The unfinished escape alone is copied; what follows it is scanned as usual.
        out.append(unit)
      } else if unit >= 0x20 ? unit != 0x7f : unit >= 0x08 && unit <= 0x0a || unit == 0x0d {
        out.append(unit)
      }
      index += 1
    }
    return out
  }

  /// Where an escape that the next chunk may finish starts.
  private static func unfinishedEscape(_ text: [UInt16]) -> Int {
    guard let last = text.lastIndex(of: esc) else { return text.count }
    if last == text.count - 1, last >= 2, opensString(text[last - 1]), text[last - 2] == esc { return last - 2 }
    let rest = text[(last + 1)...]
    guard let first = rest.first else { return last }
    if opensString(first), rest.count == 1 { return last }
    let unfinished =
      first == bracket
      ? rest.dropFirst().allSatisfy { $0 >= 0x20 && $0 <= 0x3f } : rest.allSatisfy { $0 >= 0x20 && $0 <= 0x2f }
    return unfinished ? last : text.count
  }

  private static func hasCursorMove(_ text: ArraySlice<UInt16>) -> Bool {
    var index = text.startIndex
    while index < text.endIndex {
      let unit = text[index]
      if unit == 0x08 { return true }
      if unit == 0x0d, index + 1 == text.endIndex || text[index + 1] != newline { return true }
      if unit == esc, index + 1 < text.endIndex, text[index + 1] == bracket {
        var end = index + 2
        while end < text.endIndex, isDigit(text[end]) { end += 1 }
        if end < text.endIndex, movesCursor(text[end]) { return true }
      }
      index += 1
    }
    return false
  }

  /// Runs one line's cursor moves and erases, so later characters overwrite earlier ones.
  private static func foldLine(_ raw: ArraySlice<UInt16>, _ linePen: TerminalPen)
    -> (text: [UInt16], cursor: [UInt16], pen: TerminalPen)
  {
    // Trailing returns may be part of a split CRLF. Only a later write makes them a redraw.
    var line = raw
    while line.last == 0x0d { line.removeLast() }
    var pen = linePen
    if !hasCursorMove(line) {
      _ = applyStyles(of: line, to: &pen)
      return (Array(line), [], pen)
    }
    // Code points, so an overwrite never splits a pair; styles index `sgrs`.
    var characters: [UInt32] = []
    var styles: [Int] = []
    var sgrs = [plainSgr, pen.sgr]
    if sgrs[1] == sgrs[0] { sgrs.removeLast() }
    var style = sgrs.count - 1
    var written = style
    var column = 0
    func pad(to width: Int) {
      while characters.count < width {
        characters.append(0x20)
        styles.append(0)
      }
    }
    var index = line.startIndex
    while index < line.endIndex {
      let unit = line[index]
      switch unit {
      case 0x0d: column = 0
      case 0x08: column = max(0, column - 1)
      case 0x09:
        column += tabWidth - column % tabWidth
        // Blanks written past the line's end keep the cursor on text, so the next chunk can find it.
        pad(to: column)
      case esc:
        if let end = sgrEnd(line, index) {
          pen.apply(line[index..<end])
          let sgr = pen.sgr
          style = sgrs.firstIndex(of: sgr) ?? sgrs.count
          if style == sgrs.count { sgrs.append(sgr) }
          index = end
          continue
        }
        var end = index + 1
        guard end < line.endIndex, line[end] == bracket else { break }
        end += 1
        let digits = end
        while end < line.endIndex, isDigit(line[end]) { end += 1 }
        guard end < line.endIndex, movesCursor(line[end]) else { break }
        let param = String(decoding: line[digits..<end], as: UTF16.self)
        // Far past any line's end, so sums below cannot overflow.
        let number = param.isEmpty ? 0 : min(Int(param) ?? .max, 1 << 40)
        let count = max(1, number)
        if line[end] == 0x4b {
          if param == "1" {
            for cell in 0..<min(characters.count, column + 1) { (characters[cell], styles[cell]) = (0x20, 0) }
          } else {
            let length = number == 0 ? min(characters.count, column) : 0
            characters.removeSubrange(length...)
            styles.removeSubrange(length...)
          }
        } else {
          let target =
            line[end] == 0x47 ? count - 1 : line[end] == 0x43 ? column + count : max(0, column - count)
          column = min(target, max(characters.count, maxColumn))
        }
        index = end + 1
        continue
      default:
        pad(to: column)
        var scalar = UInt32(unit)
        if unit >= 0xd800, unit <= 0xdbff, index + 1 < line.endIndex, line[index + 1] >= 0xdc00, line[index + 1] <= 0xdfff {
          scalar = 0x10000 + (UInt32(unit) - 0xd800) << 10 + UInt32(line[index + 1]) - 0xdc00
          index += 1
        }
        if column < characters.count {
          (characters[column], styles[column]) = (scalar, style)
        } else {
          characters.append(scalar)
          styles.append(style)
        }
        column += 1
      }
      index += 1
    }
    var text: [UInt16] = []
    text.reserveCapacity(characters.count + 16)
    for (cell, character) in characters.enumerated() {
      if styles[cell] != written {
        written = styles[cell]
        text += sgrs[written]
      }
      if character >= 0x10000 {
        text.append(UInt16(0xd800 + (character - 0x10000) >> 10))
        text.append(UInt16(0xdc00 + (character - 0x10000) & 0x3ff))
      } else {
        text.append(UInt16(character))
      }
    }
    if style != written { text += sgrs[style] }
    let offset = column - characters.count
    let cursor =
      offset == 0
      ? redrawn : column == 0 ? [0x0d] : Array("\u{1b}[\(abs(offset))\(offset < 0 ? "D" : "C")".utf16)
    return (text, cursor, pen)
  }

  private static func fold(
    line: ArraySlice<UInt16>, pending linePending: [UInt16], chunk: [UInt16], pen linePen: TerminalPen
  ) -> (text: [UInt16], pending: [UInt16], linePen: TerminalPen) {
    // Only a tab needs to know the line was redrawn, so other chunks do not fold the line again.
    let wasRedrawn = linePending.starts(with: redrawn) && !chunk.contains(0x09)
    let controlled = simplifyControls(line + (wasRedrawn ? linePending.dropFirst(redrawn.count) : linePending[...]) + chunk)
    let end = unfinishedEscape(controlled)
    let complete = controlled[..<end]
    let unfinished = Array(controlled[end...])
    var pen = linePen
    // Ordinary logs need no per-line buffers. Only styles before the last line carry into it.
    if !hasCursorMove(complete) {
      let settled = complete.lastIndex(of: newline).map { $0 + 1 } ?? 0
      _ = applyStyles(of: complete[..<settled], to: &pen)
      let text = complete.contains(0x0d) ? complete.filter { $0 != 0x0d } : Array(complete)
      return (text, wasRedrawn && settled == 0 ? redrawn + unfinished : unfinished, pen)
    }
    var lines = complete.split(separator: newline, omittingEmptySubsequences: false)
    let last = lines.removeLast()
    var text: [UInt16] = []
    for finished in lines {
      let folded = foldLine(finished, pen)
      text += folded.text
      text.append(newline)
      pen = folded.pen
    }
    let folded = foldLine(last, pen)
    return (text + folded.text, (last.last == 0x0d ? [0x0d] : folded.cursor) + unfinished, pen)
  }

  /// Keeps the end of the text in its colours, starting on a fresh line when one is near the cut.
  private static func keepTail(_ text: [UInt16], _ maxChars: Int) -> (text: [UInt16], truncated: Bool) {
    if text.count <= maxChars { return (text, false) }
    var start = text.count - maxChars
    if let next = text[(start - 1)...].firstIndex(of: newline), (next - start) * 4 < maxChars {
      start = next + 1
    } else {
      if let escape = text[..<start].lastIndex(of: esc) {
        start = max(start, (text[escape...].firstIndex(of: 0x6d) ?? -1) + 1)
      }
      if start < text.count, text[start] >= 0xdc00, text[start] <= 0xdfff { start += 1 }
    }
    var pen = TerminalPen()
    let styleChars = applyStyles(of: text[..<start], to: &pen)
    // The restored style can be longer than what was cut, so lengths cannot show whether text was lost.
    return ((pen == TerminalPen() ? [] : pen.sgr) + text[start...], start > styleChars)
  }

  /// `appendTerminalOutput`: one decoded chunk onto a bounded state.
  public static func append(
    _ state: TerminalOutputState, _ chunk: String, maxChars: Int = tailChars
  ) -> TerminalOutputState {
    append(state, units: Array(chunk.utf16), maxChars: maxChars)
  }

  public static func append(
    _ state: TerminalOutputState, units chunk: [UInt16], maxChars: Int = tailChars
  ) -> TerminalOutputState {
    // Only the current line can still change.
    let settled = state.text.lastIndex(of: newline).map { $0 + 1 } ?? 0
    let folded = fold(line: state.text[settled...], pending: state.pending, chunk: chunk, pen: state.linePen)
    let kept = keepTail(state.text[..<settled] + folded.text, maxChars)
    return TerminalOutputState(
      text: kept.text, pending: folded.pending, truncated: state.truncated || kept.truncated, linePen: folded.linePen)
  }

  /// Servers through 0.1.17 scrolled history out of a 64-row screen with blank rows and erased them.
  private static let legacyScrollPadding = String(repeating: "\n", count: 64) + "\u{1b}[2J"

  /// state/commandOutput.ts `applyCommandOutputFrame`.
  public static func apply(frame: JSON, to state: TerminalOutputState) -> TerminalOutputState {
    let replaces = frame["kind"]?.string == "replace"
    var base = replaces ? .empty : state
    base.truncated = base.truncated || frame["truncated"]?.bool == true
    var text = frame["text"]?.string ?? ""
    if replaces, frame["running"]?.bool == true, let padding = text.range(of: legacyScrollPadding) {
      text.replaceSubrange(padding, with: "\n")
    }
    return append(base, text)
  }

  /// `terminalOutputPlainText`: shown output without its colour codes.
  public static func plainText(_ text: String) -> String {
    let folded = fold(line: [], pending: [], chunk: Array(text.utf16), pen: TerminalPen()).text
    var plain: [UInt16] = []
    plain.reserveCapacity(folded.count)
    var index = 0
    while index < folded.count {
      if let end = sgrEnd(folded[...], index) {
        index = end
      } else {
        plain.append(folded[index])
        index += 1
      }
    }
    return String(decoding: plain, as: UTF16.self)
  }
}
