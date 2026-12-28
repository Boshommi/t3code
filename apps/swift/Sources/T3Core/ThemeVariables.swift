/// The colors a theme file sets, by role (packages/shared/src/themePalettes.ts `ThemeColorRole`).
public typealias ThemeColors = [String: CSSColor]

/// Every color the web's components use, named as in its classes: `bg-popover` is `popover`,
/// `text-muted-foreground` is `mutedForeground`.
public enum ThemeToken: Int, CaseIterable, Sendable {
  case background, foreground, card, cardForeground, popover, popoverForeground, surfaceRaised
  case primary, primaryForeground, secondary, secondaryForeground, muted, mutedForeground
  case placeholder, secondaryLabel, iconMuted, accent, accentForeground, border, input, ring
  case error, errorForeground, errorSurface, toolErrorIcon, destructive, destructiveForeground
  case warning, warningForeground, warningSurface, success, successForeground, info, infoForeground
  case update, updateForeground, guest, guestForeground, guestSurface
  case message, messageForeground, messageAction, messageActionForeground, messageActionHover
  case chrome, toolbar, toolbarForeground, toolbarBorder, toolbarControl, toolbarControlForeground, toolbarControlHover
  case sidebar, sidebarForeground, sidebarMutedForeground, sidebarControlSurface, sidebarBorder, sidebarIcon
  case sidebarRowHover, sidebarRowActive, sidebarRowSelected, sidebarStageFade
  case commandSelected, commandHighlight
  case composerSurface, composerOutline, composerHighlight
  case dropdownBorder, dialogBorder, dialogBackdrop
  case code, codeForeground, diffAddition, diffDeletion, diffAdditionForeground, diffDeletionForeground
  case diffAddedIcon, diffDeletedIcon, diffModifiedIcon
  case diffContext, diffHover, diffSeparator, diffBuffer
  case diffAdditionRow, diffAdditionNumber, diffAdditionHover, diffAdditionEmphasis
  case diffDeletionRow, diffDeletionNumber, diffDeletionHover, diffDeletionEmphasis
  case diffAdditionBase, diffDeletionBase
  case diffSelection, diffSelectionRow, diffSelectionNumber, diffSelectionText, codeCaret, codeCaretLine
  case terminalBackground, terminalForeground, terminalCursor, terminalSelection
  case searchMatch, searchMatchForeground, searchMatchActive, searchMatchActiveForeground
  case readAloudBlock, readAloudWord, citationHighlight, scrollbarThumb, scrollbarThumbHover
}

/// apps/web/src/index.css as a function: the resolved value of each color for one theme,
/// appearance and contrast setting, at `:root` and inside the sidebar, which has its own palette.
public struct ThemeVariables: Sendable {
  public private(set) var root: [ThemeToken: CSSColor]
  public private(set) var sidebar: [ThemeToken: CSSColor]

  /// `colors` is `nil` for the stock look. `contrast` is Settings → Appearance → Contrast, in percent.
  public init(
    colors: ThemeColors?, themeId: String? = nil, dark: Bool, contrast: Double = 100, blueOrangeDiffs: Bool = false
  ) {
    var root = Self.stock(dark: dark)
    if let colors { Self.apply(colors, to: &root) }
    var sidebar = root
    if let colors { Self.applySidebar(colors, to: &sidebar) } else { Self.stockSidebar(&sidebar, dark: dark) }

    let base = root
    let level = Contrast(percent: contrast, dark: dark)
    level.apply(to: &root)
    // The dark sidebar's rows tint with its own foreground, contrast included.
    if colors == nil, dark {
      let foreground = level.text(sidebar[.foreground]!, on: sidebar[.background]!)
      sidebar[.sidebarRowHover] = foreground.opacity(0.08)
      sidebar[.sidebarRowActive] = foreground.opacity(0.11)
      sidebar[.sidebarRowSelected] = foreground.opacity(0.07)
    }
    level.apply(to: &sidebar)

    Self.derive(&root, base: base, colors: colors, themeId: themeId, dark: dark, level: level, blueOrange: blueOrangeDiffs)
    // Declared on `:root` only, so the sidebar inherits the values from there.
    for token in ThemeToken.allCases where sidebar[token] == nil { sidebar[token] = root[token] }
    self.root = root
    self.sidebar = sidebar
  }

  // MARK: :root

