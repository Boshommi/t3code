import Foundation

/// Why a theme cannot be used, in the web's words.
public struct ThemeFileError: LocalizedError, Equatable {
  public let message: String
  public var errorDescription: String? { message }

  public init(_ message: String) { self.message = message }
}

// MARK: - Theme files (packages/shared/src/themeFile.ts)

extension ThemePalette {
  /// `parseThemeImport`: a T3 Code theme file, or a VS Code one with comments.
  public static func parseImport(_ text: String) throws -> ThemePalette {
    guard let file = try? JSON(foundation: JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed, .json5Allowed]))
    else { throw ThemeFileError("That theme file is not valid JSON.") }
    if isVsCode(file) { return try vsCode(file) }
    guard let strict = try? JSON.parse(text) else { throw ThemeFileError("That theme file is not valid JSON.") }
    return try parse(strict)
  }

  /// `parseThemeFile`: `{version, id, name, appearance, colors, variants}`. Missing roles come from the file's
  /// `canvas` and `accent` seeds, or from T3 Chat.
  public static func parse(_ file: JSON) throws -> ThemePalette {
    guard file.object != nil else { throw ThemeFileError("Theme files must contain a JSON object.") }
    guard file["version"] == 1 else { throw ThemeFileError("This theme file uses an unsupported version. Expected 1.") }
    guard let name = file["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.utf16.count <= 48
    else { throw ThemeFileError("Theme files need a name (48 characters or fewer).") }
    guard let appearance = file["appearance"]?.string, appearance == "light" || appearance == "dark"
    else { throw ThemeFileError("Theme files need an appearance of \"light\" or \"dark\".") }
    guard file["colors"]?.object != nil else { throw ThemeFileError("Theme files need a colors object.") }
    let id = file["id"].map { $0.string ?? "" } ?? id(name: name)
    guard id.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,47}/) != nil
    else { throw ThemeFileError("Theme ids may only contain lowercase letters, numbers, and hyphens.") }
    guard !reservedIds.contains(id) else { throw ThemeFileError("The theme id \"\(id)\" is reserved.") }

    let own = try overrides(file["colors"])
    var collection: Collection?
    if let stated = file["collection"] {
      guard let id = stated["id"]?.string, id.wholeMatch(of: /(?i)[a-z0-9][a-z0-9.:-]{0,127}/) != nil,
        let label = stated["label"]?.string?.trimmingCharacters(in: .whitespaces), !label.isEmpty, label.utf16.count <= 48
      else { throw ThemeFileError("Theme collections need a valid id and label.") }
      collection = Collection(id: id, label: label)
    }
    var base = fallback(appearance)
    if file["canvas"] != nil, file["accent"] != nil {
      let seed = { (name: String) throws -> CSSColor in
        guard let color = file[name]?.string.flatMap(CSSColor.init(css:))
        else { throw ThemeFileError("The theme's \"\(name)\" must be a literal CSS color.") }
        return color
      }
      base = try vivid(dark: appearance == "dark", canvas: seed("canvas"), accent: seed("accent"))
    }
    base.merge(own) { _, own in own }
    var variant: [String: String]?
    if let variants = file["variants"] {
      guard let variants = variants.object else { throw ThemeFileError("Theme variants must be an object.") }
      for (side, colors) in variants {
        guard side == "light" || side == "dark" else { throw ThemeFileError("Theme variants may only be named \"light\" or \"dark\".") }
        guard side != appearance else { throw ThemeFileError("Theme variants must not repeat the base appearance \"\(appearance)\".") }
        variant = fallback(side).merging(try overrides(colors)) { _, own in own }
      }
    }
    let syntax = file["syntax"]?.object?.compactMapValues { $0.object?.compactMapValues { $0["color"]?.string } }
    return ThemePalette(
      id: id, label: name, appearance: appearance, light: appearance == "light" ? base : variant,
      dark: appearance == "dark" ? base : variant, syntax: syntax, collection: collection, managed: file["managed"]?.bool == true ? true : nil)
  }

  private static func overrides(_ json: JSON?) throws -> [String: String] {
    guard let colors = json?.object else { throw ThemeFileError("Theme colors must be objects.") }
    guard !colors.isEmpty else { throw ThemeFileError("Add at least one color role to the theme file.") }
    return try colors.reduce(into: [:]) { result, entry in
      guard standardLight[entry.key] != nil else { throw ThemeFileError("\"\(entry.key)\" is not a supported theme color role.") }
      guard let css = entry.value.string, CSSColor(css: css) != nil
      else { throw ThemeFileError("The color for \"\(entry.key)\" must be a literal CSS color such as oklch(0.62 0.2 280).") }
      result[entry.key] = css
    }
  }

  /// `getDefaultThemeColors`.
  private static func fallback(_ appearance: String) -> [String: String] {
    (appearance == "dark" ? builtIn[0].dark : builtIn[0].light) ?? [:]
  }

  /// `serializeThemeFile`.
  public var fileText: String {
    let colors = { (colors: [String: String]) in JSON.object(colors.mapValues(JSON.string)) }
    let other = appearance == "light" ? "dark" : "light"
    var file: [String: JSON] = [
      "version": 1, "id": .string(id), "name": .string(label), "appearance": .string(appearance),
      "colors": colors(roles(dark: appearance == "dark")),
    ]
    if let variant = appearance == "light" ? dark : light { file["variants"] = [other: colors(variant)] }
    if let collection { file["collection"] = ["id": .string(collection.id), "label": .string(collection.label)] }
    if managed == true { file["managed"] = true }
    if let syntax {
      file["syntax"] = .object(syntax.mapValues { .object($0.mapValues { ["color": .string($0)] }) })
    }
    let object = try? JSONSerialization.jsonObject(with: JSON.object(file).data())
    let data = object.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) }
    return String(decoding: data ?? Data(), as: UTF8.self) + "\n"
  }

  /// Every role of one appearance; the stock look's as a theme would state them.
  public func roles(dark isDark: Bool) -> [String: String] {
    (isDark ? dark : light) ?? (isDark ? Self.standardDark : Self.standardLight)
  }

  public func has(dark isDark: Bool) -> Bool { isStandard || (isDark ? dark : light) != nil }

  public func with(id: String? = nil, label: String? = nil, collection: Collection? = nil) -> ThemePalette {
    ThemePalette(
      id: id ?? self.id, label: label ?? self.label, appearance: appearance, light: light, dark: dark, syntax: syntax,
      collection: collection ?? self.collection, managed: managed)
  }

  /// `renameTheme`: a copy with the id its name makes, outside the collection.
  public func renamed(_ name: String) -> ThemePalette? {
    let id = Self.id(name: name)
    guard !name.isEmpty, name.utf16.count <= 48, !Self.reservedIds.contains(id) else { return nil }
    return ThemePalette(id: id, label: name, appearance: appearance, light: light, dark: dark, syntax: syntax, managed: managed)
  }

  /// `themeIdFromName`.
  public static func id(name: String) -> String {
    let label = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
    guard !label.isEmpty else { return "custom-theme" }
    let slug = label.replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: ["-"])
    let foreign = label.contains(/[\p{L}\p{N}--\p{Script=Latin}--0-9]/)
    if !slug.isEmpty, !foreign { return String(slug.prefix(48)) }
    var hash: UInt32 = 2_166_136_261
    for unit in label.utf16 { hash = (hash ^ UInt32(unit)) &* 16_777_619 }
    let hashed = "theme-\(String(hash, radix: 36))"
    let tail = String(slug.suffix(48 - hashed.count - 1)).replacing(/^-+/, with: "")
    return tail.isEmpty ? hashed : "\(hashed)-\(tail)"
  }

  public static func isReserved(_ id: String) -> Bool { reservedIds.contains(id) }

  /// Two colors in, a whole palette out: what the editor's simple mode saves.
  public static func seeded(dark: Bool, canvas: String, accent: String) -> [String: String]? {
    guard let canvas = CSSColor(css: canvas), let accent = CSSColor(css: accent) else { return nil }
    return vivid(dark: dark, canvas: canvas, accent: accent)
  }
}

