import AppKit
import SwiftUI
import T3Core

/// The composer's hold on its text view, for edits that keep the undo history.
@MainActor final class ComposerEditorHandle {
  weak var view: ComposerTextView?

  func focus() {
    guard let view else { return }
    view.window?.makeFirstResponder(view)
  }

  /// Replaces part of the draft as typing would. False before the view exists.
  @discardableResult func replace(_ range: NSRange, with text: String) -> Bool {
    guard let view, NSMaxRange(range) <= view.string.utf16.count else { return false }
    view.insertText(text, replacementRange: range)
    return true
  }
}

enum ComposerKey { case submit, tab, up, down, escape }

/// ComposerPromptEditorTiptap.tsx: the prompt, two lines tall at rest and 200 px at most.
struct ComposerEditor: NSViewRepresentable {
  @Binding var text: String
  /// The caret in UTF-16 units; -1 while text is selected.
  @Binding var caret: Int
  let handle: ComposerEditorHandle
  let placeholder: String
  /// The rest of a past prompt, offered after the caret.
  let completion: String?
  /// What the picked tokens in the text stand for.
  let chips: [String: ComposerChip]
  /// `$name` is a chip as soon as it is written out.
  let skills: Set<String>
  let editable: Bool
  let focus: (Bool) -> Void
  let key: (ComposerKey) -> Bool
  /// Takes what is on the clipboard or was dropped, if it is more than text.
  let attach: (NSPasteboard) -> Bool
  let dragging: (Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let view = ComposerTextView(usingTextLayoutManager: false)
    view.delegate = context.coordinator
    view.isRichText = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isVerticallyResizable = true
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    view.autoresizingMask = .width
    view.textContainer?.widthTracksTextView = true
    view.textContainer?.lineFragmentPadding = 0
    view.textContainerInset = .zero
    view.setAccessibilityLabel("Message")
    handle.view = view
    let scroll = NSScrollView()
    scroll.documentView = view
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.verticalScrollElasticity = .none
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.editor = self
    guard let view = scroll.documentView as? ComposerTextView else { return }
    handle.view = view
    (view.focus, view.key, view.attach, view.dragging) = (focus, key, attach, dragging)
    view.isEditable = editable
    view.setAccessibilityPlaceholderValue(placeholder)
    if view.string != text, !view.hasMarkedText() {
      view.string = text
      view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
      view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
    }
    let look = ComposerTextView.Look(
      zoom: Zoom.shared.factor, size: FontSettings.shared.promptSize, family: FontSettings.shared.composerFamily,
      theme: ThemeStore.shared.selectedId, dark: context.environment.colorScheme == .dark, chips: chips, skills: skills)
    if view.look != look { view.look = look }
    if (view.placeholder, view.completion) != (placeholder, completion) {
      (view.placeholder, view.completion) = (placeholder, completion)
      view.needsDisplay = true
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
    guard let view = scroll.documentView as? ComposerTextView else { return nil }
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 200
    let line = view.lineHeight
    return CGSize(width: width, height: min(max(view.height(width: width), (line * 2).rounded(.up)), Zoom.px(200)))
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var editor: ComposerEditor?

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? ComposerTextView else { return }
      view.restyle()
      editor?.text = view.string
      reportCaret(view)
      view.enclosingScrollView?.invalidateIntrinsicContentSize()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? ComposerTextView else { return }
      view.typingAttributes = view.base
      reportCaret(view)
    }

    private func reportCaret(_ view: ComposerTextView) {
      let selection = view.selectedRange()
      let caret = selection.length == 0 ? selection.location : -1
      guard let editor, editor.caret != caret else { return }
      editor.caret = caret
    }

    /// A chip is one character to the caret.
    func textView(
      _ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange
    ) -> NSRange {
      guard let view = textView as? ComposerTextView, !view.hasMarkedText() else { return new }
      let forward = new.location > old.location || NSMaxRange(new) > NSMaxRange(old)
      func snap(_ location: Int, forward: Bool) -> Int {
        guard let chip = view.chipRanges.first(where: { $0.range.location < location && location < NSMaxRange($0.range) })
        else { return location }
        return forward ? NSMaxRange(chip.range) : chip.range.location
      }
      guard new.length > 0 else { return NSRange(location: snap(new.location, forward: forward), length: 0) }
      let start = snap(new.location, forward: new.location > old.location)
      let end = snap(NSMaxRange(new), forward: NSMaxRange(new) > NSMaxRange(old) || NSMaxRange(new) == NSMaxRange(old))
      return NSRange(location: start, length: max(0, end - start))
    }
  }
}

