import Foundation
import T3Core

/// harness/check-theme.ts: `{file}` gives the parsed theme's roles, `{theme, dark, contrast, blueOrange}`
/// a built-in theme's tokens as `[r, g, b, a]` in sRGB.
func themeResults(_ cases: JSON) -> JSON {
  .array((cases.array ?? []).map { testCase in
    if let file = testCase["file"] {
      guard let palette = ThemePalette.parseFile(Data(file.serialized().utf8)) else { return .null }
      let colors = { (dark: Bool) in JSON.object((palette.colors(dark: dark) ?? [:]).mapValues(channels)) }
      return ["id": .string(palette.id), "light": colors(false), "dark": colors(true)]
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
