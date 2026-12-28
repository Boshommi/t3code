import AppKit
import SwiftUI
import Synchronization

/// A Lucide icon, named as the web imports it: `ChevronDownIcon` is `.chevronDown`.
/// `harness/gen-icons.ts` writes the names and outlines.
struct Lucide: Hashable, Sendable {
  let name: String

  init(_ name: String) { self.name = name }

  /// Any of Lucide's icons by its own name (`folder-code`), as saved for projects and groups.
  init?(named name: String) {
    let name = Self.aliases[name] ?? name
    guard Self.outlines[name] != nil else { return nil }
    self.name = name
  }

  struct Outline: @unchecked Sendable {
    let stroke: CGPath
    /// The parts that Lucide fills as well, such as the dot in `tag`.
    let fill: CGPath?
  }

  private static let outlines = index(LucideData.outlines)
  static let allNames = outlines.keys.sorted()
  private static let aliases = index(LucideData.aliases).mapValues(String.init)
  private static let parsed = Mutex<[String: Outline]>([:])

  var outline: Outline {
    Self.parsed.withLock { parsed in
      if let outline = parsed[name] { return outline }
      let parts = Self.outlines[name]?.split(separator: "|") ?? []
      let outline = Outline(
        stroke: parts.first.map(Self.path) ?? CGMutablePath(), fill: parts.count > 1 ? Self.path(parts[1]) : nil)
      parsed[name] = outline
      return outline
    }
  }

  private static func index(_ table: String) -> [String: Substring] {
    Dictionary(
      uniqueKeysWithValues: table.split(separator: "\n").map { line in
        let bar = line.firstIndex(of: "|")!
        return (String(line[..<bar]), line[line.index(after: bar)...])
      })
  }

  /// Absolute M, L, C and Z commands in hundredths of the 24-unit grid.
  private static func path(_ data: Substring) -> CGPath {
    let path = CGMutablePath()
    var numbers: [CGFloat] = []
    var command: UInt8 = 0
    var value: CGFloat = 0
    var negative = false
    func endNumber() {
      numbers.append((negative ? -value : value) / 100)
      (value, negative) = (0, false)
    }
    func endCommand() {
      if command != 0 { endNumber() }
      let point = { (index: Int) in CGPoint(x: numbers[index], y: numbers[index + 1]) }
      switch command {
      case UInt8(ascii: "M"): path.move(to: point(0))
      case UInt8(ascii: "L"): path.addLine(to: point(0))
      case UInt8(ascii: "C"): path.addCurve(to: point(4), control1: point(0), control2: point(2))
      default: break
      }
      numbers.removeAll(keepingCapacity: true)
      command = 0
    }
    for byte in data.utf8 {
      switch byte {
      case UInt8(ascii: "Z"):
        endCommand()
        path.closeSubpath()
      case UInt8(ascii: "A")...UInt8(ascii: "Y"):
        endCommand()
        command = byte
      case UInt8(ascii: "-"): negative = true
      case UInt8(ascii: " "): endNumber()
      default: value = value * 10 + CGFloat(byte - UInt8(ascii: "0"))
      }
    }
    endCommand()
    return path
  }
}

/// A Lucide icon in the current foreground style: `Icon(.search, size: 16)`.
struct Icon: View {
  let glyph: Lucide
  let size: CGFloat
  /// Units of the 24-unit grid, as SVG's `stroke-width`, so a 16 px icon has a 1.17 px line.
  let strokeWidth: CGFloat
  /// The web's `fill-current`.
  let filled: Bool

  init(_ glyph: Lucide, size: CGFloat = 16, strokeWidth: CGFloat = 1.75, filled: Bool = false) {
    self.glyph = glyph
    self.size = size
    self.strokeWidth = strokeWidth
    self.filled = filled
  }

  var body: some View {
    let side = Zoom.px(size)
    LucideShape(glyph: glyph, strokeWidth: strokeWidth, filled: filled).frame(width: side, height: side)
  }
}

