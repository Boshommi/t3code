import SwiftUI

// MARK: - Pages

/// `WorkspacePageContainer` widths.
enum WebPageWidth: CGFloat { case readable = 896, wide = 1024, expanded = 1152 }

/// A scrolling page under a `workspaceHeader`: `WorkspacePageContainer`, fading out below the header.
struct WebPage<Content: View>: View {
  let width: WebPageWidth
  let spacing: CGFloat
  let content: Content

  /// `spacing` is 24 on most pages and 32 in Settings.
  init(width: WebPageWidth = .readable, spacing: CGFloat = 24, @ViewBuilder content: () -> Content) {
    (self.width, self.spacing, self.content) = (width, spacing, content())
  }

  var body: some View {
    WebScrollArea {
      VStack(alignment: .leading, spacing: Zoom.px(spacing)) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Zoom.px(24)).padding(.top, Zoom.px(24)).padding(.bottom, Zoom.px(48))
        .frame(maxWidth: Zoom.px(width.rawValue))
        .frame(maxWidth: .infinity)
        // `scrollbar-gutter-both`.
        .padding(.horizontal, 6)
    }
    .webTopbarFade()
  }
}

extension View {
  /// `topbar-scroll-fade`: content fades out over the 24 pixels below the header.
  func webTopbarFade() -> some View {
    mask {
      VStack(spacing: 0) {
        LinearGradient(
          stops: [(0, 0), (0.1, 0.1), (0.24, 0.3), (0.42, 0.58), (0.62, 0.82), (0.82, 0.96), (1, 1)]
            .map { .init(color: .black.opacity($0.1), location: $0.0) },
          startPoint: .top, endPoint: .bottom
        )
        .frame(height: Zoom.px(24))
        Color.black
      }
    }
  }

  /// `rounded-xl border border-border/60 bg-card/40 shadow-xs/5`: the card of settings groups and tiles.
  func webCard() -> some View {
    clipShape(rounded(Theme.Radius.xl))
      .box(Theme.card.opacity(0.4), border: Theme.border.opacity(0.6), radius: Theme.Radius.xl, shadow: .xs)
  }
}

// MARK: - Empty states

/// `EmptyMedia`: an icon on a small stack of cards.
struct WebEmptyMedia<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) { self.content = content() }

  var body: some View {
    ZStack {
      card().scaleEffect(0.84, anchor: .bottomLeading).rotationEffect(.degrees(-10), anchor: .bottomLeading)
        .offset(x: -Zoom.px(2), y: -Theme.borderWidth)
      card().scaleEffect(0.84, anchor: .bottomTrailing).rotationEffect(.degrees(10), anchor: .bottomTrailing)
        .offset(x: Zoom.px(2), y: -Theme.borderWidth)
      card(shadow: .sm.opacity(0.05))
      content.foregroundStyle(Theme.foreground)
    }
    .frame(width: Zoom.px(36), height: Zoom.px(36))
    .accessibilityHidden(true)
  }

  private func card(shadow: BoxShadow? = nil) -> some View {
    Color.clear.box(Theme.card, border: Theme.border, radius: Zoom.px(6), shadow: shadow)
      .overlay { WebPopupEdge(radius: Zoom.px(6)) }
  }
}

extension WebEmptyMedia where Content == Icon {
  init(_ icon: Lucide) { self.init { Icon(icon, size: 18) } }
}

/// `Empty`: a centered notice in a panel or list, with an optional action below.
struct WebEmpty<Action: View>: View {
  enum Size { case compact, `default`, hero }

  let icon: Lucide?
  let title: String
  let description: String?
  let size: Size
  let action: Action

  init(_ title: String, icon: Lucide? = nil, description: String? = nil, size: Size = .default, @ViewBuilder action: () -> Action) {
    (self.title, self.icon, self.description, self.size, self.action) = (title, icon, description, size, action())
  }

