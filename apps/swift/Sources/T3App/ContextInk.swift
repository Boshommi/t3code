import AppKit
import T3Core

/// themePalette.ts `CONTEXT_CHIP_ACCENTS`: the color of each kind of reference in a message, at the
/// lightness that reads on the page and on bubbles.
enum ContextInk: String {
  case mention, image, file, video, terminal, element, reviewComment, pullRequest, skill, model, thread, environment, citation

  private var accent: (chroma: Double, hue: Double) {
    switch self {
    case .mention: (0.11, 215)
    case .image, .file: (0.136, 237)
    case .video: (0.16, 48)
    case .terminal: (0.134, 163)
    case .element: (0.134, 70)
    case .reviewComment: (0.16, 292)
    case .pullRequest: (0.16, 277)
    case .skill: (0.16, 322)
    case .model: (0.13, 105)
    case .thread: (0.12, 190)
    case .environment: (0.11, 145)
    case .citation: (0.16, 259)
    }
  }

  /// The kind a `t3-context` reference names.
  init(reference kind: String) {
    let camel = kind.split(separator: "-").enumerated().map { $0 == 0 ? String($1) : $1.capitalized }.joined()
    self = ContextInk(rawValue: camel) ?? (kind == "preview-annotation" ? .element : .mention)
  }

  var icon: Lucide {
    switch self {
    case .mention, .file: .fileText
    case .image: .image
    case .video: .film
    case .terminal: .terminal
    case .element: .mousePointerClick
    case .reviewComment: .messageSquareText
    case .pullRequest: .gitPullRequestArrow
    case .skill: .box
    case .model: .cpu
    case .thread: .messagesSquare
    case .environment: .monitor
    case .citation: .quote
    }
  }

  @MainActor private static var colors: [String: NSColor] = [:]

  @MainActor var color: NSColor {
    let key = "\(rawValue) \(ThemeStore.shared.look)"
    if let known = Self.colors[key] { return known }
    let color = NSColor(light: solved(dark: false), dark: solved(dark: true))
    Self.colors[key] = color
    return color
  }

  @MainActor private func solved(dark: Bool) -> CSSColor {
    var surfaces: [CSSColor] = []
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      let page = Self.css(Theme.ns(.background))
      let over = { (token: ThemeToken) in Self.css(Theme.ns(token)).over(page) }
      surfaces = [page, over(.card), over(.surfaceRaised)]
      let message = over(.message)
      if (message.luminance < 0.179) == (page.luminance < 0.179) { surfaces.append(message) }
    }
    return CSSColor.solved(oklch: 0.62, accent.chroma, accent.hue, against: surfaces, minimum: 5)
  }

  private static func css(_ color: NSColor) -> CSSColor {
    guard let color = color.usingColorSpace(.extendedSRGB) else { return CSSColor(r: 0, g: 0, b: 0) }
    return CSSColor(
      r: Double(color.redComponent), g: Double(color.greenComponent), b: Double(color.blueComponent), a: Double(color.alphaComponent))
  }
}