  private static func stock(dark: Bool) -> [ThemeToken: CSSColor] {
    let tw = { (name: String) in Tailwind.color(name)! }
    var v: [ThemeToken: CSSColor] = [:]
    let foreground = dark ? tw("neutral-100") : tw("zinc-900")
    let raised = tw("neutral-950").mix(97, .white)
    v[.background] = dark ? .black : tw("zinc-25")
    v[.foreground] = foreground
    v[.card] = dark ? raised : .white
    v[.cardForeground] = foreground
    v[.popover] = dark ? raised : .white
    v[.popoverForeground] = foreground
    v[.surfaceRaised] = dark ? raised : CSSColor.white.opacity(0.2)
    v[.primary] = dark ? CSSColor(oklch: 0.571, 0.21, 264) : CSSColor(oklch: 0.488, 0.217, 264)
    v[.primaryForeground] = .white
    v[.secondary] = dark ? CSSColor.white.opacity(0.03) : tw("zinc-50")
    v[.secondaryForeground] = dark ? foreground : tw("zinc-800")
    v[.muted] = dark ? CSSColor.white.opacity(0.03) : tw("zinc-50")
    v[.mutedForeground] = dark ? tw("neutral-400") : tw("zinc-500")
    for token: ThemeToken in [.placeholder, .secondaryLabel, .iconMuted] { v[token] = v[.mutedForeground] }
    v[.accent] = dark ? CSSColor.white.opacity(0.04) : tw("zinc-100")
    v[.accentForeground] = foreground
    v[.border] = dark ? CSSColor.white.opacity(0.08) : tw("zinc-200")
    v[.input] = dark ? CSSColor.white.opacity(0.11) : tw("zinc-300")
    v[.ring] = v[.primary]
    v[.error] = dark ? tw("red-500").mix(90, .white) : tw("red-500")
    v[.errorForeground] = dark ? tw("red-400") : tw("red-700")
    v[.errorSurface] = v[.error]!.opacity(dark ? 0.16 : 0.08)
    v[.toolErrorIcon] = dark ? CSSColor(hex: 0xFCA5A5) : v[.error]
    v[.destructive] = v[.error]
    v[.destructiveForeground] = v[.errorForeground]
    v[.warning] = tw("amber-500")
    v[.warningForeground] = dark ? tw("amber-400") : tw("amber-700")
    v[.warningSurface] = v[.warning]!.opacity(dark ? 0.16 : 0.08)
    v[.success] = tw("emerald-500")
    v[.successForeground] = dark ? tw("emerald-400") : tw("emerald-700")
    v[.info] = tw("blue-500")
    v[.infoForeground] = dark ? tw("blue-400") : tw("blue-700")
    v[.update] = v[.primary]
    v[.updateForeground] = dark ? tw("blue-400") : v[.primary]
    v[.message] = dark ? tw("neutral-950").mix(92, .white) : tw("zinc-200").mix(55, tw("zinc-100"))
    v[.messageForeground] = foreground
    v[.messageAction] = v[.primary]
    v[.messageActionForeground] = v[.primaryForeground]
    v[.messageActionHover] = v[.primary]!.mix(90, v[.background]!)
    v[.guest] = tw("fuchsia-500")
    v[.guestForeground] = dark ? tw("fuchsia-300") : tw("fuchsia-600")
    v[.chrome] = v[.background]
    v[.toolbar] = v[.background]
    v[.toolbarForeground] = foreground
    v[.toolbarBorder] = v[.border]
    v[.toolbarControl] = v[.popover]
    v[.toolbarControlForeground] = foreground
    v[.toolbarControlHover] = v[.accent]
    v[.sidebar] = dark ? v[.card] : tw("zinc-50")
    v[.sidebarForeground] = foreground
    v[.sidebarMutedForeground] = v[.mutedForeground]
    v[.sidebarControlSurface] = dark ? v[.muted] : tw("zinc-100")
    v[.sidebarRowHover] = dark ? v[.accent] : tw("zinc-25")
    v[.sidebarRowActive] = dark ? v[.accent] : .white
    v[.sidebarRowSelected] = dark ? v[.muted] : .white
    v[.sidebarBorder] = v[.border]
    v[.sidebarStageFade] = v[.sidebar]
    v[.code] = v[.card]!.mix(90, v[.background]!)
    v[.codeForeground] = foreground
    v[.terminalBackground] = v[.background]
    v[.terminalForeground] = foreground
    v[.terminalCursor] = dark ? CSSColor(hex: 0xB4CBFF) : CSSColor(hex: 0x26384E)
    v[.terminalSelection] = dark ? CSSColor(hex: 0xB4CBFF).opacity(0.25) : CSSColor(hex: 0x253F63).opacity(0.2)
    v[.searchMatch] = dark ? CSSColor(oklch: 0.55, 0.1, 85) : CSSColor(oklch: 0.915, 0.11, 85)
    v[.searchMatchForeground] = dark ? CSSColor(oklch: 0.970151, 0, 0) : CSSColor(oklch: 0.216164, 0.028283, 77.423)
    v[.searchMatchActive] = CSSColor(oklch: 0.774202, 0.151946, 74.331)
    v[.searchMatchActiveForeground] = CSSColor(oklch: 0.216164, 0.028283, 77.423)
    return v
  }

