import AppKit
import SwiftUI
import Synchronization
import T3Core

/// The web's color tokens. `Theme` holds the page's; `Theme.InSidebar` those inside the sidebar,
/// where the web gives the same names other values.
protocol ThemeScope {
  static var colors: ThemeColorTable { get }
}

/// Dynamic colors that follow the light or dark appearance they are drawn in.
struct ThemeColorTable {
  fileprivate let ns: [NSColor]
  fileprivate let swiftUI: [Color]

  init(light: [ThemeToken: CSSColor], dark: [ThemeToken: CSSColor]) {
    ns = ThemeToken.allCases.map { NSColor(light: light[$0]!, dark: dark[$0]!) }
    swiftUI = ns.map(Color.init(nsColor:))
  }
}

extension ThemeScope {
  static func color(_ token: ThemeToken) -> Color { colors.swiftUI[token.rawValue] }
  /// For AppKit and TextKit.
  static func ns(_ token: ThemeToken) -> NSColor { colors.ns[token.rawValue] }

  static var background: Color { color(.background) }
  static var foreground: Color { color(.foreground) }
  static var card: Color { color(.card) }
  static var cardForeground: Color { color(.cardForeground) }
  static var popover: Color { color(.popover) }
  static var popoverForeground: Color { color(.popoverForeground) }
  static var surfaceRaised: Color { color(.surfaceRaised) }

  static var primary: Color { color(.primary) }
  static var primaryForeground: Color { color(.primaryForeground) }
  static var secondary: Color { color(.secondary) }
  static var secondaryForeground: Color { color(.secondaryForeground) }
  static var muted: Color { color(.muted) }
  static var mutedForeground: Color { color(.mutedForeground) }

  static var placeholder: Color { color(.placeholder) }
  static var secondaryLabel: Color { color(.secondaryLabel) }
  static var iconMuted: Color { color(.iconMuted) }
  static var accent: Color { color(.accent) }
  static var accentForeground: Color { color(.accentForeground) }
  static var border: Color { color(.border) }
  static var input: Color { color(.input) }
  static var ring: Color { color(.ring) }

  static var error: Color { color(.error) }
  static var errorForeground: Color { color(.errorForeground) }
  static var errorSurface: Color { color(.errorSurface) }
  static var toolErrorIcon: Color { color(.toolErrorIcon) }
  static var destructive: Color { color(.destructive) }
  static var destructiveForeground: Color { color(.destructiveForeground) }

  static var warning: Color { color(.warning) }
  static var warningForeground: Color { color(.warningForeground) }
  static var warningSurface: Color { color(.warningSurface) }
  static var success: Color { color(.success) }
  static var successForeground: Color { color(.successForeground) }
  static var info: Color { color(.info) }
  static var infoForeground: Color { color(.infoForeground) }

  static var update: Color { color(.update) }
  static var updateForeground: Color { color(.updateForeground) }
  static var guest: Color { color(.guest) }
  static var guestForeground: Color { color(.guestForeground) }
  static var guestSurface: Color { color(.guestSurface) }

  static var message: Color { color(.message) }
  static var messageForeground: Color { color(.messageForeground) }
  static var messageAction: Color { color(.messageAction) }
  static var messageActionForeground: Color { color(.messageActionForeground) }
  static var messageActionHover: Color { color(.messageActionHover) }

  static var chrome: Color { color(.chrome) }
  static var toolbar: Color { color(.toolbar) }
  static var toolbarForeground: Color { color(.toolbarForeground) }
  static var toolbarBorder: Color { color(.toolbarBorder) }
  static var toolbarControl: Color { color(.toolbarControl) }
  static var toolbarControlForeground: Color { color(.toolbarControlForeground) }
  static var toolbarControlHover: Color { color(.toolbarControlHover) }

  static var sidebar: Color { color(.sidebar) }
  static var sidebarForeground: Color { color(.sidebarForeground) }
  static var sidebarMutedForeground: Color { color(.sidebarMutedForeground) }
  static var sidebarControlSurface: Color { color(.sidebarControlSurface) }
  static var sidebarBorder: Color { color(.sidebarBorder) }
  static var sidebarIcon: Color { color(.sidebarIcon) }

  static var sidebarRowHover: Color { color(.sidebarRowHover) }
  static var sidebarRowActive: Color { color(.sidebarRowActive) }
  static var sidebarRowSelected: Color { color(.sidebarRowSelected) }
  static var sidebarStageFade: Color { color(.sidebarStageFade) }

  static var commandSelected: Color { color(.commandSelected) }
  static var commandHighlight: Color { color(.commandHighlight) }

