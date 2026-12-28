import SwiftUI

/// `components/ui/button.tsx` variants.
enum WebButtonVariant {
  case `default`, destructive, destructiveOutline, ghost, ghostMuted, ghostDestructive, ghostWarning, glass, link
  case mediaAction, mediaClose, outline, overlay, secondary, warningOutline
}

/// `components/ui/button.tsx` sizes, as the desktop window shows them.
enum WebButtonSize {
  case compact, `default`, lg, micro, multiline, sm, smPill, smMultiline, touch, xl, xs, xsMultiline, xsPill
  case icon, iconLg, iconMicro, iconTiny, iconSm, iconSmPill, iconXl, iconXs, iconXsPill

  struct Metrics {
    var height: CGFloat = 32
    var padding: CGFloat = 12
    var gap: CGFloat = 8
    var text: CGFloat = 14
    var icon: CGFloat = 16
    var radius: CGFloat = 8
    var iconOnly = false
    /// Grows with wrapped text, with this much room above and below it.
    var multiline: CGFloat?
  }

  var metrics: Metrics {
    switch self {
    case .default: Metrics()
    case .compact: Metrics(height: 28, padding: 8, gap: 6, radius: 6)
    case .lg: Metrics(height: 36, padding: 14)
    case .micro: Metrics(height: 20, padding: 6, gap: 6, text: 11, icon: 12, radius: 4)
    case .multiline: Metrics(multiline: 6)
    case .sm: Metrics(height: 28, padding: 10, gap: 6)
    case .smPill: Metrics(height: 28, padding: 11, gap: 6, radius: 999)
    case .smMultiline: Metrics(height: 28, padding: 10, gap: 6, multiline: 4)
    case .touch: Metrics(height: 44, padding: 16, gap: 6)
    case .xl: Metrics(height: 40, padding: 16, text: 16, icon: 18)
    case .xs: Metrics(height: 24, padding: 8, gap: 6, text: 12, icon: 14)
    case .xsMultiline: Metrics(height: 24, padding: 8, gap: 6, text: 12, icon: 14, multiline: 4)
    case .xsPill: Metrics(height: 20, padding: 8, gap: 4, text: 12, icon: 14, radius: 999)
    case .icon: Metrics(iconOnly: true)
    case .iconLg: Metrics(height: 36, iconOnly: true)
    case .iconMicro: Metrics(height: 20, icon: 12, radius: 4, iconOnly: true)
    case .iconTiny: Metrics(height: 16, icon: 12, iconOnly: true)
    case .iconSm: Metrics(height: 28, iconOnly: true)
    case .iconSmPill: Metrics(height: 28, radius: 999, iconOnly: true)
    case .iconXl: Metrics(height: 40, icon: 18, iconOnly: true)
    case .iconXs: Metrics(height: 24, icon: 14, iconOnly: true)
    case .iconXsPill: Metrics(height: 20, icon: 14, radius: 999, iconOnly: true)
    }
  }
}

extension WebButtonVariant {
  /// `--control-icon-color`: outline, ghost and glass buttons draw their icon muted, the rest in the text color.
  var iconColor: Color? {
    switch self {
    case .ghost, .glass, .outline: Theme.mutedForeground
    default: nil
    }
  }

  fileprivate struct Look {
    var fill = Color.clear
    var border: Color?
    var text = Theme.foreground
    /// The colored shadow under a filled button.
    var glow: Color?
    /// Drawn as `WebControlSurface`.
    var surface = false
  }