  /// `html[data-theme-id]`.
  private static let themed: [(ThemeToken, String)] = [
    (.background, "canvas"), (.chrome, "chrome"), (.toolbar, "toolbar"), (.toolbarForeground, "toolbarForeground"),
    (.toolbarBorder, "toolbarBorder"), (.toolbarControl, "toolbarControl"),
    (.toolbarControlForeground, "toolbarControlForeground"), (.toolbarControlHover, "toolbarControlHover"),
    (.surfaceRaised, "surfaceRaised"), (.foreground, "text"), (.card, "surface"), (.cardForeground, "text"),
    (.popover, "surfaceOverlay"), (.popoverForeground, "text"), (.primary, "messageAction"),
    (.primaryForeground, "messageActionForeground"), (.secondary, "secondary"),
    (.secondaryForeground, "secondaryForeground"), (.muted, "muted"), (.mutedForeground, "mutedForeground"),
    (.placeholder, "placeholder"), (.secondaryLabel, "secondaryLabel"), (.iconMuted, "iconMuted"),
    (.accent, "accentSurface"), (.accentForeground, "accentSurfaceForeground"), (.message, "messageSurface"),
    (.messageForeground, "messageForeground"), (.messageAction, "messageAction"),
    (.messageActionForeground, "messageActionForeground"), (.messageActionHover, "messageActionHover"),
    (.error, "error"), (.errorForeground, "errorForeground"), (.toolErrorIcon, "errorForeground"),
    (.errorSurface, "errorSurface"), (.destructive, "error"), (.destructiveForeground, "errorForeground"),
    (.warning, "warning"), (.warningForeground, "warningForeground"), (.warningSurface, "warningSurface"),
    (.update, "update"), (.updateForeground, "updateForeground"), (.border, "border"), (.input, "input"),
    (.ring, "focus"), (.code, "codeBackground"), (.codeForeground, "codeForeground"),
    (.terminalBackground, "terminalBackground"), (.terminalForeground, "terminalForeground"),
    (.terminalCursor, "terminalCursor"), (.terminalSelection, "terminalSelection"),
    (.searchMatch, "searchMatchBackground"), (.searchMatchForeground, "searchMatchForeground"),
    (.searchMatchActive, "searchMatchActiveBackground"), (.searchMatchActiveForeground, "searchMatchActiveForeground"),
  ]

  private static let themedSidebar: [(ThemeToken, String)] = [
    (.sidebar, "sidebar"), (.sidebarForeground, "sidebarForeground"),
    (.sidebarMutedForeground, "sidebarMutedForeground"), (.sidebarControlSurface, "sidebarControlSurface"),
    (.sidebarRowHover, "sidebarRowHover"), (.sidebarRowActive, "sidebarRowActive"),
    (.sidebarRowSelected, "sidebarRowSelected"), (.sidebarBorder, "sidebarBorder"), (.sidebarStageFade, "sidebar"),
  ]

  private static func apply(_ colors: ThemeColors, to v: inout [ThemeToken: CSSColor]) {
    for (token, role) in themed + themedSidebar { v[token] = colors[role] ?? v[token] }
  }

  // MARK: [data-app-sidebar]

  private static func stockSidebar(_ v: inout [ThemeToken: CSSColor], dark: Bool) {
    guard dark else { return }
    v[.foreground] = CSSColor(hex: 0xF1F3F7)
    v[.card] = .black
    v[.cardForeground] = v[.foreground]
    v[.accent] = CSSColor(hex: 0x191A1D)
    v[.accentForeground] = CSSColor(hex: 0xF7F9FF)
    v[.muted] = CSSColor(hex: 0x0A0A0A)
    v[.mutedForeground] = CSSColor(hex: 0xA3A3A3)
    v[.input] = CSSColor.white.opacity(0.18)
    v[.sidebar] = .black
    v[.sidebarForeground] = v[.foreground]
    v[.sidebarMutedForeground] = v[.mutedForeground]
    v[.sidebarControlSurface] = v[.muted]
    v[.sidebarBorder] = v[.border]
    v[.sidebarStageFade] = .black
    v[.secondaryLabel] = CSSColor(hex: 0x8F8F8F)
  }

