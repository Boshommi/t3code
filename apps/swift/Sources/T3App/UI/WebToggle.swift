import SwiftUI

/// A press area without a look, for rows, tiles and other semantic buttons that draw themselves.
struct WebBareButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.contentShape(Rectangle()).webPointer().focusEffectDisabled()
  }
}

extension ButtonStyle where Self == WebBareButtonStyle {
  static var webBare: WebBareButtonStyle { WebBareButtonStyle() }
}

// MARK: - Toggle (toggle.tsx)

enum WebToggleVariant { case `default`, pill, ghost, outline, segmented }

enum WebToggleSize {
  case compact, `default`, lg, segmented, sm, xs

  fileprivate var metrics: (height: CGFloat, padding: CGFloat, radius: CGFloat) {
    switch self {
    case .compact: (28, 4, 6)
    case .default: (32, 8, 8)
    case .lg: (36, 10, 8)
    case .segmented: (24, 11, 6)
    case .sm: (28, 6, 8)
    case .xs: (24, 4, 6)
    }
  }
}

/// A button that stays pressed: `WebToggle("Wrap", icon: .wrapText, isOn: $wrap, variant: .outline)`.
struct WebToggle: View {
  private let title: String?
  private let label: String
  private let icon: Lucide?
  private var iconSize: CGFloat = 16
  @Binding private var isOn: Bool
  private let variant: WebToggleVariant
  private let size: WebToggleSize

  init(
    _ title: String, icon: Lucide? = nil, isOn: Binding<Bool>, variant: WebToggleVariant = .default,
    size: WebToggleSize = .default
  ) {
    (self.title, label, self.icon) = (title, title, icon)
    _isOn = isOn
    (self.variant, self.size) = (variant, size)
  }

  init(
    icon: Lucide, label: String, isOn: Binding<Bool>, variant: WebToggleVariant = .default,
    size: WebToggleSize = .default, iconSize: CGFloat = 16
  ) {
    self.iconSize = iconSize
    (title, self.label, self.icon) = (nil, label, icon)
    _isOn = isOn
    (self.variant, self.size) = (variant, size)
  }

  var body: some View {
    Button { isOn.toggle() } label: {
      HStack(spacing: Zoom.px(8)) {
        if let icon { Icon(icon, size: iconSize).opacity(0.8).webIconInset() }
        if let title { Text(title).textStyle(.sm, variant == .pill ? .regular : .medium) }
      }
    }
    .buttonStyle(ToggleLook(isOn: isOn, variant: variant, size: size))
    .accessibilityLabel(label)
    .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
  }

  private struct ToggleLook: ButtonStyle {
    let isOn: Bool
    let variant: WebToggleVariant
    let size: WebToggleSize

    func makeBody(configuration: Configuration) -> some View {
      Look(style: self, label: configuration.label, down: configuration.isPressed)
    }
  }

  private struct Look<Label: View>: View {
    let style: ToggleLook
    let label: Label
    let down: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorScheme) private var scheme
    @Environment(\.webJoin) private var join
    @Environment(\.webFill) private var fill

    var body: some View {
      let metrics = style.size.metrics
      let variant = style.variant
      let shape = WebShape(radius: variant == .pill ? 999 : Zoom.px(metrics.radius), join: join)
      let height = Zoom.px(metrics.height)
      label
        .foregroundStyle(text)
        .lineLimit(1)
        .padding(.leading, Zoom.px(variant == .pill ? 13 : metrics.padding) - (join.hasLeading ? 1 : 0))
        .padding(.trailing, Zoom.px(variant == .pill ? 13 : metrics.padding) - (join.hasTrailing ? 1 : 0))
        .frame(minWidth: style.size == .segmented ? nil : height, maxWidth: fill ? .infinity : nil, minHeight: height, maxHeight: height)
        .background { background(shape) }
        .overlay { if focused { WebFocusRing(shape: shape) } }
        .contentShape(Rectangle())
        .webDisabled(!enabled && variant != .ghost)
        .onHover { hovering = $0 }
        .webPointer()
        .focusEffectDisabled()
    }

    private var hovered: Bool { hovering && enabled }

    private var text: Color {
      switch style.variant {
      case .pill: style.isOn ? Theme.foreground : Theme.mutedForeground
      case .segmented: style.isOn || hovered ? Theme.foreground : Theme.mutedForeground
      case .ghost: enabled ? Theme.foreground : Theme.mutedForeground
      case .default, .outline: Theme.foreground
      }
    }