// MARK: - Names

extension ThemePalette {
  /// `humanizeThemeName`: `pierre-dark` is Pierre Dark.
  public static func humanized(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.contains(where: \.isWhitespace), name.contains(where: "-_.".contains) else { return name }
    return name.split(whereSeparator: "-_.".contains).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  /// At most 48 UTF-16 units, without half a character.
  public static func truncated(_ name: String) -> String {
    var name = name
    while name.utf16.count > 48 { name.removeLast() }
    return name
  }

  /// `numberedThemeName`: shortens the label until the suffix fits and shows in the id.
  static func numbered(_ label: String, _ suffix: String) -> String {
    let suffixId = id(name: suffix)
    var stem = label
    while !stem.isEmpty {
      let trimmed = stem.trimmingCharacters(in: .whitespaces)
      let name = trimmed + suffix
      let made = id(name: name)
      if name.utf16.count <= 48, made.split(separator: "-").last.map(String.init) == suffixId, made != id(name: trimmed) { return name }
      stem.removeLast()
    }
    return suffix.trimmingCharacters(in: .whitespaces)
  }

  /// A free name for a second copy: `Nord (1)`.
  public func copy(taken: (ThemePalette) -> Bool, preferring name: String? = nil) throws -> ThemePalette {
    if let name = name.map(Self.truncated)?.trimmingCharacters(in: .whitespaces), name.lowercased() != label.lowercased(),
      let copy = renamed(name), !taken(copy)
    { return copy }
    for number in 1..<100 {
      if let copy = renamed(Self.numbered(label, " (\(number))")), !taken(copy) { return copy }
    }
    throw ThemeFileError("Too many copies of \"\(label)\".")
  }

  /// `resolveThemeLabelCollisions`: themes that share an id take their file's name, or a number.
  public static func distinct(_ entries: [(theme: ThemePalette, file: String?)]) -> [ThemePalette] {
    let counts = Dictionary(entries.map { ($0.theme.id, 1) }, uniquingKeysWith: +)
    let named = entries.map { theme, file -> ThemePalette in
      guard counts[theme.id, default: 0] > 1, let file else { return theme }
      let name = humanized(file.replacing(/\.[^.]+$/, with: ""))
      return name.isEmpty || name.lowercased() == theme.label.lowercased() ? theme : theme.renamed(truncated(name)) ?? theme
    }
    let ids = Set(named.map(\.id))
    var seen: Set<String> = []
    return named.map { theme in
      if seen.insert(theme.id).inserted { return theme }
      for number in 2..<100 {
        if let next = theme.renamed(truncated(numbered(theme.label, " \(number)"))), !ids.contains(next.id), seen.insert(next.id).inserted {
          return next
        }
      }
      return theme
    }
  }

  /// `pairVsCodeThemes`: "Nord Light" and "Nord Dark" become one theme.
  public static func paired(_ themes: [ThemePalette], id: ((ThemePalette, ThemePalette) -> String)? = nil) -> [ThemePalette] {
    var groups: [(key: String, members: [(theme: ThemePalette, order: Int)])] = []
    var result: [(theme: ThemePalette, order: Int)] = []
    for (order, theme) in themes.enumerated() {
      let key = withoutAppearance(theme.label)
      guard theme.onlyAppearance != nil, key != theme.label, key.contains(/[\p{L}\p{N}]/) else {
        result.append((theme, order))
        continue
      }
      if let at = groups.firstIndex(where: { $0.key == key }) { groups[at].members.append((theme, order)) } else { groups.append((key, [(theme, order)])) }
    }
    // Spellings that differ only in case pair up when exactly two are left over.
    for folded in Set(groups.filter { $0.members.count == 1 }.map { $0.key.lowercased() }) {
      let lone = groups.indices.filter { groups[$0].members.count == 1 && groups[$0].key.lowercased() == folded }
      guard lone.count == 2 else { continue }
      groups[lone[0]].members += groups[lone[1]].members
      groups.remove(at: lone[1])
    }
    for (key, members) in groups {
      guard members.count == 2, let light = members.first(where: { $0.theme.appearance == "light" })?.theme,
        let dark = members.first(where: { $0.theme.appearance == "dark" })?.theme, key.utf16.count <= 48
      else {
        result += members
        continue
      }
      let made = Self.id(name: key)
      let syntax = (light.syntax ?? [:]).merging(dark.syntax ?? [:]) { _, dark in dark }
      result.append((
        ThemePalette(
          id: id?(light, dark) ?? (isReserved(made) ? "\(made)-vscode" : made), label: key, appearance: "light", light: light.light, dark: dark.dark,
          syntax: syntax.isEmpty ? nil : syntax),
        members.map(\.order).min() ?? 0
      ))
    }
    return result.sorted { $0.order < $1.order }.map(\.theme)
  }

  private static func withoutAppearance(_ label: String) -> String {
    let stripped = label.replacing(/(?i)\b(?:light|dark)\b/, with: " ")
    if stripped == label { return label }
    return stripped.replacing(/\(\s*\)|\[\s*\]/, with: " ").replacing(/([(\[])\s+/) { String($0.1) }
      .replacing(/\s+([)\]])/) { String($0.1) }.replacing(/\s+/, with: " ")
      .replacing(/^[\s\-–—:\/|·•]+|[\s\-–—:\/|·•]+$/, with: "")
  }
}

// MARK: - VS Code themes (packages/shared/src/vscodeThemeImport.ts)

extension ThemePalette {
  static func isVsCode(_ file: JSON) -> Bool {
    guard file.object != nil, file["version"] != 1 else { return false }
    return file["colors"]?.object?.keys.contains { $0.contains(".") } == true || file["tokenColors"]?.array != nil
  }