  static var composerSurface: Color { color(.composerSurface) }
  static var composerOutline: Color { color(.composerOutline) }
  static var composerHighlight: Color { color(.composerHighlight) }
  static var dropdownBorder: Color { color(.dropdownBorder) }
  static var dialogBorder: Color { color(.dialogBorder) }
  static var dialogBackdrop: Color { color(.dialogBackdrop) }

  static var code: Color { color(.code) }
  static var codeForeground: Color { color(.codeForeground) }
  static var diffAddition: Color { color(.diffAddition) }
  static var diffDeletion: Color { color(.diffDeletion) }
  static var diffAdditionForeground: Color { color(.diffAdditionForeground) }
  static var diffDeletionForeground: Color { color(.diffDeletionForeground) }

  static var diffAddedIcon: Color { color(.diffAddedIcon) }
  static var diffDeletedIcon: Color { color(.diffDeletedIcon) }
  static var diffModifiedIcon: Color { color(.diffModifiedIcon) }

  static var diffContext: Color { color(.diffContext) }
  static var diffHover: Color { color(.diffHover) }
  static var diffSeparator: Color { color(.diffSeparator) }
  static var diffBuffer: Color { color(.diffBuffer) }

  static var diffAdditionRow: Color { color(.diffAdditionRow) }
  static var diffAdditionNumber: Color { color(.diffAdditionNumber) }
  static var diffAdditionHover: Color { color(.diffAdditionHover) }
  static var diffAdditionEmphasis: Color { color(.diffAdditionEmphasis) }

  static var diffDeletionRow: Color { color(.diffDeletionRow) }
  static var diffDeletionNumber: Color { color(.diffDeletionNumber) }
  static var diffDeletionHover: Color { color(.diffDeletionHover) }
  static var diffDeletionEmphasis: Color { color(.diffDeletionEmphasis) }

  static var terminalBackground: Color { color(.terminalBackground) }
  static var terminalForeground: Color { color(.terminalForeground) }
  static var terminalCursor: Color { color(.terminalCursor) }
  static var terminalSelection: Color { color(.terminalSelection) }

  static var searchMatch: Color { color(.searchMatch) }
  static var searchMatchForeground: Color { color(.searchMatchForeground) }
  static var searchMatchActive: Color { color(.searchMatchActive) }
  static var searchMatchActiveForeground: Color { color(.searchMatchActiveForeground) }

  static var readAloudBlock: Color { color(.readAloudBlock) }
  static var readAloudWord: Color { color(.readAloudWord) }
  static var citationHighlight: Color { color(.citationHighlight) }
  static var scrollbarThumb: Color { color(.scrollbarThumb) }
  static var scrollbarThumbHover: Color { color(.scrollbarThumbHover) }
}

extension NSColor {
  convenience init(_ color: CSSColor) {
    self.init(colorSpace: .extendedSRGB, components: [color.r, color.g, color.b, color.a], count: 4)
  }

  convenience init(light: CSSColor, dark: CSSColor) {
    let (light, dark) = (NSColor(light), NSColor(dark))
    self.init(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
  }

  /// Tailwind's `/60` and SwiftUI's `opacity`. `withAlphaComponent` replaces the alpha that `border` and others already have.
  func opacity(_ factor: CGFloat) -> NSColor {
    NSColor(name: nil) { appearance in
      var result = self
      appearance.performAsCurrentDrawingAppearance {
        let color = self.usingColorSpace(.extendedSRGB) ?? self
        result = color.withAlphaComponent(color.alphaComponent * factor)
      }
      return result
    }
  }

  /// See `Color.tw`.
  static func tw(_ light: String, dark: String? = nil) -> NSColor {
    let resolve = { (name: String) in
      guard let color = Tailwind.color(name) else { preconditionFailure("No Tailwind color \(name)") }
      return color
    }
    return NSColor(light: resolve(light), dark: resolve(dark ?? light))
  }
}

extension Color {
  /// A Tailwind color as the web's classes name it: `text-emerald-600 dark:text-emerald-300/90` is
  /// `Color.tw("emerald-600", dark: "emerald-300/90")`.
  static func tw(_ light: String, dark: String? = nil) -> Color {
    let key = TailwindKey(light: light, dark: dark)
    return tailwind.withLock { cache in
      if let color = cache[key] { return color }
      let color = Color(nsColor: .tw(light, dark: dark))
      cache[key] = color
      return color
    }
  }

  private struct TailwindKey: Hashable {
    let light: String
    let dark: String?
  }

  private static let tailwind = Mutex<[TailwindKey: Color]>([:])
}
