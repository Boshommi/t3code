import AppKit
import SwiftUI

/// ClientSettings' font choices (web Settings → Appearance), kept on this Mac.
@Observable
final class FontSettings: @unchecked Sendable {
  static let shared = FontSettings()

  /// Pixels. The interface size sets the web's rem, so it scales text and metrics alike.
  var interfaceSize: CGFloat { didSet { save(interfaceSize, "fontSizeInterface") } }
  var promptSize: CGFloat { didSet { save(promptSize, "fontSizePrompt") } }
  var codeSize: CGFloat { didSet { save(codeSize, "fontSizeCode") } }
  var terminalSize: CGFloat { didSet { save(terminalSize, "fontSizeTerminal") } }
  /// Family names; empty for the system's fonts, and for the composer the interface's.
  var interfaceFamily: String { didSet { save(interfaceFamily, "fontFamilySans") } }
  var composerFamily: String { didSet { save(composerFamily, "fontFamilyComposer") } }
  var codeFamily: String { didSet { save(codeFamily, "fontFamilyCode") } }
  var terminalFamily: String { didSet { save(terminalFamily, "fontFamilyTerminal") } }

  private init() {
    let defaults = UserDefaults.standard
    let size = { (key: String, standard: CGFloat) in (defaults.object(forKey: key) as? Double).map { CGFloat($0) } ?? standard }
    let family = { (key: String) in defaults.string(forKey: key) ?? "" }
    interfaceSize = size("fontSizeInterface", 16)
    promptSize = size("fontSizePrompt", 14)
    codeSize = size("fontSizeCode", 13)
    terminalSize = size("fontSizeTerminal", 12)
    interfaceFamily = family("fontFamilySans")
    composerFamily = family("fontFamilyComposer")
    codeFamily = family("fontFamilyCode")
    terminalFamily = family("fontFamilyTerminal")
  }