  static func vsCode(_ file: JSON) throws -> ThemePalette {
    let stated = file["colors"]?.object ?? [:]
    func color(_ key: String) -> CSSColor? { stated[key]?.string.flatMap(vsCodeColor) }
    /// Our roles are opaque, so a translucent color is laid over what it covers.
    func solid(_ base: CSSColor, _ keys: String...) -> CSSColor? { keys.lazy.compactMap(color).first?.over(base).rounded }
    let hex = { (color: CSSColor) in String(format: "#%06x", color.hex) }

    guard var canvas = color("editor.background") ?? color("editorPane.background")
    else { throw ThemeFileError("That VS Code theme has no \"editor.background\" color, so there is nothing to build a palette from.") }
    canvas.a = 1
    canvas = canvas.rounded
    let dark = switch file["type"]?.string?.lowercased() {
    case "light", "hc-light": false
    case "dark", "hc-black": true
    default: canvas.luminance < 0.179
    }
    let standard = { (role: String) in CSSColor(css: (dark ? standardDark : standardLight)[role]!)!.rounded }
    let raised = solid(canvas, "editorWidget.background", "dropdown.background")
    let apart = { (first: CSSColor, second: CSSColor) in first.contrast(with: second) >= 1.1 }
    let visible = { (color: CSSColor) in apart(color, canvas) && raised.map { apart(color, $0) } != false }

    let accentKeys = [
      "focusBorder", "button.background", "textLink.foreground", "activityBarBadge.background", "progressBar.background", "badge.background",
    ]
    let found = accentKeys.lazy.compactMap(color).first { visible($0.over(canvas).rounded) }
    let accentColor = found ?? [standard("accent"), .white, .black].first(where: visible) ?? standard("accent")
    let accent = accentColor.over(canvas).rounded
    var tint = accentColor
    tint.a = 0.2
    let derived = vivid(dark: dark, canvas: canvas, accent: tint.over(canvas).rounded)
    let made = { (role: String) in CSSColor(css: derived[role]!)!.rounded }

    func readable(on surface: CSSColor, _ fallback: String, _ keys: String...) -> CSSColor {
      let reads = { (color: CSSColor) in color.contrast(with: surface) >= 4.5 }
      if let specified = keys.lazy.compactMap(color).first?.over(surface).rounded, reads(specified) { return specified }
      if reads(made(fallback)) { return made(fallback) }
      return surface.luminance < 0.179 ? .white : .black
    }
    func status(_ role: String, _ specified: CSSColor?) -> CSSColor {
      let base = specified.flatMap { apart($0, canvas) ? $0 : nil } ?? made(role)
      if base.contrast(with: canvas) >= 4.5 { return base }
      return CSSColor.gamutMapped(
        CSSColor.solveLightness(base.oklch, against: [canvas], minimum: 4.5, lighter: canvas.luminance < 0.179))
    }

    let sidebar = solid(canvas, "sideBar.background", "activityBar.background") ?? made("sidebar")
    let terminal = solid(canvas, "terminal.background", "panel.background") ?? made("terminalBackground")
    let surfaceRaised = raised ?? made("surfaceRaised")
    let button = solid(canvas, "button.background")
    let action = button.flatMap { apart($0, canvas) && apart($0, surfaceRaised) ? $0 : nil } ?? accent
    let distinct = { (color: CSSColor) in apart(color, canvas) && apart(color, action) }
    let input = [solid(canvas, "input.background"), solid(canvas, "input.border")].compactMap { $0 }.first(where: distinct)
      ?? [made("input"), made("surfaceRaised"), standard("input"), .black, .white].first(where: distinct) ?? CSSColor(hex: 0x808080)
    let match = solid(canvas, "editor.findMatchHighlightBackground") ?? made("searchMatchBackground")
    let activeMatch = solid(canvas, "editor.findMatchBackground") ?? made("searchMatchActiveBackground")

    let actionForeground = readable(on: action, "messageActionForeground", "button.foreground")
    let readsOnHover = { (color: CSSColor) in actionForeground.contrast(with: color) >= 4.5 }
    let hover = action == button ? solid(canvas, "button.hoverBackground") : nil
    let shades: [CSSColor] = actionForeground.luminance > action.luminance ? [.black, .white] : [.white, .black]
    let actionHover = hover.flatMap { apart($0, canvas) && apart($0, surfaceRaised) && readsOnHover($0) ? $0 : nil }
      ?? shades.map { $0.mix(12, action).rounded }.first { $0.hex != action.hex && readsOnHover($0) } ?? action

    let own: [String: CSSColor?] = [
      "canvas": canvas, "text": readable(on: canvas, "text", "editor.foreground", "foreground"),
      "textMuted": readable(on: canvas, "textMuted", "descriptionForeground", "disabledForeground"),
      "surface": solid(canvas, "editorWidget.background"), "surfaceRaised": surfaceRaised,
      "surfaceOverlay": solid(canvas, "menu.background", "quickInput.background", "dropdown.background"),
      "border": solid(canvas, "panel.border", "editorGroup.border", "contrastBorder"), "input": input,
      "placeholder": readable(on: surfaceRaised, "placeholder", "input.placeholderForeground"),
      "error": status("error", solid(canvas, "editorError.foreground", "errorForeground")),
      "warning": status("warning", solid(canvas, "editorWarning.foreground")),
      "accentSurface": solid(canvas, "list.activeSelectionBackground", "list.hoverBackground"),
      "codeBackground": solid(canvas, "textCodeBlock.background"),
      "searchMatchBackground": match,
      "searchMatchForeground": readable(
        on: match, "searchMatchForeground", "editor.findMatchHighlightForeground", "editor.foreground", "foreground"),
      "searchMatchActiveBackground": activeMatch,
      "searchMatchActiveForeground": readable(
        on: activeMatch, "searchMatchActiveForeground", "editor.findMatchForeground", "editor.foreground", "foreground"),
      "sidebar": sidebar, "sidebarForeground": readable(on: sidebar, "sidebarForeground", "sideBar.foreground"),
      "sidebarBorder": solid(sidebar, "sideBar.border"), "sidebarRowHover": solid(sidebar, "list.hoverBackground"),
      "sidebarRowActive": solid(sidebar, "list.inactiveSelectionBackground", "list.hoverBackground"),
      "sidebarRowSelected": solid(sidebar, "list.activeSelectionBackground"),
      "terminalBackground": terminal, "terminalForeground": readable(on: terminal, "terminalForeground", "terminal.foreground"),
      "terminalCursor": solid(terminal, "terminalCursor.foreground", "editorCursor.foreground"),
      "terminalSelection": solid(terminal, "terminal.selectionBackground", "editor.selectionBackground"),
      "terminalScrollbar": solid(terminal, "scrollbarSlider.background"),
      "accent": accent, "focus": accent, "accentForeground": readable(on: accent, "accentForeground", "button.foreground"),
      "messageAction": action, "messageActionForeground": actionForeground, "messageActionHover": actionHover,
    ]
    let colors = derived.merging(own.compactMapValues { $0.map(hex) }) { _, own in own }
    let name = [file["displayName"], file["name"]].lazy.compactMap { $0?.string }.map { truncated(humanized($0)) }.first { !$0.isEmpty }
      ?? "VS Code theme"
    let id = id(name: name)
    let syntax = syntaxColors(file["tokenColors"], canvas: canvas, foreground: solid(canvas, "editor.foreground", "foreground"))
    let side = dark ? "dark" : "light"
    return ThemePalette(
      id: isReserved(id) ? "\(id)-vscode" : id, label: name, appearance: side, light: dark ? nil : colors, dark: dark ? colors : nil,
      syntax: syntax.map { [side: $0] })
  }

