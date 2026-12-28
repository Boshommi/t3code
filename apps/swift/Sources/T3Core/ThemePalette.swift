import Foundation

/// A theme as its file states it: CSS colors by role, for one or both appearances. Built-ins come
/// from harness/gen-themes.ts; imported ones from a theme file of the web or desktop app.
public struct ThemePalette: Codable, Identifiable, Hashable, Sendable {
  public let id: String
  public let label: String
  /// The appearance the theme was made for; the other may be missing.
  public let appearance: String
  public let light: [String: String]?
  public let dark: [String: String]?
  /// Code colors by Highlights token type, per appearance.
  public let syntax: [String: [String: String]]?
  /// The extension it came from, whose themes share a card.
  public var collection: Collection?
  /// Made from two colors in the editor.
  public var managed: Bool?

  public struct Collection: Codable, Hashable, Sendable {
    public let id, label: String

    public init(id: String, label: String) { (self.id, self.label) = (id, label) }
  }

  public init(
    id: String, label: String, appearance: String, light: [String: String]?, dark: [String: String]?,
    syntax: [String: [String: String]]? = nil, collection: Collection? = nil, managed: Bool? = nil
  ) {
    self.id = id
    self.label = label
    self.appearance = appearance
    self.light = light
    self.dark = dark
    self.syntax = syntax
    self.collection = collection
    self.managed = managed
  }

  /// The stock look, which index.css paints without a theme.
  public static let standard = ThemePalette(id: "default", label: "T3 Code", appearance: "light", light: nil, dark: nil)

  public var isStandard: Bool { id == Self.standard.id }

  /// Set when the file had only one appearance: picking it switches to that one.
  public var onlyAppearance: String? {
    isStandard || (light != nil && dark != nil) ? nil : appearance
  }

  /// `nil` for the stock look, whose colors are not theme roles.
  public func colors(dark isDark: Bool) -> ThemeColors? {
    guard let colors = (isDark ? dark : light) ?? (isDark ? light : dark) else { return nil }
    return colors.compactMapValues(CSSColor.init(css:))
  }

  /// The page's resolved colors in one appearance.
  public func variables(dark: Bool) -> ThemeVariables {
    ThemeVariables(colors: colors(dark: dark), themeId: id, dark: dark)
  }
}

// MARK: - Seeded themes (themeColors.ts `createVividThemeColors`)

extension ThemePalette {
  private typealias OKLCH = (l: Double, c: Double, h: Double)

