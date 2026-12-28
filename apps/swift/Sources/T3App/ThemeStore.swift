import AppKit
import Foundation
import SwiftUI
import T3Core

/// The colors `Theme` hands out, for the page and for the sidebar.
struct ThemeTokens {
  let root, sidebar: ThemeColorTable

  init(light: ThemePalette, dark: ThemePalette, contrast: Int, diffColors: String) {
    let variables = { (isDark: Bool) in
      let palette = isDark ? dark : light
      return ThemeVariables(
        colors: palette.colors(dark: isDark), themeId: palette.id, dark: isDark, contrast: Double(contrast),
        blueOrangeDiffs: diffColors == "blue-orange")
    }
    let (light, dark) = (variables(false), variables(true))
    root = ThemeColorTable(light: light.root, dark: dark.root)
    sidebar = ThemeColorTable(light: light.sidebar, dark: dark.sidebar)
  }
}

extension ThemePalette {
  /// Some of its colors for a preview, whatever theme is on.
  func preview(_ token: ThemeToken, dark: Bool) -> Color {
    Color(nsColor: NSColor(variables(dark: dark).root[token] ?? .clear))
  }
}

/// The chosen theme, kept on this Mac like the web keeps `t3code:theme` in
/// local storage. Views read tokens through `Theme`, so Observation repaints
/// them when the choice changes. Reads happen anywhere; writes on the main actor.
@Observable
final class ThemeStore: @unchecked Sendable {
  static let shared = ThemeStore()

  /// The themes of light and dark mode, which are the same unless each was picked on its own.
  private(set) var lightId: String
  private(set) var darkId: String
  /// The theme editor's colors, painted while it is open.
  var preview: ThemePalette? { didSet { repaint() } }
  private(set) var custom: [ThemePalette]
  private(set) var tokens: ThemeTokens

  /// ClientSettings `appearanceContrast`, in percent: 100 is the theme as made.
  var contrast: Int {
    didSet {
      UserDefaults.standard.set(contrast, forKey: "appearanceContrast")
      repaint()
    }
  }

  /// ClientSettings `diffColorScheme`: red-green or blue-orange.
  var diffColors: String {
    didSet {
      UserDefaults.standard.set(diffColors, forKey: "diffColorScheme")
      repaint()
    }
  }

  /// ClientSettings `glassOpacity`, in percent: how solid menus, dialogs and the composer are.
  var glassOpacity = UserDefaults.standard.object(forKey: "glassOpacity") as? Int ?? 80 {
    didSet { UserDefaults.standard.set(glassOpacity, forKey: "glassOpacity") }
  }

  /// ClientSettings `chatWidth`: comfortable, wide or full (index.css `data-chat-width`).
  var chatWidth = UserDefaults.standard.string(forKey: "chatWidth") ?? "comfortable" {
    didSet { UserDefaults.standard.set(chatWidth, forKey: "chatWidth") }
  }

  var chatContentMaxWidth: CGFloat {
    switch chatWidth {
    case "wide": 1152
    case "full": .infinity
    default: 736
    }
  }

  var all: [ThemePalette] { [.standard] + ThemePalette.builtIn + custom }

  private init() {
    let defaults = UserDefaults.standard
    let custom = defaults.data(forKey: "themeLibrary").flatMap { try? JSONDecoder().decode([ThemePalette].self, from: $0) } ?? []
    let light = defaults.string(forKey: "theme") ?? ThemePalette.standard.id
    let dark = defaults.string(forKey: "themeDark") ?? light
    let contrast = defaults.object(forKey: "appearanceContrast") as? Int ?? 100
    let diffColors = defaults.string(forKey: "diffColorScheme") ?? "red-green"
    self.custom = custom
    (lightId, darkId) = (light, dark)
    self.contrast = contrast
    self.diffColors = diffColors
    let palette = { (id: String) in (ThemePalette.builtIn + custom).first { $0.id == id } ?? .standard }
    tokens = ThemeTokens(light: palette(light), dark: palette(dark), contrast: contrast, diffColors: diffColors)
  }

  /// The theme of the appearance the app was last told to use.
  var selectedId: String { Self.isDark ? darkId : lightId }

  func current(dark: Bool) -> ThemePalette { preview ?? palette(dark ? darkId : lightId) ?? .standard }

  private static var isDark: Bool {
    let defaults = UserDefaults.standard
    let mode = defaults.string(forKey: "appearance") ?? "system"
    return mode == "dark" || mode == "system" && defaults.string(forKey: "AppleInterfaceStyle") == "Dark"
  }

  /// Changes with anything drawn text and colors depend on, for views that cache them.
  var look: String {
    let fonts = FontSettings.shared
    return "\(lightId) \(darkId) \(preview?.hashValue ?? 0) \(contrast) \(diffColors) \(fonts.interfaceFamily) \(fonts.codeFamily) \(fonts.codeSize)"
  }

  private func repaint() {
    tokens = ThemeTokens(light: current(dark: false), dark: current(dark: true), contrast: contrast, diffColors: diffColors)
  }

  func palette(_ id: String) -> ThemePalette? { all.first { $0.id == id } }

  /// Picks a theme, and with one made for a single appearance, that appearance.
  @MainActor func select(_ id: String) {
    guard let palette = palette(id) else { return }
    if let only = palette.onlyAppearance { setAppearance(only) }
    use(palette)
  }

  /// For light and dark mode, or for the one the theme has.
  @MainActor func use(_ palette: ThemePalette) {
    guard let only = palette.onlyAppearance else { return assign(light: palette.id, dark: palette.id) }
    use(palette.id, dark: only == "dark")
  }

  @MainActor func use(_ id: String, dark: Bool) { assign(light: dark ? lightId : id, dark: dark ? id : darkId) }

  @MainActor private func assign(light: String, dark: String) {
    (lightId, darkId) = (light, dark)
    UserDefaults.standard.set(light, forKey: "theme")
    UserDefaults.standard.set(light == dark ? nil : dark, forKey: "themeDark")
    repaint()
  }

  /// Adds themes, or replaces the ones with their ids in place.
  @MainActor func save(_ themes: [ThemePalette]) {
    for theme in themes {
      if let index = custom.firstIndex(where: { $0.id == theme.id }) { custom[index] = theme } else { custom.append(theme) }
    }
    saveCustom()
    repaint()
  }

  @MainActor func remove(_ ids: Set<String>) {
    custom.removeAll { ids.contains($0.id) }
    saveCustom()
    let standard = ThemePalette.standard.id
    assign(light: ids.contains(lightId) ? standard : lightId, dark: ids.contains(darkId) ? standard : darkId)
  }

  @MainActor func setAppearance(_ value: String) {
    UserDefaults.standard.set(value, forKey: "appearance")
    AppearanceSettingsView.apply(value)
  }

  /// useDefaultTheme.ts: an environment's `defaultTheme` applies once per
  /// generation (theme + set time), so a later local choice sticks until the
  /// environment sets a theme again. Ids this Mac cannot resolve wait.
  @MainActor func adoptDefault(settings: JSON, environment: String) {
    guard let theme = settings["defaultTheme"]?.string, !theme.isEmpty, palette(theme) != nil else { return }
    let setAt = settings["defaultThemeSetAt"]?.string ?? ""
    let generation = setAt.isEmpty ? theme : "\(theme)@\(setAt)"
    let key = "defaultThemeApplied.\(environment)"
    guard UserDefaults.standard.string(forKey: key) != generation else { return }
    select(theme)
    UserDefaults.standard.set(generation, forKey: key)
  }

  private func saveCustom() {
    UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: "themeLibrary")
  }
}
