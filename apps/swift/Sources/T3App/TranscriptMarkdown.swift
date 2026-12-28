import AppKit
import SwiftUI
import T3Core

/// How a run of Markdown reads: an answer's softened prose, or a prompt's own words.
struct ProseLook {
  var color: NSColor
  var strong: NSColor
  /// Every line break shows, and lists number the way they were typed.
  var typed = false

  @MainActor static var answer: ProseLook {
    ProseLook(color: Theme.ns(.foreground).opacity(0.9), strong: Theme.ns(.foreground))
  }
  @MainActor static var reasoning: ProseLook {
    ProseLook(color: Theme.ns(.foreground), strong: Theme.ns(.foreground), typed: true)
  }
  @MainActor static var prompt: ProseLook {
    ProseLook(color: Theme.ns(.messageForeground), strong: Theme.ns(.messageForeground), typed: true)
  }
}

/// Code blocks the reader switched to one line per line, by "segment/block".
@MainActor enum UnwrappedCode {
  static var keys: Set<String> = []
}

extension TranscriptTextBuilder {
  // MARK: Inline

  /// Converts inline Markdown (or highlighted code) to AppKit attributes.
  mutating func inline(
    _ value: AttributedString, size: CGFloat = 14, weight: NSFont.Weight = .regular, look: ProseLook
  ) -> NSMutableAttributedString {
    let result = NSMutableAttributedString()
    var web: URL?
    for run in value.runs {
      let intent = run.inlinePresentationIntent ?? []
      var characters = String(value[run.range].characters)
      if !intent.contains(.code) { characters = Self.breaks(characters, typed: look.typed) }
      let link = run.link
      if link == nil || link != web { web = nil }
      if let href = link?.absoluteString {
        if ThreadLink.parse(href) != nil {
          result.append(chip(characters, ink: .thread, icon: .lucide(.messagesSquare), size: size, link: link, help: characters))
          continue
        }
        if link?.scheme == Self.scheme {
          result.append(chip(characters, ink: .citation, icon: .lucide(.quote), size: size, link: link, help: "Show in the response"))
          continue
        }
        if let reference = ContextReference.parts(of: "[x](\(href))").first, case .reference(let record) = reference {
          let ink = ContextInk(reference: record.kind)
          result.append(chip(characters, ink: ink, icon: .lucide(ink.icon), size: size, link: nil, help: record.kind.replacingOccurrences(of: "-", with: " ")))
          continue
        }
        if let file = ChatFileLink(href, cwd: "/") {
          if InlineFilePath.names(characters, file) {
            result.append(chip(InlineFilePath.label(href), ink: .mention, icon: .file(file.path), size: size, link: link, help: href.removingPercentEncoding ?? href))
            continue
          }
        } else if web == nil, link?.scheme?.hasPrefix("http") == true, run.imageURL == nil {
          web = link
          result.append(icon(Self.siteIcon(link, size: style.px(14)), box: style.px(14), below: style.px(-1.75), leading: style.px(3.5), trailing: style.px(2.8)))
        }
      }
      if intent.contains(.code), link == nil, InlineFilePath.matches(characters), let url = Self.fileURL(characters) {
        result.append(chip(InlineFilePath.label(characters), ink: .mention, icon: .file(characters), size: size, link: url, help: characters))
        continue
      }
      var attributes: [NSAttributedString.Key: Any] = [:]
      var font = style.font(size, weight: intent.contains(.stronglyEmphasized) ? .bold : weight)
      if intent.contains(.code) {
        font = style.font(size * 0.85, weight: weight, mono: true)
        attributes[.transcriptCode] = NSObject()
        attributes[.transcriptBox] = InlineBox(fill: foreground.opacity(0.1), font: font, zoom: style.zoom)
      }
      if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
      if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      attributes[.font] = font
      if let link {
        attributes[.link] = link
        attributes[.foregroundColor] = Theme.ns(.infoForeground)
        attributes[.transcriptUnderline] = true
      } else if let tint = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] {
        attributes[.foregroundColor] = NSColor(tint)
      } else {
        attributes[.foregroundColor] = intent.contains(.code) ? look.strong : look.color
      }
      let start = result.length
      result.append(NSAttributedString(string: characters, attributes: attributes))
      if let box = attributes[.transcriptBox] as? InlineBox, result.length > start {
        // Kerning after the character before, and after the last one, is the box's padding.
        result.widen(at: result.length - 1, by: box.padding)
        if start > 0 { result.widen(at: start - 1, by: box.padding) }
      }
    }
    return result
  }

  /// Only two spaces or a backslash keep an answer's line break; a prompt keeps them all.
  private static func breaks(_ text: String, typed: Bool) -> String {
    guard text.contains("\n") else { return text }
    if typed { return text.replacing(/[ \t]*\n/, with: "\u{2028}") }
    return text.replacing(/(?: {2,}|\\)\n/, with: "\u{2028}").replacing(/[ \t]*\n/, with: " ")
  }

  private static func fileURL(_ path: String) -> URL? {
    URL(string: path) ?? path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap(URL.init(string:))
  }

  private static func siteIcon(_ link: URL?, size: CGFloat) -> NSImage {
    let host = link?.host()?.lowercased() ?? ""
    let brand: Brand? =
      host == "github.com" ? .hostGithub : host == "gitlab.com" ? .hostGitlab : host == "bitbucket.org" ? .hostBitbucket : nil
    return brand.map { sized(BrandIcon.image($0, dark: isDark), size) } ?? Icon.image(.globe, size: size, color: Theme.ns(.infoForeground), strokeWidth: 2)
  }

  static var isDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

  static func sized(_ image: NSImage, _ size: CGFloat) -> NSImage {
    guard let copy = image.copy() as? NSImage else { return image }
    copy.size = NSSize(width: size, height: size)
    return copy
  }

  enum ChipIcon {
    case lucide(Lucide)
    case file(String)
    case image(NSImage)
  }

  /// ContextChip.tsx: an icon and a colored name that stay on one line together.
  func chip(_ label: String, ink: ContextInk, icon glyph: ChipIcon, size: CGFloat = 14, link: URL?, help: String) -> NSAttributedString {
    let color = ink.color
    let points = style.px(size)
    let image =
      switch glyph {
      case .lucide(let glyph): Icon.image(glyph, size: points, color: color, strokeWidth: 2)
      case .file(let path): Self.sized(FileTypeIcon.image(path, dark: Self.isDark), points)
      case .image(let image): Self.sized(image, points)
      }
    let result = NSMutableAttributedString(
      attributedString: icon(image, box: points, below: -points / 8, trailing: points * 0.2))
    result.append(
      NSAttributedString(
        string: label.replacingOccurrences(of: " ", with: "\u{A0}"),
        attributes: [.font: style.font(size, weight: .medium), .foregroundColor: color]))
    var attributes: [NSAttributedString.Key: Any] = [.toolTip: help]
    if let link {
      attributes[.link] = link
      attributes[.transcriptUnderline] = true
    }
    result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
    return result
  }

  // MARK: Blocks

  /// `.chat-markdown`.
  mutating func markdown(_ source: String, look: ProseLook = .answer) {
    markdown(MarkdownCache.blocks(source), look: look)
  }

  private struct OpenList {
    var ordered: Bool
    var number: Int
    /// Its items are paragraphs, with their margins.
    var loose: Bool
    /// Room for the widest marker.
    var gutter: CGFloat
  }

  private mutating func markdown(_ blocks: [MarkdownBlock], look: ProseLook) {
    var lists: [OpenList] = []
    let edge = leading
    for (index, block) in blocks.enumerated() {
      let first = index == 0
      if case .listItem(let marker, let depth, let text, _) = block {
        let ordered = marker.last == "."
        let deeper = depth >= lists.count
        lists.removeLast(max(0, lists.count - depth - 1))
        while lists.count < depth { lists.append(OpenList(ordered: false, number: 0, loose: false, gutter: style.px(20))) }
        let continues = !deeper && lists.last?.ordered == ordered
        if continues {
          lists[depth].number += 1
        } else {
          if lists.count > depth { lists.removeLast() }
          lists.append(
            OpenList(
              ordered: ordered, number: Int(marker.dropLast()) ?? 1, loose: Self.isLoose(from: index, in: blocks), gutter: gutter(from: index, in: blocks)))
        }
        if !first {
          // `li + li`; paragraphs of a loose list keep their own margins, as does a nested list.
          if continues, !lists[depth].loose, case .listItem(_, depth, _, _) = blocks[index - 1] {
            spaceAfterLast(style.px(4))
          } else {
            margin(style.px(10.4))
          }
        }
        leading = edge + lists.reduce(0) { $0 + $1.gutter }
        item(marker, lists: lists, text: text, look: look)
        leading = edge
        margin(style.px(10.4))
        continue
      }
      var content = block
      var depth = 0
      if case .nested(let level, let inner) = block { (depth, content) = (level, inner) }
      lists.removeLast(max(0, lists.count - depth))
      leading = edge + lists.reduce(0) { $0 + $1.gutter }
      self.block(content, first: first, look: look)
      leading = edge
    }
  }

  private mutating func block(_ block: MarkdownBlock, first: Bool, look: ProseLook) {
    let gap = style.px(10.4)
    switch block {
    case .heading(let level, let value):
      let size: CGFloat = level == 1 ? 20 : level == 2 ? 18 : level == 3 ? 16 : 14
      if !first { margin(style.px(20)) }
      let color = level == 6 ? muted : look.strong
      let content = inline(MarkdownCache.inline(value), size: size, weight: .semibold, look: ProseLook(color: color, strong: color))
      append(content, TranscriptLineBox(font: style.font(size, weight: .semibold), height: style.px(size * 1.3)))
      margin(style.px(8))
    case .paragraph(let value):
      if !first { margin(gap) }
      append(inline(MarkdownCache.inline(value), look: look), style.prose)
      margin(gap)
    case .quote(let value):
      if !first { margin(gap) }
      let bar = style.px(2)
      let (box, inner) = box(
        .leftBar(look.color.opacity(0.35), width: bar), padding: NSEdgeInsets(top: 0, left: bar + style.px(12.8), bottom: 0, right: 0))
      inside(box, width: inner) { $0.markdown(value, look: look) }
      margin(gap)
    case .code(let language, let code):
      if !first { margin(gap) }
      self.code(code, language: language)
      margin(gap)
    case .table(let table):
      if !first { margin(gap) }
      self.table(table, look: look)
      margin(gap)
    case .rule:
      let color = Theme.ns(Self.isDark ? .mutedForeground : .border)
      let (box, inner) = box(.box(fill: color, stroke: nil, radius: 0), padding: NSEdgeInsets())
      inside(box, width: inner) { $0.append("", TranscriptLineBox(font: $0.style.font(1), height: 1), color: color) }
    case .listItem, .nested:
      break
    }
  }

  // MARK: Lists

  /// CommonMark: one blank line between its items, or inside one, makes the whole list loose.
  private static func isLoose(from start: Int, in blocks: [MarkdownBlock]) -> Bool {
    guard case .listItem(_, let depth, _, _) = blocks[start] else { return false }
    for (offset, block) in blocks[start...].enumerated() {
      switch block {
      case .listItem(_, let level, _, let loose):
        if level < depth { return false }
        if level == depth, loose, offset > 0 { return true }
      case .nested(let level, let inner):
        if level <= depth { return false }
        if level == depth + 1, case .paragraph = inner { return true }
      default: return false
      }
    }
    return false
  }

  /// The widest marker of the ordered list that starts at `start`, when it needs more than 20px.
  private func gutter(from start: Int, in blocks: [MarkdownBlock]) -> CGFloat {
    let standard = style.px(20)
    guard case .listItem(let marker, let depth, _, _) = blocks[start], marker.last == ".", let first = Int(marker.dropLast())
    else { return standard }
    var count = 0
    for block in blocks[start...] {
      if case .listItem(let marker, let level, _, _) = block {
        if level == depth, marker.last == "." { count += 1 } else if level <= depth { break }
      } else if case .nested(let level, _) = block, level > depth {
        continue
      } else {
        break
      }
    }
    let digits = "\(first + max(count, 1) - 1)".count
    guard digits > 1 else { return standard }
    let widest = String(repeating: "0", count: digits) + ". "
    return max(standard, (widest as NSString).size(withAttributes: [.font: style.font(14)]).width.rounded(.up))
  }

  private mutating func item(_ marker: String, lists: [OpenList], text: String, look: ProseLook) {
    let line = style.prose
    let gutter = lists.last?.gutter ?? 0
    let content = NSMutableAttributedString()
    var stops: [NSTextTab] = []
    let space = (" " as NSString).size(withAttributes: [.font: line.font]).width
    var start = leading
    let base: [NSAttributedString.Key: Any] = [.font: line.font, .foregroundColor: look.color]
    if marker == "[ ]" || marker == "[x]" {
      let box = style.px(13)
      start = leading - gutter
      content.append(
        icon(Self.checkbox(checked: marker == "[x]", size: box), box: box, below: line.baseline - style.px(4.8) - box, trailing: gutter - box + style.px(2.1)))
      content.addAttribute(.toolTip, value: marker == "[x]" ? "Done" : "Not done", range: NSRange(location: 0, length: 1))
    } else if marker == "•" {
      let depth = lists.count { !$0.ordered }
      let shape = ListMarker(depth == 1 ? .disc : depth == 2 ? .circle : .square, color: look.color, zoom: style.zoom)
      start = leading - style.px(14)
      var attributes = base
      attributes[.foregroundColor] = NSColor.clear
      attributes[.transcriptMarker] = shape
      content.append(NSAttributedString(string: "•", attributes: attributes))
      content.append(NSAttributedString(string: "\t", attributes: base))
    } else {
      let depth = look.typed ? 1 : lists.count(where: \.ordered)
      let number = lists.last?.number ?? 1
      let label = depth == 1 ? "\(number)." : depth == 2 ? Self.letters(number) + "." : Self.roman(number) + "."
      let width = (label as NSString).size(withAttributes: base).width
      start = max(0, leading - space - width)
      content.append(NSAttributedString(string: label + "\t", attributes: base))
    }
    let body = inline(MarkdownCache.inline(text), look: look)
    // The layout manager cannot shift text after a tab, so the stop makes room for a box there.
    let pad = body.length > 0 ? (body.attribute(.transcriptBox, at: 0, effectiveRange: nil) as? InlineBox)?.padding ?? 0 : 0
    stops.append(NSTextTab(textAlignment: .left, location: leading + pad))
    content.append(body)
    let interval = style.px(28)
    append(content, line) { paragraph in
      paragraph.firstLineHeadIndent = start
      paragraph.tabStops = stops
      paragraph.defaultTabInterval = interval
    }
  }

  private static func letters(_ number: Int) -> String {
    var (rest, result) = (max(1, number), "")
    while rest > 0 {
      result = String(UnicodeScalar(UInt8(97 + (rest - 1) % 26))) + result
      rest = (rest - 1) / 26
    }
    return result
  }

  private static func roman(_ number: Int) -> String {
    var (rest, result) = (max(1, number), "")
    for (value, symbol) in [(100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")] {
      while rest >= value {
        result += symbol
        rest -= value
      }
    }
    return result
  }

  /// Chromium's disabled checkbox.
  private static func checkbox(checked: Bool, size: CGFloat) -> NSImage {
    let dark = isDark
    let gray = { (value: CGFloat) in NSColor(srgbRed: value / 255, green: value / 255, blue: value / 255, alpha: 1) }
    let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
      let unit = rect.width / 13
      let path = NSBezierPath(roundedRect: rect.insetBy(dx: unit / 2, dy: unit / 2), xRadius: 2 * unit, yRadius: 2 * unit)
      gray(checked ? (dark ? 117 : 205) : (dark ? 59 : 242)).setFill()
      path.fill()
      gray(checked ? (dark ? 117 : 205) : (dark ? 98 : 201)).setStroke()
      path.lineWidth = unit
      path.stroke()
      if checked {
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: 3 * unit, y: 6.7 * unit))
        mark.line(to: NSPoint(x: 5.4 * unit, y: 9.2 * unit))
        mark.line(to: NSPoint(x: 10 * unit, y: 3.8 * unit))
        mark.lineWidth = 1.8 * unit
        gray(dark ? 59 : 235).setStroke()
        mark.stroke()
      }
      return true
    }
    image.accessibilityDescription = checked ? "Done" : "Not done"
    return image
  }

  // MARK: Code

  /// MarkdownCodeBlockFrame: a header strip with the language, wrap and copy, over highlighted code.
  mutating func code(_ code: String, language: String, run: (() -> Void)? = nil) {
    let key = "\(id)/\(nextBlock())"
    let wraps = !UnwrappedCode.keys.contains(key)
    let strip = style.px(30)
    let padding = NSEdgeInsets(top: 1, left: 1, bottom: 1 + style.px(12.8), right: 1)
    let dark = Self.isDark
    let (box, inner) = box(
      .code(
        fill: dark ? Theme.ns(.input).opacity(0.32) : Theme.ns(.secondary), stroke: dark ? nil : Theme.ns(.border).opacity(0.7),
        radius: style.px(8), header: Theme.ns(.code), height: strip),
      padding: padding)
    let (refresh, style, ink) = (refresh, style, foreground)
    inside(box, width: inner) { text in
      let line = TranscriptLineBox(font: style.font(11, mono: true), height: strip)
      let header = NSMutableAttributedString()
      if let name = Self.fileName(for: language) {
        let size = style.px(14)
        header.append(text.icon(Self.sized(FileTypeIcon.image(name, dark: dark), size), box: size, below: line.baseline - style.px(25)))
        header.addAttribute(.toolTip, value: language, range: NSRange(location: 0, length: 1))
      } else {
        header.append(NSAttributedString(string: language.isEmpty ? "text" : language, attributes: [.font: line.font, .foregroundColor: ink.opacity(0.72)]))
      }
      header.append(NSAttributedString(string: "\t", attributes: [.font: line.font]))
      let below = line.baseline - strip
      if let run { header.append(text.button(.play, label: "Run in terminal", below: below, trailing: style.px(2), run)) }
      header.append(
        text.button(.textWrap, label: wraps ? "Disable line wrap" : "Wrap lines", pressed: wraps, below: below, trailing: style.px(2)) {
          if UnwrappedCode.keys.remove(key) == nil { UnwrappedCode.keys.insert(key) }
          refresh()
        })
      header.append(text.button(.copy, label: "Copy code", below: below, confirms: true) { Pasteboard.copy(code) })
      header.addAttribute(.transcriptSkip, value: true, range: NSRange(location: 0, length: header.length))
      text.append(header, line) { paragraph in
        paragraph.firstLineHeadIndent = style.px(12)
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: inner - style.px(6))]
      }
      text.space(style.px(12.8))
      let size = FontSettings.shared.codeSize
      let mono = TranscriptLineBox(font: style.font(size, mono: true), height: style.px(size * TextStyle.snug))
      let shown = MarkdownCache.code(code, language: language)
      if wraps {
        (text.leading, text.trailing) = (style.px(14.4), style.px(14.4))
        text.append(text.highlighted(shown, font: mono.font), mono)
      } else {
        let inset = style.px(14.4)
        text.embed("code\(key)", width: inner) {
          ScrollView(.horizontal) {
            Text(shown).font(.scaled(size, design: .monospaced)).lineSpacing(mono.height - ceil(mono.font.ascender - mono.font.descender))
              .foregroundStyle(Theme.foreground).fixedSize().padding(.horizontal, inset).selectableInTranscript()
          }
        }
      }
    }
  }

  func highlighted(_ value: AttributedString, font: NSFont) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for run in value.runs {
      let tint = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self].map { NSColor($0) }
      let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
      result.append(
        NSAttributedString(
          string: String(value[run.range].characters),
          attributes: [
            .font: bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font,
            .foregroundColor: tint ?? foreground,
          ]))
    }
    return result
  }

  /// `syntheticFileNameForLanguageId`, where a file type's icon exists for it.
  static func fileName(for language: String) -> String? {
    let known = [
      "bash": "sh", "csharp": "cs", "elixir": "ex", "haskell": "hs", "javascript": "js", "kotlin": "kt", "markdown": "md",
      "powershell": "ps1", "python": "py", "ruby": "rb", "rust": "rs", "shell": "sh",
      "shellscript": "sh", "typescript": "ts", "yaml": "yml",
    ]
    guard !["", "text", "plaintext", "txt"].contains(language) else { return nil }
    let name = language == "dockerfile" ? "Dockerfile" : "file.\(known[language] ?? language)"
    return FileTypeIcon.icon(name) == "default" ? nil : name
  }

  // MARK: Tables

  /// Cells wrap at 24rem. A table that fits fills the lane; one whose words do not fit scrolls sideways.
  mutating func table(_ table: MarkdownBlock.Table, look: ProseLook) {
    let key = nextBlock()
    let columns = table.header.count
    let line = style.prose
    var rows: [[NSAttributedString]] = []
    for (row, cells) in ([table.header] + table.rows).enumerated() {
      var line: [NSAttributedString] = []
      for column in 0..<columns {
        line.append(inline(MarkdownCache.inline(column < cells.count ? cells[column] : ""), weight: row == 0 ? .semibold : .regular, look: look))
      }
      rows.append(line)
    }
    let (gutter, end) = (style.px(12), style.px(5.6))
    let pad = { (column: Int) -> (left: CGFloat, right: CGFloat) in
      (column == 0 ? 0 : gutter, column == columns - 1 ? end : gutter)
    }
    let widest = style.px(384)
    let natural = (0..<columns).map { column in
      min(widest, rows.map { Self.width($0[column]) }.max() ?? 0) + pad(column).left + pad(column).right
    }
    let total = natural.reduce(0, +)
    var widths = natural.map { $0 * measure / max(total, 1) }
    if total > measure {
      let least = (0..<columns).map { column in
        min(natural[column], rows.map { Self.widestWord($0[column]) }.max() ?? 0) + pad(column).left + pad(column).right
      }
      let floor = least.reduce(0, +)
      if floor > measure {
        embed("table\(key)") { MarkdownTableView(table: table) }
        return copyRow(table)
      }
      widths = zip(least, natural).map { $0 + ($1 - $0) * (measure - floor) / max(total - floor, 1) }
    }
    flushGap()
    let start = text.length
    let grid = NSTextTable()
    grid.numberOfColumns = columns
    grid.layoutAlgorithm = .fixedLayoutAlgorithm
    grid.collapsesBorders = false
    grid.setContentWidth(leading + measure, type: .absoluteValueType)
    let rule = Theme.ns(.border).opacity(0.6)
    let outer = (blocks, leading, trailing)
    for (row, cells) in rows.enumerated() {
      // A text block rounds its padding up, so the fractions go to the baseline and the space after.
      // Whole points: a text block rounds its padding up, and drops the space after a cell's last line.
      let (above, below) = (style.px(row == 0 ? 8.5 : 7).rounded(.down), style.px(row == 0 ? 10 : 7).rounded())
      let shifted = TranscriptLineBox(font: line.font, height: line.height.rounded(.up), baseline: line.baseline + (row == 0 ? 0.5 : 0))
      for (column, content) in cells.enumerated() {
        let cell = TableCell(table: grid, row: row, column: column, rule: rule, inset: column == 0 ? outer.1 : 0)
        let (left, right) = pad(column)
        cell.setContentWidth(widths[column] - left - right, type: .absoluteValueType)
        cell.setWidth(left + (column == 0 ? outer.1 : 0), type: .absoluteValueType, for: .padding, edge: .minX)
        cell.setWidth(right, type: .absoluteValueType, for: .padding, edge: .maxX)
        cell.setWidth(above, type: .absoluteValueType, for: .padding, edge: .minY)
        cell.setWidth(below + 1, type: .absoluteValueType, for: .padding, edge: .maxY)
        cell.verticalAlignment = .topAlignment
        (blocks, leading, trailing) = (outer.0 + [cell], 0, 0)
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        append(content, shifted) {
          $0.alignment = alignment == .center ? .center : alignment == .trailing ? .right : .left
        }
      }
    }
    (blocks, leading, trailing) = outer
    mark(.transcriptTable, TableBox(table), from: start)
    copyRow(table)
  }

  private mutating func copyRow(_ table: MarkdownBlock.Table) {
    space(style.px(2))
    let height = style.px(24)
    let line = TranscriptLineBox(font: style.font(12), height: height)
    let button = NSMutableAttributedString(
      attributedString: button(.copy, label: "Copy table", below: line.baseline - height) { TableCopy.popUp([table]) })
    button.addAttribute(.transcriptSkip, value: true, range: NSRange(location: 0, length: button.length))
    let edge = max(0, trailing - style.px(4))
    append(button, line) { paragraph in
      paragraph.alignment = .right
      paragraph.tailIndent = -edge
    }
  }

  /// With the padding of a box that starts it, which the layout manager adds.
  private static func width(_ text: NSAttributedString) -> CGFloat {
    let lead = text.length > 0 ? (text.attribute(.transcriptBox, at: 0, effectiveRange: nil) as? InlineBox)?.padding ?? 0 : 0
    return (text.size().width + lead).rounded(.up)
  }

  private static func widestWord(_ text: NSAttributedString) -> CGFloat {
    let string = text.string as NSString
    var widest: CGFloat = 0
    string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byWords, .substringNotRequired]) { _, range, _, _ in
      widest = max(widest, text.attributedSubstring(from: range).size().width)
    }
    return widest.rounded(.up)
  }
}

extension NSMutableAttributedString {
  /// Adds to the space after a character.
  fileprivate func widen(at index: Int, by amount: CGFloat) {
    let kern = attribute(.kern, at: index, effectiveRange: nil) as? CGFloat ?? 0
    // Kerning must cover a whole emoji or accented letter.
    addAttribute(.kern, value: kern + amount, range: (string as NSString).rangeOfComposedCharacterSequence(at: index))
  }
}

/// A cell with the rule under it, which starts where the table's text does.
private final class TableCell: NSTextTableBlock {
  private let rule: NSColor
  private let inset: CGFloat

  init(table: NSTextTable, row: Int, column: Int, rule: NSColor, inset: CGFloat) {
    (self.rule, self.inset) = (rule, inset)
    super.init(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override func drawBackground(
    withFrame frame: NSRect, in controlView: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager
  ) {
    rule.setFill()
    NSRect(x: frame.minX + inset, y: frame.maxY - 1, width: frame.width - inset, height: 1).fill(using: .sourceOver)
  }
}

enum Pasteboard {
  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
