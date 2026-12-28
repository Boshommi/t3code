import SwiftUI
import T3Core

/// threadDetailsPanelStyles.ts: the card's rows, split rows and small actions.
struct DetailsControlStyle: ButtonStyle {
  enum Part { case row, title, primary, secondary, icon, meta, checks }
  enum Tone { case normal, muted, primary, destructive }

  var part = Part.row
  var tone = Tone.normal

  func makeBody(configuration: Configuration) -> some View { Look(style: self, configuration: configuration) }

  private struct Look: View {
    let style: DetailsControlStyle
    let configuration: Configuration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.webPopupOpen) private var popupOpen

    var body: some View {
      let part = style.part
      let small = part == .meta || part == .checks
      configuration.label
        .offset(y: part == .row || part == .primary ? 0.5 : 0)
        .textStyle(small ? .xs : .px(13), part == .checks ? .regular : .medium)
        .foregroundStyle(text)
        .padding(.horizontal, Zoom.px(small ? 6 : part == .secondary || part == .icon ? 0 : 11))
        .frame(maxWidth: part == .row || part == .title || part == .primary ? .infinity : nil, alignment: .leading)
        .frame(width: part == .secondary ? Zoom.px(32) : part == .icon ? Zoom.px(24) : nil)
        .frame(minHeight: part == .title ? Zoom.px(32) : nil, alignment: .top)
        .frame(height: height)
        .background { shape.fill(fill) }
        .contentShape(shape)
        .scaleEffect(configuration.isPressed && popupOpen == nil ? 0.97 : 1)
        .onHover { hovering = $0 }
        .webPointer()
        .focusEffectDisabled()
        .opacity(enabled || part == .title ? 1 : 0.64)
    }

    private var height: CGFloat? {
      switch style.part {
      case .title: nil
      case .row, .primary, .secondary: Zoom.px(32)
      case .icon: Zoom.px(24)
      case .checks: Zoom.px(20)
      case .meta: Zoom.px(style.tone == .primary || style.tone == .destructive ? 20 : 24)
      }
    }

    private var shape: WebShape {
      let small = [.icon, .meta, .checks].contains(style.part)
      return WebShape(
        radius: small ? Theme.Radius.md : Theme.Radius.lg,
        join: style.part == .primary ? .trailing : style.part == .secondary ? .leading : .none)
    }

    private var text: Color {
      switch style.tone {
      case .normal: [.meta, .checks].contains(style.part) ? Theme.mutedForeground : Theme.foreground.opacity(0.8)
      case .muted: hovering ? Theme.foreground.opacity(0.8) : Theme.mutedForeground
      case .primary: hovering ? Theme.foreground : Theme.foreground.opacity(0.8)
      case .destructive: Theme.destructive
      }
    }

    private var fill: Color {
      let active = (hovering && enabled) || popupOpen == true
      switch style.tone {
      case .destructive where style.part != .icon: return Theme.destructive.opacity(active ? 0.16 : 0.1)
      case .primary: return scheme == .dark ? .white.opacity(active ? 0.12 : 0.08) : .black.opacity(active ? 0.06 : 0.035)
      default: return active ? DetailsControlStyle.hoverFill(scheme) : .clear
      }
    }
  }

  static func hoverFill(_ scheme: ColorScheme) -> Color { scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.035) }
}

extension ButtonStyle where Self == DetailsControlStyle {
  static func details(_ part: DetailsControlStyle.Part = .row, _ tone: DetailsControlStyle.Tone = .normal) -> DetailsControlStyle {
    DetailsControlStyle(part: part, tone: tone)
  }
}

extension View {
  /// A quiet fill under a row that is not one button.
  func detailsHover(_ hovering: Bool, radius: CGFloat = Theme.Radius.lg) -> some View { modifier(DetailsHover(hovering: hovering, radius: radius)) }
}

private struct DetailsHover: ViewModifier {
  let hovering: Bool
  let radius: CGFloat
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    content.background { if hovering { rounded(radius).fill(DetailsControlStyle.hoverFill(scheme)) } }
  }
}

/// The inside of a row: a 16 px icon, the label, and what follows it.
struct DetailsRowLabel<Leading: View, Trailing: View>: View {
  let title: String
  var truncation = Text.TruncationMode.tail
  @ViewBuilder let leading: Leading
  @ViewBuilder let trailing: Trailing

  var body: some View {
    HStack(spacing: Zoom.px(10)) {
      leading.foregroundStyle(Theme.mutedForeground)
      Text(title).lineLimit(1).truncationMode(truncation).frame(maxWidth: .infinity, alignment: .leading)
      trailing
    }
  }
}

/// A row whose inside is its own.
struct DetailsRowButton<Content: View>: View {
  let action: () -> Void
  @ViewBuilder let content: Content

  var body: some View {
    Button(action: action) { HStack(spacing: Zoom.px(10)) { content } }.buttonStyle(.details())
  }
}

