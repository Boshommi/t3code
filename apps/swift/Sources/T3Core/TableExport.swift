import Foundation

/// packages/shared/src/markdownClipboard.ts: a chat table in the formats
/// other apps take. Cells arrive as displayed text, without Markdown.
public enum TableExport {
  public typealias Alignment = MarkdownBlock.Table.Alignment

  private static func line(_ cell: String) -> String {
    cell.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  public static func csv(_ rows: [[String]]) -> String {
    rows.map { row in
      row.map { cell in
        let quoted = cell.contains { "\",\n\u{2028}\u{2029}".contains($0) } || cell != cell.trimmingCharacters(in: .whitespaces)
        return quoted ? "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\"" : cell
      }.joined(separator: ",")
    }.joined(separator: "\n")
  }

  /// `source` cells keep their Markdown.
  public static func markdown(_ rows: [[String]], alignments: [Alignment]) -> String {
    guard let header = rows.first else { return "" }
    let row = { (cells: [String]) in "| \(cells.map { $0.replacing(/\\?\|/, with: "\\|") }.joined(separator: " | ")) |" }
    let rule = header.indices.map { column -> String in
      switch column < alignments.count ? alignments[column] : .leading {
      case .leading: return "---"
      case .center: return ":---:"
      case .trailing: return "---:"
      }
    }
    return ([row(header), "| \(rule.joined(separator: " | ")) |"] + rows.dropFirst().map(row)).joined(separator: "\n")
  }

  public static func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }

  public static func html(_ rows: [[String]], alignments: [Alignment]) -> String {
    let cell = { (tag: String, text: String, column: Int) in
      let align = column < alignments.count ? alignments[column] : .leading
      let side = align == .center ? "center" : align == .trailing ? "right" : "left"
      return "<\(tag) style=\"border: 1px solid #d0d7de; padding: 6px 13px; text-align: \(side);\">\(escapeHTML(text))</\(tag)>"
    }
    let row = { (tag: String, cells: [String]) in
      "<tr>\(cells.enumerated().map { cell(tag, $1, $0) }.joined())</tr>"
    }
    return """
      <table style="border-collapse: collapse;">
      <thead>
      \(rows.first.map { row("th", $0) } ?? "")
      </thead>
      <tbody>
      \(rows.dropFirst().map { row("td", $0) }.joined(separator: "\n"))
      </tbody>
      </table>
      """
  }

  /// `serializeTableElementForChat`: columns lined up in a code block, for apps without tables.
  public static func aligned(_ rows: [[String]], alignments: [Alignment]) -> (text: String, html: String) {
    guard let columns = rows.map(\.count).max(), columns > 0 else { return ("", "") }
    let cells = rows.map { row in (0..<columns).map { $0 < row.count ? line(row[$0]) : "" } }
    let widths = (0..<columns).map { column in max(1, cells.map { width($0[column]) }.max() ?? 1) }
    let joined = { (row: [String]) -> String in
      var text = widths.indices.map { column in
        let gap = widths[column] - width(row[column])
        switch column < alignments.count ? alignments[column] : .leading {
        case .leading: return row[column] + String(repeating: " ", count: gap)
        case .trailing: return String(repeating: " ", count: gap) + row[column]
        case .center:
          return String(repeating: " ", count: gap / 2) + row[column] + String(repeating: " ", count: gap - gap / 2)
        }
      }.joined(separator: "  ")
      while text.last?.isWhitespace == true { text.removeLast() }
      return text
    }
    let rule = widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")
    let body = ([joined(cells[0]), rule] + cells.dropFirst().map(joined)).joined(separator: "\n")
    let ticks = body.matches(of: /`+/).map(\.output.count).max() ?? 0
    let fence = String(repeating: "`", count: max(3, ticks + 1))
    return ("\(fence)\n\(body)\n\(fence)", "<meta charset=\"utf-8\"><pre>\(escapeHTML(body))</pre>")
  }

  /// CJK, emoji, flags and keycaps take two columns.
  static func width(_ text: String) -> Int {
    text.reduce(0) { total, character in
      let scalars = character.unicodeScalars
      let wide = scalars.contains { scalar in
        scalar.properties.isEmojiPresentation || scalar.value == 0xFE0F || scalar.value == 0x20E3 || isWide(scalar.value)
      }
      return total + (wide ? 2 : 1)
    }
  }

  private static func isWide(_ value: UInt32) -> Bool {
    switch value {
    case 0x1100...0x115F, 0x2E80...0x3029, 0x302E...0x3098, 0x309B...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
      0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F1E6...0x1F1FF, 0x16FE0...0x16FE3, 0x16FF0...0x191D2, 0x1AFF0...0x1B2FB,
      0x20000...0x2FFFD, 0x30000...0x3FFFD:
      true
    default: false
    }
  }
}
