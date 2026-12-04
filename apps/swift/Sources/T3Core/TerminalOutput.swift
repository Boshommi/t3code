import Foundation

/// Port of packages/shared/src/terminalOutput.ts (`appendTerminalOutput` and
/// `terminalOutputTail`). The server runs the same model before output crosses
/// the wire, so client and server must reach identical states: everything here
/// counts UTF-16 code units and follows JavaScript's number semantics, exactly
/// as the TypeScript does.
public struct TerminalOutputState: Equatable, Sendable {
  /// Fixed lines then the live window; contains only SGR escapes.
  public var text: [UInt16]
  public var truncated: Bool
  /// An unfinished escape sequence awaiting the next chunk.
  public var pending: [UInt16]
  var screen: TerminalScreen

  public static let empty = TerminalOutputState(
    text: [], truncated: false, pending: [],
    screen: TerminalScreen(settled: [], lines: [[]], row: 0, col: 0, pen: "", saved: nil))

  public var string: String { String(decoding: text, as: UTF16.self) }

  /// Cursor state, for parity checks.
  public var debugCursor: (row: Int, col: Int, pen: String, saved: (row: Int, col: Int)?) {
    (screen.row, screen.col, screen.pen, screen.saved.map { ($0.row, $0.col) })
  }
}

struct Run: Equatable, Sendable {
  var pen: String
  var text: [UInt16]
}

typealias Line = [Run]

struct TerminalScreen: Equatable, Sendable {
  var settled: [UInt16]
  var lines: [Line]
  var row: Int
  var col: Int
  var pen: String
  var saved: Position?
}

struct Position: Equatable, Sendable {
  var row: Int
  var col: Int
}

public enum TerminalOutput {
  public static let tailChars = 64 * 1024
  static let liveLines = 64
  static let maxPendingEscape = 64
  static let maxLineRuns = 2_048
  static let esc: UInt16 = 0x1b

  static func u16(_ text: String) -> [UInt16] { Array(text.utf16) }

  static func sgr(_ pen: String) -> [UInt16] {
    pen.isEmpty ? u16("\u{1b}[0m") : u16("\u{1b}[0;\(pen)m")
  }

  static func lineLength(_ line: Line) -> Int { line.reduce(0) { $0 + $1.text.count } }

  static func sliceLine(_ line: Line, _ start: Int, _ end: Int) -> [Run] {
    var out: [Run] = []
    var offset = 0
    for run in line {
      let runEnd = offset + run.text.count
      if runEnd > start, offset < end {
        let from = max(0, start - offset)
        let to = min(run.text.count, end - offset)
        out.append(Run(pen: run.pen, text: from < to ? Array(run.text[from..<to]) : []))
      }
      offset = runEnd
      if offset >= end { break }
    }
    return out
  }

  static func pushRun(_ runs: inout [Run], _ run: Run) {
    if run.text.isEmpty { return }
    if let last = runs.last, last.pen == run.pen {
      runs[runs.count - 1].text += run.text
    } else {
      runs.append(run)
    }
  }

  static func trimLineStart(_ runs: inout [Run], _ count: Int) {
    var dropped = 0
    var remaining = count
    while remaining > 0, dropped < runs.count {
      let run = runs[dropped]
      if run.text.count <= remaining {
        remaining -= run.text.count
        dropped += 1
      } else {
        runs[dropped] = Run(pen: run.pen, text: Array(run.text[remaining...]))
        remaining = 0
      }
    }
    if dropped > 0 { runs.removeFirst(dropped) }
  }

  static func spaces(_ count: Int) -> [UInt16] { Array(repeating: 0x20, count: max(0, count)) }

  static func writeLine(_ line: Line, _ col: Int, _ text: [UInt16], _ pen: String) -> Line {
    let length = lineLength(line)
    if col == length {
      var runs = line
      pushRun(&runs, Run(pen: pen, text: text))
      return runs
    }
    var runs: [Run] = []
    for run in sliceLine(line, 0, min(col, length)) { pushRun(&runs, run) }
    if col > length { pushRun(&runs, Run(pen: "", text: spaces(col - length))) }
    pushRun(&runs, Run(pen: pen, text: text))
    for run in sliceLine(line, col + text.count, length) { pushRun(&runs, run) }
    return runs
  }

