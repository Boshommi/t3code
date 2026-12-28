import AppKit
import SwiftUI
import T3Core

/// What a diff's rows can do besides being read.
struct DiffActions {
  /// Opens the file, at a line when one was asked for.
  var open: ((ReviewDiffFile, ClosedRange<Int>?) -> Void)?
  var menu: (ReviewDiffFile) -> [WebMenuEntry] = { _ in [] }
  /// Takes a comment on some lines, `left` for the old side. Without it lines cannot be picked.
  var comment: ((ReviewDiffFile, _ lines: ClosedRange<Int>, _ left: Bool, _ code: String, _ text: String) -> Void)?
  /// The file's new side, for the unchanged lines between hunks.
  var contents: ((ReviewDiffFile) async throws -> String)?
}

/// A patch's files under one another, as `StyledDiffCodeView` draws them. Only the lines on screen are
/// laid out and drawn, so a patch of any length scrolls the same.
struct DiffCanvas: NSViewRepresentable {
  let files: [ReviewDiffFile]
  let folds: DiffFolds
  var foldedByDefault: (String) -> Bool = { _ in false }
  var split = false
  var wraps = true
  var reveal: DiffReveal?
  var actions = DiffActions()

  func makeNSView(context: Context) -> DiffScrollView { DiffScrollView() }

  func updateNSView(_ view: DiffScrollView, context: Context) {
    // Read here, so a change of theme, font or zoom repaints.
    let look = "\(ThemeStore.shared.look) \(Zoom.shared.factor)"
    let folded = Set(files.lazy.map(\.path).filter { folds.isFolded($0, byDefault: foldedByDefault($0)) })
    view.document.update(
      files: files, folded: folded, split: split, wraps: wraps, look: look, reveal: reveal, actions: actions
    ) { folds.set($0, folded: $1) }
  }
}

final class DiffScrollView: NSScrollView {
  let document = DiffDocumentView()

  init() {
    super.init(frame: .zero)
    drawsBackground = false
    hasVerticalScroller = true
    scrollerStyle = .overlay
    autohidesScrollers = true
    contentView.drawsBackground = false
    documentView = document
    contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(document, selector: #selector(DiffDocumentView.moved), name: NSView.boundsDidChangeNotification, object: contentView)
  }

  required init?(coder: NSCoder) { fatalError() }

  override func tile() {
    super.tile()
    document.fit()
  }
}

/// Sizes in CSS pixels times the zoom.
@MainActor private struct DiffMetrics {
  let font = FontSettings.shared.nsFont(Zoom.px(FontSettings.shared.codeSize), mono: true)
  let small = FontSettings.shared.nsFont(Zoom.px(11))
  /// One column.
  let column: CGFloat
  let line: CGFloat
  let baseline: CGFloat
  let header = Zoom.px(32)
  let gap = Zoom.px(24)
  let bottom = Zoom.px(8)

  init() {
    column = ("0" as NSString).size(withAttributes: [.font: font]).width
    line = Zoom.px((FontSettings.shared.codeSize * 20 / 13).rounded())
    baseline = Self.baseline(font, line)
  }

  static func baseline(_ font: NSFont, _ line: CGFloat) -> CGFloat {
    let ascent = font.ascender.rounded()
    return ascent + ((line - ascent + font.descender.rounded()) / 2).rounded(.down)
  }
}

@MainActor private final class DiffSection {
  let file: ReviewDiffFile
  var lines: DiffLines
  var contents: [String]?
  var expanded: [Int: DiffLines.Expansion] = [:]
  var folded = false
  var top: CGFloat = 0
  var height: CGFloat = 0
  /// Tops of the items below the header, then their end.
  var offsets: [CGFloat] = [0]
  var gutter: CGFloat = 0
  /// How far its unwrapped lines are scrolled to the side.
  var side: CGFloat = 0
  var widest = 0
  /// By line: where each color ends, in UTF-16 units of `shown`.
  var colors: [[(end: Int, kind: SyntaxHighlighter.Kind)]] = []
  var coloring: Task<Void, Never>?
  var changes: [Int: [Range<Int>]] = [:]

  init(file: ReviewDiffFile, lines: DiffLines) {
    (self.file, self.lines) = (file, lines)
    widest = lines.lines.reduce(0) { max($0, $1.columns) }
  }

  /// Characters of all its lines.
  private(set) lazy var length = lines.lines.reduce(0) { $0 + $1.columns }

  func items(split: Bool) -> [DiffLines.Item] { split ? lines.split : lines.stacked }

  /// A file that is all new or all gone has one side.
  var oneSided: Bool { file.change == .added || file.change == .deleted }

  func changed(_ index: Int) -> [Range<Int>] {
    if let known = changes[index] { return known }
    guard let mate = lines.lines[index].mate else { return [] }
    let (old, new) = lines.lines[index].kind == .removed ? (index, mate) : (mate, index)
    let ranges = DiffLines.changed(lines.lines[old], lines.lines[new])
    (changes[old], changes[new]) = (ranges.old, ranges.new)
    return changes[index] ?? []
  }

  func rebuild(expandable: Bool) {
    lines = DiffLines(file, contents: contents, expanded: expanded, expandable: expandable)
    widest = lines.lines.reduce(0) { max($0, $1.columns) }
    length = lines.lines.reduce(0) { $0 + $1.columns }
    (colors, changes) = ([], [:])
    coloring?.cancel()
    coloring = nil
  }
}

final class DiffDocumentView: NSView {
  /// A place in the text; `line` indexes the section's lines.
  private struct Spot: Equatable {
    var section: Int
    var line: Int
    var column: Int
  }

  private struct Target {
    let section: Int
    let item: Int
    let line: Int?
    let onRight: Bool
    let inGutter: Bool
    let gap: DiffLines.Gap?
    /// The line's top, in the document.
    let top: CGFloat
    let textX: CGFloat
    let width: CGFloat
  }

  /// Lines picked in the gutter, all on one side.
  private struct Pick: Equatable {
    var section: Int
    var from: Int
    var to: Int
    var range: ClosedRange<Int> { min(from, to)...max(from, to) }
  }

  private struct LineKey: Hashable {
    let section, line, start: Int
  }