  /// `active` is hovered, pressed or open.
  fileprivate func look(active: Bool, dark: Bool) -> Look {
    switch self {
    case .default:
      Look(fill: Theme.primary.opacity(active ? 0.9 : 1), border: Theme.primary, text: Theme.primaryForeground, glow: Theme.primary)
    case .destructive:
      Look(fill: Theme.destructive.opacity(active ? 0.9 : 1), border: Theme.destructive, text: .white, glow: Theme.destructive)
    case .destructiveOutline:
      Look(
        fill: active ? Theme.destructive.opacity(0.04) : dark ? Theme.input.opacity(0.32) : Theme.popover,
        border: active ? Theme.destructive.opacity(0.32) : Theme.input, text: Theme.destructiveForeground, surface: true)
    case .outline:
      Look(
        fill: dark ? Theme.input.opacity(active ? 0.64 : 0.32) : active ? Theme.accent.opacity(0.5) : Theme.popover,
        border: Theme.input, surface: true)
    case .warningOutline:
      Look(
        fill: active ? Theme.warning.opacity(dark ? 0.24 : 0.16) : Theme.warningSurface,
        border: Theme.warning.opacity(active ? 0.4 : 0.32), text: Theme.warningForeground)
    case .ghost: Look(fill: active ? Theme.accent : .clear)
    case .ghostMuted: Look(fill: active ? Theme.accent : .clear, text: active ? Theme.foreground : Theme.mutedForeground)
    case .ghostDestructive: Look(fill: active ? Theme.accent : .clear, text: active ? Theme.destructive : Theme.mutedForeground)
    case .ghostWarning:
      Look(fill: active ? Theme.warning.opacity(0.24) : .clear, text: Theme.warningForeground.opacity(active ? 1 : 0.64))
    case .glass: Look(fill: Theme.background.opacity(0.8), border: Theme.border.opacity(active ? 1 : 0.6))
    case .link: Look()
    case .mediaAction: Look(fill: active ? .white.opacity(0.1) : .clear, text: .white.opacity(active ? 1 : 0.9))
    case .mediaClose: Look(fill: .black.opacity(active ? 0.8 : 0.65), border: .white.opacity(0.2), text: .white)
    case .overlay: Look(fill: .black.opacity(active ? 0.9 : 0.7), text: .white.opacity(0.65))
    case .secondary: Look(fill: Theme.secondary.opacity(active ? 0.9 : 1), text: Theme.secondaryForeground)
    }
  }
}

/// The web's `<Button variant size>`: `.buttonStyle(.web(.outline, size: .sm))`.
/// For a plain title or icon use `WebButton`, which also sizes and colors the icon.
struct WebButtonStyle: ButtonStyle {
  var variant = WebButtonVariant.default
  var size = WebButtonSize.default
  /// `data-pressed`: the hover look held, as for a toggled button.
  var pressed = false
  /// The width a full-width button fills; the background follows the label otherwise.
  var fill = false

  func makeBody(configuration: Configuration) -> some View {
    WebButtonBody(style: self, label: configuration.label, down: configuration.isPressed)
  }
}

extension ButtonStyle where Self == WebButtonStyle {
  static func web(
    _ variant: WebButtonVariant = .default, size: WebButtonSize = .default, pressed: Bool = false, fill: Bool = false
  ) -> WebButtonStyle {
    WebButtonStyle(variant: variant, size: size, pressed: pressed, fill: fill)
  }
}