  private func save(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

  /// The web's stack: SF Mono where it is installed, else Menlo. The system's own monospaced font
  /// has the look of SF Mono but isn't available to a browser.
  private static let monoFamily =
    NSFontManager.shared.availableMembers(ofFontFamily: "SF Mono")?.isEmpty == false ? "SF Mono" : "Menlo"

  /// Empty for the system's interface font.
  func family(mono: Bool) -> String {
    mono ? (codeFamily.isEmpty ? Self.monoFamily : codeFamily) : interfaceFamily
  }

  /// `size` is in points on screen, zoom included.
  func nsFont(_ size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
    let family = family(mono: mono)
    if !family.isEmpty, let font = Self.font(family, size: size, weight: weight) { return font }
    return .systemFont(ofSize: size, weight: weight)
  }

  private static func font(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont? {
    guard NSFont(name: family, size: size) != nil || NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    else { return nil }
    return NSFont(
      descriptor: NSFontDescriptor(fontAttributes: [
        .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
      ]), size: size)
  }
}

/// A Tailwind text size: `text-sm` is 14 px on a 20 px line. Unzoomed CSS pixels.
struct TextStyle: Hashable, Sendable {
  let size: CGFloat
  let lineHeight: CGFloat

  static let xs5 = TextStyle(size: 7, lineHeight: 7)
  static let xs4 = TextStyle(size: 8, lineHeight: 8)
  static let xs3 = TextStyle(size: 10, lineHeight: 14)
  static let xs2 = TextStyle(size: 11, lineHeight: 16)
  static let xs = TextStyle(size: 12, lineHeight: 16)
  static let sm = TextStyle(size: 14, lineHeight: 20)
  static let base = TextStyle(size: 16, lineHeight: 24)
  static let lg = TextStyle(size: 18, lineHeight: 28)
  static let xl = TextStyle(size: 20, lineHeight: 28)
  static let xl2 = TextStyle(size: 24, lineHeight: 32)
  static let xl3 = TextStyle(size: 30, lineHeight: 36)
  static let xl4 = TextStyle(size: 36, lineHeight: 40)

  /// The same size on another line: `leading-none`, `leading-5`, `leading-relaxed`.
  func leading(_ height: CGFloat) -> TextStyle { TextStyle(size: size, lineHeight: height) }
  static let tight: CGFloat = 1.25, snug: CGFloat = 1.375, normal: CGFloat = 1.5, relaxed: CGFloat = 1.625
  func leading(times factor: CGFloat) -> TextStyle { leading(size * factor) }

  func font(_ weight: Font.Weight = .regular, mono: Bool = false) -> Font {
    .scaled(size, weight: weight, design: mono ? .monospaced : .default)
  }

  func nsFont(_ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
    FontSettings.shared.nsFont(size * Zoom.shared.factor, weight: weight, mono: mono)
  }

  /// For attributed strings in AppKit text views: same line height and baselines as `textStyle`.
  func attributes(_ weight: NSFont.Weight = .regular, mono: Bool = false) -> [NSAttributedString.Key: Any] {
    let font = nsFont(weight, mono: mono)
    let line = lineHeight * Zoom.shared.factor
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = line
    paragraph.maximumLineHeight = line
    // TextKit puts the spare height above the glyphs; CSS splits it.
    let baseline = cssBaseline(font, lineHeight: line)
    return [.font: font, .paragraphStyle: paragraph, .baselineOffset: line - baseline + font.descender]
  }
}

/// Where the baseline sits in a CSS line box: Blink rounds ascent and descent to whole pixels and
/// gives the odd pixel of what is left to the bottom.
private func cssBaseline(_ font: NSFont, lineHeight: CGFloat) -> CGFloat {
  let ascent = font.ascender.rounded()
  return ascent + ((lineHeight - ascent + font.descender.rounded()) / 2).rounded(.down)
}

/// The height SwiftUI gives a line of a font, which no AppKit metric predicts at every size.
@MainActor private enum NaturalLine {
  private struct Key: Hashable {
    let family: String
    let size: CGFloat
    let mono: Bool
  }
  private static var heights: [Key: CGFloat] = [:]

  static func height(_ size: CGFloat, mono: Bool) -> CGFloat {
    let settings = FontSettings.shared
    let size = size * Zoom.shared.factor
    let key = Key(family: settings.family(mono: mono), size: size, mono: mono)
    if let known = heights[key] { return known }
    let font = Font.scaled(size / Zoom.shared.factor, design: mono ? .monospaced : .default)
    let height = NSHostingView(rootView: Text("Ag").font(font)).fittingSize.height
    heights[key] = height
    return height
  }
}

/// A text size with the web's line height, also when it wraps.
private struct TextStyleModifier: ViewModifier {
  let style: TextStyle
  let weight: Font.Weight
  let mono: Bool

  func body(content: Content) -> some View {
    let font = style.nsFont(mono: mono)
    let line = style.lineHeight * Zoom.shared.factor
    let spacing = line - NaturalLine.height(style.size, mono: mono)
    let top = cssBaseline(font, lineHeight: line) - font.ascender.rounded()
    content
      .font(style.font(weight, mono: mono))
      .lineSpacing(spacing)
      .padding(.top, top).padding(.bottom, spacing - top)
  }
}

extension View {
  /// `text-sm font-medium` is `.textStyle(.sm, .medium)`; `text-xs/5` is `.textStyle(.xs.leading(20))`.
  func textStyle(_ style: TextStyle, _ weight: Font.Weight = .regular, mono: Bool = false) -> some View {
    modifier(TextStyleModifier(style: style, weight: weight, mono: mono))
  }
}

extension Theme {
  /// Tailwind's text sizes as plain fonts, where the line height comes from the row.
  enum Text {
    static var xs3: Font { TextStyle.xs3.font() }
    static var xs2: Font { TextStyle.xs2.font() }
    static var xs: Font { TextStyle.xs.font() }
    static var sm: Font { TextStyle.sm.font() }
    static var base: Font { TextStyle.base.font() }
    static var lg: Font { TextStyle.lg.font() }
    static var xl: Font { TextStyle.xl.font() }
    static var mono: Font { TextStyle.xs.font(mono: true) }
  }
}
