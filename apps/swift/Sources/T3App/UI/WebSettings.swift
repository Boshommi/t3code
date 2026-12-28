import SwiftUI

// settingsLayout.tsx, SettingsGroup.tsx

/// A title, an optional line on what the section is for, and a card of rows.
struct SettingsSection<Header: View, Content: View>: View {
  let title: String
  let description: String?
  let header: Header
  let content: Content
  private var icon: AnyView?
  private var titleAction: AnyView?

  /// `header` sits at the right of the title.
  init(
    _ title: String, description: String? = nil, icon: Lucide? = nil, @ViewBuilder header: () -> Header,
    @ViewBuilder content: () -> Content
  ) {
    (self.title, self.description, self.header, self.content) = (title, description, header(), content())
    self.icon = icon.map { AnyView(Icon($0, size: 16).foregroundStyle(Theme.mutedForeground)) }
  }

  /// Something before the title.
  func titleIcon(_ view: some View) -> Self {
    var section = self
    section.icon = AnyView(view)
    return section
  }

  /// Something right after the title.
  func titleAction(_ view: some View) -> Self {
    var section = self
    section.titleAction = AnyView(view)
    return section
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(16)) {
          HStack(spacing: Zoom.px(8)) {
            icon
            Text(title).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
            titleAction
          }
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(8)) { header }
        }
        .frame(minHeight: Zoom.px(28))
        if let description { Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      }
      .padding(.horizontal, Zoom.px(16))
      SettingsCard { content }
    }
  }
}

extension SettingsSection where Header == EmptyView {
  init(_ title: String, description: String? = nil, icon: Lucide? = nil, @ViewBuilder content: () -> Content) {
    self.init(title, description: description, icon: icon, header: { EmptyView() }, content: content)
  }
}

/// `SettingsGroup`: rows in a card, separated by hairlines.
struct SettingsCard<Content: View>: View {
  @ViewBuilder let content: Content
  @Environment(\.settingsPlainCards) private var plain

  var body: some View {
    let rows = VStack(alignment: .leading, spacing: 0) {
      Group(subviews: content) { subviews in
        ForEach(subviews) { subview in
          if subview.id != subviews.first?.id { SettingsHairline() }
          subview
        }
      }
    }
    .padding(Theme.borderWidth)
    if plain { rows } else { rows.settingsCardStyle() }
  }
}

extension EnvironmentValues {
  /// `variant="plain"`: groups inside a card that already has a surface.
  @Entry var settingsPlainCards = false
}

struct SettingsHairline: View {
  var body: some View { Theme.border.opacity(0.5).frame(height: Theme.borderWidth) }
}

extension View {
  func settingsCardStyle() -> some View { webCard() }
}

/// Title and muted description on the left, the control on the right, or below them in a narrow row.
struct SettingsRow<Status: View, Control: View>: View {
  let title: String
  let description: String?
  let stacked: Bool
  let reset: (() -> Void)?
  let status: Status
  let control: Control
  private var key: String?
  private var field: String?
  private var feedback: (save: SaveFeedback, retry: (() -> Void)?)?
  private var wide = false
  private var leading: AnyView?
  private var accessory: AnyView?
  private var mono: Bool?
  private var compact = false
  private var children: AnyView?
  private var lines: Int?
  @Environment(\.settingsScope) private var scope
  @State private var hovering = false

  /// `stacked` keeps the control under the text at full width. `reset` shows the reset button beside the title;
  /// pass nil while the setting has its default.
  init(
    _ title: String, description: String? = nil, stacked: Bool = false, reset: (() -> Void)? = nil,
    @ViewBuilder status: () -> Status, @ViewBuilder control: () -> Control
  ) {
    (self.title, self.description, self.stacked, self.reset) = (title, description, stacked, reset)
    (self.status, self.control) = (status(), control())
  }

  /// `settingKeys`: the server setting the row edits, or a field of it. The row then shows where the value comes
  /// from, offers its reset, and locks while the page's scope cannot change it.
  func setting(_ key: String, _ field: String? = nil) -> Self {
    var row = self
    (row.key, row.field) = (key, field)
    return row
  }