final class ComposerTextView: NSTextView {
  struct Look: Equatable {
    let zoom: CGFloat
    let size: CGFloat
    let family: String
    let theme: String
    let dark: Bool
    let chips: [String: ComposerChip]
    let skills: Set<String>
  }

  var look: Look? { didSet { restyle(all: true) } }
  var placeholder = ""
  var completion: String?
  var focus: ((Bool) -> Void)?
  var key: ((ComposerKey) -> Bool)?
  var attach: ((NSPasteboard) -> Bool)?
  var dragging: ((Bool) -> Void)?
  private(set) var base: [NSAttributedString.Key: Any] = [:]
  private(set) var chipRanges: [(range: NSRange, chip: ComposerChip)] = []
  private var measured: (width: CGFloat, text: String, completion: String?, look: Look?, height: CGFloat)?

  /// `leading-relaxed`.
  var lineHeight: CGFloat { FontSettings.shared.promptSize * TextStyle.relaxed * Zoom.shared.factor }

  private func attributes(_ weight: NSFont.Weight = .regular) -> [NSAttributedString.Key: Any] {
    let size = FontSettings.shared.promptSize
    var result = TextStyle(size: size, lineHeight: size * TextStyle.relaxed).attributes(weight)
    let family = FontSettings.shared.composerFamily
    if !family.isEmpty, let font = NSFont(name: family, size: size * Zoom.shared.factor) {
      result[.font] = weight == .regular ? font : NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    }
    result[.foregroundColor] = Theme.ns(.foreground)
    return result
  }

  // MARK: Chips

  /// Colors the chips again. Text without one, the usual case, is left alone.
  func restyle(all: Bool = false) {
    guard let textStorage, let look, !hasMarkedText() else { return }
    if all {
      base = attributes()
      typingAttributes = base
      defaultParagraphStyle = base[.paragraphStyle] as? NSParagraphStyle
      insertionPointColor = Theme.ns(.foreground)
    }
    let next = findChips(look)
    guard all || !next.isEmpty || !chipRanges.isEmpty else { return }
    chipRanges = next
    textStorage.beginEditing()
    textStorage.setAttributes(base, range: NSRange(location: 0, length: textStorage.length))
    let medium = attributes(.medium)
    let em = look.size * look.zoom
    for (range, chip) in next {
      textStorage.setAttributes(medium, range: range)
      textStorage.addAttribute(.foregroundColor, value: chip.color(dark: look.dark), range: range)
      reserve(NSRange(location: range.location, length: 1), width: em * 1.2)
      // The closing mark of `[NAME]` and of a quote.
      if chip.kind == .secret || chip.kind == .quote { reserve(NSRange(location: NSMaxRange(range) - 1, length: 1), width: 0.01) }
    }
    textStorage.endEditing()
    needsDisplay = true
  }

  /// Hides a character and gives it `width`.
  private func reserve(_ range: NSRange, width: CGFloat) {
    guard let textStorage, let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
    let character = (string as NSString).substring(with: range) as NSString
    textStorage.addAttributes(
      [.foregroundColor: NSColor.clear, .kern: width - character.size(withAttributes: [.font: font]).width], range: range)
  }

  private func findChips(_ look: Look) -> [(range: NSRange, chip: ComposerChip)] {
    let text = string
    var result = ComposerReferences.occurrences(of: look.chips.keys, in: text).compactMap { found in
      look.chips[found.token].map { (range: NSRange(found.range, in: text), chip: $0) }
    }
    if !look.skills.isEmpty, text.contains("$") {
      for match in text.matches(of: #/(?:^|\s)(\$[A-Za-z0-9][A-Za-z0-9:_.\-]*)(?=\s)/#) {
        let token = match.output.1
        guard look.skills.contains(String(token.dropFirst())) else { continue }
        result.append((NSRange(token.startIndex..<token.endIndex, in: text), ComposerChip(kind: .skill, detail: String(token))))
      }
    }
    return result
  }

  // MARK: Layout and drawing

