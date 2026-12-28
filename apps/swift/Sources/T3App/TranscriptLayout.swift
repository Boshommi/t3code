import AppKit
import SwiftUI
import T3Core

extension NSAttributedString.Key {
  /// How far a line's baseline sits below its top. The layout manager's delegate applies it, so a
  /// line of mixed fonts keeps the place CSS gives it.
  static let transcriptBaseline = NSAttributedString.Key("t3.baseline")
  /// The box behind inline code (`InlineBox`).
  static let transcriptBox = NSAttributedString.Key("t3.box")
  /// A list marker drawn as a shape (`ListMarker`); its character only holds the place.
  static let transcriptMarker = NSAttributedString.Key("t3.marker")
  /// The color a link's text takes under the pointer.
  static let transcriptHoverInk = NSAttributedString.Key("t3.hoverInk")
  /// A link that gets a dotted underline under the pointer.
  static let transcriptUnderline = NSAttributedString.Key("t3.underline")
  /// The color of clear text that shows while the pointer is on its segment.
  static let transcriptReveal = NSAttributedString.Key("t3.reveal")
  /// Left out of copied text.
  static let transcriptSkip = NSAttributedString.Key("t3.skip")
  /// Space between blocks: one blank line in copied text.
  static let transcriptGap = NSAttributedString.Key("t3.gap")
}

/// `.chat-markdown :not(pre) > code`: a rounded fill around the glyphs. `box-decoration-break: clone`
/// repeats its padding on every line it wraps to.
final class InlineBox: NSObject {
  let fill: NSColor
  let padding: CGFloat
  let above: CGFloat
  let below: CGFloat
  let radius: CGFloat

  init(fill: NSColor, font: NSFont, zoom: CGFloat) {
    self.fill = fill
    padding = font.pointSize * 0.35 + zoom
    above = font.ascender.rounded() + font.pointSize * 0.1 + zoom
    below = -font.descender.rounded() + font.pointSize * 0.1 + zoom
    radius = 4 * zoom
  }
}

final class ListMarker: NSObject {
  enum Shape { case disc, circle, square }
  let shape: Shape
  let color: NSColor
  let zoom: CGFloat

  init(_ shape: Shape, color: NSColor, zoom: CGFloat) {
    (self.shape, self.color, self.zoom) = (shape, color, zoom)
  }
}