  private var sections: [DiffSection] = []
  private var files: [ReviewDiffFile] = []
  private var folded: Set<String> = []
  private var split = false
  private var wraps = true
  private var look = ""
  private var metrics = DiffMetrics()
  private var actions = DiffActions()
  private var fold: (String, Bool) -> Void = { _, _ in }
  private var revealed: DiffReveal?
  private var building: Task<Void, Never>?
  private var laidOut: CGFloat = 0

  private let page = DiffPageView()
  private var headers: [Int: NSHostingView<DiffFileHeader>] = [:]
  private var typeset: [LineKey: CTLine] = [:]
  private var hovered: (section: Int, item: Int, line: Int?, inGutter: Bool)?
  private var selection: (anchor: Spot, head: Spot)?
  private var pick: Pick?
  private var draft: (pick: Pick, after: Int, onRight: Bool, height: CGFloat, view: NSHostingView<AnyView>)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  /// The page is drawn for each position, so scrolling has to wait for it.
  override class var isCompatibleWithResponsiveScrolling: Bool { false }

  init() {
    super.init(frame: .zero)
    page.document = self
    addSubview(page)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Diff")
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: Content

  func update(
    files: [ReviewDiffFile], folded: Set<String>, split: Bool, wraps: Bool, look: String, reveal: DiffReveal?, actions: DiffActions,
    fold: @escaping (String, Bool) -> Void
  ) {
    (self.actions, self.fold) = (actions, fold)
    let relook = look != self.look
    if relook {
      self.look = look
      metrics = DiffMetrics()
      typeset = [:]
    }
    let restyled = relook || split != self.split || wraps != self.wraps
    if split != self.split { endDraft() }
    (self.split, self.wraps) = (split, wraps)
    let refolded = folded != self.folded
    self.folded = folded
    if files != self.files {
      self.files = files
      build(reveal)
    } else {
      if restyled || refolded {
        for section in sections { section.folded = folded.contains(section.file.path) }
        layout(keepingPlace: true)
      }
      if building == nil { self.reveal(reveal) }
    }
  }

  private func build(_ reveal: DiffReveal?) {
    building?.cancel()
    let expandable = actions.contents != nil
    let kept = Dictionary(sections.map { ($0.file.path, $0) }) { first, _ in first }
    let files = files
    let same = files.map { kept[$0.path]?.file == $0 }
    building = Task { [weak self] in
      let fresh = await Task.detached(priority: .userInitiated) {
        zip(files, same).map { file, same in same ? nil : DiffLines(file, expandable: expandable) }
      }.value
      guard !Task.isCancelled, let self else { return }
      building = nil
      for section in sections { section.coloring?.cancel() }
      endDraft()
      let place = self.place()
      sections = zip(files, fresh).map { file, lines in
        let section = lines.map { DiffSection(file: file, lines: $0) } ?? kept[file.path]!
        section.coloring = nil
        section.folded = self.folded.contains(file.path)
        return section
      }
      (typeset, selection, pick, hovered) = ([:], nil, nil, nil)
      for view in headers.values { view.removeFromSuperview() }
      headers = [:]
      layout(keepingPlace: false)
      if let place { restore(place) }
      self.reveal(reveal)
    }
  }

  private func reveal(_ target: DiffReveal?) {
    guard let target, target != revealed, let index = sections.firstIndex(where: { $0.file.path == target.path }) else { return }
    revealed = target
    if sections[index].folded {
      sections[index].folded = false
      layout(keepingPlace: false)
      let fold = fold
      DispatchQueue.main.async { fold(target.path, false) }
    }
    scroll(NSPoint(x: 0, y: sections[index].top))
    moved()
  }

  /// The file at the top edge and how far it is scrolled.
  private func place() -> (path: String, offset: CGFloat)? {
    guard let index = section(at: visibleRect.minY), visibleRect.minY > 0 else { return nil }
    return (sections[index].file.path, visibleRect.minY - sections[index].top)
  }

  private func restore(_ place: (path: String, offset: CGFloat)) {
    guard let section = sections.first(where: { $0.file.path == place.path }) else { return }
    scroll(NSPoint(x: 0, y: section.top + min(place.offset, max(0, section.height - metrics.header))))
  }

  // MARK: Layout

  /// Called when the scroll view gets another size.
  func fit() {
    guard let clip = superview else { return }
    if clip.bounds.width != laidOut { layout(keepingPlace: true) } else { moved() }
  }

  private func columns(_ section: DiffSection) -> (text: CGFloat, width: CGFloat, right: CGFloat) {
    let width = split && !section.oneSided ? ((bounds.width - Zoom.px(2)) / 2).rounded(.down) : bounds.width
    return (section.gutter + Zoom.px(2) + metrics.column, width, split && !section.oneSided ? width + Zoom.px(2) : 0)
  }

  private func rowWidth(_ section: DiffSection) -> CGFloat {
    let columns = columns(section)
    return columns.width - columns.text - metrics.column
  }

  private func layout(keepingPlace: Bool) {
    guard let clip = superview, clip.bounds.width > 0 else { return }
    let place = keepingPlace ? place() : nil
    laidOut = clip.bounds.width
    setFrameSize(NSSize(width: laidOut, height: max(frame.height, clip.bounds.height)))
    var y: CGFloat = 0
    for (index, section) in sections.enumerated() {
      section.top = y
      section.gutter = (CGFloat(section.lines.digits + 3) * metrics.column).rounded(.down)
      y += metrics.header
      if !section.folded {
        measure(section, index)
        y += section.offsets.last! + metrics.bottom
      }
      section.height = y - section.top
    }
    setFrameSize(NSSize(width: laidOut, height: max(y, clip.bounds.height)))
    typeset = [:]
    if let place { restore(place) }
    if let draft { self.place(draft: draft) }
    moved()
  }

  private func measure(_ section: DiffSection, _ index: Int) {
    let width = rowWidth(section)
    let count = max(1, Int(width / metrics.column + 0.001))
    let rows = { (line: Int?) -> CGFloat in
      guard let line, self.wraps else { return 1 }
      let value = section.lines.lines[line]
      if value.isPlain { return value.columns <= count ? 1 : CGFloat(value.rows(width: count).count) }
      return CGFloat(self.starts(value, width: width).count)
    }
    var y: CGFloat = 0
    section.offsets = []
    let items = section.items(split: split)
    section.offsets.reserveCapacity(items.count + 1)
    if items.isEmpty {
      section.offsets = [0, metrics.line + Zoom.px(12)]
      return
    }
    for (position, item) in items.enumerated() {
      section.offsets.append(y)
      switch item {
      case .gap: y += metrics.gap
      case .note: y += metrics.line
      case .line(let line): y += rows(line) * metrics.line
      case .pair(let left, let right): y += max(rows(left), left == right ? 1 : rows(right)) * metrics.line
      }
      if let draft, draft.pick.section == index, draft.after == position { y += draft.height }
    }
    section.offsets.append(y)
  }

  /// Where the rows of a line start, in UTF-16 units.
  private func starts(_ line: DiffLine, width: CGFloat) -> [Int] {
    if line.isPlain { return line.rows(width: max(1, Int(width / metrics.column + 0.001))) }
    let text = NSAttributedString(string: line.shown, attributes: [.font: metrics.font])
    let setter = CTTypesetterCreateWithAttributedString(text)
    var starts: [Int] = []
    var start = 0
    while start < text.length {
      starts.append(start)
      start += max(1, CTTypesetterSuggestLineBreak(setter, start, width))
    }
    return starts.isEmpty ? [0] : starts
  }

  private func section(at y: CGFloat) -> Int? {
    var (low, high) = (0, sections.count)
    while low < high {
      let middle = (low + high) / 2
      if sections[middle].top + sections[middle].height <= y { low = middle + 1 } else { high = middle }
    }
    return low < sections.count && sections[low].top <= y ? low : nil
  }

  private func item(of section: DiffSection, at y: CGFloat) -> Int? {
    let y = y - section.top - metrics.header
    guard !section.folded, y >= 0, y < section.offsets.last! else { return nil }
    var (low, high) = (0, section.offsets.count - 1)
    while low + 1 < high {
      let middle = (low + high) / 2
      if section.offsets[middle] <= y { low = middle } else { high = middle }
    }
    return low
  }

  /// Moves the page and the headers to the part on screen.
  @objc func moved() {
    guard let clip = superview else { return }
    let visible = clip.bounds.intersection(bounds)
    guard visible.height > 0 else { return }
    page.frame = visible
    page.needsDisplay = true
    var shown: Set<Int> = []
    var index = section(at: visible.minY) ?? 0
    while index < sections.count, sections[index].top < visible.maxY {
      let section = sections[index]
      shown.insert(index)
      let view = header(index)
      // The header stays in view while its file does.
      let y = min(max(section.top, visible.minY), section.top + section.height - metrics.header)
      view.frame = NSRect(x: 0, y: y, width: bounds.width, height: metrics.header)
      if !section.folded { color(section) }
      index += 1
    }
    for (index, view) in headers where !shown.contains(index) {
      view.removeFromSuperview()
      headers[index] = nil
    }
  }

  private func header(_ index: Int) -> NSHostingView<DiffFileHeader> {
    let section = sections[index]
    let path = section.file.path
    let folded = section.folded
    let content = DiffFileHeader(
      file: section.file, folded: folded, toggle: { [weak self] in self?.fold(path, !folded) },
      open: actions.open.map { open in { open(section.file, nil) } }, menu: { [actions] in actions.menu(section.file) })
    if let view = headers[index] {
      if view.rootView.folded != folded { view.rootView = content }
      return view
    }
    let view = NSHostingView(rootView: content)
    view.sizingOptions = []
    headers[index] = view
    addSubview(view)
    return view
  }

  // MARK: Colors

  private func color(_ section: DiffSection) {
    guard section.coloring == nil, section.length <= 600_000 else { return }
    let (lines, language) = (section.lines.lines, SourceView.Coordinator.language((section.file.path as NSString).lastPathComponent))
    section.coloring = Task { [weak self, weak section] in
      let colors = await Task.detached(priority: .userInitiated) { Self.colors(lines, language: language) }.value
      guard !Task.isCancelled, let self, let section, !colors.isEmpty else { return }
      section.colors = colors
      typeset = [:]
      page.needsDisplay = true
    }
  }

  private nonisolated static func colors(_ lines: [DiffLine], language: String) -> [[(end: Int, kind: SyntaxHighlighter.Kind)]] {
    var result = [[(end: Int, kind: SyntaxHighlighter.Kind)]](repeating: [], count: lines.count)
    // Each side reads as its own file, so a removed line cannot open a string in an added one.
    for side in [ReviewDiffFile.Kind.removed, .added] {
      let mine = lines.indices.filter { lines[$0].kind == side || lines[$0].kind == .context }
      guard mine.contains(where: { lines[$0].kind == side || side == .added }) else { continue }
      let code = mine.map { lines[$0].shown }.joined(separator: "\n")
      guard let spans = SyntaxHighlighter.highlight(code, language: language) else { return [] }
      var (position, unit, byte) = (0, 0, 0)
      var spanIndex = 0
      var runs: [(end: Int, kind: SyntaxHighlighter.Kind)] = []
      for next in code.utf8 {
        while spanIndex < spans.count, spans[spanIndex].end <= byte {
          if unit > (runs.last?.end ?? 0) { runs.append((unit, spans[spanIndex].kind)) }
          spanIndex += 1
        }
        byte += 1
        if next == 0x0A {
          if unit > (runs.last?.end ?? 0), spanIndex < spans.count { runs.append((unit, spans[spanIndex].kind)) }
          result[mine[position]] = runs
          (runs, unit, position) = ([], 0, position + 1)
        } else if next & 0xC0 != 0x80 {
          unit += next >= 0xF0 ? 2 : 1
        }
      }
      if position < mine.count {
        if unit > (runs.last?.end ?? 0) { runs.append((unit, spans.last?.kind ?? .plain)) }
        result[mine[position]] = runs
      }
    }
    return result
  }

  /// One row of a line, from `start` to `end`.
  private func typeset(_ section: Int, _ index: Int, _ start: Int, _ end: Int) -> CTLine {
    let key = LineKey(section: section, line: index, start: start)
    if let known = typeset[key] { return known }
    let line = sections[section].lines.lines[index]
    let units = line.shown.utf16
    let from = units.index(units.startIndex, offsetBy: start)
    let text = String(line.shown[from..<units.index(from, offsetBy: end - start)])
    let color = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    let string = NSMutableAttributedString(string: text, attributes: [.font: metrics.font, color: Theme.ns(.codeForeground).cgColor])
    if sections[section].colors.indices.contains(index) {
      var at = 0
      for run in sections[section].colors[index] {
        let (low, high) = (max(at, start), min(run.end, end))
        if low < high, let tint = SyntaxColors.color(run.kind) {
          string.addAttribute(color, value: NSColor(tint).cgColor, range: NSRange(location: low - start, length: high - low))
        }
        at = run.end
        if at >= end { break }
      }
    }
    let result = CTLineCreateWithAttributedString(string)
    if typeset.count > 3000 { typeset = [:] }
    typeset[key] = result
    return result
  }

  // MARK: Drawing

  fileprivate func draw(page rect: NSRect, in context: CGContext) {
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    Theme.ns(.background).setFill()
    var index = section(at: rect.minY) ?? sections.count
    while index < sections.count, sections[index].top < rect.maxY {
      let section = sections[index]
      Theme.ns(.background).setFill()
      NSRect(x: 0, y: section.top, width: bounds.width, height: section.height).intersection(rect).fill()
      if !section.folded {
        let items = section.items(split: split)
        let body = section.top + metrics.header
        if items.isEmpty {
          let text = section.file.isBinary ? "Binary file" : section.file.change == .renamed ? "Renamed without changes" : "No lines to show"
          draw(label: text, x: metrics.column + Zoom.px(4), y: body, height: section.offsets.last!, context)
        }
        var position = item(of: section, at: max(rect.minY, body)) ?? items.count
        while position < items.count, body + section.offsets[position] < rect.maxY {
          draw(items[position], position, index, y: body + section.offsets[position], height: section.offsets[position + 1] - section.offsets[position], context)
          position += 1
        }
      }
      index += 1
    }
  }

  private func draw(_ item: DiffLines.Item, _ position: Int, _ index: Int, y: CGFloat, height: CGFloat, _ context: CGContext) {
    let section = sections[index]
    let columns = columns(section)
    var height = height
    if let draft, draft.pick.section == index, draft.after == position { height -= draft.height }
    switch item {
    case .gap(let gap): draw(gap, index, position, y: y, context)
    case .note(let text): draw(label: text, x: columns.text, y: y, height: height, context)
    case .line(let line): draw(line, index, x: 0, y: y, width: columns.width, height: height, context)
    case .pair(let left, let right):
      if section.oneSided {
        if let line = right ?? left { draw(line, index, x: 0, y: y, width: columns.width, height: height, context) }
        return
      }
      for (line, x, width) in [(left, 0, columns.width), (right, columns.right, bounds.width - columns.right)] {
        if let line {
          draw(line, index, x: x, y: y, width: width, height: height, old: x == 0, context)
        } else {
          buffer(NSRect(x: x, y: y, width: width, height: height), context)
        }
      }
    }
  }

  /// `data-content-buffer`: the diagonal lines across from a change with no counterpart.
  private func buffer(_ rect: NSRect, _ context: CGContext) {
    context.saveGState()
    context.clip(to: rect)
    context.setStrokeColor(Theme.ns(.diffBuffer).cgColor)
    context.setLineWidth(Zoom.px(1))
    let step = Zoom.px(8) * 2.0.squareRoot() / 1.5
    var x = rect.minX - rect.height - (rect.minY + rect.minX).truncatingRemainder(dividingBy: step) - step
    while x < rect.maxX {
      context.move(to: CGPoint(x: x, y: rect.maxY))
      context.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
      x += step
    }
    context.strokePath()
    context.restoreGState()
  }

  private func draw(label text: String, x: CGFloat, y: CGFloat, height: CGFloat, lit: Bool = false, _ context: CGContext) {
    let color = lit ? Theme.ns(.codeForeground) : Theme.ns(.codeForeground).opacity(0.5)
    let string = NSAttributedString(string: text, attributes: [
      .font: metrics.small, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
    ])
    context.textPosition = CGPoint(x: x, y: y + DiffMetrics.baseline(metrics.small, height))
    CTLineDraw(CTLineCreateWithAttributedString(string), context)
  }

  private func draw(_ gap: DiffLines.Gap, _ index: Int, _ position: Int, y: CGFloat, _ context: CGContext) {
    let section = sections[index]
    let (inset, radius) = (Zoom.px(8), Zoom.px(6))
    let edge = section.gutter + Zoom.px(1)
    let columns = columns(section)
    let expands = actions.contents != nil
    let hover = hovered.flatMap { $0.section == index && $0.item == position ? $0 : nil }
    let quiet = Theme.ns(.diffContext)
    let lit = Theme.ns(.background).blended(withFraction: 0.08, of: Theme.ns(.codeForeground)) ?? quiet

    let whole = NSRect(x: inset, y: y, width: bounds.width - inset * 2, height: metrics.gap)
    context.saveGState()
    NSBezierPath(roundedRect: whole, xRadius: radius, yRadius: radius).addClip()
    (expands && hover?.inGutter == true ? lit : quiet).setFill()
    NSRect(x: inset, y: y, width: edge - inset, height: metrics.gap).fill()
    (expands && hover?.inGutter == false ? lit : quiet).setFill()
    let content = edge + Zoom.px(2)
    if columns.right > 0 {
      NSRect(x: content, y: y, width: columns.width - content, height: metrics.gap).fill()
      quiet.setFill()
      NSRect(x: columns.right, y: y, width: bounds.width, height: metrics.gap).fill()
    } else {
      NSRect(x: content, y: y, width: bounds.width, height: metrics.gap).fill()
    }
    context.restoreGState()

    if expands {
      let size = Zoom.px(16)
      // The arrow points to where the lines appear.
      let icon: Lucide = gap.isFirst ? .chevronUp : gap.isLast ? .chevronDown : .chevronsUpDown
      let color = hover?.inGutter == true ? Theme.ns(.codeForeground) : Theme.ns(.codeForeground).opacity(0.5)
      Icon.image(icon, size: size, color: color)
        .draw(in: NSRect(x: (inset + (edge - inset - size) / 2).rounded(), y: y + (metrics.gap - size) / 2, width: size, height: size))
    }
    let text = gap.hidden.map { "\($0) unmodified line\($0 == 1 ? "" : "s")" } ?? "More unchanged context may be available"
    draw(label: text, x: columns.text, y: y, height: metrics.gap, lit: expands && hover?.inGutter == false, context)
  }

  private func draw(
    _ line: Int, _ index: Int, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, old: Bool? = nil, _ context: CGContext
  ) {
    let section = sections[index]
    let value = section.lines.lines[line]
    let picked = (pick ?? draft?.pick).map { $0.section == index && $0.range.contains(line) && value.kind != .context
      || $0.section == index && $0.range.contains(line) && (old == nil || old == false) } ?? false
    let gutter = NSRect(x: x, y: y, width: section.gutter, height: height)
    let content = NSRect(x: gutter.maxX + Zoom.px(2), y: y, width: x + width - gutter.maxX - Zoom.px(2), height: height)
    if picked {
      Theme.ns(.diffSelectionNumber).setFill()
      gutter.fill()
      Theme.ns(.diffSelectionRow).setFill()
      content.fill()
    } else if value.kind != .context {
      let added = value.kind == .added
      Theme.ns(added ? .diffAdditionNumber : .diffDeletionNumber).setFill()
      gutter.fill()
      Theme.ns(added ? .diffAdditionRow : .diffDeletionRow).setFill()
      content.fill()
    }
    let bar = NSRect(x: x, y: y, width: Zoom.px(4), height: height)
    if picked {
      Theme.ns(.diffSelection).setFill()
      bar.fill()
    } else if value.kind == .added {
      Theme.ns(.diffAdditionBase).setFill()
      bar.fill()
    } else if value.kind == .removed {
      Theme.ns(.diffDeletionBase).setFill()
      var stripe = y
      while stripe < bar.maxY {
        NSRect(x: x, y: stripe, width: bar.width, height: Zoom.px(1)).fill()
        stripe += Zoom.px(2)
      }
    }

    let number = old == true ? value.old : value.new ?? value.old
    if let number {
      let color =
        picked ? Theme.ns(.diffSelectionText)
        : value.kind == .added ? Theme.ns(.diffAdditionBase)
        : value.kind == .removed ? Theme.ns(.diffDeletionBase) : Theme.ns(.codeForeground).opacity(0.65)
      let label = String(number)
      let string = NSAttributedString(string: label, attributes: [
        .font: metrics.font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
      ])
      context.textPosition = CGPoint(x: gutter.maxX - CGFloat(label.count + 1) * metrics.column, y: y + metrics.baseline)
      CTLineDraw(CTLineCreateWithAttributedString(string), context)
    }

    context.saveGState()
    context.clip(to: content)
    let textX = content.minX + metrics.column - (wraps ? 0 : section.side)
    let rowWidth = width - section.gutter - Zoom.px(2) - metrics.column * 2
    let starts = wraps ? starts(value, width: rowWidth) : [0]
    let emphasis = value.mate == nil ? [] : section.changed(line)
    let marked = selected(index, line)
    for (row, first) in starts.enumerated() {
      let end = row + 1 < starts.count ? starts[row + 1] : value.columns
      let top = y + CGFloat(row) * metrics.line
      // Of a very long unwrapped line only the part on screen.
      var start = first
      var last = end
      var left = textX
      if !wraps, value.isPlain {
        start = min(end, max(0, Int(section.side / metrics.column) / 64 * 64))
        last = min(end, start + Int(content.width / metrics.column) + 130)
        left += CGFloat(start) * metrics.column
      }
      let text = typeset(index, line, start, last)
      let position = { (offset: Int) -> CGFloat in
        value.isPlain ? left + CGFloat(offset - start) * self.metrics.column : left + CTLineGetOffsetForStringIndex(text, offset - start, nil)
      }
      Theme.ns(value.kind == .added ? .diffAdditionEmphasis : .diffDeletionEmphasis).setFill()
      for range in emphasis where range.lowerBound < last && range.upperBound > start {
        let (from, to) = (position(max(range.lowerBound, start)), position(min(range.upperBound, last)))
        NSBezierPath(roundedRect: NSRect(x: from, y: top + (metrics.line - Zoom.px(15)) / 2, width: to - from, height: Zoom.px(15)), xRadius: Zoom.px(3), yRadius: Zoom.px(3)).fill()
      }
      if let marked, marked.lowerBound < max(last, start + 1), marked.upperBound > start || marked.isEmpty {
        Theme.ns(.primary).opacity(0.3).setFill()
        let from = position(max(marked.lowerBound, start))
        let to = marked.upperBound > end ? position(last) + metrics.column : position(min(marked.upperBound, last))
        NSRect(x: from, y: top, width: to - from, height: metrics.line).fill()
      }
      context.textPosition = CGPoint(x: left, y: top + metrics.baseline)
      CTLineDraw(text, context)
    }
    context.restoreGState()

    if actions.comment != nil, draft == nil, pick == nil, let hovered, hovered.section == index, hovered.line == line,
      old == nil || (old == true) == (value.kind == .removed)
    {
      let button = NSRect(x: gutter.maxX - metrics.line + Zoom.px(2), y: y, width: metrics.line, height: metrics.line)
      Theme.ns(.diffSelection).setFill()
      NSBezierPath(roundedRect: button, xRadius: Zoom.px(4), yRadius: Zoom.px(4)).fill()
      let size = Zoom.px(14)
      Icon.image(.plus, size: size, color: Theme.ns(.background), strokeWidth: 2)
        .draw(in: NSRect(x: button.midX - size / 2, y: button.midY - size / 2, width: size, height: size))
    }
  }

  /// The selected part of a line; past its end when the selection goes on below.
  private func selected(_ section: Int, _ line: Int) -> Range<Int>? {
    guard let selection, selection.anchor != selection.head else { return nil }
    let (first, last) = ordered(selection)
    guard (first.section, first.line) <= (section, line), (section, line) <= (last.section, last.line) else { return nil }
    let value = sections[section].lines.lines[line]
    // A selection stays on the side it began on.
    let start = sections[selection.anchor.section].lines.lines[selection.anchor.line].kind
    if split, start != .context, value.kind != .context, value.kind != start { return nil }
    let from = (section, line) == (first.section, first.line) ? first.column : 0
    let to = (section, line) == (last.section, last.line) ? last.column : value.columns + 1
    return from..<max(from, to)
  }

  private func ordered(_ selection: (anchor: Spot, head: Spot)) -> (Spot, Spot) {
    let (a, b) = selection
    return (a.section, a.line, a.column) <= (b.section, b.line, b.column) ? (a, b) : (b, a)
  }

  // MARK: Pointer

  private func target(at point: NSPoint) -> Target? {
    guard let index = section(at: point.y) else { return nil }
    let section = sections[index]
    let items = section.items(split: split)
    guard let position = item(of: section, at: point.y), items.indices.contains(position) else { return nil }
    let columns = columns(section)
    let onRight = columns.right > 0 && point.x >= columns.right
    let x = onRight ? columns.right : 0
    var line: Int?
    var gap: DiffLines.Gap?
    switch items[position] {
    case .line(let index): line = index
    case .pair(let left, let right): line = section.oneSided ? right ?? left : onRight ? right : left
    case .gap(let value): gap = value
    case .note: break
    }
    return Target(
      section: index, item: position, line: line, onRight: onRight, inGutter: point.x - x < section.gutter + Zoom.px(gap == nil ? 0 : 1), gap: gap,
      top: section.top + metrics.header + section.offsets[position], textX: x + columns.text - (wraps ? 0 : section.side),
      width: onRight ? bounds.width - columns.right : columns.width)
  }

  private func spot(at point: NSPoint) -> Spot? {
    guard let target = target(at: point), let line = target.line else { return nil }
    let section = sections[target.section]
    let value = section.lines.lines[line]
    let width = target.width - section.gutter - Zoom.px(2) - metrics.column * 2
    let starts = wraps ? starts(value, width: width) : [0]
    let row = min(starts.count - 1, max(0, Int((point.y - target.top) / metrics.line)))
    let end = row + 1 < starts.count ? starts[row + 1] : value.columns
    let x = point.x - target.textX
    let column: Int
    if value.isPlain {
      column = starts[row] + Int((x / metrics.column).rounded())
    } else {
      let text = typeset(target.section, line, starts[row], end)
      column = starts[row] + max(0, CTLineGetStringIndexForPosition(text, CGPoint(x: x, y: 0)))
    }
    return Spot(section: target.section, line: line, column: min(max(starts[row], column), end))
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === page ? self : hit
  }

  override func mouseMoved(with event: NSEvent) {
    let target = target(at: convert(event.locationInWindow, from: nil))
    let next = target.map { (section: $0.section, item: $0.item, line: $0.line, inGutter: $0.inGutter) }
    if next?.section != hovered?.section || next?.item != hovered?.item || next?.line != hovered?.line || next?.inGutter != hovered?.inGutter {
      hovered = next
      page.needsDisplay = true
    }
    let presses = target.map { $0.gap != nil ? actions.contents != nil : $0.inGutter && actions.comment != nil } ?? false
    (presses ? NSCursor.pointingHand : target?.line != nil && target?.inGutter == false ? .iBeam : .arrow).set()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = nil
    page.needsDisplay = true
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    guard let target = target(at: point) else {
      selection = nil
      page.needsDisplay = true
      return
    }
    if let gap = target.gap { return expand(target.section, gap, wholly: !target.inGutter) }
    guard let line = target.line else { return }
    if target.inGutter {
      if actions.comment != nil, draft == nil { track(pick: Pick(section: target.section, from: line, to: line), onRight: target.onRight) }
      return
    }
    guard let spot = spot(at: point) else { return }
    if event.clickCount == 2 {
      let value = sections[spot.section].lines.lines[line]
      let word = NSAttributedString(string: value.shown).doubleClick(at: min(spot.column, max(0, value.columns - 1)))
      selection = value.columns == 0 ? nil : (Spot(section: spot.section, line: line, column: word.location), Spot(section: spot.section, line: line, column: NSMaxRange(word)))
    } else if event.clickCount > 2 {
      selection = (Spot(section: spot.section, line: line, column: 0), Spot(section: spot.section, line: line, column: sections[spot.section].lines.lines[line].columns))
    } else if event.modifierFlags.contains(.shift), let selection {
      self.selection = (selection.anchor, spot)
    } else {
      selection = (spot, spot)
    }
    page.needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    guard let selection else { return }
    autoscroll(with: event)
    if let spot = spot(at: convert(event.locationInWindow, from: nil)) {
      self.selection = (selection.anchor, spot)
      page.needsDisplay = true
    }
  }

  /// Follows a drag down the gutter, then asks for the comment.
  private func track(pick start: Pick, onRight: Bool) {
    pick = start
    page.needsDisplay = true
    while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), event.type != .leftMouseUp {
      autoscroll(with: event)
      let point = convert(event.locationInWindow, from: nil)
      if let target = target(at: point), target.section == start.section, let line = target.line { pick?.to = line }
      page.needsDisplay = true
      page.displayIfNeeded()
    }
    guard let pick else { return }
    self.pick = nil
    beginDraft(pick, onRight: onRight)
  }

