import AppKit
import SwiftUI

/// `kbd.tsx`. `outline` draws a physical key, for a hint inside text.
struct WebKbd: View {
  enum Variant { case `default`, outline }
  let keys: String
  var variant = Variant.default

  init(_ keys: String, variant: Variant = .default) {
    self.keys = keys
    self.variant = variant
  }

  var body: some View {
    let side = Zoom.px(20)
    let shape = WebShape(radius: Zoom.px(4))
    Text(keys)
      .textStyle(.xs, .medium)
      .foregroundStyle(Theme.mutedForeground)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Zoom.px(variant == .outline ? 7 : 4))
      .frame(minWidth: side, minHeight: side, maxHeight: side)
      .background {
        if variant == .outline {
          // `border border-b-2`: the lower edge is twice as thick.
          WebKeyEdge(shape: shape).fill(Theme.foreground.opacity(0.15))
        } else {
          shape.fill(Theme.foreground.opacity(0.07))
        }
      }
      .accessibilityLabel(keys)
  }
}

/// Several keys side by side.
struct WebKbdGroup: View {
  let keys: [String]

  init(_ keys: String...) { self.keys = keys }

  var body: some View {
    HStack(spacing: Zoom.px(4)) { ForEach(Array(keys.enumerated()), id: \.offset) { WebKbd($0.element) } }
  }
}

private struct WebKeyEdge: Shape {
  let shape: WebShape

  func path(in rect: CGRect) -> Path {
    let inside = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - 1)
    return shape.path(in: rect).subtracting(shape.inset(by: 1).path(in: inside))
  }
}

/// `max-w-*` on a box as wide as its content: never wider than `limit` or the room there is. Without a limit it keeps its ideal size.
struct WebMaxWidth: ViewModifier {
  let limit: CGFloat?

  func body(content: Content) -> some View {
    if let limit { Hug(limit: Zoom.px(limit)) { content } } else { content.fixedSize() }
  }

  private struct Hug: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      guard let view = subviews.first else { return .zero }
      let ideal = view.sizeThatFits(.unspecified)
      let width = min(ideal.width, limit, max(0, proposal.width ?? .infinity))
      return width < ideal.width ? CGSize(width: width, height: view.sizeThatFits(.init(width: width, height: nil)).height) : ideal
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
  }
}

/// `badge.tsx`: `WebBadge("Beta", variant: .info, size: .sm)`.
struct WebBadge: View {
  enum Variant: Equatable {
    case `default`, destructive, error, info, outline, secondary, success, warning
    /// An issue or pull request label in its own color.
    case label(Color)
  }

  enum Size {
    case control, `default`, lg, sm

    fileprivate var metrics: (height: CGFloat, padding: CGFloat, text: CGFloat, radius: CGFloat) {
      switch self {
      case .control: (24, 8, 12, 8)
      case .default: (18, 4, 12, 4)
      case .lg: (22, 6, 14, 4)
      case .sm: (16, 4, 10, 4)
      }
    }
  }

  let title: String
  var icon: Lucide?
  var variant = Variant.default
  var size = Size.default
  /// `max-w-*`: a longer title is cut, also where there is less room.
  var maxWidth: CGFloat?
  /// A count after the title, never cut.
  var trailing: String?
  @Environment(\.colorScheme) private var scheme

  init(
    _ title: String, icon: Lucide? = nil, variant: Variant = .default, size: Size = .default, maxWidth: CGFloat? = nil,
    trailing: String? = nil
  ) {
    (self.title, self.icon, self.variant, self.size, self.maxWidth) = (title, icon, variant, size, maxWidth)
    self.trailing = trailing
  }

  var body: some View {
    let metrics = size.metrics
    let height = Zoom.px(metrics.height)
    let (fill, text) = colors
    let shape = WebShape(radius: Zoom.px(metrics.radius))
    HStack(spacing: Zoom.px(4)) {
      if let icon { Icon(icon, size: 12).opacity(0.8) }
      if !title.isEmpty { Text(title).lineLimit(1).textStyle(.px(metrics.text), .medium) }
      if let trailing { Text(trailing).textStyle(.px(metrics.text), .medium).fixedSize() }
    }
    .foregroundStyle(text)
    .padding(.horizontal, Zoom.px(metrics.padding))
    .frame(minWidth: height, minHeight: height, maxHeight: height)
    .background {
      shape.fill(fill)
      if variant == .outline { shape.strokeBorder(Theme.input) }
    }
    .modifier(WebMaxWidth(limit: maxWidth))
  }

  private var colors: (Color, Color) {
    let dark = scheme == .dark
    let tint = dark ? 0.16 : 0.08
    return switch variant {
    case .default: (Theme.primary, Theme.primaryForeground)
    case .destructive: (Theme.destructive, .white)
    case .error: (Theme.destructive.opacity(tint), Theme.destructiveForeground)
    case .info: (Theme.info.opacity(tint), Theme.infoForeground)
    case .outline: (dark ? Theme.input.opacity(0.32) : Theme.background, Theme.foreground)
    case .secondary: (Theme.secondary, Theme.secondaryForeground)
    case .success: (Theme.success.opacity(tint), Theme.successForeground)
    case .warning: (Theme.warning.opacity(tint), Theme.warningForeground)
    case .label(let color):
      (color.opacity(dark ? 0.12 : 0.08), Theme.foreground.mix(with: color, by: dark ? 0.45 : 0.3, in: .device))
    }
  }
}