/// Draws the boxes behind inline code and the list markers.
final class TranscriptLayoutManager: NSLayoutManager {
  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    guard let storage = textStorage, storage.length > 0 else { return }
    let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
    storage.enumerateAttribute(.transcriptBox, in: characters) { value, range, _ in
      guard let box = value as? InlineBox else { return }
      // Whole box, so one cut by the redrawn area still has its corners.
      var whole = NSRange()
      _ = storage.attribute(.transcriptBox, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
      box.fill.setFill()
      for rect in rects(of: whole, box: box) {
        NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: box.radius, yRadius: box.radius).fill()
      }
    }
    storage.enumerateAttribute(.transcriptMarker, in: characters) { value, range, _ in
      guard let marker = value as? ListMarker else { return }
      draw(marker, at: range.location, origin: origin)
    }
  }

  private func rects(of characters: NSRange, box: InlineBox) -> [NSRect] {
    let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    var rects: [NSRect] = []
    enumerateLineFragments(forGlyphRange: glyphs) { line, _, container, lineGlyphs, _ in
      let shown = NSIntersectionRange(lineGlyphs, glyphs)
      guard shown.length > 0 else { return }
      let start = self.location(forGlyphAt: shown.location)
      let bounds = self.boundingRect(forGlyphRange: shown, in: container)
      // The last glyph's kerning is the right padding; a line that wraps inside the box has none.
      let ends = NSMaxRange(shown) == NSMaxRange(glyphs)
      let left = line.minX + start.x - box.padding
      let right = bounds.maxX + (ends ? 0 : box.padding)
      let baseline = line.minY + start.y
      rects.append(NSRect(x: left, y: baseline - box.above, width: right - left, height: box.above + box.below))
    }
    return rects
  }

  /// Blink paints a disc, circle or square of a size taken from the font's ascent.
  private func draw(_ marker: ListMarker, at character: Int, origin: NSPoint) {
    let glyph = glyphIndexForCharacter(at: character)
    let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    let start = location(forGlyphAt: glyph)
    let zoom = marker.zoom
    let size = 5 * zoom
    let rect = NSRect(x: origin.x + line.minX + start.x, y: origin.y + line.minY + start.y - 7 * zoom, width: size, height: size)
    marker.color.set()
    switch marker.shape {
    case .disc: NSBezierPath(ovalIn: rect).fill()
    case .square: rect.fill()
    case .circle:
      let path = NSBezierPath(ovalIn: rect.insetBy(dx: zoom / 2, dy: zoom / 2))
      path.lineWidth = zoom
      path.stroke()
    }
  }

  /// The text ends in a newline; the empty line after it would add its height to the document.
  override func setExtraLineFragmentRect(_ rect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
    super.setExtraLineFragmentRect(
      NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 0), usedRect: NSRect(x: usedRect.minX, y: usedRect.minY, width: 0, height: 0),
      textContainer: container)
  }

  /// Sets a line's baseline and makes room for the padding of a box that starts it.
  func place(
    _ line: UnsafeMutablePointer<NSRect>, _ used: UnsafeMutablePointer<NSRect>, baseline: UnsafeMutablePointer<CGFloat>, glyphs: NSRange
  ) -> Bool {
    guard let storage = textStorage else { return false }
    let character = characterIndexForGlyph(at: glyphs.location)
    guard character < storage.length, let offset = storage.attribute(.transcriptBaseline, at: character, effectiveRange: nil) as? CGFloat
    else { return false }
    // Browsers put every baseline on a pixel.
    baseline.pointee = ((line.pointee.minY + offset) * 2).rounded() / 2 - line.pointee.minY
    if let box = storage.attribute(.transcriptBox, at: character, effectiveRange: nil) as? InlineBox {
      line.pointee.origin.x += box.padding
      // Else a table's next column starts that much later.
      line.pointee.size.width -= box.padding
      used.pointee.origin.x += box.padding
    }
    return true
  }
}

/// An image centered in a square of its own.
class TranscriptIconCell: NSTextAttachmentCell {
  let box: CGFloat
  let below: CGFloat
  let opacity: CGFloat
  /// Space beside the box.
  nonisolated(unsafe) var leading: CGFloat = 0
  nonisolated(unsafe) var trailing: CGFloat = 0
  /// Shows only while the pointer is on its segment.
  var reveals = false
  var revealed = false

  init(image: NSImage, box: CGFloat, below: CGFloat, opacity: CGFloat = 1) {
    (self.box, self.below, self.opacity) = (box, below, opacity)
    super.init(imageCell: image)
  }

  @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

  override func cellSize() -> NSSize { NSSize(width: leading + box + trailing, height: box) }
  override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: below) }
  override func wantsToTrackMouse() -> Bool { false }

  override func draw(withFrame frame: NSRect, in controlView: NSView?) {
    if let image { draw(image, in: frame) }
  }

  override func draw(withFrame frame: NSRect, in controlView: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
    guard !reveals || revealed else { return }
    draw(withFrame: NSRect(x: frame.minX + leading, y: frame.minY, width: box, height: box), in: controlView)
  }

  func draw(_ image: NSImage, in frame: NSRect) {
    let rect = NSRect(
      x: frame.midX - image.size.width / 2, y: frame.midY - image.size.height / 2, width: image.size.width, height: image.size.height)
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
  }
}

/// `Button variant="ghost-muted" size="icon-xs"`, drawn as part of the text. The document tells it
/// when the pointer is over it.
final class TranscriptButtonCell: TranscriptIconCell {
  enum Look { case idle, hovered, confirmed }
  var look = Look.idle
  private let hoverImage: NSImage
  private let confirmation: NSImage?
  private let radius: CGFloat
  private let pressed: Bool