    @ViewBuilder private func background(_ shape: WebShape) -> some View {
      let dark = scheme == .dark
      switch style.variant {
      case .outline:
        WebControlSurface(
          shape: shape,
          fill: dark
            ? Theme.input.opacity(style.isOn ? 1 : hovered ? 0.64 : 0.32)
            : style.isOn ? Theme.input.opacity(0.64) : hovered ? Theme.accent : Theme.background,
          raised: enabled && !style.isOn && !down)
      case .segmented:
        if style.isOn {
          shape.fill(dark ? Theme.input.opacity(0.72) : Theme.background)
            .shadow(color: .black.opacity(dark ? 0 : 0.1), radius: 1, y: 1)
        } else if hovered {
          shape.fill(dark ? Theme.input.opacity(0.32) : Theme.background.opacity(0.55))
        }
      case .ghost: if style.isOn || hovered { shape.fill(Theme.accent) }
      case .default, .pill:
        if style.isOn { shape.fill(Theme.input.opacity(0.64)) } else if hovered { shape.fill(Theme.accent) }
      }
    }
  }
}

/// One choice of a `WebToggleGroup`, `WebRadioGroup`, `WebSelect` or `WebCombobox`.
struct WebOption<Value: Hashable>: Identifiable {
  let value: Value
  let title: String
  var icon: Lucide?
  /// Muted text at the row's end in menus.
  var detail: String?
  /// A second, muted line.
  var description: String?
  var disabled = false
  /// The browser's `title`, on the options of a `WebToggleGroup`.
  var help = ""

  init(
    _ value: Value, _ title: String, icon: Lucide? = nil, detail: String? = nil, description: String? = nil,
    disabled: Bool = false, help: String = ""
  ) {
    self.help = help
    (self.value, self.title, self.icon) = (value, title, icon)
    (self.detail, self.description, self.disabled) = (detail, description, disabled)
  }

  var id: Value { value }
}

/// `toggle-group.tsx`: one of several, in the segmented look unless told otherwise.
struct WebToggleGroup<Value: Hashable>: View {
  @Binding var selection: Value
  let options: [WebOption<Value>]
  var variant = WebToggleVariant.segmented
  var size: WebToggleSize?
  /// Shows only the icons; the titles stay as accessibility labels.
  var iconsOnly = false
  /// The options share the width offered.
  var fill = false

  var body: some View {
    let size = size ?? (variant == .segmented ? .segmented : .default)
    HStack(spacing: variant == .outline ? 0 : Zoom.px(2)) {
      ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
        if variant == .outline, index > 0 { Rectangle().fill(Theme.input).frame(width: 1) }
        toggle(option, size: size)
          .disabled(option.disabled)
          .help(option.help)
          .environment(\.webJoin, variant == .outline ? WebJoin(index, of: options.count) : .none)
      }
    }
    .padding(variant == .segmented ? Zoom.px(2) : 0)
    .background { if variant == .segmented { WebShape(radius: Zoom.px(8)).fill(Theme.input.opacity(0.4)) } }
    .environment(\.webFill, fill)
    .fixedSize(horizontal: !fill, vertical: true)
  }

  @ViewBuilder private func toggle(_ option: WebOption<Value>, size: WebToggleSize) -> some View {
    let isOn = Binding { selection == option.value } set: { _ in selection = option.value }
    if iconsOnly, let icon = option.icon {
      WebToggle(icon: icon, label: option.title, isOn: isOn, variant: variant, size: size)
    } else {
      WebToggle(option.title, icon: option.icon, isOn: isOn, variant: variant, size: size)
    }
  }
}

// MARK: - Switch, checkbox, radio

/// `switch.tsx`. `mixed` shows the thumb in the middle, when several things disagree.
struct WebSwitch: View {
  enum Size { case `default`, sm }

  @Binding var isOn: Bool
  var label = ""
  var size = Size.default
  var mixed = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button { isOn.toggle() } label: { WebSwitchMark(isOn: isOn, thumb: size == .sm ? 14 : 16, mixed: mixed) }
      .buttonStyle(.webBare)
      .webDisabled(!enabled)
      .accessibilityRepresentation { Toggle(label, isOn: $isOn).toggleStyle(.switch) }
  }
}