  /// A whole palette from a canvas and an accent color.
  static func vivid(dark appearanceIsDark: Bool, canvas: CSSColor, accent: CSSColor) -> [String: String] {
    let canvasRGB = CSSColor.gamutMapped(canvas.oklch)
    let accentRGB = CSSColor.gamutMapped(accent.oklch)
    let canvas = canvasRGB.oklch
    let accent = accentRGB.oklch
    let dark = canvasRGB.luminance < 0.179
    let hue = accent.c < 0.02 ? canvas.h : accent.h
    let tint = min(0.045, max(0.008, accent.c * 0.22))
    let step: Double = dark ? 1 : -1
    let surface = { (delta: Double, chroma: Double) -> OKLCH in
      (min(0.98, max(0.05, canvas.l + step * delta)), chroma, hue)
    }
    let rgb = { (color: OKLCH) in CSSColor.gamutMapped(color) }
    let css = { (color: OKLCH) -> String in
      let mapped = CSSColor.inGamut(color.l, color.c, color.h)
      return "oklch(\(mapped.l) \(mapped.c) \(mapped.h))"
    }
    let hex = { (color: CSSColor) in String(format: "#%06x", color.hex) }

    let textBase: OKLCH = (dark ? 0.95 : 0.2, min(0.035, accent.c * 0.25), hue)
    let text = rgb(CSSColor.solveLightness(textBase, against: [canvasRGB], minimum: 7, lighter: dark))
    let textMuted = mutedText(on: canvasRGB, text)
    let foreground = { (surface: OKLCH) in
      css(CSSColor.solveLightness(textBase, against: [rgb(surface)], minimum: 4.6, lighter: dark))
    }
    let action: OKLCH = (
      min(0.85, max(0.35, accent.l + (dark ? 0.06 : -0.02))), max(accent.c * 0.9, 0.06),
      (hue + 50).truncatingRemainder(dividingBy: 360)
    )
    let sidebar = surface(0.045, tint * 1.4)
    let raised = surface(0.05, tint)
    let secondary = surface(dark ? 0.1 : 0.06, min(0.09, accent.c * 0.5))
    let muted = surface(dark ? 0.06 : 0.04, min(0.06, accent.c * 0.35))
    let accentSurface = surface(dark ? 0.13 : 0.08, min(0.11, accent.c * 0.55))
    let message = surface(dark ? 0.16 : 0.1, min(0.13, accent.c * 0.6))
    let update = surface(dark ? 0.14 : 0.09, min(0.12, accent.c * 0.55))
    let match = rgb(surface(0.22, min(0.12, accent.c)))
    let activeMatch = rgb(surface(0.4, min(0.18, accent.c)))

    var colors = statusColors(on: canvasRGB)
    for role in ["canvas", "chrome", "toolbar", "terminalBackground"] { colors[role] = hex(canvasRGB) }
    for role in ["toolbarForeground", "toolbarControlForeground", "text", "codeForeground", "terminalForeground"] {
      colors[role] = hex(text)
    }
    for role in ["textMuted", "secondaryLabel", "iconMuted"] { colors[role] = hex(textMuted) }
    for role in ["focus", "accent", "update", "terminalCursor"] { colors[role] = hex(accentRGB) }
    colors["toolbarBorder"] = css(surface(dark ? 0.14 : 0.1, min(0.08, accent.c * 0.4)))
    colors["toolbarControl"] = css(surface(dark ? 0.09 : 0.05, tint * 1.3))
    colors["toolbarControlHover"] = css(surface(dark ? 0.14 : 0.09, tint * 1.6))
    colors["surface"] = css(surface(0.015, tint))
    colors["surfaceRaised"] = css(raised)
    colors["surfaceOverlay"] = css(surface(0.075, tint))
    colors["border"] = css(surface(dark ? 0.16 : 0.12, min(0.07, accent.c * 0.35)))
    colors["input"] = css(surface(dark ? 0.21 : 0.16, min(0.08, accent.c * 0.4)))
    colors["accentForeground"] = hex(readableForeground(on: accentRGB))
    colors["secondary"] = css(secondary)
    colors["secondaryForeground"] = foreground(secondary)
    colors["muted"] = css(muted)
    colors["mutedForeground"] = hex(readableText(on: rgb(muted), text, minimum: 4.6))
    colors["placeholder"] = hex(readableText(on: rgb(raised), text, minimum: 4.6))
    colors["updateForeground"] = foreground(update)
    colors["updateSurface"] = css(update)
    colors["accentSurface"] = css(accentSurface)
    colors["accentSurfaceForeground"] = foreground(accentSurface)
    colors["messageSurface"] = css(message)
    colors["messageForeground"] = foreground(message)
    colors["messageAction"] = hex(rgb(action))
    colors["messageActionForeground"] = hex(readableForeground(on: rgb(action)))
    colors["messageActionHover"] = css((action.l + (dark ? 0.06 : -0.06), action.c, action.h))
    colors["codeBackground"] = css(surface(0.035, tint * 0.8))
    colors["searchMatchBackground"] = hex(match)
    colors["searchMatchForeground"] = hex(readableForeground(on: match))
    colors["searchMatchActiveBackground"] = hex(activeMatch)
    colors["searchMatchActiveForeground"] = hex(readableForeground(on: activeMatch))
    colors["sidebar"] = css(sidebar)
    colors["sidebarForeground"] = foreground(sidebar)
    colors["sidebarMutedForeground"] = hex(mutedText(on: rgb(sidebar), text))
    colors["sidebarControlSurface"] = css(surface(dark ? 0.1 : 0.07, tint * 1.5))
    colors["sidebarRowHover"] = css(surface(dark ? 0.08 : 0.06, min(0.08, accent.c * 0.45)))
    colors["sidebarRowActive"] = css(surface(dark ? 0.12 : 0.09, min(0.1, accent.c * 0.55)))
    colors["sidebarRowSelected"] = css(surface(dark ? 0.14 : 0.1, min(0.11, accent.c * 0.6)))
    colors["sidebarBorder"] = css(surface(dark ? 0.17 : 0.12, min(0.08, accent.c * 0.4)))
    colors["terminalSelection"] = css(surface(dark ? 0.18 : 0.12, min(0.12, accent.c * 0.55)))
    colors["terminalScrollbar"] = css(surface(dark ? 0.22 : 0.16, tint))
    colors["terminalScrollbarHover"] = css(surface(dark ? 0.3 : 0.22, tint))
    return colors
  }

