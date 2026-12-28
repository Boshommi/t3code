import AppKit
import SwiftUI

/// Escape drops what was typed in the focused field before it closes the dialog around it.
@MainActor enum WebFieldDraft {
  /// False when there was nothing to drop.
  static var revert: (() -> Bool)?
}

extension View {
  func webFieldDraft<Draft: Equatable>(_ draft: Binding<Draft?>, focused: Bool) -> some View {
    onChange(of: focused, initial: true) { _, focused in
      WebFieldDraft.revert = !focused ? nil : {
        defer { draft.wrappedValue = nil }
        return draft.wrappedValue != nil
      }
    }
  }
}

/// Input sizes (`input.tsx`).
enum WebInputSize {
  /// `group` is `InputGroup`, whose border lies outside its 32 px input.
  case sm, compact, `default`, group, lg

  fileprivate var metrics: (height: CGFloat, padding: CGFloat, text: CGFloat, radius: CGFloat) {
    switch self {
    case .sm: (28, 10, 14, 8)
    case .compact: (30, 10, 12, 6)
    case .default: (32, 12, 14, 8)
    case .group: (34, 12, 14, 8)
    case .lg: (36, 12, 14, 8)
    }
  }
}

/// The surface of a text field: `WebControlSurface` with the focus and invalid looks.
struct WebFieldSurface: View {
  let shape: WebShape
  var focused = false
  var invalid = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      WebControlSurface(shape: shape, border: border, raised: enabled && !focused && !invalid)
      if focused { shape.inset(by: 1).strokeBorder(ring, lineWidth: 3) }
    }
  }

  private var border: Color {
    if invalid { return Theme.destructive.opacity(focused ? 0.64 : 0.36) }
    return focused ? Theme.ring : Theme.input
  }

  private var ring: Color {
    invalid ? Theme.destructive.opacity(scheme == .dark ? 0.24 : 0.16) : Theme.ring.opacity(0.24)
  }
}

/// `input.tsx`, and `input-group.tsx` through `icon` and the trailing view:
/// `WebInput("Search", text: $query, icon: .search) { WebKbd("⌘F") }`.
/// It fills the width it is offered. `.focused` works on it as on a `TextField`.
struct WebInput<Trailing: View>: View {
  enum Variant { case `default`, ghost }

  private let placeholder: String
  @Binding private var text: String
  private let size: WebInputSize
  private let variant: Variant
  private let icon: Lucide?
  /// Shows a spinner in the icon's place.
  private let busy: Bool
  private let mono: Bool
  private let secure: Bool
  private let invalid: Bool
  /// Another height than the size's, as an input group with its own border has.
  private let height: CGFloat?
  private let trailing: Trailing
  @State private var hovering = false
  @FocusState private var focused: Bool
  @Environment(\.isEnabled) private var enabled

  init(
    _ placeholder: String = "", text: Binding<String>, size: WebInputSize = .default, height: CGFloat? = nil,
    variant: Variant = .default, icon: Lucide? = nil, busy: Bool = false, mono: Bool = false, secure: Bool = false,
    invalid: Bool = false, @ViewBuilder trailing: () -> Trailing
  ) {
    self.placeholder = placeholder
    _text = text
    (self.size, self.variant, self.icon) = (size, variant, icon)
    (self.mono, self.secure, self.invalid, self.busy, self.height) = (mono, secure, invalid, busy, height)
    self.trailing = trailing()
  }