  override func scrollWheel(with event: NSEvent) {
    guard !wraps, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
      let index = section(at: convert(event.locationInWindow, from: nil).y)
    else { return super.scrollWheel(with: event) }
    let section = sections[index]
    let most = max(0, CGFloat(section.widest) * metrics.column - rowWidth(section))
    section.side = min(max(0, section.side - event.scrollingDeltaX), most)
    page.needsDisplay = true
  }

  override func keyDown(with event: NSEvent) {
    let page = visibleRect.height - metrics.header - metrics.line
    let step: CGFloat? =
      switch event.keyCode {
      case 49: event.modifierFlags.contains(.shift) ? -page : page
      case 116: -page
      case 121: page
      case 125: metrics.line * 2
      case 126: -metrics.line * 2
      case 115: -bounds.height
      case 119: bounds.height
      default: nil
      }
    guard let step else {
      if event.keyCode == 53, selection != nil {
        selection = nil
        self.page.needsDisplay = true
      } else {
        super.keyDown(with: event)
      }
      return
    }
    scroll(NSPoint(x: 0, y: min(max(0, visibleRect.minY + step), bounds.height - visibleRect.height)))
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)
    let menu = NSMenu()
    if selectedText != nil { menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "") }
    if let target = target(at: point), let line = target.line, let open = actions.open {
      let section = sections[target.section]
      let number = section.lines.lines[line].new
      menu.addItem(DiffMenuItem(number.map { "Open file at line \($0)" } ?? "Open file") { open(section.file, number.map { $0...$0 }) })
    }
    return menu.items.isEmpty ? nil : menu
  }

  private var selectedText: String? {
    guard let selection, selection.anchor != selection.head else { return nil }
    let (first, last) = ordered(selection)
    var parts: [String] = []
    for section in first.section...last.section {
      let lines = sections[section].lines.lines
      let range = (section == first.section ? first.line : 0)...(section == last.section ? last.line : max(0, lines.count - 1))
      for line in range where lines.indices.contains(line) {
        if let part = selected(section, line) { parts.append(lines[line].original(part.lowerBound..<min(part.upperBound, lines[line].columns))) }
      }
    }
    return parts.joined(separator: "\n")
  }

  @objc func copy(_ sender: Any?) {
    if let selectedText { copyToPasteboard(selectedText) }
  }

  // MARK: Unchanged lines

  /// `wholly` opens all of it; the arrow opens the next hundred lines.
  private func expand(_ index: Int, _ gap: DiffLines.Gap, wholly: Bool) {
    guard let load = actions.contents else { return }
    let section = sections[index]
    let apply = { [weak self, weak section] in
      guard let self, let section, let index = sections.firstIndex(where: { $0 === section }) else { return }
      var open = section.expanded[gap.id] ?? DiffLines.Expansion()
      let step = wholly ? Int(Int32.max) : DiffLines.step
      if !gap.isFirst { open.above = min(open.above + step, Int(Int32.max)) }
      if !gap.isLast { open.below = min(open.below + step, Int(Int32.max)) }
      section.expanded[gap.id] = open
      section.rebuild(expandable: true)
      if draft?.pick.section == index { endDraft() }
      (selection, hovered) = (nil, nil)
      layout(keepingPlace: true)
    }
    if section.contents != nil { return apply() }
    Task {
      do {
        let text = try await load(section.file)
        section.contents = await Task.detached { DiffLines.contents(text) }.value
        apply()
      } catch {
        WebToasts.show(.error, "Could not load file contents", description: FilesModel.describe(error))
      }
    }
  }

  // MARK: Comments

  private func beginDraft(_ pick: Pick, onRight: Bool) {
    endDraft()
    let section = sections[pick.section]
    let items = section.items(split: split)
    let last = pick.range.upperBound
    guard
      let after = items.firstIndex(where: { item in
        switch item {
        case .line(let line): line == last
        case .pair(let left, let right): left == last || right == last
        default: false
        }
      })
    else { return }
    let view = NSHostingView(rootView: AnyView(EmptyView()))
    view.sizingOptions = []
    let content = DiffCommentDraft { [weak self] in
      self?.endDraft()
    } submit: { [weak self] text in
      self?.submit(text)
    } resized: { [weak self] height in
      self?.resizeDraft(height)
    }
    view.rootView = AnyView(content.webLineBreaks())
    draft = (pick, after, onRight, Zoom.px(112), view)
    addSubview(view)
    layout(keepingPlace: true)
  }

  private func place(draft: (pick: Pick, after: Int, onRight: Bool, height: CGFloat, view: NSHostingView<AnyView>)) {
    let section = sections[draft.pick.section]
    let columns = columns(section)
    let x = (draft.onRight ? columns.right : 0) + section.gutter + Zoom.px(2)
    let end = section.offsets[min(draft.after + 1, section.offsets.count - 1)]
    draft.view.isHidden = section.folded
    draft.view.frame = NSRect(
      x: x, y: section.top + metrics.header + end - draft.height,
      width: (draft.onRight ? bounds.width : columns.width) - x, height: draft.height)
  }

  private func resizeDraft(_ height: CGFloat) {
    guard let current = draft, abs(current.height - height) > 0.5 else { return }
    draft?.height = height
    layout(keepingPlace: true)
  }

  private func endDraft() {
    guard let current = draft else { return }
    draft = nil
    if window?.firstResponder is NSText { window?.makeFirstResponder(self) }
    current.view.removeFromSuperview()
    layout(keepingPlace: true)
  }

  private func submit(_ text: String) {
    guard let current = draft else { return }
    let section = sections[current.pick.section]
    let end = section.lines.lines[current.pick.to].kind
    let left = end == .removed
    // The lines of the side the selection ended on.
    let lines = current.pick.range.map { section.lines.lines[$0] }.filter { left ? $0.old != nil : $0.new != nil }
    let numbers = lines.compactMap { left ? $0.old : $0.new }
    if let first = numbers.first, let last = numbers.last {
      actions.comment?(section.file, min(first, last)...max(first, last), left, lines.map(\.text).joined(separator: "\n"), text)
    }
    endDraft()
  }

  // MARK: Appearance and accessibility

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    typeset = [:]
    page.needsDisplay = true
  }

  override func accessibilityChildren() -> [Any]? {
    var elements: [Any] = headers.sorted { $0.key < $1.key }.flatMap { $0.value.accessibilityChildren() ?? [] }
    if let draft { elements.append(draft.view) }
    let visible = visibleRect
    for index in headers.keys.sorted() where sections.indices.contains(index) && !sections[index].folded {
      let section = sections[index]
      let body = section.top + metrics.header
      let items = section.items(split: split)
      var position = item(of: section, at: max(visible.minY, body)) ?? items.count
      while position < items.count, body + section.offsets[position] < visible.maxY {
        let label: String =
          switch items[position] {
          case .gap(let gap): gap.hidden.map { "\($0) unmodified lines" } ?? "Unmodified lines"
          case .note(let text): text
          case .line(let line): spoken(section.lines.lines[line])
          case .pair(let left, let right): Set([left, right].compactMap { $0 }).sorted().map { spoken(section.lines.lines[$0]) }.joined(separator: ", ")
          }
        let frame = NSRect(x: 0, y: body + section.offsets[position], width: bounds.width, height: section.offsets[position + 1] - section.offsets[position])
        elements.append(
          NSAccessibilityElement.element(
            withRole: .staticText, frame: window?.convertToScreen(convert(frame, to: nil)) ?? .zero, label: label, parent: self))
        position += 1
      }
    }
    return elements
  }

  private func spoken(_ line: DiffLine) -> String {
    let kind = line.kind == .added ? "Added" : line.kind == .removed ? "Removed" : "Line"
    return "\(kind) \(line.new ?? line.old ?? 0): \(line.text)"
  }
}

