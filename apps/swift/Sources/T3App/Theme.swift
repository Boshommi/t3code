import AppKit
import SwiftUI
import T3Core

/// The web client's design tokens (apps/web/src/index.css). Colors are in `ThemeColors.swift`,
/// text in `TextStyles.swift`.
enum Theme: ThemeScope {
  static var colors: ThemeColorTable { ThemeStore.shared.tokens.root }

  /// Colors inside the sidebar (`[data-app-sidebar]`).
  enum InSidebar: ThemeScope {
    static var colors: ThemeColorTable { ThemeStore.shared.tokens.sidebar }
  }

  /// Tailwind's `rounded-*`, from the web's `--radius`.
  enum Radius {
    static var xs: CGFloat { Zoom.px(2) }
    static var sm: CGFloat { Zoom.px(base - 4) }
    static var md: CGFloat { Zoom.px(base - 2) }
    static var lg: CGFloat { Zoom.px(base) }
    static var xl: CGFloat { Zoom.px(base + 4) }
    static var xl2: CGFloat { Zoom.px(base + 8) }
    static var xl3: CGFloat { Zoom.px(base + 12) }
    /// `--control-radius`: buttons, inputs and rows, whatever the theme's radius.
    static var control: CGFloat { Zoom.px(8) }

    private static var base: CGFloat { ThemeStore.shared.selectedId == "liquid-glass" ? 12 : 8 }
  }

  /// `--chat-content-max-width` (46rem): the transcript and composer lane.
  static var chatContentMaxWidth: CGFloat { Zoom.px(ThemeStore.shared.chatContentMaxWidth) }

  static func adaptive(light: UInt32, dark: UInt32) -> Color {
    Color(nsColor: NSColor(light: CSSColor(hex: light), dark: CSSColor(hex: dark)))
  }
}

/// View → Zoom In / Out / Actual Size, as in the Electron app: Chromium zoom
/// levels in ±0.5 steps, factor 1.2^level, kept across launches. Fonts and
/// metrics multiply the factor, so text re-lays out crisply instead of being
/// scaled as a bitmap. Views that read it re-render when it changes.
@Observable final class Zoom: @unchecked Sendable {
  static let shared = Zoom()
  /// 53%–207% (Chromium allows 300%, but past about 200% the sidebar and
  /// the chat lane no longer fit a laptop window side by side).
  static let levels: ClosedRange<Double> = -3.5...4

  private(set) var level = UserDefaults.standard.double(forKey: "zoomLevel") {
    didSet {
      UserDefaults.standard.set(level, forKey: "zoomLevel")
      guard Debug.tracing else { return }
      // `T3_TRACE`: time from the change to the end of the first commit that renders it.
      let start = CACurrentMediaTime()
      let pressed = NSApp.currentEvent.map { ProcessInfo.processInfo.systemUptime - $0.timestamp } ?? 0
      CATransaction.setCompletionBlock {
        Debug.trace(String(format: "zoom %.2f rendered after %.0fms (+%.0fms from key press)",
          pow(1.2, self.level), (CACurrentMediaTime() - start) * 1000, pressed * 1000))
      }
    }
  }

  /// The interface text size sets the web's rem, which every size there is made of.
  var factor: CGFloat { pow(1.2, level) * FontSettings.shared.interfaceSize / 16 }

  /// `T3_ZOOM_LEVEL` overrides the saved level, for scripted snapshots.
  private init() {
    if let forced = Double(Debug.environment["T3_ZOOM_LEVEL"] ?? "") { level = forced }
    level = min(max(level, Self.levels.lowerBound), Self.levels.upperBound)
  }

  @MainActor func zoomIn() { step(to: (target ?? level) + 0.5) }
  @MainActor func zoomOut() { step(to: (target ?? level) - 0.5) }
  @MainActor func reset() { step(to: 0) }

  /// A zoom step re-renders the whole window, so presses typed during one queue
  /// up. While more key presses wait, a press only moves the target; the last
  /// applies it, so ⌘= ⌘= ⌘= costs one re-render and a single press none extra.
  @ObservationIgnored private var target: Double?

  @MainActor private func step(to next: Double) {
    target = min(max(next, Self.levels.lowerBound), Self.levels.upperBound)
    let pending = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: false)
    guard pending == nil, let target else { return }
    self.target = nil
    if target != level { level = target }
  }

  static func px(_ value: CGFloat) -> CGFloat { (value * shared.factor).rounded() }
}

extension Font {
  /// `Font.system(size:)` at the current zoom, in the chosen interface or code font.
  static func scaled(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
    let size = size * Zoom.shared.factor
    let fonts = FontSettings.shared
    let family = design == .monospaced ? fonts.codeFamily : design == .default ? fonts.interfaceFamily : ""
    return family.isEmpty ? .system(size: size, weight: weight, design: design) : .custom(family, fixedSize: size).weight(weight)
  }

  /// A macOS text style at the current zoom; plain `.body` or `.caption` ignore it.
  static func ui(_ style: Font.TextStyle) -> Font {
    switch style {
    case .largeTitle: .scaled(26)
    case .title: .scaled(22)
    case .title2: .scaled(17)
    case .title3: .scaled(15)
    case .headline: .scaled(13, weight: .bold)
    case .subheadline: .scaled(11)
    case .callout: .scaled(12)
    case .footnote, .caption, .caption2: .scaled(10)
    default: .scaled(13)
    }
  }
}

extension Color {
  init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
  convenience init(hex: UInt32) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }
}

/// Liquid Glass for surfaces floating over the window on macOS 26, as the
/// composer and the thread card; a card with an outline and soft shadow before.
struct GlassCard: ViewModifier {
  let cornerRadius: CGFloat

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if #available(macOS 26, *) {
      // Glass as a background layer, so the content keeps its own layout and alignment guides.
      content.background { Color.clear.glassEffect(.regular, in: shape) }.contentShape(shape)
    } else {
      content.background(Theme.card, in: shape).overlay(shape.strokeBorder(Theme.border)).contentShape(shape)
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
  }
}

extension View {
  func glassCard(cornerRadius: CGFloat) -> some View { modifier(GlassCard(cornerRadius: cornerRadius)) }
}