  /// A theme gives the sidebar the same roles as the page, so nothing but the sidebar's own differ.
  private static func applySidebar(_ colors: ThemeColors, to v: inout [ThemeToken: CSSColor]) {
    for (token, role) in themedSidebar { v[token] = colors[role] ?? v[token] }
  }

  // MARK: Derived

  private struct Contrast {
    let base: Double
    let boost: Double
    let borderBoost: Double
    let target: CSSColor

    init(percent: Double, dark: Bool) {
      base = min(percent, 100)
      boost = max(percent - 100, 0)
      borderBoost = boost / 4
      target = dark ? .white : .black
    }

    func text(_ color: CSSColor, on surface: CSSColor) -> CSSColor {
      target.mixOklab(boost, color.mixOklab(base, surface))
    }

    func line(_ color: CSSColor, _ foreground: CSSColor) -> CSSColor {
      foreground.mix(borderBoost, color.opacity(base / 100))
    }

    /// The `--contrast-*` block, computed again wherever a subtree has its own palette.
    func apply(to v: inout [ThemeToken: CSSColor]) {
      let o = v
      let texts: [(ThemeToken, ThemeToken)] = [
        (.toolbarForeground, .toolbar), (.toolbarControlForeground, .toolbarControl), (.foreground, .background),
        (.mutedForeground, .background), (.placeholder, .background), (.secondaryLabel, .background),
        (.iconMuted, .background), (.cardForeground, .card), (.popoverForeground, .popover),
        (.accentForeground, .accent), (.secondaryForeground, .secondary), (.messageForeground, .message),
        (.sidebarForeground, .sidebar), (.sidebarMutedForeground, .sidebar),
      ]
      for (token, surface) in texts { v[token] = text(o[token]!, on: o[surface]!) }
      let lines: [(ThemeToken, ThemeToken)] = [
        (.toolbarBorder, .toolbarForeground), (.input, .foreground), (.accent, .foreground), (.border, .foreground),
        (.sidebarBorder, .sidebarForeground), (.sidebarRowHover, .sidebarForeground),
        (.sidebarRowActive, .sidebarForeground), (.sidebarRowSelected, .sidebarForeground),
      ]
      for (token, foreground) in lines { v[token] = line(o[token]!, o[foreground]!) }
      v[.ring] = target.mixOklab(borderBoost, o[.ring]!.mixOklab(base, o[.background]!))
      v[.commandSelected] = o[.foreground]!.mix(borderBoost, v[.foreground]!.opacity(0.06))
      v[.commandHighlight] = o[.foreground]!.mix(borderBoost, v[.foreground]!.opacity(0.09))
    }
  }