  var body: some View {
    let compact = size == .compact
    VStack(spacing: Zoom.px(compact ? 16 : 24)) {
      if let icon { WebEmptyMedia(icon).padding(.bottom, compact ? 0 : Zoom.px(24)) }
      VStack(spacing: 0) {
        Text(title)
          .textStyle(size == .hero ? .xl3 : compact ? TextStyle(size: 17, lineHeight: 24) : .xl, .semibold)
          .foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
        if let description {
          Text(description).textStyle(compact ? TextStyle(size: 13, lineHeight: 18) : .sm)
            .foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(4))
        }
      }
      .frame(maxWidth: Zoom.px(384))
      if Action.self != EmptyView.self {
        VStack(spacing: Zoom.px(16)) { action }.frame(maxWidth: Zoom.px(384))
      }
    }
    .multilineTextAlignment(.center)
    .padding(Zoom.px(compact ? 40 : 48))
    .frame(maxWidth: .infinity, minHeight: compact ? Zoom.px(256) : nil)
  }
}

extension WebEmpty where Action == EmptyView {
  init(_ title: String, icon: Lucide? = nil, description: String? = nil, size: Size = .default) {
    self.init(title, icon: icon, description: description, size: size) { EmptyView() }
  }
}

/// `PageEmptyState`: a whole page's empty state, with `WebEmptyTiles` or buttons under it.
struct WebPageEmpty<Content: View>: View {
  let icon: Lucide
  let title: String
  let description: String
  let content: Content

  init(_ title: String, icon: Lucide, description: String, @ViewBuilder content: () -> Content) {
    (self.title, self.icon, self.description, self.content) = (title, icon, description, content())
  }

  var body: some View {
    VStack(spacing: Zoom.px(28)) {
      WebEmptyMedia(icon)
      VStack(spacing: Zoom.px(6)) {
        Text(title).textStyle(.sm, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
        Text(description).textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: Zoom.px(480))
      if Content.self != EmptyView.self { content }
    }
    .frame(maxWidth: Zoom.px(600))
    .frame(maxWidth: .infinity)
  }
}

extension WebPageEmpty where Content == EmptyView {
  init(_ title: String, icon: Lucide, description: String) {
    self.init(title, icon: icon, description: description) { EmptyView() }
  }
}

/// `PageEmptyTiles`: a row of equal `WebEmptyTile`s.
struct WebEmptyTiles<Content: View>: View {
  let title: String?
  let wide: Bool
  let content: Content

  init(_ title: String? = nil, wide: Bool = false, @ViewBuilder content: () -> Content) {
    (self.title, self.wide, self.content) = (title, wide, content())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if let title {
        Text(title).textStyle(.sm).foregroundStyle(Theme.mutedForeground).frame(minHeight: Zoom.px(28))
      }
      HStack(alignment: .top, spacing: Zoom.px(12)) { content }.fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: wide ? .infinity : Zoom.px(420), alignment: .leading)
  }
}

struct WebEmptyTile<Aside: View, Action: View>: View {
  let icon: Lucide
  let title: String
  let description: String
  let aside: Aside
  let action: Action

  /// `aside` sits at the top right; `action` at the bottom.
  init(
    _ title: String, icon: Lucide, description: String, @ViewBuilder aside: () -> Aside = { EmptyView() },
    @ViewBuilder action: () -> Action = { EmptyView() }
  ) {
    (self.title, self.icon, self.description, self.aside, self.action) = (title, icon, description, aside(), action())
  }

  var body: some View {
    let hasAside = Aside.self != EmptyView.self
    let glyph = Icon(icon, size: 14).foregroundStyle(Theme.mutedForeground)
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if hasAside {
        HStack(spacing: Zoom.px(8)) {
          glyph
          Spacer(minLength: 0)
          aside
        }
        .foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(4))
      }
      HStack(spacing: Zoom.px(8)) {
        if !hasAside { glyph }
        Text(title).textStyle(.sm).foregroundStyle(Theme.foreground)
      }
      Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if Action.self != EmptyView.self {
        Spacer(minLength: 0)
        action.padding(.leading, -Zoom.px(8)).padding(.top, Zoom.px(8))
      }
    }
    .padding(Zoom.px(12) + Theme.borderWidth)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .webCard()
  }
}

