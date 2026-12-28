import AppKit
import SwiftUI
import Synchronization

/// A CSS `box-shadow` in black. `shadow-xs/5` is `.xs.opacity(0.05)`.
struct BoxShadow: Hashable, Sendable {
  fileprivate struct Layer: Hashable, Sendable {
    let y, blur, spread, alpha: CGFloat
  }
  fileprivate let layers: [Layer]

  fileprivate init(_ layers: (y: CGFloat, blur: CGFloat, spread: CGFloat, alpha: CGFloat)...) {
    self.layers = layers.map { Layer(y: $0.y, blur: $0.blur, spread: $0.spread, alpha: $0.alpha) }
  }

  private init(layers: [Layer]) { self.layers = layers }

  static let xs2 = BoxShadow((1, 0, 0, 0.05))
  static let xs = BoxShadow((1, 2, 0, 0.05))
  static let sm = BoxShadow((1, 3, 0, 0.1), (1, 2, -1, 0.1))
  static let md = BoxShadow((4, 6, -1, 0.1), (2, 4, -2, 0.1))
  static let lg = BoxShadow((10, 15, -3, 0.1), (4, 6, -4, 0.1))
  static let xl = BoxShadow((20, 25, -5, 0.1), (8, 10, -6, 0.1))
  static let xl2 = BoxShadow((25, 50, -12, 0.25))
  /// `shadow-composer`; the dark one is `--shadow-composer-dark`.
  static let composer = BoxShadow((1, 2, 0, 0.05))
  static let composerDark = BoxShadow((14, 32, -18, 0.75))
  static let dialog = BoxShadow((24, 64, -24, 0.65))
  static let dialogDark = BoxShadow((24, 72, -20, 0.9))

  /// Menus, selects and popovers.
  static let popup = BoxShadow((16, 40, -18, 0.55))
  static let popupDark = BoxShadow((18, 44, -18, 0.8))

  /// Tailwind's `shadow-lg/5`: every layer at this opacity.
  func opacity(_ alpha: CGFloat) -> BoxShadow {
    BoxShadow(layers: layers.map { Layer(y: $0.y, blur: $0.blur, spread: $0.spread, alpha: alpha) })
  }

  /// How far it reaches past the box, on every side.
  fileprivate var outset: CGFloat { (layers.map { max(0, $0.blur + $0.spread + abs($0.y)) }.max() ?? 0).rounded(.up) }
  fileprivate var blur: CGFloat { layers.map(\.blur).max() ?? 0 }
}

/// A shadow as a stretchable picture, drawn once per shape: blurring live shapes costs a pass per
/// row in long lists, and SwiftUI's own shadow has no spread.
private enum ShadowImage {
  private struct Key: Hashable {
    let shadow: BoxShadow
    let radius: CGFloat
    let size: CGSize?
  }
  private struct Picture: @unchecked Sendable { let image: NSImage }
  private static let cache = Mutex<[Key: Picture]>([:])

  /// `size` is that of the box.
  static func image(_ shadow: BoxShadow, radius: CGFloat, size: CGSize) -> NSImage {
    // A box too small to stretch the middle of a picture gets one of its own size.
    let stretches = min(size.width, size.height) > 2 * corner(shadow, radius)
    let key = Key(shadow: shadow, radius: radius, size: stretches ? nil : size)
    if let known = cache.withLock({ $0[key] }) { return known.image }
    let image = draw(shadow, radius: radius, size: key.size)
    cache.withLock { $0[key] = Picture(image: image) }
    return image
  }

  private static func corner(_ shadow: BoxShadow, _ radius: CGFloat) -> CGFloat { (radius + shadow.blur).rounded(.up) }

  private static func draw(_ shadow: BoxShadow, radius: CGFloat, size: CGSize?) -> NSImage {
    let scale: CGFloat = 2
    let outset = shadow.outset
    let corner = corner(shadow, radius)
    let inner = size ?? CGSize(width: 2 * corner + 1, height: 2 * corner + 1)
    let bounds = CGRect(x: 0, y: 0, width: inner.width + 2 * outset, height: inner.height + 2 * outset)
    let context = CGContext(
      data: nil, width: Int((bounds.width * scale).rounded(.up)), height: Int((bounds.height * scale).rounded(.up)),
      bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    let box = CGRect(origin: CGPoint(x: outset, y: outset), size: inner)
    let shape = { (rect: CGRect, radius: CGFloat) in
      let radius = max(0, min(radius, rect.width / 2, rect.height / 2))
      return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    // CSS never paints a shadow under its own box, which matters under translucent ones.
    context.addRect(bounds)
    context.addPath(shape(box, radius))
    context.clip(using: .evenOdd)
    for layer in shadow.layers {
      context.saveGState()
      let color = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: layer.alpha)
      // The shape itself is drawn out of sight, so only its shadow lands here.
      let away = bounds.width * 4
      context.setShadow(
        offset: CGSize(width: away * scale, height: -layer.y * scale), blur: layer.blur * scale, color: color)
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      let rect = box.insetBy(dx: -layer.spread, dy: -layer.spread).offsetBy(dx: -away, dy: 0)
      context.addPath(shape(rect, radius + layer.spread))
      context.fillPath()
      context.restoreGState()
    }
    let image = NSImage(cgImage: context.makeImage()!, size: bounds.size)
    guard size == nil else { return image }
    let cap = outset + corner
    image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
    return image
  }
}

private struct ShadowView: View {
  let shadow: BoxShadow
  let radius: CGFloat