  /// `base` has the values before the contrast setting.
  private static func derive(
    _ v: inout [ThemeToken: CSSColor], base: [ThemeToken: CSSColor], colors: ThemeColors?, themeId: String?, dark: Bool,
    level: Contrast, blueOrange: Bool
  ) {
    let tw = { (name: String) in Tailwind.color(name)! }
    v[.sidebarIcon] = v[.sidebarMutedForeground]!.mix(85, v[.sidebar]!)
    v[.guestSurface] = v[.guest]!.mix(14, v[.message]!)
    v[.readAloudBlock] = v[.info]!.opacity(dark ? 0.22 : 0.09)
    v[.readAloudWord] = v[.info]!.opacity(dark ? 0.55 : 0.32)
    let highlight = v[.primary]!.oklch
    v[.citationHighlight] = dark
      ? CSSColor(oklch: min(highlight.l, 0.62), highlight.c, highlight.h).opacity(0.8) : v[.primary]!.opacity(0.45)
    v[.scrollbarThumb] = dark ? CSSColor.white.opacity(0.36) : CSSColor(hex: 0xD9D9D9)
    v[.scrollbarThumbHover] = dark ? CSSColor.white.opacity(0.45) : CSSColor(hex: 0xBFBFBF)

    var outline = CSSColor(r: 0, g: 0, b: 0, a: 0.08)
    var surface = v[.card]!
    var composerHighlight = CSSColor.clear
    if let colors {
      surface = v[.surfaceRaised]!
      outline = base[.toolbarBorder]!
      if dark {
        let input = colors["input"] ?? base[.input]!
        let chat = themeId == "t3-chat"
        composerHighlight = (chat ? CSSColor(hex: 0x432D48) : input).opacity(0.12)
        outline = chat ? CSSColor(hex: 0x241E28) : input.mix(30, v[.background]!)
      }
    } else if dark {
      surface = v[.surfaceRaised]!
      composerHighlight = CSSColor.white.opacity(0.03)
      outline = CSSColor.white.opacity(0.05)
    }
    v[.composerSurface] = surface
    v[.composerOutline] = base[.foreground]!.mix(level.borderBoost, outline)
    v[.composerHighlight] = composerHighlight
    let edge = v[.foreground]!.opacity(0.1)
    v[.dropdownBorder] = base[.foreground]!.mix(level.borderBoost, edge)
    v[.dialogBorder] = base[.foreground]!.mix(level.borderBoost, dark ? CSSColor.white.opacity(0.08) : edge)
    v[.dialogBackdrop] = v[.background]!.opacity(dark ? 0.64 : 0.6)

    if blueOrange {
      v[.diffAddition] = dark ? tw("blue-400") : tw("blue-600")
      v[.diffDeletion] = dark ? tw("orange-400") : tw("orange-600")
      v[.diffAdditionForeground] = v[.diffAddition]
      v[.diffDeletionForeground] = v[.diffDeletion]
    } else {
      v[.diffAddition] = v[.success]
      v[.diffDeletion] = v[.destructive]
      v[.diffAdditionForeground] = dark ? tw("emerald-400") : tw("emerald-700")
      v[.diffDeletionForeground] = dark ? tw("red-400") : tw("red-700")
    }
    // The diff library's own colors, which its icons keep in dark mode.
    let additionBase = blueOrange ? v[.diffAddition]! : CSSColor(css: dark ? ThemeData.added.1 : ThemeData.added.0)!
    let deletionBase = blueOrange ? v[.diffDeletion]! : CSSColor(css: dark ? ThemeData.deleted.1 : ThemeData.deleted.0)!
    v[.diffAdditionBase] = additionBase
    v[.diffDeletionBase] = deletionBase
    v[.diffAddedIcon] = !dark ? v[.diffAdditionForeground] : blueOrange ? additionBase : v[.successForeground]
    v[.diffDeletedIcon] = dark ? deletionBase : v[.diffDeletionForeground]
    let muted = base[.mutedForeground]!
    v[.diffModifiedIcon] =
      blueOrange ? (dark ? muted.opacity(0.65) : muted)
      : dark ? v[.infoForeground]!.opacity(0.65) : v[.infoForeground]!.mix(50, muted)
    // `StyledDiffCodeView` puts its code on the page's background.
    let (page, text) = (v[.background]!, v[.codeForeground]!)
    v[.diffContext] = page.mix(97, text)
    v[.diffHover] = page.mix(94, text)
    v[.diffSeparator] = page.mix(95, text)
    v[.diffBuffer] = page.mix(90, text)
    // The library mixes the page's tints into the surface once more, in Lab.
    let row = { (srgb: Double, color: CSSColor) in page.mixLab(dark ? 80 : 88, page.mix(srgb, color)) }
    let number = { (srgb: Double, color: CSSColor) in page.mixLab(dark ? 85 : 91, page.mix(srgb, color)) }
    let modified = CSSColor(css: dark ? ThemeData.modified.1 : ThemeData.modified.0)!
    let selection = blueOrange ? (dark ? tw("teal-400") : tw("teal-600")) : modified
    v[.diffSelection] = selection
    v[.diffSelectionRow] = row(dark ? 70 : 50, selection)
    v[.diffSelectionNumber] = number(dark ? 60 : 35, selection)
    v[.diffSelectionText] = dark ? selection.mixLab(75, .white) : selection.mixLab(65, .black)
    v[.codeCaret] = modified
    v[.codeCaretLine] = v[.code]!.mixLab(85, modified)
    let boost = level.boost / 4
    let rows: [(ThemeToken, ThemeToken, ThemeToken, ThemeToken, ThemeToken, CSSColor)] = [
      (.diffAddition, .diffAdditionRow, .diffAdditionNumber, .diffAdditionHover, .diffAdditionEmphasis, additionBase),
      (.diffDeletion, .diffDeletionRow, .diffDeletionNumber, .diffDeletionHover, .diffDeletionEmphasis, deletionBase),
    ]
    for (color, line, gutter, hover, emphasis, strong) in rows {
      v[line] = row((dark ? 70 : 50) - boost, v[color]!)
      v[gutter] = number((dark ? 60 : 35) - boost, v[color]!)
      v[hover] = page.mix(85, v[color]!)
      v[emphasis] = strong.opacity(dark ? 0.2 + boost / 100 : 0.15)
    }
  }
}
