import Foundation
import T3Core

/// harness/check-theme.ts: `{file}` gives the parsed theme's roles, `{colors, role, value, dark}` those after an edit, `{theme, dark, contrast, blueOrange}`
/// a built-in theme's tokens as `[r, g, b, a]` in sRGB.
func themeResults(_ cases: JSON) -> JSON {
  .array((cases.array ?? []).map { testCase in
    if let colors = testCase["colors"]?.object, let role = testCase["role"]?.string, let value = testCase["value"]?.string {
      let edited = ThemePalette.updated(colors.compactMapValues(\.string), role: role, to: value, dark: testCase["dark"]?.bool ?? false)
      return .object(edited.compactMapValues { CSSColor(css: $0).map(channels) })
    }
    if let file = testCase["file"] {
      guard let palette = try? ThemePalette.parseImport(file.serialized()) else { return .null }
      let colors = { (dark: Bool) in JSON.object((palette.colors(dark: dark) ?? [:]).mapValues(channels)) }
      let syntax = (palette.syntax ?? [:]).mapValues { JSON.object($0.mapValues(JSON.string)) }
      return ["id": .string(palette.id), "light": colors(false), "dark": colors(true), "syntax": .object(syntax)]
    }
    let id = testCase["theme"]?.string
    let palette = ThemePalette.builtIn.first { $0.id == id } ?? .standard
    let dark = testCase["dark"]?.bool ?? false
    let variables = ThemeVariables(
      colors: palette.colors(dark: dark), themeId: palette.id, dark: dark,
      contrast: testCase["contrast"]?.number ?? 100, blueOrangeDiffs: testCase["blueOrange"]?.bool ?? false)
    let table = { (values: [ThemeToken: CSSColor]) in
      JSON.object(
        Dictionary(uniqueKeysWithValues: ThemeToken.allCases.map { ("\($0)", channels(values[$0]!)) }))
    }
    return ["root": table(variables.root), "sidebar": table(variables.sidebar)]
  })
}

private func channels(_ color: CSSColor) -> JSON {
  .array([color.r, color.g, color.b, color.a].map(JSON.number))
}