/// `THREAD_DETAILS_PANEL_ROW_CLASS`. Without an action it is the locked row.
struct DetailsRow<Trailing: View>: View {
  let icon: Lucide
  let title: String
  var tone = DetailsControlStyle.Tone.normal
  var iconSize: CGFloat = 16
  var action: (() -> Void)?
  @ViewBuilder var trailing: Trailing
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let action {
      Button(action: action) { label }.buttonStyle(.details(.row, tone))
    } else {
      label.offset(y: 0.5)
        .textStyle(.px(13), .medium)
        .foregroundStyle(scheme == .dark ? Theme.mutedForeground : Theme.foreground.opacity(0.8))
        .padding(.horizontal, Zoom.px(11)).frame(height: Zoom.px(32))
    }
  }

  private var label: some View {
    DetailsRowLabel(title: title) {
      Icon(icon, size: iconSize).foregroundStyle(tone == .muted || iconSize == 16 ? Theme.mutedForeground : Theme.foreground.opacity(0.8))
        .padding(.trailing, Zoom.px(16 - iconSize))
    } trailing: { trailing }
  }
}

extension DetailsRow where Trailing == EmptyView {
  init(icon: Lucide, title: String, tone: DetailsControlStyle.Tone = .normal, iconSize: CGFloat = 16, action: (() -> Void)? = nil) {
    self.init(icon: icon, title: title, tone: tone, iconSize: iconSize, action: action, trailing: { EmptyView() })
  }
}

/// `THREAD_DETAILS_PANEL_SPLIT_GROUP_CLASS`: a row with its own menu at the end. The pair shares
/// one soft fill, each half adds a second, and the hairline shows only while either is in use.
struct DetailsSplit<Primary: View, Secondary: View>: View {
  var secondaryOpen = false
  @ViewBuilder let primary: Primary
  @ViewBuilder let secondary: Secondary
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 0) {
      primary
      Rectangle().fill(hovering || secondaryOpen ? Theme.border.opacity(0.65) : .clear)
        .frame(width: Theme.borderWidth, height: Zoom.px(16))
      secondary
    }
    .detailsHover(hovering || secondaryOpen)
    .onHover { hovering = $0 }
  }
}

/// A split row whose second half opens a menu as wide as the row.
struct DetailsMenuRow<Leading: View, Trailing: View>: View {
  let title: String
  let menuLabel: String
  var disabled = false
  let action: () -> Void
  let menu: @MainActor () -> [WebMenuEntry]
  @ViewBuilder let leading: Leading
  @ViewBuilder let trailing: Trailing
  @State private var open = false

  init(
    _ title: String, menuLabel: String, disabled: Bool = false, action: @escaping () -> Void,
    @WebMenuBuilder menu: @escaping @MainActor () -> [WebMenuEntry], @ViewBuilder leading: () -> Leading,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    (self.title, self.menuLabel, self.disabled, self.action, self.menu) = (title, menuLabel, disabled, action, menu)
    (self.leading, self.trailing) = (leading(), trailing())
  }

  var body: some View {
    DetailsSplit(secondaryOpen: open) {
      Button(action: action) {
        DetailsRowLabel(title: title) { leading } trailing: { trailing }
      }
      .buttonStyle(.details(.primary)).disabled(disabled)
    } secondary: {
      DetailsMenuButton(label: menuLabel, open: $open, menu: menu)
    }
  }
}

struct DetailsMenuButton: View {
  let label: String
  @Binding var open: Bool
  let menu: @MainActor () -> [WebMenuEntry]

  var body: some View {
    WebMenu(
      placement: WebPopupPlacement(align: .end), options: WebMenuOptions(width: ThreadDetailsPanel.rowWidth), isOpen: $open, content: menu
    ) {
      Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground).offset(y: 0.5)
    }
    .buttonStyle(.details(.secondary))
    .accessibilityLabel(label)
  }
}

/// `THREAD_DETAILS_PANEL_SELECT_ROW_CLASS`: the whole row opens a menu; the caret sits in its own part.
struct DetailsSelectLabel<Leading: View>: View {
  let title: String
  var truncation = Text.TruncationMode.tail
  @ViewBuilder let leading: Leading

  var body: some View {
    DetailsRowLabel(title: title, truncation: truncation) { leading } trailing: { EmptyView() }
  }
}

struct DetailsSelectStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }

  private struct Look: View {
    let configuration: Configuration
    @State private var overLabel = false
    @State private var overCaret = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.webPopupOpen) private var popupOpen

    var body: some View {
      let active = enabled && (overLabel || overCaret || popupOpen == true)
      HStack(spacing: 0) {
        configuration.label.offset(y: 0.5)
          .padding(.leading, Zoom.px(11)).padding(.trailing, Zoom.px(10)).frame(maxHeight: .infinity)
          .background { half(overLabel, .trailing) }
          .contentShape(Rectangle()).onHover { overLabel = $0 }
        Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground).offset(y: 0.5)
          .frame(width: Zoom.px(32)).frame(maxHeight: .infinity)
          .background { half(overCaret, .leading) }
          .overlay(alignment: .leading) {
            Rectangle().fill(active ? Theme.border.opacity(0.65) : .clear).frame(width: Theme.borderWidth, height: Zoom.px(16))
          }
          .contentShape(Rectangle()).onHover { overCaret = $0 }
      }
      .textStyle(.px(13), .medium)
      .foregroundStyle(Theme.foreground.opacity(0.8))
      .frame(height: Zoom.px(32))
      .detailsHover(active)
      .webPointer().focusEffectDisabled()
      .opacity(enabled ? 1 : 0.64)
    }

    private func half(_ on: Bool, _ join: WebJoin) -> some View { DetailsHalfFill(on: on && enabled, join: join) }
  }
}

