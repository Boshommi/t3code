import AppKit
import SwiftUI
import T3Core

/// Source with line numbers, edited in place where the file allows it. TextKit 1 with non-contiguous layout
/// lays out only what is on screen, so a long file opens as fast as a short one.
struct SourceView: NSViewRepresentable {
  let document: FileDocument
  let text: String
  let wraps: Bool
  let quote: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    layout.allowsNonContiguousLayout = true
    storage.addLayoutManager(layout)
    let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    layout.addTextContainer(container)
    let view = SourceTextView(frame: .zero, textContainer: container)
    view.isSelectable = true
    view.allowsUndo = true
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.isGrammarCheckingEnabled = false
    view.isRichText = false
    view.usesFindBar = true
    view.isIncrementalSearchingEnabled = true
    container.lineFragmentPadding = 0
    view.minSize = .zero
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    view.isVerticallyResizable = true
    view.setAccessibilityLabel("Contents of \(document.source.name)")
    view.delegate = context.coordinator

    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.documentView = view
    let ruler = LineNumberRuler(scrollView: scroll, view: view)
    scroll.verticalRulerView = ruler
    scroll.hasVerticalRuler = true
    scroll.rulersVisible = true
    context.coordinator.view = view
    context.coordinator.ruler = ruler
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.document = document
    coordinator.view?.quote = quote
    coordinator.view?.isEditable = document.isEditable
    coordinator.wrap(wraps, in: scroll)
    coordinator.show(text, version: document.version, look: "\(ThemeStore.shared.look) \(Zoom.shared.factor)", name: document.source.name)
    coordinator.reveal(document.reveal)
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    weak var view: SourceTextView?
    weak var ruler: LineNumberRuler?
    weak var document: FileDocument?
    private var shown: (version: Int, look: String)?
    private var wrapped: Bool?
    private var revealed = 0
    private var highlighting: Task<Void, Never>?
    /// Past this many bytes, colours cost more than they help.
    static let highlightLimit = 600_000

    func wrap(_ wraps: Bool, in scroll: NSScrollView) {
      guard wraps != wrapped, let view, let container = view.textContainer else { return }
      wrapped = wraps
      container.widthTracksTextView = wraps
      view.isHorizontallyResizable = !wraps
      view.autoresizingMask = wraps ? [.width] : []
      let width = scroll.contentSize.width
      container.size = NSSize(width: wraps ? max(width, 1) : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      if wraps { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
      ruler?.needsDisplay = true
    }

    func show(_ text: String, version: Int, look: String, name: String) {
      guard let view, let storage = view.textStorage, shown?.version != version || shown?.look != look else { return }
      // A save hands back what is already on screen, with the caret in it.
      if shown?.look == look, storage.string == text {
        shown = (version, look)
        return
      }
      let selected = view.selectedRange()
      let origin = view.enclosingScrollView?.contentView.bounds.origin
      let reload = shown != nil
      shown = (version, look)
      let size = FontSettings.shared.codeSize
      let font = FontSettings.shared.nsFont(Zoom.px(size), mono: true)
      let column = ("0" as NSString).size(withAttributes: [.font: font]).width
      let line = Zoom.px((size * 20 / 13).rounded())
      let paragraph = NSMutableParagraphStyle()
      paragraph.tabStops = []
      paragraph.defaultTabInterval = column * 2
      paragraph.minimumLineHeight = line
      paragraph.maximumLineHeight = line
      let ascent = font.ascender.rounded()
      let baseline = ascent + ((line - ascent + font.descender.rounded()) / 2).rounded(.down)
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: Theme.ns(.codeForeground), .paragraphStyle: paragraph,
        .baselineOffset: line - baseline + font.descender,
      ]
      view.typingAttributes = attributes
      view.textContainerInset = NSSize(width: Zoom.px(1) + column, height: Zoom.px(8))
      view.backgroundColor = Theme.ns(.code)
      view.insertionPointColor = Theme.ns(.codeCaret)
      view.selectedTextAttributes = [.backgroundColor: Theme.ns(.primary).opacity(0.3)]
      storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
      ruler?.setText(text, font: font, column: column)
      if reload, let origin {
        view.setSelectedRange(NSRange(location: min(selected.location, storage.length), length: 0))
        view.scroll(origin)
      }
      highlight(name)
    }

    func textDidChange(_ notification: Notification) {
      guard let view, let document else { return }
      document.edit(view.string)
      ruler?.setText(view.string)
      highlight(document.source.name, after: .milliseconds(250))
    }

    private func highlight(_ name: String, after delay: Duration? = nil) {
      highlighting?.cancel()
      guard let text = view?.string, text.utf8.count <= Self.highlightLimit else { return }
      let language = Self.language(name)
      highlighting = Task { [weak self] in
        if let delay { try? await Task.sleep(for: delay) }
        guard !Task.isCancelled else { return }
        let ranges = await Task.detached(priority: .userInitiated) { Self.ranges(text, language: language) }.value
        guard !Task.isCancelled, let self, let storage = self.view?.textStorage, storage.string.utf16.count == text.utf16.count
        else { return }
        storage.beginEditing()
        if delay != nil {
          storage.addAttribute(.foregroundColor, value: Theme.ns(.codeForeground), range: NSRange(location: 0, length: storage.length))
        }
        for (range, kind) in ranges {
          if let color = SyntaxColors.color(kind) { storage.addAttribute(.foregroundColor, value: NSColor(color), range: range) }
        }
        storage.endEditing()
      }
    }

    nonisolated static func language(_ name: String) -> String {
      let lower = name.lowercased()
      if lower == "dockerfile" || lower == "makefile" || lower.hasPrefix(".env") || lower == ".gitignore" { return "sh" }
      return (lower as NSString).pathExtension
    }

    /// The highlighter's UTF-8 offsets as UTF-16 ranges.
    nonisolated static func ranges(_ text: String, language: String) -> [(NSRange, SyntaxHighlighter.Kind)] {
      guard let spans = SyntaxHighlighter.highlight(text, language: language) else { return [] }
      var result: [(NSRange, SyntaxHighlighter.Kind)] = []
      var (byte, unit) = (0, 0)
      var bytes = text.utf8.makeIterator()
      for span in spans {
        let start = unit
        while byte < span.end, let next = bytes.next() {
          byte += 1
          // One unit per lead byte; a four-byte scalar is a surrogate pair.
          if next & 0xC0 != 0x80 { unit += next >= 0xF0 ? 2 : 1 }
        }
        if span.kind != .plain, unit > start { result.append((NSRange(location: start, length: unit - start), span.kind)) }
      }
      return result
    }

    func reveal(_ target: FileDocument.Reveal?) {
      guard let target, target.serial != revealed, let view, let ruler else { return }
      revealed = target.serial
      let range = ruler.range(ofLines: target.lines)
      view.setSelectedRange(range)
      // After this update's layout, when the scroll view has its size.
      DispatchQueue.main.async { [weak view] in
        guard let view, let layout = view.layoutManager, let container = view.textContainer else { return }
        layout.ensureLayout(forCharacterRange: range)
        let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        let height = view.enclosingScrollView?.contentSize.height ?? 0
        view.scroll(NSPoint(x: 0, y: max(0, rect.minY - height / 3)))
      }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view, let ruler, let document else { return }
      ruler.needsDisplay = true
      view.needsDisplay = true
      let range = view.selectedRange()
      var selection: (lines: ClosedRange<Int>, code: String)?
      if range.length > 0 {
        let first = ruler.line(at: range.location)
        let last = max(first, ruler.line(at: range.upperBound - 1))
        var code = (view.string as NSString).substring(with: ruler.range(ofLines: first...last))
        if code.hasSuffix("\r\n") || code.hasSuffix("\n") { code.removeLast() }
        selection = (first...last, code)
      }
      // Selection moves during view updates too (`reveal`).
      DispatchQueue.main.async { document.selection = selection }
    }
  }
}