  /// Shows how the row's last save went beside its title.
  func saveMark(_ save: SaveFeedback, retry: (() -> Void)? = nil) -> Self {
    var row = self
    row.feedback = (save, retry)
    return row
  }

  /// Something small right after the title.
  func titleAccessory(_ view: some View) -> Self {
    var row = self
    row.accessory = AnyView(view)
    return row
  }

  /// Something small right before the title.
  func titleLeading(_ view: some View) -> Self {
    var row = self
    row.leading = AnyView(view)
    return row
  }

  /// The description is a path or a command: one line, shown as it is.
  func literal(mono: Bool = false) -> Self {
    var row = self
    row.mono = mono
    return row
  }

  /// `py-2`, for lists of things rather than settings.
  func dense() -> Self {
    var row = self
    row.compact = true
    return row
  }

  /// Something under the whole row, inside it.
  func below(_ view: some View) -> Self {
    var row = self
    row.children = AnyView(view)
    return row
  }

  /// The description as it is, cut after this many lines: someone's own text.
  func quoting(lines: Int) -> Self {
    var row = self
    row.lines = lines
    return row
  }

  /// A control half as wide as the row, up to 384 (`WIDE_SETTINGS_CONTROL_CLASSNAME`).
  func wideControl(_ wide: Bool = true) -> Self {
    var row = self
    row.wide = wide
    return row
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      main
      children
    }
    .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(compact ? 8 : 12)).padding(.bottom, Zoom.px(children != nil ? 4 : compact ? 8 : 12))
    .contentShape(Rectangle())
    .onHover { if key != nil { hovering = $0 } }
    .settingsTarget(title)
  }

  @ViewBuilder private var main: some View {
    let lock = key.flatMap { key in scope?.lock(key) }
    SettingsRowLayout(stacked: stacked, wide: wide) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(6)) {
          leading
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(mono == nil ? nil : 1)
            .overlay(alignment: .trailing) {
              if let feedback { SaveMark(save: feedback.save, retry: feedback.retry).alignmentGuide(.trailing) { $0[.leading] - Zoom.px(8) } }
            }
          accessory
          if let key, let scope {
            if lock == nil, scope.project != nil ? scope.isOverridden(key, field) : !scope.isDefault(key, field) {
              SettingsResetButton(title, tooltip: scope.project != nil ? "Reset to inherited value" : "Reset to default") {
                if let reset, scope.project == nil { reset() } else { scope.reset(key, field) }
              }
            }
            SettingInheritance(scope: scope, key: key, field: field, hovering: hovering)
          } else if let reset {
            SettingsResetButton(title, action: reset)
          }
        }
        .frame(minHeight: Zoom.px(20))
        if let description, let mono {
          Text(description).textStyle(.xs.leading(18), mono: mono).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            .webTooltip(description, variant: .code, describes: false)
        } else if let description {
          (lines == nil ? Text(.init(description)) : Text(description)).lineLimit(lines).textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground).webLineBreaks(pretty: true)
            .frame(maxWidth: Zoom.px(672), alignment: .leading)
        }
        if Status.self != EmptyView.self {
          status.textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(2))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if Control.self != EmptyView.self { HStack(spacing: Zoom.px(8)) { control }.settingsLock(lock) }
    }
  }
}

/// Side by side from 512 pixels of room inside the row on, as the web's container query.
private struct SettingsRowLayout: Layout {
  let stacked: Bool
  var wide = false