  var body: some View {
    let metrics = size.metrics
    let shape = WebShape(radius: Zoom.px(metrics.radius))
    let hasTrailing = Trailing.self != EmptyView.self
    HStack(spacing: 0) {
      if let icon {
        ZStack { if busy { WebSpinner(size: 16) } else { Icon(icon, size: 16) } }
          .opacity(0.8).padding(.trailing, Zoom.px(size == .sm ? 4 : 6)).padding(.leading, size == .sm ? 0 : -Zoom.px(2))
      }
      field
        .textFieldStyle(.plain)
        .foregroundStyle(Theme.foreground)
        .focused($focused)
        .focusEffectDisabled()
        .tint(Theme.foreground)
        .textStyle(.px(metrics.text), mono: mono)
      if hasTrailing { trailing.padding(.leading, Zoom.px(8)) }
    }
    .foregroundStyle(Theme.foreground)
    .padding(.leading, Zoom.px(metrics.padding))
    .padding(.trailing, Zoom.px(hasTrailing ? 4 : metrics.padding))
    .frame(minWidth: 0, maxWidth: .infinity)
    .frame(height: Zoom.px(height ?? metrics.height))
    .background {
      if variant == .default || focused {
        WebFieldSurface(shape: shape, focused: focused, invalid: invalid)
      } else if hovering {
        shape.fill(Theme.muted.opacity(0.4))
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { focused = true }
    .onHover { if variant == .ghost { hovering = $0 } }
    .webDisabled(!enabled)
  }

  @ViewBuilder private var field: some View {
    let prompt = Text(placeholder).foregroundStyle(Theme.placeholder)
    if !enabled {
      // A disabled TextField dims its text a second time.
      (text.isEmpty ? prompt : Text(secure ? String(repeating: "•", count: text.count) : text)).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    } else if secure {
      SecureField(placeholder, text: $text, prompt: prompt)
    } else {
      TextField(placeholder, text: $text, prompt: prompt)
    }
  }
}

extension WebInput where Trailing == EmptyView {
  init(
    _ placeholder: String = "", text: Binding<String>, size: WebInputSize = .default, height: CGFloat? = nil,
    variant: Variant = .default, icon: Lucide? = nil, busy: Bool = false, mono: Bool = false, secure: Bool = false, invalid: Bool = false
  ) {
    self.init(
      placeholder, text: text, size: size, height: height, variant: variant, icon: icon, busy: busy, mono: mono, secure: secure, invalid: invalid,
      trailing: { EmptyView() })
  }
}

/// `draft-input.tsx`: edits a copy, and hands it over on Return or when the field loses the focus.
struct WebDraftInput: View {
  let placeholder: String
  let value: String
  var size = WebInputSize.default
  var mono = false
  let commit: (String) -> Void
  @State private var draft: String?
  @FocusState private var focused: Bool

  init(
    _ placeholder: String = "", value: String, size: WebInputSize = .default, mono: Bool = false,
    commit: @escaping (String) -> Void
  ) {
    (self.placeholder, self.value, self.size, self.mono, self.commit) = (placeholder, value, size, mono, commit)
  }

  var body: some View {
    WebInput(placeholder, text: Binding { draft ?? value } set: { draft = $0 }, size: size, mono: mono)
      .focused($focused)
      .onSubmit { finish() }
      .onChange(of: focused) { if !focused { finish() } }
      .onKeyPress(.escape) {
        guard draft != nil else { return .ignored }
        draft = nil
        return .handled
      }
      .webFieldDraft($draft, focused: focused)
      .onDisappear { finish() }
  }

  private func finish() {
    if let draft, draft != value { commit(draft) }
    draft = nil
  }
}

/// `label.tsx`: the caption of a field.
struct WebLabel: View {
  let title: String

  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).textStyle(.sm.leading(16), .medium).foregroundStyle(Theme.foreground)
  }
}

/// `number-field.tsx`: minus and plus around a number that can also be typed. Up and Down step it.
struct WebNumberField: View {
  enum Size { case sm, `default`, lg }

