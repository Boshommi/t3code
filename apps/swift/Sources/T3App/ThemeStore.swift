import AppKit
import Foundation
import SwiftUI
import T3Core

/// The colors `Theme` hands out, for the page and for the sidebar.
struct ThemeTokens {
  let root, sidebar: ThemeColorTable

  init(_ palette: ThemePalette, contrast: Int, diffColors: String) {
    let variables = { (dark: Bool) in
      ThemeVariables(
        colors: palette.colors(dark: dark), themeId: palette.id, dark: dark, contrast: Double(contrast),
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

  private(set) var selectedId: String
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
    let selected = defaults.string(forKey: "theme") ?? ThemePalette.standard.id
    let contrast = defaults.object(forKey: "appearanceContrast") as? Int ?? 100
    let diffColors = defaults.string(forKey: "diffColorScheme") ?? "red-green"
    self.custom = custom
    selectedId = selected
    self.contrast = contrast
    self.diffColors = diffColors
    tokens = ThemeTokens(
      (ThemePalette.builtIn + custom).first { $0.id == selected } ?? .standard, contrast: contrast, diffColors: diffColors)
  }

  var current: ThemePalette { palette(selectedId) ?? .standard }

  /// Changes with anything drawn text and colors depend on, for views that cache them.
  var look: String {
    let fonts = FontSettings.shared
    return "\(selectedId) \(contrast) \(diffColors) \(fonts.interfaceFamily) \(fonts.codeFamily) \(fonts.codeSize)"
  }

  private func repaint() { tokens = ThemeTokens(current, contrast: contrast, diffColors: diffColors) }

  func palette(_ id: String) -> ThemePalette? { all.first { $0.id == id } }

  @MainActor func select(_ id: String) {
    guard let palette = palette(id) else { return }
    selectedId = id
    repaint()
    UserDefaults.standard.set(id, forKey: "theme")
    if let only = palette.onlyAppearance { setAppearance(only) }
  }

  /// Adds or replaces a theme from a web theme file and selects it.
  @MainActor func importFile(_ url: URL) -> Bool {
    guard let data = try? Data(contentsOf: url), let palette = ThemePalette.parseFile(data),
      ThemePalette.builtIn.allSatisfy({ $0.id != palette.id }), palette.id != ThemePalette.standard.id
    else { return false }
    custom.removeAll { $0.id == palette.id }
    custom.append(palette)
    saveCustom()
    select(palette.id)
    return true
  }

  @MainActor func remove(_ id: String) {
    custom.removeAll { $0.id == id }
    saveCustom()
    if selectedId == id { select(ThemePalette.standard.id) }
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