final class SourceTextView: NSTextView {
  var quote: () -> Void = {}

  /// The caret's line, tinted while the file can be typed in.
  var currentLine: NSRect? {
    guard isEditable, window?.firstResponder === self, selectedRange().length == 0, let layoutManager else { return nil }
    let at = (string as NSString).lineRange(for: selectedRange())
    let glyphs = layoutManager.glyphRange(forCharacterRange: at, actualCharacterRange: nil)
    var rect = glyphs.length == 0 ? layoutManager.extraLineFragmentRect : .null
    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in rect = rect.union(fragment) }
    guard !rect.isNull, rect.height > 0 else { return nil }
    return NSRect(x: 0, y: rect.minY + textContainerOrigin.y, width: bounds.width, height: rect.height)
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let currentLine else { return }
    Theme.ns(.codeCaretLine).setFill()
    currentLine.intersection(rect).fill()
  }

  override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
    var rect = rect
    rect.size.width = Zoom.px(2)
    super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
  }

  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    enclosingScrollView?.verticalRulerView?.needsDisplay = true
    return super.becomeFirstResponder()
  }

  override func resignFirstResponder() -> Bool {
    needsDisplay = true
    enclosingScrollView?.verticalRulerView?.needsDisplay = true
    return super.resignFirstResponder()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 5, flags == [.command] || flags == [.command, .shift], FocusedFind.focused(in: window) === self {
      FocusedFind.perform(flags.contains(.shift) ? .previousMatch : .nextMatch, on: self)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    if selectedRange().length > 0 {
      if isEditable { menu.addItem(withTitle: "Cut", action: #selector(cut(_:)), keyEquivalent: "") }
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
      let item = menu.addItem(withTitle: "Quote in composer", action: #selector(quoteSelection), keyEquivalent: "")
      item.target = self
      menu.addItem(.separator())
    }
    if isEditable { menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "") }
    menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
    return menu
  }

  @objc private func quoteSelection() { quote() }
}

/// The gutter: numbers for the lines on screen; a click or drag selects lines.
final class LineNumberRuler: NSRulerView {
  private var starts: [Int] = [0]
  private var length = 0
  private var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
  private var column: CGFloat = 8
  private var anchor: Int?
  private weak var text: NSTextView?

  init(scrollView: NSScrollView, view: NSTextView) {
    text = view
    super.init(scrollView: scrollView, orientation: .verticalRuler)
    clientView = view
    clipsToBounds = true
    setAccessibilityElement(false)
    NotificationCenter.default.addObserver(
      self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.frameDidChangeNotification, object: view)
    scrollView.contentView.postsBoundsChangedNotifications = true
  }

  required init(coder: NSCoder) { fatalError() }

  @objc private func redraw() { needsDisplay = true }

  /// Without a font only the line starts change.
  func setText(_ string: String, font: NSFont? = nil, column: CGFloat = 0) {
    if let font { (self.font, self.column) = (font, column) }
    starts = [0]
    var unit = 0
    var previous: UInt16 = 0
    for value in string.utf16 {
      unit += 1
      if value == 0x0A {
        if previous == 0x0D { starts[starts.count - 1] = unit } else { starts.append(unit) }
      } else if value == 0x0D {
        starts.append(unit)
      }
      previous = value
    }
    length = unit
    let thickness = (CGFloat(max(2, String(starts.count).count) + 3) * self.column).rounded(.down) + Zoom.px(2)
    if thickness != ruleThickness { ruleThickness = thickness }
    needsDisplay = true
  }

  /// The 1-based line holding a UTF-16 offset.
  func line(at offset: Int) -> Int {
    var (low, high) = (0, starts.count)
    while low + 1 < high {
      let middle = (low + high) / 2
      if starts[middle] <= offset { low = middle } else { high = middle }
    }
    return low + 1
  }

  func range(ofLines lines: ClosedRange<Int>) -> NSRange {
    let first = min(max(lines.lowerBound, 1), starts.count)
    let last = min(max(lines.upperBound, first), starts.count)
    let end = last < starts.count ? starts[last] : length
    return NSRange(location: starts[first - 1], length: end - starts[first - 1])
  }

  override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }

  override func drawHashMarksAndLabels(in rect: NSRect) {
    guard let text, let layout = text.layoutManager, let container = text.textContainer else { return }
    let visible = text.visibleRect
    let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible.offsetBy(dx: 0, dy: -text.textContainerOrigin.y), in: container)
    let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let selection = text.selectedRange()
    let selected = selection.length > 0 ? line(at: selection.location)...line(at: selection.upperBound - 1) : nil
    let offset = convert(NSPoint.zero, from: text).y + text.textContainerOrigin.y
    Theme.ns(.code).setFill()
    let top = convert(NSPoint.zero, from: text).y
    NSRect(x: 0, y: top, width: bounds.width, height: text.frame.height).intersection(bounds).fill()
    if let current = (text as? SourceTextView)?.currentLine {
      Theme.ns(.codeCaretLine).setFill()
      NSRect(x: 0, y: current.minY + top, width: bounds.width - Zoom.px(2), height: current.height).fill()
    }
    let caret = (text as? SourceTextView)?.currentLine == nil ? nil : line(at: selection.location)
    var number = line(at: characters.location)
    while number <= starts.count {
      let start = starts[number - 1]
      if start > characters.upperBound { break }
      let fragment: NSRect
      if start < length {
        fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
      } else {
        fragment = layout.extraLineFragmentRect
        if fragment.height == 0 { break }
      }
      let label = "\(number)" as NSString
      let current = selected?.contains(number) == true
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: number == caret ? Theme.ns(.diffSelectionText) : current ? Theme.ns(.codeForeground) : Theme.ns(.codeForeground).opacity(0.65),
      ]
      let size = label.size(withAttributes: attributes)
      let height = min(fragment.height, Zoom.px((FontSettings.shared.codeSize * 20 / 13).rounded()))
      label.draw(at: NSPoint(x: bounds.width - size.width - Zoom.px(2) - column, y: fragment.minY + offset + (height - size.height) / 2), withAttributes: attributes)
      number += 1
    }
  }

  private func line(at event: NSEvent) -> Int? {
    guard let text, let layout = text.layoutManager, let container = text.textContainer, layout.numberOfGlyphs > 0 else { return nil }
    let point = text.convert(event.locationInWindow, from: nil)
    let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: point.y - text.textContainerOrigin.y), in: container)
    return line(at: layout.characterIndexForGlyph(at: glyph))
  }

  override func mouseDown(with event: NSEvent) {
    guard let line = line(at: event), let text else { return }
    if event.modifierFlags.contains(.shift), text.selectedRange().length > 0 {
      anchor = self.line(at: text.selectedRange().location)
    } else {
      anchor = line
    }
    select(to: line)
    window?.makeFirstResponder(text)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let line = line(at: event) else { return }
    select(to: line)
    text?.autoscroll(with: event)
  }

  private func select(to line: Int) {
    guard let anchor else { return }
    text?.setSelectedRange(range(ofLines: min(anchor, line)...max(anchor, line)))
  }
}