  @Binding var value: Double
  var range: ClosedRange<Double> = -.greatestFiniteMagnitude ... .greatestFiniteMagnitude
  var step = 1.0
  var size = Size.default
  var label = ""
  /// The unit, inside the field.
  var suffix = ""
  var startsFocused = false
  /// Return, or the focus leaving, after the value is set.
  var ended: () -> Void = {}
  @State private var draft: String?
  @FocusState private var focused: Bool
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    let shape = WebShape(radius: Zoom.px(8))
    HStack(spacing: 0) {
      stepper(.minus, "Decrease", by: -step, join: .trailing).disabled(value <= range.lowerBound)
      TextField(label, text: Binding { draft ?? Self.text(value) } set: { draft = $0 })
        .textFieldStyle(.plain)
        .foregroundStyle(Theme.foreground)
        .multilineTextAlignment(.center)
        .focused($focused)
        .focusEffectDisabled()
        .tint(Theme.foreground)
        .textStyle(.sm).monospacedDigit()
        .padding(.horizontal, Zoom.px(size == .sm ? 9 : 11))
        .onSubmit {
          commit()
          ended()
        }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
          move(by: (press.key == .upArrow ? step : -step) * (press.modifiers.contains(.shift) ? 10 : 1))
          return .handled
        }
      if !suffix.isEmpty { Text(suffix).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(8)) }
      stepper(.plus, "Increase", by: step, join: .leading).disabled(value >= range.upperBound)
    }
    .padding(1)
    .frame(height: Zoom.px(size == .sm ? 28 : size == .lg ? 36 : 32))
    .background { WebFieldSurface(shape: shape, focused: focused) }
    .webDisabled(!enabled)
    .onChange(of: focused) {
      guard !focused else { return }
      commit()
      ended()
    }
    .onDisappear { commit() }
    .webFieldDraft($draft, focused: focused)
    .onAppear { if startsFocused { focused = true } }
  }

  private func stepper(_ icon: Lucide, _ label: String, by amount: Double, join: WebJoin) -> some View {
    Button { move(by: amount) } label: {
      Icon(icon, size: 16).frame(width: Zoom.px(size == .sm ? 34 : 38)).frame(maxHeight: .infinity)
    }
    .buttonStyle(StepLook(join: join))
    .buttonRepeatBehavior(.enabled)
    .focusable(false)
    .accessibilityLabel(label)
  }

  private struct StepLook: ButtonStyle {
    let join: WebJoin

    func makeBody(configuration: Configuration) -> some View { Look(label: configuration.label, join: join) }

    struct Look<Label: View>: View {
      let label: Label
      let join: WebJoin
      @State private var hovering = false
      @Environment(\.isEnabled) private var enabled

      var body: some View {
        label
          .foregroundStyle(Theme.foreground)
          .background { if hovering, enabled { WebShape(radius: Zoom.px(7), join: join).fill(Theme.accent) } }
          .contentShape(Rectangle())
          .onHover { hovering = $0 }
          .webPointer()
      }
    }
  }

  private func move(by amount: Double) {
    commit()
    set(value + amount)
  }

  private func commit() {
    guard let draft else { return }
    self.draft = nil
    if let typed = try? Double(draft, format: .number) { set(typed) }
  }

  private func set(_ next: Double) {
    let next = min(max(next, range.lowerBound), range.upperBound)
    if next != value { value = next }
  }

  private static func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...3))) }
}

extension WebNumberField {
  init(
    _ label: String = "", value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, size: Size = .default,
    suffix: String = "", startsFocused: Bool = false, ended: @escaping () -> Void = {}
  ) {
    self.init(
      value: Binding { Double(value.wrappedValue) } set: { value.wrappedValue = Int($0.rounded()) },
      range: Double(range.lowerBound)...Double(range.upperBound), step: Double(step), size: size, label: label,
      suffix: suffix, startsFocused: startsFocused, ended: ended)
  }
}

// MARK: - Textarea

/// Completion over a `WebTextArea`: where its caret is, and the commands an open list takes first.
struct WebTextCompletion {
  /// Nil without focus or with a selection. Setting it with new text moves the caret there.
  var caret: Binding<Int?>
  var command: (Selector) -> Bool
}

extension EnvironmentValues {
  @Entry var webTextCompletion: WebTextCompletion?
  /// A `WebTextArea` takes the focus when it appears.
  @Entry var webTextAutofocus = false
}

/// `textarea.tsx`: grows with its text up to 256 px, and its corner drags it taller.
/// `rows` sets the least number of lines shown. ⌘Return calls `onSubmit`.
struct WebTextArea: View {
  /// `code` is 12 px monospaced, for JSON.
  enum Size { case sm, `default`, lg, code }