  init(image: NSImage, hoverImage: NSImage, confirmation: NSImage?, box: CGFloat, below: CGFloat, radius: CGFloat, pressed: Bool) {
    (self.hoverImage, self.confirmation, self.radius, self.pressed) = (hoverImage, confirmation, radius, pressed)
    super.init(image: image, box: box, below: below)
  }

  var confirms: Bool { confirmation != nil }

  override func draw(withFrame frame: NSRect, in controlView: NSView?) {
    if pressed || look != .idle {
      (pressed ? Theme.ns(.secondary) : Theme.ns(.accent)).setFill()
      NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    }
    if look == .confirmed, let confirmation { return draw(confirmation, in: frame) }
    if let image { draw(look == .hovered ? hoverImage : image, in: frame) }
  }
}

/// A text block that draws its own background.
final class DecoratedBlock: NSTextBlock {
  enum Decoration {
    case none
    case box(fill: NSColor?, stroke: NSColor?, radius: CGFloat)
    /// A prompt's bubble, whose right corners tighten where they touch its neighbors.
    case bubble(NSColor, radius: CGFloat, topRight: CGFloat, bottomRight: CGFloat)
    /// A code block: `box` under a header strip.
    case code(fill: NSColor, stroke: NSColor?, radius: CGFloat, header: NSColor, height: CGFloat)
    case leftBar(NSColor, width: CGFloat)
    case bottomLine(NSColor)
    case midLine(NSColor)
  }

  let decoration: Decoration

  init(_ decoration: Decoration) {
    self.decoration = decoration
    super.init()
    // Without a width, TextKit 1 drops a block that spans several paragraphs.
    setValue(100, type: .percentageValueType, for: .width)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override func drawBackground(
    withFrame frameRect: NSRect, in controlView: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager
  ) {
    let frame = NSRect(
      x: frameRect.minX + width(for: .margin, edge: .minX), y: frameRect.minY + width(for: .margin, edge: .minY),
      width: frameRect.width - width(for: .margin, edge: .minX) - width(for: .margin, edge: .maxX),
      height: frameRect.height - width(for: .margin, edge: .minY) - width(for: .margin, edge: .maxY))
    switch decoration {
    case .none: break
    case .box(let fill, let stroke, let radius): draw(frame, fill: fill, stroke: stroke, radius: radius)
    case .bubble(let fill, let radius, let top, let bottom):
      fill.setFill()
      let shape = UnevenRoundedRectangle(
        topLeadingRadius: radius, bottomLeadingRadius: radius, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .circular)
      NSBezierPath(cgPath: shape.path(in: frame).cgPath).fill()
    case .code(let fill, let stroke, let radius, let header, let height):
      draw(frame, fill: fill, stroke: nil, radius: radius)
      NSGraphicsContext.saveGraphicsState()
      let inner = frame.insetBy(dx: 1, dy: 1)
      NSBezierPath(roundedRect: inner, xRadius: radius - 1, yRadius: radius - 1).addClip()
      header.setFill()
      NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: height).fill()
      NSGraphicsContext.restoreGraphicsState()
      draw(frame, fill: nil, stroke: stroke, radius: radius)
    case .leftBar(let color, let width):
      color.setFill()
      NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height).fill(using: .sourceOver)
    case .bottomLine(let color):
      color.setFill()
      NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill(using: .sourceOver)
    case .midLine(let color):
      color.setFill()
      NSRect(x: frame.minX, y: frame.midY.rounded(), width: frame.width, height: 1).fill(using: .sourceOver)
    }
  }

  private func draw(_ frame: NSRect, fill: NSColor?, stroke: NSColor?, radius: CGFloat) {
    if let fill {
      fill.setFill()
      NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    }
    if let stroke {
      stroke.setStroke()
      let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
      path.lineWidth = 1
      path.stroke()
    }
  }
}