/// The switch's drawing alone, for a row that is itself the button.
struct WebSwitchMark: View {
  let isOn: Bool
  /// `--thumb-size`.
  var thumb: CGFloat = 16
  var mixed = false
  var inset: CGFloat = 2
  var thumbColor: Color?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isFocused) private var focused

  var body: some View {
    let on = isOn && !mixed
    let side = Zoom.px(thumb + 2 - inset * 2)
    let travel = Zoom.px(thumb - 4)
    ZStack(alignment: .leading) {
      Capsule().fill(on ? Theme.primary : Theme.input)
      if focused {
        on
          ? WebFocusRing(shape: WebShape(radius: 999), color: Theme.primaryForeground, gap: Theme.ring)
          : WebFocusRing(shape: WebShape(radius: 999))
      }
      Circle().fill(thumbColor ?? (on || scheme == .light ? Theme.background : Theme.mutedForeground))
        .frame(width: side, height: side)
        .opacity(mixed ? 0.7 : 1)
        .offset(x: Zoom.px(inset) + (mixed ? travel / 2 : on ? travel : 0))
    }
    .frame(width: Zoom.px(thumb * 2 - 2), height: Zoom.px(thumb + 2))
    .animation(.easeInOut(duration: 0.15), value: isOn)
  }
}

/// The checkbox's drawing alone, for a row that is itself the button. `nil` is indeterminate.
struct WebCheckboxMark: View {
  let isOn: Bool?
  var invalid = false

  static let check: [CGPoint] = [.init(x: 5.252, y: 12.7), .init(x: 10.2, y: 18.63), .init(x: 18.748, y: 5.37)]
  private static let dash: [CGPoint] = [.init(x: 5.252, y: 12), .init(x: 18.748, y: 12)]

  var body: some View {
    let side = Zoom.px(16)
    ZStack {
      let shape = WebShape(radius: Zoom.px(4))
      if isOn == true {
        shape.fill(Theme.primary)
      } else {
        WebControlSurface(
          shape: shape, border: invalid ? Theme.destructive.opacity(0.36) : Theme.foreground.opacity(0.55), raised: !invalid)
      }
      if isOn != false {
        WebPolyline(points: isOn == true ? Self.check : Self.dash, width: 3)
          .fill(isOn == true ? Theme.primaryForeground : Theme.foreground)
          .frame(width: Zoom.px(12), height: Zoom.px(12))
      }
    }
    .frame(width: side, height: side)
  }
}

/// A round-capped line on the 24-unit icon grid, for the marks that are not Lucide icons.
struct WebPolyline: Shape {
  let points: [CGPoint]
  let width: CGFloat

  func path(in rect: CGRect) -> Path {
    let scale = rect.width / 24
    var path = Path()
    path.addLines(points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) })
    return path.strokedPath(StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round))
  }
}

/// `checkbox.tsx`, with an optional title beside it.
struct WebCheckbox: View {
  private let title: String?
  @Binding private var isOn: Bool
  private let indeterminate: Bool
  @Environment(\.isEnabled) private var enabled

  init(_ title: String? = nil, isOn: Binding<Bool>, indeterminate: Bool = false) {
    self.title = title
    _isOn = isOn
    self.indeterminate = indeterminate
  }

  var body: some View {
    Button { isOn.toggle() } label: {
      HStack(spacing: Zoom.px(8)) {
        WebCheckboxMark(isOn: indeterminate ? nil : isOn)
        if let title { Text(title).textStyle(.sm).foregroundStyle(Theme.foreground) }
      }
    }
    .buttonStyle(.webBare)
    .webDisabled(!enabled)
    .accessibilityRepresentation { Toggle(title ?? "", isOn: $isOn).toggleStyle(.checkbox) }
  }
}

struct WebRadioMark: View {
  let isOn: Bool

  var body: some View {
    let side = Zoom.px(16)
    ZStack {
      if isOn {
        Circle().fill(Theme.primary)
        Circle().fill(Theme.primaryForeground).frame(width: Zoom.px(6), height: Zoom.px(6))
      } else {
        WebControlSurface(shape: WebShape(radius: 999), border: Theme.foreground.opacity(0.55))
      }
    }
    .frame(width: side, height: side)
  }
}

/// `radio-group.tsx`: a column of choices.
struct WebRadioGroup<Value: Hashable>: View {
  @Binding var selection: Value
  let options: [WebOption<Value>]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      ForEach(options) { option in
        Button { selection = option.value } label: {
          HStack(alignment: .top, spacing: Zoom.px(8)) {
            WebRadioMark(isOn: selection == option.value)
            VStack(alignment: .leading, spacing: 0) {
              if !option.title.isEmpty { Text(option.title).textStyle(.sm).foregroundStyle(Theme.foreground) }
              if let description = option.description {
                Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
              }
            }
          }
        }
        .buttonStyle(.webBare)
        .disabled(option.disabled)
        .webDisabled(option.disabled)
        .accessibilityAddTraits(selection == option.value ? .isSelected : [])
      }
    }
  }
}