  private let placeholder: String
  @Binding private var text: String
  private let size: Size
  private let rows: Int?
  private let mono: Bool
  private let invalid: Bool
  private let highlight: ((String) -> [(NSRange, NSColor)])?
  private let onSubmit: (() -> Void)?
  private let bare: Bool
  @State private var focused = false
  @State private var dragged: CGFloat?
  @State private var dragStart: CGFloat?
  @State private var height: CGFloat = 0
  @Environment(\.isEnabled) private var enabled

  init(
    _ placeholder: String = "", text: Binding<String>, size: Size = .default, rows: Int? = nil, mono: Bool = false,
    invalid: Bool = false, highlight: ((String) -> [(NSRange, NSColor)])? = nil, onSubmit: (() -> Void)? = nil
  ) {
    self.placeholder = placeholder
    _text = text
    (self.size, self.rows, self.mono, self.invalid) = (size, rows, mono || size == .code, invalid)
    (self.highlight, self.onSubmit, bare) = (highlight, onSubmit, false)
  }

  /// A card's own message field: no surface of its own (`px-3.5 pt-3 pb-1`).
  init(bare placeholder: String, text: Binding<String>, rows: Int, onSubmit: @escaping () -> Void) {
    self.placeholder = placeholder
    _text = text
    (size, self.rows, mono, invalid, highlight, self.onSubmit, bare) = (.default, rows, false, false, nil, onSubmit, true)
  }

  var body: some View {
    if bare {
      WebTextAreaView(
        text: $text, placeholder: placeholder, placeholderColor: Theme.ns(.mutedForeground).opacity(0.7), mono: false,
        inset: NSSize(width: Zoom.px(14), height: Zoom.px(4)), minimum: Zoom.px(CGFloat(rows ?? 2) * 20 - 8),
        maximum: Zoom.px(248), fixed: nil, enabled: enabled, color: Theme.ns(.foreground),
        style: .sm, highlight: nil, focus: { _ in }, onSubmit: onSubmit)
        .padding(.top, Zoom.px(8))
        .webDisabled(!enabled)
    } else {
      field
    }
  }

  @ViewBuilder private var field: some View {
    let (inset, line, least): (NSSize, CGFloat, CGFloat) =
      switch size {
      case .sm: (NSSize(width: 9, height: 3), 20, 66)
      case .default: (NSSize(width: 11, height: 5), 20, 70)
      case .lg: (NSSize(width: 11, height: 7), 20, 74)
      case .code: (NSSize(width: 12, height: 12), 20, 176)
      }
    let minimum = Zoom.px(rows.map { CGFloat($0) * line + inset.height * 2 } ?? least)
    WebTextAreaView(
      text: $text, placeholder: placeholder, mono: mono, inset: NSSize(width: Zoom.px(inset.width), height: Zoom.px(inset.height)),
      minimum: minimum, maximum: Zoom.px(256), fixed: dragged, enabled: enabled,
      color: Theme.ns(.foreground), style: size == .code ? .xs.leading(20) : .sm, highlight: highlight, focus: { focused = $0 },
      onSubmit: onSubmit)
      .padding(1)
      .background { WebFieldSurface(shape: WebShape(radius: Zoom.px(size == .code ? 12 : 8)), focused: focused, invalid: invalid) }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
      .overlay(alignment: .bottomTrailing) { grip(minimum: minimum) }
      .webDisabled(!enabled)
  }

  private func grip(minimum: CGFloat) -> some View {
    ResizeGrip().stroke(Theme.foreground.opacity(0.6), lineWidth: 1)
      .frame(width: 9, height: 9)
      .padding(2)
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: .bottom))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let start = dragStart ?? height - 2
            dragStart = start
            dragged = max(minimum, start + drag.translation.height)
          }
          .onEnded { _ in dragStart = nil }
      )
      .accessibilityHidden(true)
  }

  private struct ResizeGrip: Shape {
    func path(in rect: CGRect) -> Path {
      var path = Path()
      for length in [rect.width - 1, 3] {
        path.move(to: CGPoint(x: rect.maxX - length, y: rect.maxY - 1))
        path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - length))
      }
      return path
    }
  }
}