  var body: some View {
    let zoom = Zoom.shared.factor
    let shadow = zoom == 1 ? shadow : shadow.scaled(zoom)
    GeometryReader { box in
      if box.size.width > 0, box.size.height > 0 {
        let image = ShadowImage.image(shadow, radius: radius, size: box.size)
        let caps = image.capInsets
        Image(nsImage: image)
          .resizable(capInsets: EdgeInsets(top: caps.top, leading: caps.left, bottom: caps.bottom, trailing: caps.right))
          .frame(width: box.size.width + 2 * shadow.outset, height: box.size.height + 2 * shadow.outset)
          .offset(x: -shadow.outset, y: -shadow.outset)
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

extension BoxShadow {
  fileprivate func scaled(_ factor: CGFloat) -> BoxShadow {
    BoxShadow(
      layers: layers.map {
        Layer(y: $0.y * factor, blur: $0.blur * factor, spread: $0.spread * factor, alpha: $0.alpha)
      })
  }
}

/// `rounded-*`: circular corners, where SwiftUI's default ones are continuous curves.
func rounded(_ radius: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .circular) }

extension Theme {
  /// A CSS `1px` border: whole screen pixels, never less than one.
  static var borderWidth: CGFloat { max(1, (2 * pow(1.2, Zoom.shared.level)).rounded(.down)) / 2 }
}

extension View {
  /// `border bg-card rounded-lg shadow-sm` in one: fill, a border drawn inside the box, a shadow.
  func box(
    _ fill: Color, border: Color? = nil, radius: CGFloat = 0, shadow: BoxShadow? = nil
  ) -> some View {
    background {
      ZStack {
        if let shadow { ShadowView(shadow: shadow, radius: radius) }
        rounded(radius).fill(fill)
        if let border { rounded(radius).strokeBorder(border, lineWidth: Theme.borderWidth) }
      }
    }
  }

  /// A border alone, over the content.
  func outline(_ color: Color, radius: CGFloat = 0) -> some View {
    overlay { rounded(radius).strokeBorder(color, lineWidth: Theme.borderWidth).allowsHitTesting(false) }
  }

  /// `border-t`, `border-b`, `border-l` or `border-r`, inside the box.
  func divider(_ edge: Edge, _ color: Color = Theme.border) -> some View {
    overlay(alignment: Alignment(edge)) {
      let vertical = edge == .leading || edge == .trailing
      color.frame(width: vertical ? Theme.borderWidth : nil, height: vertical ? nil : Theme.borderWidth)
        .allowsHitTesting(false)
    }
  }

  func boxShadow(_ shadow: BoxShadow, radius: CGFloat = 0) -> some View {
    background { ShadowView(shadow: shadow, radius: radius) }
  }

  /// `inset-shadow-[0_1px_…]`: a line along the inside of the top edge (`y: 1`) or bottom edge (`y: -1`).
  func insetLine(_ color: Color, y: CGFloat = 1, radius: CGFloat = 0) -> some View {
    overlay {
      rounded(radius).subtracting(rounded(radius).offset(y: y * Theme.borderWidth)).fill(color)
        .allowsHitTesting(false)
    }
  }
}

extension Alignment {
  fileprivate init(_ edge: Edge) {
    self = switch edge {
    case .top: .top
    case .bottom: .bottom
    case .leading: .leading
    case .trailing: .trailing
    }
  }
}

/// The web's translucent surfaces. On its flat page they are a fixed color, painted as one here: a
/// live backdrop blur re-renders everything behind it on every scrolled frame.
enum GlassSurface {
  /// `surface-glass`, `dropdown-glass`, `dialog-glass`, `alert-glass` and the composer.
  case surface, dropdown, dialog, composer
  case alert(Color)

  fileprivate var fill: Color {
    switch self {
    case .surface, .dialog, .alert: Theme.background
    case .dropdown: Theme.popover
    case .composer: Theme.composerSurface
    }
  }

  fileprivate var opacity: Double {
    let glass = Double(ThemeStore.shared.glassOpacity) / 100
    return if case .dropdown = self { 0.18 + 0.82 * glass } else { glass }
  }

  fileprivate var border: Color? {
    switch self {
    case .surface, .alert: nil
    case .dropdown: Theme.dropdownBorder
    case .dialog: Theme.dialogBorder
    case .composer: Theme.composerOutline
    }
  }
}

private struct GlassBackground: View {
  @Environment(\.colorScheme) private var scheme
  let glass: GlassSurface
  let radius: CGFloat

  var body: some View {
    let dark = scheme == .dark
    ZStack {
      switch glass {
      case .dialog: ShadowView(shadow: dark ? .dialogDark : .dialog, radius: radius)
      case .composer where !dark: ShadowView(shadow: .composer, radius: radius)
      default: EmptyView()
      }
      if #available(macOS 26, *), ThemeStore.shared.selectedId == "liquid-glass" {
        Color.clear.glassEffect(.regular, in: rounded(radius))
      } else {
        rounded(radius).fill(Theme.background)
        rounded(radius).fill(glass.fill.opacity(glass.opacity))
      }
      if case .alert(let tint) = glass { rounded(radius).fill(tint.opacity(0.04)) }
    }
    .overlay {
      if let border = glass.border { rounded(radius).strokeBorder(border, lineWidth: Theme.borderWidth) }
    }
    .overlay {
      switch glass {
      case .dialog where dark: Color.clear.insetLine(.white.opacity(0.04), radius: radius)
      case .composer where dark:
        Color.clear.insetLine(Theme.composerHighlight, radius: max(0, radius - Theme.borderWidth)).padding(Theme.borderWidth)
      default: EmptyView()
      }
    }
  }
}

extension View {
  /// The `*-glass` classes: fill, border, shadow and highlight of a floating surface.
  func glass(_ surface: GlassSurface, radius: CGFloat) -> some View {
    background { GlassBackground(glass: surface, radius: radius) }.contentShape(rounded(radius))
  }
}