  func height(width: CGFloat) -> CGFloat {
    if let measured, measured.width == width, measured.text == string, measured.completion == completion, measured.look == look {
      return measured.height
    }
    let height: CGFloat
    if completion == nil, let layoutManager, let textContainer, textContainer.size.width == width {
      layoutManager.ensureLayout(for: textContainer)
      height = layoutManager.usedRect(for: textContainer).height
    } else {
      // `boundingRect` leaves out the line height, so this lays the text out the way the view will.
      let text = NSTextStorage(attributedString: textStorage ?? NSTextStorage())
      if let completion { text.append(NSAttributedString(string: completion, attributes: base)) }
      if text.length == 0 || text.string.hasSuffix("\n") { text.append(NSAttributedString(string: " ", attributes: base)) }
      let (manager, container) = (NSLayoutManager(), NSTextContainer(size: NSSize(width: max(1, width), height: .greatestFiniteMagnitude)))
      container.lineFragmentPadding = 0
      manager.addTextContainer(container)
      text.addLayoutManager(manager)
      manager.ensureLayout(for: container)
      height = manager.usedRect(for: container).height
    }
    measured = (width, string, completion, look, height)
    return height
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let look, let layoutManager, let textContainer else { return }
    let em = look.size * look.zoom
    for (range, chip) in chipRanges where NSMaxRange(range) <= string.utf16.count {
      let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
      let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
      let line = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
      chip.icon(size: em, dark: look.dark).draw(
        in: NSRect(x: box.minX, y: line.midY - em / 2, width: em, height: em), from: .zero, operation: .sourceOver, fraction: 1,
        respectFlipped: true, hints: nil)
    }
    guard !hasMarkedText() else { return }
    if string.isEmpty {
      drawGhost(placeholder, color: Theme.ns(.placeholder), at: .zero)
    } else if let completion {
      let end = NSRange(location: string.utf16.count, length: 0)
      let caret = layoutManager.boundingRect(
        forGlyphRange: layoutManager.glyphRange(forCharacterRange: end, actualCharacterRange: nil), in: textContainer)
      let last = layoutManager.lineFragmentRect(forGlyphAt: max(0, layoutManager.numberOfGlyphs - 1), effectiveRange: nil)
      let used = layoutManager.lineFragmentUsedRect(forGlyphAt: max(0, layoutManager.numberOfGlyphs - 1), effectiveRange: nil)
      let x = caret.minX > 0 ? caret.minX : used.maxX
      drawGhost(completion, color: Theme.ns(.mutedForeground).opacity(0.6), at: NSPoint(x: x, y: last.minY))
    }
  }

  private func drawGhost(_ text: String, color: NSColor, at point: NSPoint) {
    var look = base
    look[.foregroundColor] = color
    if point.x > 0, let paragraph = (base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
      paragraph.firstLineHeadIndent = point.x
      look[.paragraphStyle] = paragraph
    }
    (text as NSString).draw(
      with: NSRect(x: 0, y: point.y, width: bounds.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
      attributes: look)
  }

  // MARK: Input

  /// The click that brings the window back also goes into the prompt.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result { focus?(true) }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result { focus?(false) }
    return result
  }

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
    guard !hasMarkedText() else { return super.keyDown(with: event) }
    let returns = event.keyCode == 36 || event.keyCode == 76
    if returns, modifiers == .shift || modifiers == .option { return insertText("\n", replacementRange: selectedRange()) }
    let key: ComposerKey? =
      switch event.keyCode {
      case 36, 76: .submit
      case 48: .tab
      case 125: .down
      case 126: .up
      case 53: .escape
      default: nil
      }
    guard let key, modifiers.isEmpty, self.key?(key) == true else { return super.keyDown(with: event) }
  }

  // Tab moves between controls, as in a browser.
  override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
  override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

  override func deleteBackward(_ sender: Any?) {
    let selection = selectedRange()
    if selection.length == 0, let chip = chipRanges.first(where: { NSMaxRange($0.range) == selection.location }) {
      insertText("", replacementRange: chip.range)
    } else {
      super.deleteBackward(sender)
    }
  }

  override func deleteForward(_ sender: Any?) {
    let selection = selectedRange()
    if selection.length == 0, let chip = chipRanges.first(where: { $0.range.location == selection.location }) {
      insertText("", replacementRange: chip.range)
    } else {
      super.deleteForward(sender)
    }
  }

  override func paste(_ sender: Any?) {
    if attach?(.general) != true { pasteAsPlainText(sender) }
  }

  // MARK: Drops

  private func bringsFiles(_ info: NSDraggingInfo) -> Bool {
    info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }

  override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard bringsFiles(sender) else { return super.draggingEntered(sender) }
    dragging?(true)
    return .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    bringsFiles(sender) ? .copy : super.draggingUpdated(sender)
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    dragging?(false)
    super.draggingExited(sender)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard bringsFiles(sender) else { return super.performDragOperation(sender) }
    dragging?(false)
    return attach?(sender.draggingPasteboard) == true
  }
}