  private static func statusColors(on canvas: CSSColor) -> [String: String] {
    let dark = canvas.luminance < 0.179
    let hex = { (color: CSSColor) in String(format: "#%06x", color.hex) }
    func surface(_ color: UInt32) -> CSSColor { CSSColor(hex: color).mix(dark ? 16 : 8, canvas) }
    func readable(_ color: UInt32, on surface: CSSColor) -> String {
      hex(
        CSSColor.gamutMapped(
          CSSColor.solveLightness(CSSColor(hex: color).oklch, against: [surface], minimum: 4.6, lighter: dark)))
    }
    let error: UInt32 = dark ? 0xFB414A : 0xFB2C36
    let warning: UInt32 = 0xFE9A00
    return [
      "error": hex(CSSColor(hex: error)), "errorSurface": hex(surface(error)),
      "errorForeground": readable(dark ? 0xFF6467 : 0xC10007, on: surface(error)),
      "warning": hex(CSSColor(hex: warning)), "warningSurface": hex(surface(warning)),
      "warningForeground": readable(dark ? 0xFFB900 : 0xBB4D00, on: surface(warning)),
    ]
  }

  static func readableForeground(on background: CSSColor) -> CSSColor {
    let pairs = [(CSSColor(hex: 0xFFFAFF), CSSColor(hex: 0x241523)), (.white, .black)]
    let (light, dark) = pairs.first { max(background.contrast(with: $0.0), background.contrast(with: $0.1)) >= 4.5 } ?? pairs[1]
    return background.contrast(with: light) >= background.contrast(with: dark) ? light : dark
  }

  /// The softest mix of the text into its background that still reads.
  private static func readableText(on background: CSSColor, _ text: CSSColor, minimum: Double) -> CSSColor {
    var readable = text
    var (low, high) = (0.0, 1.0)
    for _ in 0..<12 {
      let amount = (low + high) / 2
      let candidate = background.mix(amount * 100, text)
      if candidate.contrast(with: background) >= minimum { (readable, low) = (candidate, amount) } else { high = amount }
    }
    return readable
  }

  private static func mutedText(on background: CSSColor, _ text: CSSColor) -> CSSColor {
    readableText(on: background, text, minimum: background.luminance < 0.179 ? 5.082 : 4.705)
  }
}

// MARK: - Tailwind and code colors

public enum Tailwind {
  private static let colors: [Substring: CSSColor] = {
    let lines = ThemeData.tailwind.split(separator: "\n").map { $0.split(separator: "|") }
    var colors = Dictionary(uniqueKeysWithValues: lines.map { ($0[0], CSSColor(css: String($0[1]))!) })
    colors["zinc-25"] = CSSColor(oklch: 0.992, 0, 0)
    colors["black"] = .black
    colors["white"] = .white
    return colors
  }()

  /// A color as classes name it: `emerald-600`, or `white/8` for 8% opacity.
  public static func color(_ name: String) -> CSSColor? {
    let parts = name.split(separator: "/")
    guard let first = parts.first, let color = colors[first] else { return nil }
    guard parts.count == 2 else { return parts.count == 1 ? color : nil }
    return Double(parts[1]).map { color.opacity($0 / 100) }
  }
}

public enum SyntaxPalette {
  private static let colors = Dictionary(
    uniqueKeysWithValues: ThemeData.syntax.split(separator: "\n").map { line in
      let parts = line.split(separator: "|").map(String.init)
      return (parts[0], (light: CSSColor(css: parts[1])!, dark: CSSColor(css: parts[2])!))
    })

  /// The color of a Highlights token type such as `keyword`, `string` or `foreground` (unscoped code).
  public static func color(_ scope: String, dark: Bool, theme: ThemePalette? = nil) -> CSSColor? {
    if let own = theme?.syntax?[dark ? "dark" : "light"]?[scope].flatMap(CSSColor.init(css:)) { return own }
    return colors[scope].map { dark ? $0.dark : $0.light }
  }
}