private struct WebButtonBody<Label: View>: View {
  let style: WebButtonStyle
  let label: Label
  let down: Bool
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.isFocused) private var focused
  @Environment(\.colorScheme) private var scheme
  @Environment(\.webPopupOpen) private var popupOpen
  @Environment(\.webJoin) private var join

  var body: some View {
    let metrics = style.size.metrics
    let variant = style.variant
    let held = style.pressed || popupOpen == true
    let active = held || enabled && (hovering || down)
    let look = variant.look(active: active, dark: scheme == .dark)
    let shape = WebShape(radius: variant == .glass ? 999 : Zoom.px(metrics.radius), join: join)
    let height = Zoom.px(metrics.height)
    label
      .font(.scaled(metrics.text, weight: .medium))
      .foregroundStyle(look.text)
      .environment(\.webCurrentColor, look.text)
      .underline(variant == .link && active)
      .lineLimit(metrics.multiline == nil ? 1 : nil)
      .padding(.leading, metrics.iconOnly ? 0 : Zoom.px(metrics.padding) - (join.hasLeading ? 1 : 0))
      .padding(.trailing, metrics.iconOnly ? 0 : Zoom.px(metrics.padding) - (join.hasTrailing ? 1 : 0))
      .padding(.vertical, Zoom.px(metrics.multiline ?? 0))
      .frame(minWidth: metrics.iconOnly ? height : nil, maxWidth: style.fill ? .infinity : nil, minHeight: height)
      .frame(width: metrics.iconOnly && !style.fill ? height : nil, height: metrics.multiline == nil ? height : nil)
      .background { background(look, shape: shape, raised: enabled && !down && !held) }
      .overlay {
        if focused {
          variant == .default ? WebFocusRing(shape: shape, color: Theme.primaryForeground, gap: Theme.ring) : WebFocusRing(shape: shape)
        }
      }
      .contentShape(Rectangle())
      .webDisabled(!enabled)
      .scaleEffect(down && popupOpen == nil ? 0.97 : 1)
      .animation(.easeInOut(duration: 0.15), value: down)
      .onHover { hovering = $0 }
      .webPointer()
      .focusEffectDisabled()
  }

  @ViewBuilder private func background(_ look: WebButtonVariant.Look, shape: WebShape, raised: Bool) -> some View {
    if look.surface {
      WebControlSurface(shape: shape, fill: look.fill, border: look.border, raised: raised)
    } else if look.border != nil || look.fill != .clear {
      ZStack {
        shape.fill(look.fill).shadow(color: shadow(look, raised: raised), radius: style.variant == .glass ? 1.5 : 1, y: 1)
        if let border = look.border { WebBorder(shape: shape, color: border) }
        if look.glow != nil, enabled {
          WebEdgeLine(shape: shape, offset: 1, inside: true).fill(raised ? .white.opacity(0.16) : .black.opacity(0.08))
        }
      }
    }
  }

  private func shadow(_ look: WebButtonVariant.Look, raised: Bool) -> Color {
    if let glow = look.glow { return glow.opacity(raised ? 0.24 : 0) }
    guard scheme == .light else { return .clear }
    switch style.variant {
    case .glass: return .black.opacity(0.1)
    case .warningOutline: return .black.opacity(raised ? 0.05 : 0)
    default: return .clear
    }
  }
}

/// A button with a title, an icon or both, laid out as the web's:
/// `WebButton("Archive", icon: .archive, variant: .outline, size: .sm) { … }` and
/// `WebButton(icon: .x, label: "Close", variant: .ghost, size: .iconSm) { … }`.
struct WebButton: View {
  private let title: String?
  private let label: String
  private let icon: Lucide?
  private let trailingIcon: Lucide?
  private let iconSize: CGFloat?
  private let style: WebButtonStyle
  /// Shows a spinner in the icon's place.
  private let loading: Bool
  private let action: () -> Void

  init(
    _ title: String, icon: Lucide? = nil, trailingIcon: Lucide? = nil, variant: WebButtonVariant = .default,
    size: WebButtonSize = .default, pressed: Bool = false, loading: Bool = false, fill: Bool = false,
    action: @escaping () -> Void
  ) {
    self.title = title
    label = title
    self.icon = icon
    self.trailingIcon = trailingIcon
    iconSize = nil
    self.loading = loading
    self.action = action
    style = WebButtonStyle(variant: variant, size: size, pressed: pressed, fill: fill)
  }

  init(
    icon: Lucide, label: String, variant: WebButtonVariant = .ghost, size: WebButtonSize = .icon,
    iconSize: CGFloat? = nil, pressed: Bool = false, loading: Bool = false, action: @escaping () -> Void
  ) {
    title = nil
    self.label = label
    self.icon = icon
    trailingIcon = nil
    self.iconSize = iconSize
    self.loading = loading
    self.action = action
    style = WebButtonStyle(variant: variant, size: size, pressed: pressed)
  }