/// The part of the diff on screen.
private final class DiffPageView: NSView {
  weak var document: DiffDocumentView?
  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    guard let document, let context = NSGraphicsContext.current?.cgContext else { return }
    context.translateBy(x: -frame.minX, y: -frame.minY)
    document.draw(page: frame, in: context)
  }

  override func isAccessibilityElement() -> Bool { false }
}

private final class DiffMenuItem: NSMenuItem {
  private let run: () -> Void

  init(_ title: String, run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(runAction), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError() }

  @objc private func runAction() { run() }
}

/// A file's name, what happened to it and its counts.
struct DiffFileHeader: View {
  let file: ReviewDiffFile
  let folded: Bool
  let toggle: () -> Void
  let open: (() -> Void)?
  let menu: () -> [WebMenuEntry]
  @State private var hovering = false
  @State private var overTitle = false

  var body: some View {
    HStack(spacing: 0) {
      Icon(folded ? .chevronRight : .chevronDown, size: 16).foregroundStyle(Theme.codeForeground.opacity(0.65))
        .frame(width: Zoom.px(16))
      DiffChangeIcon(change: file.change).frame(width: Zoom.px(16), height: Zoom.px(16)).padding(.leading, Zoom.px(9.5))
      HStack(spacing: Zoom.px(4)) {
        if let old = file.oldPath, file.change == .renamed {
          Text(old).foregroundStyle(Theme.codeForeground.opacity(0.65)).lineLimit(1).truncationMode(.head)
          Icon(.arrowRight, size: 14).foregroundStyle(Theme.codeForeground.opacity(0.65))
        }
        Text(file.path).foregroundStyle(Theme.codeForeground).lineLimit(1).truncationMode(.head)
          .underline(overTitle && open != nil)
          .onHover { overTitle = $0 }
          .onTapGesture { if let open { open() } else { toggle() } }
          .pointerStyle(open == nil ? nil : .link)
      }
      .textStyle(.xs)
      .padding(.leading, Zoom.px(8.5))
      Spacer(minLength: Zoom.px(8))
      HStack(spacing: Zoom.px(4)) {
        count("+\(file.additions)", Theme.diffAdditionForeground)
        count("−\(file.deletions)", Theme.diffDeletionForeground)
      }
    }
    .padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(12))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .overlay(alignment: .leading) { if hovering { Rectangle().fill(Theme.codeForeground.opacity(0.24)).frame(width: Zoom.px(3)) } }
    .contentShape(.rect)
    .onTapGesture(perform: toggle)
    .onHover { hovering = $0 }
    .webContextMenu { menu() }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("\(file.path), \(folded ? "folded" : "unfolded"), \(file.additions) added, \(file.deletions) removed")
    .accessibilityAction { toggle() }
  }

  private func count(_ text: String, _ color: Color) -> some View {
    Text(text).textStyle(.xs2, mono: true).foregroundStyle(color).frame(minWidth: Zoom.px(34), alignment: .trailing)
  }
}