private struct WebTextAreaView: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  var placeholderColor: NSColor?
  let mono: Bool
  let inset: NSSize
  let minimum: CGFloat
  let maximum: CGFloat
  let fixed: CGFloat?
  let enabled: Bool
  let color: NSColor
  let style: TextStyle
  let highlight: ((String) -> [(NSRange, NSColor)])?
  let focus: (Bool) -> Void
  let onSubmit: (() -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let view = AreaTextView(usingTextLayoutManager: false)
    view.delegate = context.coordinator
    view.isRichText = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isVerticallyResizable = true
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    view.autoresizingMask = .width
    view.textContainer?.widthTracksTextView = true
    view.textContainer?.lineFragmentPadding = 0
    let scroll = NSScrollView()
    scroll.documentView = view
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.verticalScrollElasticity = .none
    if context.environment.webTextAutofocus {
      Task {
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
      }
    }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.area = self
    context.coordinator.completion = context.environment.webTextCompletion
    guard let view = scroll.documentView as? AreaTextView else { return }
    (view.focus, view.submit, view.placeholder, view.placeholderColor) = (focus, onSubmit, placeholder, placeholderColor)
    view.setAccessibilityPlaceholderValue(placeholder)
    view.isEditable = enabled
    view.isSelectable = enabled
    view.textContainerInset = inset
    view.insertionPointColor = color
    let look = AreaTextView.Look(font: style.nsFont(mono: mono), style: style, mono: mono, color: color)
    let changed = view.string != text && !view.hasMarkedText()
    if changed {
      let caret = context.coordinator.completion?.caret.wrappedValue
      context.coordinator.updating = true
      view.string = text
      if let caret, caret <= text.utf16.count { view.setSelectedRange(NSRange(location: caret, length: 0)) }
      context.coordinator.updating = false
    }
    if changed || view.look != look { view.apply(look, highlight: highlight) }
    view.needsDisplay = true
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
    guard let view = scroll.documentView as? AreaTextView else { return nil }
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 200
    return CGSize(width: width, height: fixed ?? min(max(view.height(width: width), minimum), maximum))
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var area: WebTextAreaView?
    var completion: WebTextCompletion?
    var updating = false

    func textViewDidChangeSelection(_ notification: Notification) {
      guard !updating, let completion, let view = notification.object as? NSTextView else { return }
      let range = view.selectedRange()
      completion.caret.wrappedValue = range.length == 0 ? range.location : nil
    }

    func textDidEndEditing(_ notification: Notification) { completion?.caret.wrappedValue = nil }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool { completion?.command(selector) ?? false }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? AreaTextView else { return }
      area?.text = view.string
      if let look = view.look, let highlight = area?.highlight { view.apply(look, highlight: highlight) }
      view.needsDisplay = true
      view.enclosingScrollView?.invalidateIntrinsicContentSize()
    }
  }

  final class AreaTextView: NSTextView {
    struct Look: Equatable {
      let font: NSFont
      let style: TextStyle
      let mono: Bool
      let color: NSColor
    }

    private(set) var look: Look?
    var focus: ((Bool) -> Void)?
    var submit: (() -> Void)?
    var placeholder = ""
    var placeholderColor: NSColor?
    private var measured: (width: CGFloat, text: String, look: Look?, height: CGFloat)?

    func apply(_ look: Look, highlight: ((String) -> [(NSRange, NSColor)])?) {
      self.look = look
      var attributes = look.style.attributes(mono: look.mono)
      attributes[.foregroundColor] = look.color
      typingAttributes = attributes
      defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
      textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: string.utf16.count))
      for (range, color) in highlight?(string) ?? [] { textStorage?.addAttribute(.foregroundColor, value: color, range: range) }
    }

    func height(width: CGFloat) -> CGFloat {
      if let measured, measured.width == width, measured.text == string, measured.look == look { return measured.height }
      let text = NSAttributedString(string: string.isEmpty || string.hasSuffix("\n") ? string + " " : string, attributes: typingAttributes)
      let box = text.boundingRect(
        with: NSSize(width: max(1, width - textContainerInset.width * 2), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      let height = ceil(box.height) + textContainerInset.height * 2
      measured = (width, string, look, height)
      return height
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard string.isEmpty, !hasMarkedText() else { return }
      var attributes = typingAttributes
      attributes[.foregroundColor] = placeholderColor ?? look?.color.withAlphaComponent(0.5)
      placeholder.draw(
        in: bounds.insetBy(dx: textContainerInset.width, dy: textContainerInset.height), withAttributes: attributes)
    }

    override func becomeFirstResponder() -> Bool {
      let result = super.becomeFirstResponder()
      if result { focus?(true) }
      return result
    }

    override func resignFirstResponder() -> Bool {
      let result = super.resignFirstResponder()
      if result { focus?(false) }
      return result
    }

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36, event.modifierFlags.contains(.command), let submit { submit() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.keyCode == 36, event.modifierFlags.contains(.command), window?.firstResponder === self, let submit
      else { return super.performKeyEquivalent(with: event) }
      submit()
      return true
    }

    // Tab moves between fields, as in a browser.
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }
  }
}