  var body: some View {
    Button(action: action) {
      WebButtonLabel(
        title: title, icon: icon, trailingIcon: trailingIcon, variant: style.variant, size: style.size,
        iconSize: iconSize, loading: loading)
    }
    .buttonStyle(style)
    .accessibilityLabel(label)
  }
}

/// The inside of a `WebButton`, for a `Button`, `WebMenu` or `WebPopover` trigger that sets its own style.
struct WebButtonLabel: View {
  var title: String?
  var icon: Lucide?
  var trailingIcon: Lucide?
  var variant = WebButtonVariant.outline
  var size = WebButtonSize.default
  var iconSize: CGFloat?
  var loading = false

  var body: some View {
    let metrics = size.metrics
    let side = iconSize ?? metrics.icon
    HStack(spacing: Zoom.px(metrics.gap)) {
      if loading { WebSpinner(size: side).webIconInset() } else if let icon { glyph(icon, side) }
      if let title { Text(title).textStyle(.px(metrics.text), .medium) }
      if let trailingIcon { glyph(trailingIcon, side) }
    }
  }

  @ViewBuilder private func glyph(_ icon: Lucide, _ side: CGFloat) -> some View {
    if let color = variant.iconColor {
      Icon(icon, size: side).foregroundStyle(color).webIconInset()
    } else {
      Icon(icon, size: side).webIconInset()
    }
  }
}

/// `InlineButton`: underlined text on hover, for actions inside a sentence.
struct WebInlineButtonStyle: ButtonStyle {
  enum Tone { case `default`, muted, destructive }
  var tone = Tone.default

  func makeBody(configuration: Configuration) -> some View { InlineBody(tone: tone, label: configuration.label) }

  private struct InlineBody<Label: View>: View {
    let tone: Tone
    let label: Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      label.fontWeight(.medium).underline(hovering && enabled)
        .foregroundStyle(color)
        .opacity(enabled ? 1 : 0.64)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .webPointer()
    }

    private var color: Color {
      switch tone {
      case .default: Theme.foreground
      case .muted: hovering ? Theme.foreground : Theme.mutedForeground
      case .destructive: Theme.destructive.opacity(hovering ? 1 : 0.8)
      }
    }
  }
}

extension ButtonStyle where Self == WebInlineButtonStyle {
  static func webInline(_ tone: WebInlineButtonStyle.Tone = .default) -> WebInlineButtonStyle { WebInlineButtonStyle(tone: tone) }
}

/// `components/ui/group.tsx`: buttons joined into one, with a line between them. Its direct children are the parts.
struct WebButtonGroup<Content: View>: View {
  private let content: Content

  // Joining sets each part's environment, which `Group(subviews:)` cannot do.
  init<each Part: View>(@ViewBuilder parts: () -> TupleView<(repeat each Part)>)
  where Content == TupleView<(repeat WebGroupPart<each Part>)> {
    let parts = parts().value
    var count = 0
    repeat ((each parts, count += 1).1)
    var index = -1
    func join<One: View>(_ part: One) -> WebGroupPart<One> {
      index += 1
      return WebGroupPart(part: part, join: WebJoin(index, of: count))
    }
    content = TupleView((repeat join(each parts)))
  }

  var body: some View { HStack(spacing: 0) { content }.fixedSize() }
}

struct WebGroupPart<Part: View>: View {
  let part: Part
  let join: WebJoin

  var body: some View {
    if join.hasLeading { WebGroupSeparator() }
    part.environment(\.webJoin, join)
  }
}

private struct WebGroupSeparator: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      Theme.input
      if scheme == .dark { Theme.input.opacity(0.32) }
    }
    .frame(width: 1)
  }
}