  private func control(_ width: CGFloat) -> ProposedViewSize { wide ? .init(width: min(Zoom.px(384), width / 2), height: nil) : .unspecified }
  private func beside(_ width: CGFloat) -> Bool { !stacked && width >= Zoom.px(512) }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let text = subviews.first else { return .zero }
    let width = proposal.width.map { $0.isFinite ? $0 : Zoom.px(864) } ?? Zoom.px(864)
    guard subviews.count > 1 else { return CGSize(width: width, height: text.sizeThatFits(.init(width: width, height: nil)).height) }
    if beside(width) {
      let control = subviews[1].sizeThatFits(control(width))
      let text = text.sizeThatFits(.init(width: max(0, width - control.width - Zoom.px(32)), height: nil))
      return CGSize(width: width, height: max(text.height, control.height))
    }
    let fit = ProposedViewSize(width: width, height: nil)
    return CGSize(width: width, height: text.sizeThatFits(fit).height + Zoom.px(12) + subviews[1].sizeThatFits(fit).height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let text = subviews.first else { return }
    guard subviews.count > 1 else { return text.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil)) }
    if beside(bounds.width) {
      let control = subviews[1].sizeThatFits(control(bounds.width))
      text.place(
        at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
        proposal: .init(width: max(0, bounds.width - control.width - Zoom.px(32)), height: nil))
      subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .init(control))
    } else {
      let fit = ProposedViewSize(width: bounds.width, height: nil)
      text.place(at: bounds.origin, proposal: fit)
      subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: fit)
    }
  }
}

extension SettingsRow where Status == EmptyView {
  init(
    _ title: String, description: String? = nil, stacked: Bool = false, reset: (() -> Void)? = nil,
    @ViewBuilder control: () -> Control
  ) {
    self.init(title, description: description, stacked: stacked, reset: reset, status: { EmptyView() }, control: control)
  }
}

extension SettingsRow where Status == EmptyView, Control == EmptyView {
  init(_ title: String, description: String? = nil) {
    self.init(title, description: description, status: { EmptyView() }, control: { EmptyView() })
  }
}

/// `SettingResetButton`.
struct SettingsResetButton: View {
  let setting: String
  let tooltip: String
  let action: () -> Void

  init(_ setting: String, tooltip: String = "Reset to default", action: @escaping () -> Void) {
    (self.setting, self.tooltip, self.action) = (setting, tooltip, action)
  }

  var body: some View {
    WebButton(icon: .undo2, label: "Reset \(setting) to default", variant: .ghostMuted, size: .iconMicro, action: action)
      .webTooltip(tooltip, describes: false)
  }
}

extension View {
  /// `SettingsInertControl`: a control that shows why it cannot be used.
  @ViewBuilder func settingsLock(_ reason: String?) -> some View {
    if let reason {
      allowsHitTesting(false).opacity(0.5).contentShape(Rectangle()).webTooltip(reason)
        .accessibilityElement(children: .combine).accessibilityHint(reason)
    } else {
      self
    }
  }

  /// Search results with these titles scroll here and mark the view for a moment (`settings-search-target-pulse`).
  func settingsTarget(_ titles: String...) -> some View { modifier(SettingsTargetMark(titles: titles)) }
}

struct SettingsTargetID: Hashable { let title: String }

private struct SettingsTargetMark: ViewModifier {
  let titles: [String]

  func body(content: Content) -> some View {
    let marked = SettingsModel.shared.target.map(titles.contains) == true
    content
      .background { ForEach(titles, id: \.self) { Color.clear.id(SettingsTargetID(title: $0)) } }
      .overlay { if marked { SettingsTargetPulse() } }
  }
}

private struct SettingsTargetPulse: View {
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    let ring = rounded(Theme.Radius.xl).strokeBorder(Theme.primary.opacity(0.7), lineWidth: Zoom.px(2)).allowsHitTesting(false)
    if still || Debug.unseen {
      ring
    } else {
      ring.keyframeAnimator(initialValue: 0.0) { $0.opacity($1) } keyframes: { _ in
        KeyframeTrack {
          CubicKeyframe(1, duration: 0.325)
          CubicKeyframe(0, duration: 0.325)
          CubicKeyframe(1, duration: 0.325)
          CubicKeyframe(0, duration: 0.325)
        }
      }
    }
  }
}

/// A switch row bound to a value, or to a server setting.
struct SettingsToggleRow: View {
  private let title: String
  private let description: String?
  private let reset: (() -> Void)?
  private let isOn: Binding<Bool>?
  private let key: String?
  private let field: String?
  @Environment(\.settingsScope) private var scope

  init(_ title: String, description: String? = nil, isOn: Binding<Bool>, reset: (() -> Void)? = nil) {
    (self.title, self.description, self.reset, self.isOn) = (title, description, reset, isOn)
    (key, field) = (nil, nil)
  }