extension Text {
  /// InlineCodeText.tsx: spans in backticks are code. An odd backtick is prose.
  init(inlineCode text: String, style: TextStyle = .sm, color: Color? = Theme.foreground) {
    let parts = text.split(separator: "`", omittingEmptySubsequences: false)
    guard parts.count > 1, !parts.count.isMultiple(of: 2) else { self.init(verbatim: text); return }
    var result = AttributedString()
    for (index, part) in parts.enumerated() {
      var piece = AttributedString(String(part))
      if !index.isMultiple(of: 2) { (piece.font, piece.foregroundColor) = (style.font(mono: true), color) }
      result += piece
    }
    self.init(result)
  }
}

// MARK: - Alerts

enum WebCalloutVariant { case `default`, error, info, success, warning, sidebar }

/// `Alert`: a colored notice inside a page. The question that blocks the window is `.webAlert`.
struct WebCallout<Action: View>: View {
  let variant: WebCalloutVariant
  let icon: Lucide?
  let title: String?
  let description: String?
  let compact: Bool
  /// `surface="glass"`, over other content.
  let glass: Bool
  /// `controlAlignment="first-line"`: the icon and the button stay beside the title.
  let firstLine: Bool
  let action: Action
  private var detail: AnyView?
  @Environment(\.colorScheme) private var scheme

  init(
    _ title: String?, icon: Lucide? = nil, description: String? = nil, variant: WebCalloutVariant = .default, compact: Bool = false,
    glass: Bool = false, firstLine: Bool = false, @ViewBuilder action: () -> Action
  ) {
    (self.title, self.icon, self.description, self.variant) = (title, icon, description, variant)
    (self.compact, self.glass, self.firstLine, self.action) = (compact, glass, firstLine, action())
  }

  /// More of the description, such as a command to copy.
  func detail(@ViewBuilder _ content: () -> some View) -> Self {
    var callout = self
    callout.detail = AnyView(content())
    return callout
  }

  var body: some View {
    let look = look
    let sidebar = variant == .sidebar
    let text: TextStyle = sidebar ? .xs2 : compact ? .xs : .sm
    let line = Zoom.px(text.lineHeight)
    HStack(alignment: firstLine ? .top : .center, spacing: Zoom.px(8)) {
      if let icon { Icon(icon).foregroundStyle(look.icon).frame(height: firstLine ? line : nil) }
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        if let title { Text(inlineCode: title, style: text, color: firstLine ? Theme.foreground : nil).textStyle(text, .medium).foregroundStyle(firstLine ? Theme.foreground : look.title) }
        VStack(alignment: .leading, spacing: Zoom.px(10)) {
          if let description { Text(inlineCode: description, style: text).textStyle(text).foregroundStyle(firstLine ? Theme.mutedForeground : look.text) }
          detail?.textStyle(text).foregroundStyle(look.text)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if Action.self != EmptyView.self { HStack(spacing: Zoom.px(4)) { action }.fixedSize().frame(height: firstLine ? line : nil) }
    }
    .padding(.top, firstLine && Action.self != EmptyView.self ? Zoom.px(2) : 0)
    .padding(.horizontal, Zoom.px(sidebar ? 8 : compact ? 12 : 14) + Theme.borderWidth)
    .padding(.vertical, Zoom.px(sidebar ? 6 : compact ? 8 : 12) + Theme.borderWidth)
    .background {
      let radius = sidebar ? Theme.Radius.lg : Theme.Radius.xl
      if glass { Color.clear.glass(.alert(look.icon), radius: radius).outline(look.border, radius: radius) }
      else { Color.clear.box(look.fill, border: look.border, radius: radius) }
    }
    .accessibilityElement(children: .contain)
  }

  private var look: (fill: Color, border: Color, icon: Color, title: Color, text: Color) {
    let (text, muted) = (Theme.cardForeground, Theme.mutedForeground)
    return switch variant {
    case .default: (scheme == .dark ? Theme.input.opacity(0.32) : .clear, Theme.border, muted, text, muted)
    case .error: (Theme.errorSurface, Theme.error.opacity(0.32), Theme.error, Theme.errorForeground, Theme.errorForeground.opacity(0.8))
    case .info: (Theme.info.opacity(0.04), Theme.info.opacity(0.32), Theme.info, text, muted)
    case .success: (Theme.success.opacity(0.04), Theme.success.opacity(0.32), Theme.success, text, muted)
    case .warning:
      (Theme.warningSurface, Theme.warning.opacity(0.32), Theme.warning, Theme.warningForeground, Theme.warningForeground.opacity(0.8))
    case .sidebar:
      (Theme.sidebarControlSurface, Theme.sidebarBorder, Theme.InSidebar.mutedForeground, text, Theme.InSidebar.mutedForeground)
    }
  }
}

extension WebCallout where Action == EmptyView {
  init(
    _ title: String?, icon: Lucide? = nil, description: String? = nil, variant: WebCalloutVariant = .default, compact: Bool = false,
    glass: Bool = false
  ) {
    self.init(title, icon: icon, description: description, variant: variant, compact: compact, glass: glass) { EmptyView() }
  }
}

// MARK: - Collapsible

/// `CollapsibleSectionHeader`: a small title, a rule and a chevron. Without a binding it is only a title.
struct WebSectionHeader<Accessory: View>: View {
  enum Tone { case muted, emphasized, accent }