  /// `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, and `color(srgb …)` or `color(display-p3 …)`.
  private static func vsCodeColor(_ text: String) -> CSSColor? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = value.wholeMatch(of: /(?i)color\(\s*(display-p3|srgb)\s+([^)]+)\)/) else {
      return CSSColor(css: value.hasPrefix("#") ? value : "#\(value)")
    }
    let parts = match.2.split(separator: "/", maxSplits: 1)
    let number = { (text: Substring) -> Double? in
      text.hasSuffix("%") ? Double(text.dropLast()).map { $0 / 100 } : Double(text)
    }
    let channels = parts[0].split(separator: " ").compactMap(number)
    guard channels.count == 3 else { return nil }
    let alpha = parts.count > 1 ? number(Substring(parts[1].trimmingCharacters(in: .whitespaces))) : 1
    guard let alpha else { return nil }
    let clamped = min(1, max(0, alpha))
    guard match.1.lowercased() == "display-p3" else { return CSSColor(r: channels[0], g: channels[1], b: channels[2], a: clamped) }
    let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    let encode = { (value: Double) -> Double in
      let value = min(1, max(0, value))
      return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
    return CSSColor(
      r: encode(1.2249401762805 * linear[0] - 0.2249401762805 * linear[1]),
      g: encode(-0.042056961239 * linear[0] + 1.042056961239 * linear[1]),
      b: encode(-0.0196375547643 * linear[0] - 0.0786360655012 * linear[1] + 1.0982736202656 * linear[2]), a: clamped)
  }

