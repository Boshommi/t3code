import SwiftUI

// settingsLayout.tsx, SettingsGroup.tsx

/// A title, an optional line on what the section is for, and a card of rows.
struct SettingsSection<Header: View, Content: View>: View {
  let title: String
  let description: String?
  let header: Header
  let content: Content

  /// `header` sits at the right of the title.
  init(_ title: String, description: String? = nil, @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
    (self.title, self.description, self.header, self.content) = (title, description, header(), content())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(16)) {
          Text(title).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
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
  init(_ title: String, description: String? = nil, @ViewBuilder content: () -> Content) {
    self.init(title, description: description, header: { EmptyView() }, content: content)
  }
}

/// `SettingsGroup`: rows in a card, separated by hairlines.
struct SettingsCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group(subviews: content) { subviews in
        ForEach(subviews) { subview in
          if subview.id != subviews.first?.id { SettingsHairline() }
          subview
        }
      }
    }
    .padding(Theme.borderWidth)
    .settingsCardStyle()
  }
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

  /// `stacked` keeps the control under the text at full width. `reset` shows the reset button beside the title;
  /// pass nil while the setting has its default.
  init(
    _ title: String, description: String? = nil, stacked: Bool = false, reset: (() -> Void)? = nil,
    @ViewBuilder status: () -> Status, @ViewBuilder control: () -> Control
  ) {
    (self.title, self.description, self.stacked, self.reset) = (title, description, stacked, reset)
    (self.status, self.control) = (status(), control())
  }

  var body: some View {
    SettingsRowLayout(stacked: stacked) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(6)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          if let reset { SettingsResetButton(title, action: reset) }
        }
        if let description {
          Text(description).textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground).webLineBreaks(pretty: true)
            .frame(maxWidth: Zoom.px(672), alignment: .leading)
        }
        if Status.self != EmptyView.self {
          status.textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(2))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if Control.self != EmptyView.self { HStack(spacing: Zoom.px(8)) { control } }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }
}

/// Side by side from 512 pixels of room inside the row on, as the web's container query.
private struct SettingsRowLayout: Layout {
  let stacked: Bool

  private func beside(_ width: CGFloat) -> Bool { !stacked && width >= Zoom.px(512) }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let text = subviews.first else { return .zero }
    let width = proposal.width.map { $0.isFinite ? $0 : Zoom.px(864) } ?? Zoom.px(864)
    guard subviews.count > 1 else { return CGSize(width: width, height: text.sizeThatFits(.init(width: width, height: nil)).height) }
    if beside(width) {
      let control = subviews[1].sizeThatFits(.unspecified)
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
      let control = subviews[1].sizeThatFits(.unspecified)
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

/// A switch row bound to a value.
struct SettingsToggleRow: View {
  let title: String
  let description: String?
  let reset: (() -> Void)?
  @Binding var isOn: Bool

  init(_ title: String, description: String? = nil, isOn: Binding<Bool>, reset: (() -> Void)? = nil) {
    (self.title, self.description, self.reset) = (title, description, reset)
    _isOn = isOn
  }

  var body: some View {
    SettingsRow(title, description: description, reset: reset) { WebSwitch(isOn: $isOn, label: title) }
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
  let commit: (String) async -> Void
  @State private var draft: String?
  /// Return, then the blur that follows, would otherwise commit the same text twice.
  @State private var committing = false
  @FocusState private var focused: Bool

  var body: some View {
    let text = Binding(get: { draft ?? value }, set: { draft = $0 })
    Group {
      if multiline {
        WebTextArea(placeholder, text: text, rows: 2, mono: mono, onSubmit: save)
      } else {
        WebInput(placeholder, text: text, mono: mono, secure: secure)
      }
    }
    .focused($focused)
    .onSubmit(save)
    .onChange(of: focused) { _, now in if !now { save() } }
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