  static func eraseLine(_ line: Line, _ col: Int, _ mode: Double) -> Line {
    let length = lineLength(line)
    if mode == 0 { return sliceLine(line, 0, col) }
    if mode == 1 {
      var runs: [Run] = []
      pushRun(&runs, Run(pen: "", text: spaces(min(col + 1, length))))
      for run in sliceLine(line, col + 1, length) { pushRun(&runs, run) }
      return runs
    }
    return []
  }

  static func serializeLine(_ line: Line) -> [UInt16] {
    var out: [UInt16] = []
    var current = ""
    for run in line {
      if run.pen != current {
        out += sgr(run.pen)
        current = run.pen
      }
      out += run.text
    }
    return current.isEmpty ? out : out + sgr("")
  }

  // MARK: - SGR

  struct Attributes {
    var bold = false, dim = false, italic = false, underline = false, strike = false, inverse = false
    var fg = "", bg = ""
  }

  /// JavaScript `Number(string)` for the characters a CSI sequence can carry.
  static func jsNumber(_ text: Substring) -> Double {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return 0 }
    var body = Substring(trimmed)
    var sign = 1.0
    if body.first == "+" || body.first == "-" {
      sign = body.first == "-" ? -1 : 1
      body = body.dropFirst()
    }
    if body == "Infinity" { return sign * .infinity }
    let parts = body.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count <= 2, !body.isEmpty, body != ".",
      parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } })
    else { return .nan }
    var literal = String(body)
    if literal.hasPrefix(".") { literal = "0" + literal }
    if literal.hasSuffix(".") { literal += "0" }
    return sign * (Double(literal) ?? .nan)
  }

  /// JavaScript `String(number)`.
  static func jsString(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value > 0 ? "Infinity" : "-Infinity" }
    if value == value.rounded(), abs(value) < 1e21 { return String(Int64(value)) }
    return String(value)
  }

  /// JavaScript `value & 255`.
  static func byte(_ value: Double) -> Int {
    guard value.isFinite else { return 0 }
    let wrapped = fmod(value.rounded(.towardZero), 4_294_967_296)
    return Int(Int64(wrapped) & 255)
  }

  static func parsePen(_ pen: String) -> Attributes {
    var attributes = Attributes()
    if !pen.isEmpty { applySgr(&attributes, pen.split(separator: ";", omittingEmptySubsequences: false).map(jsNumber)) }
    return attributes
  }

  static func formatPen(_ a: Attributes) -> String {
    var parts: [String] = []
    if a.bold { parts.append("1") }
    if a.dim { parts.append("2") }
    if a.italic { parts.append("3") }
    if a.underline { parts.append("4") }
    if a.inverse { parts.append("7") }
    if a.strike { parts.append("9") }
    if !a.fg.isEmpty { parts.append(a.fg) }
    if !a.bg.isEmpty { parts.append(a.bg) }
    return parts.joined(separator: ";")
  }

  static func extendedColor(_ code: Double, _ params: [Double], _ index: Int) -> (String?, Int) {
    let at = { (i: Int) -> Double? in i < params.count ? params[i] : nil }
    let mode = at(index + 1)
    if mode == 5 {
      guard let value = at(index + 2), !(value > 255) else { return (nil, index + 3) }
      return ("\(jsString(code));5;\(jsString(value))", index + 3)
    }
    if mode == 2 {
      guard let r = at(index + 2), let g = at(index + 3), let b = at(index + 4) else { return (nil, index + 5) }
      return ("\(jsString(code));2;\(byte(r));\(byte(g));\(byte(b))", index + 5)
    }
    return (nil, index + 2)
  }

  static func applySgr(_ a: inout Attributes, _ input: [Double]) {
    let params = input.isEmpty ? [0] : input
    var index = 0
    while index < params.count {
      let code = params[index]
      if code == 0 || code.isNaN {
        a = Attributes()
      } else if code == 1 { a.bold = true }
      else if code == 2 { a.dim = true }
      else if code == 3 { a.italic = true }
      else if code == 4 { a.underline = true }
      else if code == 7 { a.inverse = true }
      else if code == 9 { a.strike = true }
      else if code == 22 { a.bold = false; a.dim = false }
      else if code == 23 { a.italic = false }
      else if code == 24 { a.underline = false }
      else if code == 27 { a.inverse = false }
      else if code == 29 { a.strike = false }
      else if (code >= 30 && code <= 37) || (code >= 90 && code <= 97) { a.fg = jsString(code) }
      else if (code >= 40 && code <= 47) || (code >= 100 && code <= 107) { a.bg = jsString(code) }
      else if code == 39 { a.fg = "" }
      else if code == 49 { a.bg = "" }
      else if code == 38 || code == 48 {
        let (color, next) = extendedColor(code, params, index)
        if let color { if code == 38 { a.fg = color } else { a.bg = color } }
        index = next
        continue
      }
      index += 1
    }
  }

  static let stringIntroducers: Set<UInt16> = [0x5d, 0x50, 0x58, 0x5f, 0x5e]  // ] P X _ ^

  static func escapeLength(_ input: [UInt16], _ index: Int) -> Int {
    guard index + 1 < input.count else { return -1 }
    let next = input[index + 1]
    if next == 0x5b {  // [
      var cursor = index + 2
      while cursor < input.count {
        if input[cursor] >= 0x40, input[cursor] <= 0x7e { return cursor - index + 1 }
        cursor += 1
      }
      return -1
    }
    if stringIntroducers.contains(next) {
      var cursor = index + 2
      while cursor < input.count {
        if input[cursor] == 0x07 { return cursor - index + 1 }
        if input[cursor] == 0x0a { return cursor - index }
        if input[cursor] == esc {
          if cursor + 1 >= input.count { return -1 }
          if input[cursor + 1] == 0x5c { return cursor - index + 2 }
        }
        cursor += 1
      }
      return -1
    }
    if next == 0x28 || next == 0x29 || next == 0x2a || next == 0x2b {  // ( ) * +
      return index + 2 < input.count ? 3 : -1
    }
    return 2
  }

  static func csiParams(_ params: String) -> [Double] {
    var numbers: [Double] = []
    for part in params.split(separator: ";", omittingEmptySubsequences: false) {
      guard part.contains(":") else {
        numbers.append(jsNumber(part))
        continue
      }
      var sub = part.split(separator: ":", omittingEmptySubsequences: false).map(jsNumber)
      if sub[0] == 38 || sub[0] == 48, sub.count >= 6, sub[1] == 2 { sub.remove(at: 2) }
      numbers += sub
    }
    return numbers
  }

  // MARK: - Terminal

  struct Terminal {
    var settled: [UInt16]
    var lines: [Line]
    var row: Int
    var col: Int
    var pen: String
    var saved: Position?
    var dropped = false
    let maxChars: Int

    init(_ screen: TerminalScreen, maxChars: Int) {
      settled = screen.settled
      lines = screen.lines
      row = screen.row
      col = screen.col
      pen = screen.pen
      saved = screen.saved
      self.maxChars = maxChars
    }

    mutating func write(_ text: [UInt16]) {
      var line = TerminalOutput.writeLine(lines[row], col, text, pen)
      col += text.count
      if line.count > TerminalOutput.maxLineRuns {
        let keep = line.count - TerminalOutput.maxLineRuns / 8
        let plain = line[..<keep].flatMap(\.text)
        line = [Run(pen: "", text: plain)] + line[keep...]
      }
      var current = TerminalOutput.lineLength(line)
      if current > maxChars {
        var removed = current - maxChars
        TerminalOutput.trimLineStart(&line, removed)
        if let first = line.first?.text.first, first >= 0xdc00, first <= 0xdfff {
          TerminalOutput.trimLineStart(&line, 1)
          removed += 1
        }
        current -= removed
        dropped = true
        col = max(0, col - removed)
        if let position = saved, position.row == row {
          saved = Position(row: position.row, col: max(0, position.col - removed))
        }
      }
      lines[row] = line
    }

    mutating func newline() {
      row += 1
      col = 0
      if row == lines.count { lines.append([]) }
      while lines.count > TerminalOutput.liveLines { _ = scrollOut() }
    }

    mutating func scrollOut() -> Int {
      let line = lines.removeFirst()
      settle(line)
      row -= 1
      if let position = saved { saved = Position(row: max(0, position.row - 1), col: position.col) }
      return TerminalOutput.lineLength(line)
    }

    mutating func settle(_ line: Line) {
      settled += TerminalOutput.serializeLine(line) + [0x0a]
      if settled.count > 2 * maxChars {
        settled = TerminalOutput.tail(settled, maxChars).text
        dropped = true
      }
    }

    mutating func moveTo(_ row: Double, _ col: Double) {
      self.row = Int(max(0, min(Double(lines.count - 1), row)).rounded(.towardZero))
      self.col = Int(max(0, min(Double(TerminalOutput.tailChars), col)).rounded(.towardZero))
    }

    mutating func csi(_ params: String, _ final: UInt16) {
      if let first = params.first, "?>=".contains(first) { return }
      let numbers = params.isEmpty ? [] : TerminalOutput.csiParams(params)
      let first = numbers.first.flatMap { $0.isNaN || $0 == 0 ? nil : $0 } ?? 1
      let count = max(1, first)
      let r = Double(row), c = Double(col)
      switch final {
      case 0x6d:  // m
        var attributes = TerminalOutput.parsePen(pen)
        TerminalOutput.applySgr(&attributes, numbers)
        pen = TerminalOutput.formatPen(attributes)
      case 0x41: moveTo(r - count, c)  // A
      case 0x42: moveTo(r + count, c)  // B
      case 0x43: moveTo(r, c + count)  // C
      case 0x44: moveTo(r, c - count)  // D
      case 0x45: moveTo(r + count, 0)  // E
      case 0x46: moveTo(r - count, 0)  // F
      case 0x47: moveTo(r, count - 1)  // G
      case 0x48, 0x66:  // H f
        let second = numbers.count > 1 && !numbers[1].isNaN && numbers[1] != 0 ? numbers[1] : 1
        moveTo(count - 1, max(1, second) - 1)
      case 0x4b:  // K
        lines[row] = TerminalOutput.eraseLine(lines[row], col, numbers.first ?? 0)
      case 0x4a:  // J
        let mode = numbers.first ?? 0
        if mode == 0 {
          lines[row] = TerminalOutput.eraseLine(lines[row], col, 0)
          lines.removeSubrange((row + 1)...)
        } else if mode == 1 {
          for index in 0..<row { lines[index] = [] }
          lines[row] = TerminalOutput.eraseLine(lines[row], col, 1)
        } else if mode == 3 {
          if !settled.isEmpty { dropped = true }
          settled = []
        } else {
          lines = [[]]
          row = 0
          col = 0
        }
      case 0x73: saved = Position(row: row, col: col)  // s
      case 0x75: if let position = saved { moveTo(Double(position.row), Double(position.col)) }  // u
      default: break
      }
    }

    mutating func escape(_ sequence: ArraySlice<UInt16>) {
      let bytes = Array(sequence)
      if bytes.count >= 2, bytes[1] == 0x5b {
        csi(String(decoding: bytes[2..<(bytes.count - 1)], as: UTF16.self), bytes[bytes.count - 1])
      } else if bytes == [TerminalOutput.esc, 0x37] {
        saved = Position(row: row, col: col)
      } else if bytes == [TerminalOutput.esc, 0x38] {
        if let position = saved { moveTo(Double(position.row), Double(position.col)) }
      } else if bytes == [TerminalOutput.esc, 0x4d] {
        moveTo(Double(row - 1), Double(col))
      }
    }

    mutating func feed(_ input: [UInt16]) -> [UInt16] {
      var printable = 0
      var index = 0
      while index < input.count {
        let code = input[index]
        if code == 0x09 || (code >= 0x20 && code != 0x7f && (code < 0x80 || code > 0x9f)) {
          index += 1
          continue
        }
        if index > printable { write(Array(input[printable..<index])) }
        printable = index + 1
        if code == 0x0a {
          newline()
        } else if code == 0x0d {
          col = 0
        } else if code == 0x08 {
          col = max(0, col - 1)
        } else if code == TerminalOutput.esc {
          let length = TerminalOutput.escapeLength(input, index)
          if length == -1 {
            let fragment = Array(input[index...])
            if fragment.count <= TerminalOutput.maxPendingEscape { return fragment }
            if TerminalOutput.stringIntroducers.contains(fragment[1]) {
              return Array(fragment[0..<2]) + (fragment.last == TerminalOutput.esc ? [TerminalOutput.esc] : [])
            }
            return []
          }
          escape(input[index..<(index + length)])
          index += length - 1
          printable = index + 1
        }
        index += 1
      }
      if input.count > printable { write(Array(input[printable...])) }
      return []
    }
  }

  // MARK: - Public API

  static func indexOf(_ text: [UInt16], _ needle: [UInt16], from: Int) -> Int {
    guard !needle.isEmpty, from <= text.count - needle.count else { return -1 }
    var index = max(0, from)
    while index <= text.count - needle.count {
      if text[index] == needle[0], Array(text[index..<(index + needle.count)]) == needle { return index }
      index += 1
    }
    return -1
  }

  static func styleAt(_ text: [UInt16], _ index: Int) -> (start: Int, prefix: [UInt16]) {
    var lineStart = 0
    var probe = min(index - 1, text.count - 1)
    while probe >= 0 {
      if text[probe] == 0x0a {
        lineStart = probe + 1
        break
      }
      probe -= 1
    }
    var prefix: [UInt16] = []
    var cursor = lineStart
    let introducer: [UInt16] = [esc, 0x5b]
    while cursor < index {
      let found = indexOf(text, introducer, from: cursor)
      if found == -1 || found >= index { break }
      let end = indexOf(text, [0x6d], from: found)
      if end == -1 { break }
      if end >= index { return (end + 1, Array(text[found...end])) }
      prefix = Array(text[found...end])
      cursor = end + 1
    }
    return (index, prefix == sgr("") ? [] : prefix)
  }

  /// `terminalOutputTail`: the last `maxChars`, preferring a fresh line.
  public static func tail(_ text: [UInt16], _ maxChars: Int) -> (text: [UInt16], truncated: Bool) {
    if text.count <= maxChars { return (text, false) }
    var start = text.count - maxChars
    let newline = indexOf(text, [0x0a], from: start)
    if newline != -1, Double(newline - start) < Double(maxChars) / 4 {
      return (Array(text[(newline + 1)...]), true)
    }
    let style = styleAt(text, start)
    start = style.start
    if start < text.count, text[start] >= 0xdc00, text[start] <= 0xdfff { start += 1 }
    return (style.prefix + (start < text.count ? Array(text[start...]) : []), true)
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
    let input = state.pending + chunk
    if input.isEmpty { return state }
    var terminal = Terminal(state.screen, maxChars: maxChars)
    let pending = terminal.feed(input)
    var truncated = state.truncated
    var windowChars = terminal.lines.reduce(0) { $0 + lineLength($1) }
    while windowChars > maxChars, terminal.row > 0 { windowChars -= terminal.scrollOut() }
    if windowChars > maxChars {
      var budget = maxChars
      for row in 0...terminal.row { budget -= lineLength(terminal.lines[row]) }
      var row = terminal.row + 1
      while row < terminal.lines.count {
        let line = terminal.lines[row]
        let length = lineLength(line)
        let keep = max(0, min(length, budget))
        if keep < length {
          truncated = true
          terminal.lines[row] = sliceLine(line, length - keep, length)
          if let position = terminal.saved, position.row == row {
            terminal.saved = Position(row: position.row, col: max(0, position.col - (length - keep)))
          }
        }
        budget -= keep
        row += 1
      }
    }
    if terminal.dropped { truncated = true }
    let settled = tail(terminal.settled, maxChars)
    var window: [UInt16] = []
    for (index, line) in terminal.lines.enumerated() {
      if index > 0 { window.append(0x0a) }
      window += serializeLine(line)
    }
    let shown = tail(settled.text + window, maxChars)
    return TerminalOutputState(
      text: shown.text, truncated: truncated || settled.truncated || shown.truncated, pending: pending,
      screen: TerminalScreen(
        settled: settled.text, lines: terminal.lines, row: terminal.row, col: terminal.col,
        pen: terminal.pen, saved: terminal.saved))
  }

  /// `terminalOutputPlainText`: shown output without its colour codes.
  public static func plainText(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)
  }
}