  /// Highlights token types and the TextMate scopes that stand for them, tried in order.
  private static let scopes: [(String, [String])] = [
    ("comment", ["comment"]), ("string", ["string.quoted"]), ("string.escape", ["constant.character.escape"]),
    ("string.regex", ["string.regexp"]), ("number", ["constant.numeric"]), ("boolean", ["constant.language.boolean", "constant.language"]),
    ("constant", ["variable.other.constant", "constant"]), ("keyword", ["keyword.control", "keyword", "storage"]),
    ("keyword.declaration", ["storage.type", "storage"]), ("keyword.import", ["keyword.control.import"]), ("operator", ["keyword.operator"]),
    ("function", ["entity.name.function", "support.function"]), ("type", ["entity.name.type", "entity.name.class", "support.type"]),
    ("variable", ["variable.other.readwrite", "variable"]), ("variable.parameter", ["variable.parameter"]),
    ("variable.special", ["variable.language"]), ("property", ["variable.other.property", "support.type.property-name"]),
    ("selector.class", ["entity.other.attribute-name.class.css"]), ("selector.id", ["entity.other.attribute-name.id.css"]),
    ("selector.pseudo", ["entity.other.attribute-name.pseudo-class.css"]), ("punctuation", ["punctuation"]), ("tag", ["entity.name.tag"]),
    ("attribute", ["entity.other.attribute-name"]), ("namespace", ["entity.name.namespace"]), ("title", ["markup.heading"]),
    ("emphasis", ["markup.italic"]), ("emphasis.strong", ["markup.bold"]), ("link_uri", ["markup.underline.link"]),
    ("text.literal", ["markup.inline.raw"]), ("diff.plus", ["markup.inserted.diff"]), ("diff.minus", ["markup.deleted.diff"]),
  ]