  let title: String
  let isExpanded: Binding<Bool>?
  let tone: Tone
  let accessory: Accessory
  @Environment(\.accessibilityReduceMotion) private var still

  /// An `accessory`, such as a count, takes the place of the rule.
  init(_ title: String, isExpanded: Binding<Bool>? = nil, tone: Tone = .muted, @ViewBuilder accessory: () -> Accessory) {
    (self.title, self.isExpanded, self.tone, self.accessory) = (title, isExpanded, tone, accessory())
  }

  var body: some View {
    if let isExpanded {
      Button { withAnimation(still ? nil : .easeInOut(duration: 0.2)) { isExpanded.wrappedValue.toggle() } } label: {
        row(isExpanded.wrappedValue).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).webPointer()
      .accessibilityLabel(title).accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
    } else {
      row(nil).accessibilityAddTraits(.isHeader)
    }
  }

  private func row(_ expanded: Bool?) -> some View {
    let (label, line) =
      switch tone {
      case .muted: (Theme.InSidebar.mutedForeground, Theme.sidebarBorder.opacity(0.5))
      case .emphasized: (Theme.sidebarForeground.opacity(0.8), Theme.sidebarForeground.opacity(0.25))
      case .accent: (Theme.primary, Theme.primary.opacity(0.5))
      }
    return HStack(spacing: Zoom.px(8)) {
      Text(title).textStyle(.xs, .medium).lineLimit(1)
      (Accessory.self == EmptyView.self ? line : .clear).frame(minWidth: Zoom.px(8), maxWidth: .infinity).frame(height: Theme.borderWidth)
      accessory
      if let expanded { Icon(.chevronDown, size: 12).rotationEffect(.degrees(expanded ? 0 : -90)) }
    }
    .foregroundStyle(label)
    .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
  }
}

extension WebSectionHeader where Accessory == EmptyView {
  init(_ title: String, isExpanded: Binding<Bool>? = nil, tone: Tone = .muted) {
    self.init(title, isExpanded: isExpanded, tone: tone) { EmptyView() }
  }
}

/// `CollapsiblePanel`: content whose height opens and closes with the state, changed inside `withAnimation`.
struct WebCollapsible<Content: View>: View {
  let isExpanded: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if isExpanded { content.transition(.identity) }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .clipped()
  }
}

// MARK: - Lists

/// `DiscoveryList`: a bordered list of `WebListRow`s.
struct WebList<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      Group(subviews: content) { rows in
        ForEach(rows) { row in
          row
          if row.id != rows.last?.id { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
        }
      }
    }
    .padding(Theme.borderWidth)
    .clipShape(rounded(Theme.Radius.xl))
    .box(Theme.background, border: Theme.border.opacity(0.7), radius: Theme.Radius.xl)
  }
}