/// Pierre's `symbol-added`, `-deleted`, `-modified` and `-moved`.
struct DiffChangeIcon: View {
  let change: ReviewDiffFile.Change

  var body: some View {
    let color =
      switch change {
      case .added: Theme.diffAddedIcon
      case .deleted: Theme.diffDeletedIcon
      default: Theme.diffModifiedIcon
      }
    Canvas { context, size in
      context.scaleBy(x: size.width / 16, y: size.height / 16)
      // The symbols' 1.5 px ring, close to a superellipse.
      let ring = Path(roundedRect: CGRect(x: 0.75, y: 0.75, width: 14.5, height: 14.5), cornerRadius: 4.6, style: .continuous)
      context.stroke(ring, with: .color(color), lineWidth: 1.5)
      let line = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
      func stroke(_ points: [[CGPoint]]) {
        context.stroke(Path { path in for part in points { path.addLines(part) } }, with: .color(color), style: line)
      }
      switch change {
      case .added: stroke([[CGPoint(x: 4.75, y: 8), CGPoint(x: 11.25, y: 8)], [CGPoint(x: 8, y: 4.75), CGPoint(x: 8, y: 11.25)]])
      case .deleted: stroke([[CGPoint(x: 4.75, y: 8), CGPoint(x: 11.25, y: 8)]])
      case .modified: context.fill(Path(ellipseIn: CGRect(x: 5, y: 5, width: 6, height: 6)), with: .color(color))
      case .renamed:
        stroke([4.95, 8.95].map { x in [CGPoint(x: x, y: 5.25), CGPoint(x: x + 2.5, y: 8), CGPoint(x: x, y: 10.75)] })
      }
    }
    .accessibilityHidden(true)
  }
}

/// `DiffCommentAnnotation`, kind "draft".
struct DiffCommentDraft: View {
  let cancel: () -> Void
  let submit: (String) -> Void
  let resized: (CGFloat) -> Void
  @State private var text = ""
  @FocusState private var focused: Bool

  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(spacing: Zoom.px(8)) {
      WebTextArea("Add a comment…", text: $text, rows: 2, onSubmit: send).focused($focused)
      HStack(spacing: Zoom.px(6)) {
        Text("⌘ + Enter to send").textStyle(.xs3).foregroundStyle(Theme.mutedForeground)
        Spacer(minLength: 0)
        WebButton("Cancel", variant: .ghostMuted, size: .xs, action: cancel)
        WebButton("Comment", size: .xs, action: send).disabled(trimmed.isEmpty)
      }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.background)
    .onExitCommand(perform: cancel)
    .onAppear { focused = true }
  }

  private func send() { if !trimmed.isEmpty { submit(trimmed) } }
}