  init(_ title: String, description: String? = nil, setting key: String, _ field: String? = nil) {
    (self.title, self.description, self.key, self.field) = (title, description, key, field)
    (reset, isOn) = (nil, nil)
  }

  var body: some View {
    if let key {
      SettingsRow(title, description: description) {
        WebSwitch(isOn: scope?.toggle(key, field) ?? .constant(false), label: title, mixed: scope?.isMixed(key, field) ?? false)
      }
      .setting(key, field)
    } else {
      SettingsRow(title, description: description, reset: reset) { WebSwitch(isOn: isOn ?? .constant(false), label: title) }
    }
  }
}

/// `AdvancedSettings`: rows folded away at the end of a card. `titles` are the rows a search result can lead to.
struct SettingsAdvanced<Content: View>: View {
  let titles: [String]
  @ViewBuilder let content: Content
  @State private var open = false

  init(_ titles: String..., @ViewBuilder content: () -> Content) { (self.titles, self.content) = (titles, content()) }

  var body: some View {
    let shown = open
    VStack(alignment: .leading, spacing: 0) {
      Button { open.toggle() } label: {
        HStack(spacing: Zoom.px(6)) {
          Icon(.chevronRight, size: 14).rotationEffect(.degrees(shown ? 90 : 0))
          Text("Advanced").textStyle(.xs, .medium)
        }
        .foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(16)).frame(maxWidth: .infinity, minHeight: Zoom.px(40), alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
      .accessibilityValue(shown ? "Expanded" : "Collapsed")
      if shown {
        Group(subviews: content) { subviews in
          ForEach(subviews) { subview in
            SettingsHairline()
            subview
          }
        }
      }
    }
    .onChange(of: SettingsModel.shared.target, initial: true) { _, target in if let target, titles.contains(target) { open = true } }
  }
}

struct SettingsSwitch: View {
  @Binding var isOn: Bool

  var body: some View { WebSwitch(isOn: $isOn) }
}

extension View {
  /// Until a page's `Picker` becomes a `WebSelect`: a menu picker that reads as a plain value.
  func settingsPicker() -> some View { labelsHidden().pickerStyle(.menu).fixedSize().tint(Theme.foreground) }
}

/// `SettingsLoadingNotice`.
struct SettingsLoadingNotice: View {
  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      WebSpinner(size: 14, color: Theme.mutedForeground)
      Text("Loading…").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
    }
  }
}

/// DraftInput: edits stay local until Return or the field loses focus, then
/// `commit` runs once with the new text.
struct SettingsTextField: View {
  let value: String
  var placeholder = ""
  var width: CGFloat? = 224
  var mono = false
  var secure = false
  var multiline = false
  var rows = 2
  var size = WebInputSize.default
  let commit: (String) async -> Void
  @State private var draft: String?
  /// Return, then the blur that follows, would otherwise commit the same text twice.
  @State private var committing = false
  @FocusState private var focused: Bool

  var body: some View {
    let text = Binding(get: { draft ?? value }, set: { draft = $0 })
    Group {
      if multiline {
        WebTextArea(placeholder, text: text, rows: rows, mono: mono, onSubmit: save)
      } else {
        WebInput(placeholder, text: text, size: size, mono: mono, secure: secure)
      }
    }
    .focused($focused)
    .onSubmit(save)
    .onChange(of: focused) { _, now in if !now { save() } }
    .webFieldDraft($draft, focused: focused)
    // Leaving the page or closing the window keeps the edit, as blurring does.
    .onDisappear(perform: save)
    .frame(width: width.map(Zoom.px))
    .frame(maxWidth: width == nil ? .infinity : nil)
  }

  private func save() {
    guard let draft, !committing else { return }
    guard draft != value else {
      self.draft = nil
      return
    }
    committing = true
    Task {
      await commit(draft)
      self.draft = nil
      committing = false
    }
  }
}

/// `actionError` from the last settings write.
struct SettingsErrorRow: View {
  let model: AppModel

  var body: some View {
    if let error = model.actionError {
      Text(error).textStyle(.xs).foregroundStyle(Theme.error).textSelection(.enabled).padding(.horizontal, Zoom.px(16))
    }
  }
}