struct LucideShape: Shape {
  let glyph: Lucide
  var strokeWidth: CGFloat = 1.75
  var filled = false

  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 24
    let transform = CGAffineTransform(
      a: scale, b: 0, c: 0, d: scale, tx: rect.midX - 12 * scale, ty: rect.midY - 12 * scale)
    return Path(Self.ink(glyph, strokeWidth: strokeWidth, filled: filled)).applying(transform)
  }

  private struct Key: Hashable {
    let glyph: Lucide
    let strokeWidth: CGFloat
    let filled: Bool
  }

  /// A finished `CGPath` never changes, but the type is not marked `Sendable`.
  private struct Ink: @unchecked Sendable { let path: CGPath }

  private static let inks = Mutex<[Key: Ink]>([:])

  /// The stroke as one filled shape, so overlapping lines do not darken in a translucent color.
  static func ink(_ glyph: Lucide, strokeWidth: CGFloat, filled: Bool) -> CGPath {
    let key = Key(glyph: glyph, strokeWidth: strokeWidth, filled: filled)
    if let ink = inks.withLock({ $0[key] }) { return ink.path }
    let outline = glyph.outline
    var ink = outline.stroke.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    if let fill = filled ? outline.stroke : outline.fill { ink = ink.union(fill) }
    let result = Ink(path: ink)
    inks.withLock { $0[key] = result }
    return result.path
  }
}

extension Icon {
  private struct ImageKey: Hashable {
    let glyph: Lucide
    let size: CGFloat
    let strokeWidth: CGFloat
    let filled: Bool
    let color: NSColor?
  }

  @MainActor private static var images: [ImageKey: NSImage] = [:]

  /// For AppKit, TextKit and menus, where a view does not work. `size` is in points, already zoomed.
  /// Without a color it is a template, which menus and image views tint.
  @MainActor static func image(
    _ glyph: Lucide, size: CGFloat, color: NSColor? = nil, strokeWidth: CGFloat = 1.75, filled: Bool = false
  ) -> NSImage {
    let key = ImageKey(glyph: glyph, size: size, strokeWidth: strokeWidth, filled: filled, color: color)
    if let image = images[key] { return image }
    let ink = LucideShape.ink(glyph, strokeWidth: strokeWidth, filled: filled)
    let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.scaleBy(x: rect.width / 24, y: rect.height / 24)
      context.addPath(ink)
      context.setFillColor((color ?? .black).cgColor)
      context.fillPath()
      return true
    }
    image.isTemplate = color == nil
    // Colors made per call never match again, so the cache must not keep growing.
    if images.count > 1000 { images.removeAll() }
    images[key] = image
    return image
  }
}

extension Image {
  /// For menu items, which show images but no views. Elsewhere use `Icon`.
  @MainActor init(lucide glyph: Lucide, size: CGFloat = 14, filled: Bool = false) {
    self.init(nsImage: Icon.image(glyph, size: Zoom.px(size), filled: filled))
  }
}

extension Label where Title == Text, Icon == Image {
  /// `Label("New thread", icon: .squarePen)`, in views and in menus. `nil` leaves a menu's icon column empty.
  @MainActor init(_ title: some StringProtocol, icon: Lucide?, size: CGFloat = 14) {
    self.init { Text(title) } icon: { icon.map { Image(lucide: $0, size: size) } ?? Image(nsImage: NSImage()) }
  }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
  @MainActor init(_ title: some StringProtocol, icon: Lucide, role: ButtonRole? = nil, action: @escaping () -> Void) {
    self.init(role: role, action: action) { SwiftUI.Label(title, icon: icon) }
  }
}

extension Toggle where Label == SwiftUI.Label<Text, Image> {
  @MainActor init(_ title: some StringProtocol, icon: Lucide, isOn: Binding<Bool>) {
    self.init(isOn: isOn) { SwiftUI.Label(title, icon: icon) }
  }
}

extension ContentUnavailableView where Label == SwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
  @MainActor init(_ title: some StringProtocol, icon: Lucide, description: Text? = nil) {
    self.init { SwiftUI.Label(title, icon: icon, size: 40) } description: { description }
  }
}