  private static func syntaxColors(_ tokens: JSON?, canvas: CSSColor, foreground: CSSColor?) -> [String: String]? {
    guard let rules = tokens?.array else { return nil }
    let parsed = rules.compactMap { rule -> (selectors: [String], color: String)? in
      guard let color = rule["settings"]?["foreground"]?.string else { return nil }
      let scopes = rule["scope"]?.string?.split(separator: ",").map(String.init) ?? rule["scope"]?.array?.compactMap(\.string) ?? []
      return (scopes.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.wholeMatch(of: /\w[\w.-]*/) != nil }, color)
    }
    // The longest matching selector wins, then the later rule.
    let lookup = { (scope: String) -> String? in
      var (value, depth): (String?, Int) = (nil, 0)
      for (selectors, color) in parsed {
        for selector in selectors where scope == selector || scope.hasPrefix("\(selector).") {
          let length = selector.split(separator: ".").count
          if length >= depth { (value, depth) = (color, length) }
        }
      }
      return value
    }
    var syntax: [String: String] = [:]
    for (type, candidates) in scopes {
      if let color = candidates.lazy.compactMap({ lookup($0).flatMap(vsCodeColor) }).first {
        syntax[type] = String(format: "#%06x", color.over(canvas).hex)
      }
    }
    guard !syntax.isEmpty else { return nil }
    if let foreground { syntax["foreground"] = String(format: "#%06x", foreground.hex) }
    return syntax
  }
}