// MARK: - Select trigger

enum WebSelectSize {
  case xs, compact, sm, `default`, lg

  fileprivate var metrics: (height: CGFloat, padding: CGFloat, gap: CGFloat, text: CGFloat, radius: CGFloat) {
    switch self {
    case .xs: (24, 8, 4, 12, 6)
    case .compact: (28, 8, 4, 14, 6)
    case .sm: (28, 10, 6, 14, 8)
    case .default: (32, 12, 8, 14, 8)
    case .lg: (36, 12, 8, 14, 8)
    }
  }
}

/// `SelectTrigger` / `SelectButton`: a value with a chevron at the end, as the style of any button or popup trigger.
/// At least 144 px wide, and as wide as offered with `fill`.
struct WebSelectTriggerStyle: ButtonStyle {
  enum Variant { case `default`, ghost }
  var size = WebSelectSize.default
  var variant = Variant.default
  var fill = false
  var minWidth: CGFloat = 144

  func makeBody(configuration: Configuration) -> some View { Look(style: self, label: configuration.label) }

  private struct Look<Label: View>: View {
    let style: WebSelectTriggerStyle
    let label: Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.webPopupOpen) private var open

    var body: some View {
      let metrics = style.size.metrics
      let ghost = style.variant == .ghost
      let active = open == true || hovering && enabled
      let shape = WebShape(radius: Zoom.px(metrics.radius))
      let padding = ghost && metrics.padding == 8 ? 12 : metrics.padding
      let text = ghost && !active ? Theme.secondaryLabel : Theme.foreground
      HStack(spacing: Zoom.px(metrics.gap)) {
        label.lineLimit(1).textStyle(.px(metrics.text))
          .frame(maxWidth: ghost && !style.fill ? nil : .infinity, alignment: .leading)
        Icon(.chevronDown, size: 14).opacity(0.7).padding(.trailing, -Zoom.px(4))
          .foregroundStyle(ghost ? text : Theme.iconMuted)
      }
      .foregroundStyle(text)
      .environment(\.webCurrentColor, text)
      .padding(.horizontal, Zoom.px(padding))
      .frame(minWidth: ghost ? nil : Zoom.px(style.minWidth), maxWidth: style.fill ? .infinity : nil)
      .frame(height: Zoom.px(metrics.height))
      .fixedSize(horizontal: !style.fill, vertical: false)
      .background {
        if ghost {
          if active { shape.fill(Theme.accent) }
        } else if focused {
          WebFieldSurface(shape: shape, focused: true)
        } else {
          WebControlSurface(shape: shape, raised: enabled && open != true)
        }
      }
      .overlay { if ghost, focused { shape.inset(by: 1).strokeBorder(Theme.ring, lineWidth: 2) } }
      .contentShape(Rectangle())
      .webDisabled(!enabled)
      .onHover { if ghost { hovering = $0 } }
      .webPointer()
      .focusEffectDisabled()
    }
  }
}

extension ButtonStyle where Self == WebSelectTriggerStyle {
  static func webSelect(
    size: WebSelectSize = .default, variant: WebSelectTriggerStyle.Variant = .default, fill: Bool = false
  ) -> WebSelectTriggerStyle {
    WebSelectTriggerStyle(size: size, variant: variant, fill: fill)
  }
}