private struct DetailsHalfFill: View {
  let on: Bool
  let join: WebJoin
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    WebShape(radius: Theme.Radius.lg, join: join).fill(on ? DetailsControlStyle.hoverFill(scheme) : .clear)
  }
}

/// ThreadDetailsSection.tsx. Every section draws the line above itself; the card clips the first one's.
struct DetailsSection<Actions: View, Content: View>: View {
  var title: String?
  @ViewBuilder let actions: Actions
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let title {
        HStack(spacing: Zoom.px(8)) {
          Text(title).textStyle(.xs2, .medium).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(4)) { actions }
        }
        .padding(.horizontal, Zoom.px(10)).frame(minHeight: Zoom.px(32)).padding(.bottom, Zoom.px(4))
      }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Zoom.px(8)).padding(.top, Zoom.px(8)).padding(.bottom, Zoom.px(10))
    .padding(.top, Theme.borderWidth)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border.opacity(0.65)).frame(height: Theme.borderWidth) }
  }
}

extension DetailsSection where Actions == EmptyView {
  init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
    self.init(title: title, actions: { EmptyView() }, content: content)
  }
}

/// ThreadDetailsMoreButton.
struct DetailsMoreButton: View {
  let expanded: Bool
  let remaining: Int
  let toggle: () -> Void

  var body: some View {
    DetailsRow(icon: expanded ? .chevronUp : .chevronDown, title: expanded ? "Show less" : "Show \(remaining) more", tone: .muted, action: toggle)
  }
}

/// A list that scrolls once it is taller than `limit`; its height never makes the card compact.
struct DetailsList<Content: View>: View {
  var limit: CGFloat = 216
  @ViewBuilder let content: Content
  @State private var height: CGFloat?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) { content }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
    .frame(height: min(height ?? 0, Zoom.px(limit)))
    .detailsGrows()
  }
}

/// Heights of lists that grow at the user's request, which density leaves out.
struct DetailsGrowth: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

extension View {
  func detailsGrows() -> some View {
    background { GeometryReader { Color.clear.preference(key: DetailsGrowth.self, value: $0.size.height) } }
  }
}

/// `UsageRow`: a label, a hairline bar and a value; the row's tooltip has the details.
struct DetailsUsageRow<Tooltip: View>: View {
  enum Tone { case normal, warning, error }

  let label: String
  /// 0 to 100; nil hides the bar.
  let fill: Double?
  var tone = Tone.normal
  var tick: Double?
  let value: String
  var muted = true
  /// Every row's label and value, for rows that share their columns.
  var labels: [String] = []
  var values: [String] = []
  @ViewBuilder let tooltip: () -> Tooltip
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      cell(label, among: labels, .leading).foregroundStyle(Theme.mutedForeground)
      if let fill {
        bar(fill).frame(minWidth: Zoom.px(24))
      } else {
        Spacer(minLength: 0)
      }
      cell(value, among: values, .trailing).fontWeight(.medium).monospacedDigit().foregroundStyle(valueColor)
    }
    .textStyle(.xs)
    .padding(.horizontal, Zoom.px(10)).frame(height: Zoom.px(24))
    .detailsHover(hovering)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .webTooltip(side: .leading, offset: 16) { VStack(alignment: .leading, spacing: Zoom.px(2)) { tooltip() } }
    .accessibilityElement(children: .combine)
  }

  private func cell(_ text: String, among all: [String], _ alignment: Alignment) -> some View {
    ZStack(alignment: alignment) {
      ForEach(all, id: \.self) { Text($0).hidden() }
      Text(text)
    }
    .lineLimit(1).fixedSize()
  }

  private func bar(_ fill: Double) -> some View {
    GeometryReader { box in
      let width = box.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.mutedForeground.opacity(scheme == .dark ? 0.2 : 0.3))
        if fill > 0 { Capsule().fill(barColor).frame(width: max(width * min(1, fill / 100), Zoom.px(6))) }
        if let tick {
          Rectangle().fill(Theme.foreground.opacity(0.75)).frame(width: Theme.borderWidth, height: Zoom.px(9))
            .offset(x: min(width - 1, max(0, width * tick / 100)))
        }
      }
      .frame(height: box.size.height)
    }
    .frame(height: Zoom.px(3))
  }

  private var barColor: Color {
    switch tone {
    case .error: Theme.error
    case .warning: Theme.warning
    case .normal: muted ? Theme.mutedForeground : Theme.foreground.opacity(0.8)
    }
  }

  private var valueColor: Color {
    switch tone {
    case .error: Theme.errorForeground
    case .warning: Theme.warningForeground
    case .normal: fill == nil ? Theme.mutedForeground : Theme.foreground.opacity(0.8)
    }
  }
}