// MARK: - Editing (themeColors.ts `updateThemeColorFamily`)

extension ThemePalette {
  /// Sets a role and the ones that follow from it.
  public static func updated(_ colors: [String: String], role: String, to value: String, dark: Bool) -> [String: String] {
    var colors = colors
    colors[role] = value
    guard let parsed = CSSColor(css: value) else { return colors }
    let rgb = { (role: String, fallback: UInt32) in
      colors[role].flatMap(CSSColor.init(css:)).map { CSSColor(r: $0.r, g: $0.g, b: $0.b).rounded } ?? CSSColor(hex: fallback)
    }
    let canvas = rgb("canvas", dark ? 0x180F1B : 0xFAF5FA)
    let selected = CSSColor(r: parsed.r, g: parsed.g, b: parsed.b).rounded
    let on = { (background: CSSColor) in selected.mix(parsed.a * 100, background) }
    let shown = on(canvas)
    let css = { (color: CSSColor) in
      let (l, c, h) = color.oklch
      return "oklch(\(l) \(c) \(h))"
    }
    let foreground = { (background: CSSColor) in css(readableForeground(on: background)) }
    let tone = { (background: CSSColor) in
      css(CSSColor.gamutMapped(CSSColor.solveLightness(selected.oklch, against: [background], minimum: 4.6, lighter: background.luminance < 0.179)))
    }
    let set = { (roles: [String], value: String) in for role in roles { colors[role] = value } }
    let darkCanvas = canvas.luminance < 0.179
    switch role {
    case "canvas": set(["chrome", "toolbar"], value)
    case "text": set(["toolbarForeground", "toolbarControlForeground"], value)
    case "mutedForeground": set(["textMuted", "placeholder", "secondaryLabel", "iconMuted", "sidebarMutedForeground"], value)
    case "border": set(["toolbarBorder", "sidebarBorder"], value)
    case "secondary":
      set(["muted", "toolbarControl"], value)
      set(["secondaryForeground"], foreground(shown))
    case "accentSurface":
      set(["toolbarControlHover"], value)
      set(["accentSurfaceForeground"], foreground(shown))
    case "accent":
      let surface = shown.mix(darkCanvas ? 32 : 16, canvas)
      set(["focus", "update", "terminalCursor"], value)
      set(["accentForeground"], foreground(shown))
      set(["updateSurface"], css(surface))
      set(["updateForeground"], tone(surface))
    case "messageAction":
      let label = readableForeground(on: shown)
      var hover = (label.luminance > 0.5 ? CSSColor.black : .white).mix(12, selected)
      hover.a = parsed.a
      set(["messageActionForeground"], css(label))
      set(["messageActionHover"], parsed.a < 1 ? hover.css : css(hover))
    case "messageSurface": set(["messageForeground"], foreground(shown))
    case "searchMatchBackground", "searchMatchActiveBackground":
      set([role], css(shown))
      set([role.replacing("Background", with: "Foreground")], foreground(shown))
    case "codeBackground": set(["codeForeground"], foreground(shown))
    case "sidebar": set(["sidebarForeground"], foreground(shown))
    case "sidebarRowSelected":
      let sidebar = rgb("sidebar", canvas.hex)
      set(["sidebarRowHover"], css(on(sidebar).mix(50, sidebar)))
      set(["sidebarRowActive"], css(on(sidebar).mix(80, sidebar)))
    case "terminalBackground":
      let dark = shown.luminance < 0.179
      let text = readableForeground(on: shown)
      set(["terminalForeground"], css(text))
      set(["terminalSelection"], css(rgb("accent", 0xA84370).mix(dark ? 35 : 18, shown)))
      set(["terminalScrollbar"], css(text.mix(dark ? 42 : 22, shown)))
      set(["terminalScrollbarHover"], css(text.mix(dark ? 55 : 32, shown)))
    case "error", "warning":
      let surface = shown.mix(darkCanvas ? 16 : 8, canvas)
      set(["\(role)Surface"], css(surface))
      set(["\(role)Foreground"], tone(surface))
    default: break
    }
    return colors
  }
}