/// `separator.tsx`.
struct WebSeparator: View {
  var axis = Axis.horizontal
  var color = Theme.border

  init(_ axis: Axis = .horizontal, color: Color = Theme.border) { (self.axis, self.color) = (axis, color) }

  var body: some View {
    Rectangle().fill(color).frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
      .accessibilityHidden(true)
  }
}

/// `spinner.tsx`: turns in Core Animation, so it costs the app nothing per frame.
/// Without a color it takes the button's or menu item's around it.
struct WebSpinner: View {
  /// The web's xs, sm, md and lg are 12, 14, 16 and 20.
  var size: CGFloat = 16
  var color: Color?
  @Environment(\.webCurrentColor) private var current

  init(size: CGFloat = 16, color: Color? = nil) { (self.size, self.color) = (size, color) }

  var body: some View {
    let side = Zoom.px(size)
    WebTurningIcon(glyph: .loaderCircle, color: NSColor(color ?? current ?? Theme.foreground), turning: true)
      .frame(width: side, height: side)
      .accessibilityElement()
      .accessibilityLabel("Loading")
  }
}

/// `refresh-icon.tsx`: the refresh arrows, turning while something reloads.
struct WebRefreshIcon: View {
  let refreshing: Bool
  var size: CGFloat = 14
  var color: Color?
  @Environment(\.webCurrentColor) private var current

  var body: some View {
    let side = Zoom.px(size)
    WebTurningIcon(glyph: .refreshCw, color: NSColor(color ?? current ?? Theme.foreground), turning: refreshing)
      .frame(width: side, height: side)
  }
}

private struct WebTurningIcon: NSViewRepresentable {
  let glyph: Lucide
  let color: NSColor
  let turning: Bool

  func makeNSView(context: Context) -> TurningView { TurningView() }
  func updateNSView(_ view: TurningView, context: Context) { view.show(glyph, color: color, turning: turning) }

  final class TurningView: NSView {
    private let shape = CAShapeLayer()
    private var color = NSColor.labelColor
    private var turning = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.addSublayer(shape)
      shape.actions = ["fillColor": NSNull(), "position": NSNull(), "bounds": NSNull(), "transform": NSNull()]
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ glyph: Lucide, color: NSColor, turning: Bool) {
      shape.path = LucideShape.ink(glyph, strokeWidth: 1.75, filled: false)
      self.color = color
      self.turning = turning
      needsDisplay = true
      turn()
    }

    override func updateLayer() { shape.fillColor = color.cgColor }

    override func layout() {
      super.layout()
      shape.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
      shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
      layer?.sublayerTransform = CATransform3DIdentity
      shape.contentsScale = window?.backingScaleFactor ?? 2
      let scale = bounds.width / 24
      shape.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    /// Core Animation drops running animations when a view leaves its window.
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      turn()
    }

    private func turn() {
      guard turning, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
        shape.removeAnimation(forKey: "turn")
        return
      }
      guard shape.animation(forKey: "turn") == nil else { return }
      let spin = CABasicAnimation(keyPath: "transform.rotation.z")
      spin.byValue = CGFloat.pi * 2
      spin.duration = 1
      spin.repeatCount = .infinity
      shape.add(spin, forKey: "turn")
    }
  }
}

/// `skeleton.tsx`: give it a frame. The bar breathes in a few steps, in Core Animation.
struct WebSkeleton: View {
  enum Form { case block, card, pill }
  var form = Form.block

  init(_ form: Form = .block) { self.form = form }

  var body: some View {
    SkeletonBar(color: NSColor(Theme.mutedForeground.opacity(0.15)), radius: form == .pill ? 999 : Zoom.px(form == .card ? 8 : 4))
      .accessibilityHidden(true)
  }

  private struct SkeletonBar: NSViewRepresentable {
    let color: NSColor
    let radius: CGFloat

    func makeNSView(context: Context) -> Bar { Bar() }
    func updateNSView(_ view: Bar, context: Context) {
      (view.color, view.radius) = (color, radius)
      view.needsDisplay = true
      view.needsLayout = true
    }
  }

  private final class Bar: NSView {
    var color = NSColor.clear
    var radius: CGFloat = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }

    override func layout() {
      super.layout()
      layer?.cornerRadius = min(radius, bounds.height / 2)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      layer?.removeAnimation(forKey: "breathe")
      guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
      // `@keyframes skeleton`: four steps down, a hold, four steps back.
      let breathe = CAKeyframeAnimation(keyPath: "opacity")
      breathe.calculationMode = .discrete
      breathe.values = [1, 0.8875, 0.775, 0.6625, 0.55, 0.6625, 0.775, 0.8875]
      breathe.keyTimes = [0, 0.44, 0.46, 0.48, 0.5, 0.94, 0.96, 0.98, 1]
      breathe.duration = 2.4
      breathe.repeatCount = .infinity
      layer?.add(breathe, forKey: "breathe")
    }
  }
}