struct WebListRow<Leading: View, Trailing: View>: View {
  let title: String
  let description: String
  let leading: Leading
  let trailing: Trailing
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  init(
    _ title: String, description: String, action: @escaping () -> Void, @ViewBuilder leading: () -> Leading,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    (self.title, self.description, self.action) = (title, description, action)
    (self.leading, self.trailing) = (leading(), trailing())
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(12)) {
        leading
        VStack(alignment: .leading, spacing: 0) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        trailing
      }
      .padding(Zoom.px(12))
      .background(hovering && enabled ? Theme.accent.opacity(0.4) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }.webDisabled(!enabled)
  }
}

// MARK: - Table

struct WebTableColumn: ExpressibleByStringLiteral {
  let title: String
  var align = HorizontalAlignment.leading

  init(_ title: String, align: HorizontalAlignment = .leading) { (self.title, self.align) = (title, align) }
  init(stringLiteral title: String) { self.init(title) }
}

/// `Table`: columns as wide as their content, sharing out what is left. Lays out every row, so it is for short
/// tables; long lists need a `LazyVStack` with fixed columns.
struct WebTable<Rows: RandomAccessCollection, Cells: View>: View where Rows.Element: Identifiable {
  let columns: [WebTableColumn]
  let rows: Rows
  @ViewBuilder let cells: (Rows.Element) -> Cells
  @State private var hovered: Rows.Element.ID?

  init(_ columns: [WebTableColumn], rows: Rows, @ViewBuilder cells: @escaping (Rows.Element) -> Cells) {
    (self.columns, self.rows, self.cells) = (columns, rows, cells)
  }

  var body: some View {
    WebTableLayout(columns: columns.count) {
      line(last: false)
      ForEach(columns.indices, id: \.self) { index in
        cell(Text(columns[index].title).fontWeight(.medium), index).frame(height: Zoom.px(40))
      }
      ForEach(rows) { row in
        Color.clear.overlay { line(last: row.id == rows.last?.id) }
          .background(hovered == row.id ? Theme.muted.opacity(0.5) : .clear)
        Group(subviews: cells(row)) { views in
          ForEach(Array(views.enumerated()), id: \.element.id) { index, view in
            cell(view, index).padding(.vertical, Zoom.px(8)).contentShape(Rectangle())
              .onHover { if $0 { hovered = row.id } else if hovered == row.id { hovered = nil } }
          }
        }
      }
    }
    .foregroundStyle(Theme.foreground)
  }

  private func line(last: Bool) -> some View {
    VStack(spacing: 0) {
      Color.clear
      if !last { Theme.border.frame(height: Theme.borderWidth) }
    }
  }

  private func cell(_ view: some View, _ index: Int) -> some View {
    view.textStyle(.xs).lineLimit(1).padding(.horizontal, Zoom.px(8))
      .frame(maxWidth: .infinity, alignment: Alignment(horizontal: columns.indices.contains(index) ? columns[index].align : .leading, vertical: .center))
  }
}

/// Rows of one background and then the cells.
private struct WebTableLayout: Layout {
  let columns: Int

  struct Plan {
    var widths: [CGFloat] = []
    var heights: [CGFloat] = []
  }

  func makeCache(subviews: Subviews) -> Plan {
    let stride = columns + 1
    var plan = Plan(widths: Array(repeating: 0, count: columns))
    for row in 0..<(subviews.count / stride) {
      var height: CGFloat = 0
      for column in 0..<columns {
        let size = subviews[row * stride + column + 1].sizeThatFits(.unspecified)
        plan.widths[column] = max(plan.widths[column], size.width)
        height = max(height, size.height)
      }
      plan.heights.append(height + (row < subviews.count / stride - 1 ? Theme.borderWidth : 0))
    }
    return plan
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) -> CGSize {
    let ideal = cache.widths.reduce(0, +)
    let width = proposal.width.map { $0.isFinite ? $0 : ideal } ?? ideal
    return CGSize(width: width, height: cache.heights.reduce(0, +))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) {
    let stride = columns + 1
    let scale = bounds.width / max(1, cache.widths.reduce(0, +))
    var y = bounds.minY
    for (row, height) in cache.heights.enumerated() {
      subviews[row * stride].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
      var x = bounds.minX
      for column in 0..<columns {
        let width = cache.widths[column] * scale
        subviews[row * stride + column + 1].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: nil))
        x += width
      }
      y += height
    }
  }
}
