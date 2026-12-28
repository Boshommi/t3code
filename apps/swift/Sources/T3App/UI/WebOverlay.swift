import AppKit
import CoreImage
import SwiftUI

/// What a dialog or sheet looks like and how it closes.
enum WebOverlayRole: Equatable {
  /// Closes on Escape, its close button and a click outside. An alert has only Escape and its buttons.
  case dialog, alert
  /// `AppRouteModal`: a page of its own, such as Settings, over nearly the whole window.
  case app
  /// A picture or video on black, without a surface of its own.
  case media
  /// Slides in from an edge.
  case sheet(HorizontalEdge)
  /// The command palette and pickers like it: hangs from a quarter of the way down and hugs its rows.
  case command
}

extension EnvironmentValues {
  @Entry var webOverlayRole: WebOverlayRole?
  /// Set for a default action's button, which then takes the initial focus from the fields.
  @Entry var webOverlayModel: WebOverlayModel?
}

@MainActor @Observable final class WebOverlayModel {
  fileprivate(set) var shown = false
  /// Dialogs opened from inside this one, which push it back.
  fileprivate(set) var nested = 0
  @ObservationIgnored var hasDefaultAction = false
  @ObservationIgnored var focusesField = false
  /// `disablePointerDismissal`.
  @ObservationIgnored var ignoresOutsideClicks = false
  /// Takes Escape first; false lets it close the overlay.
  @ObservationIgnored var onEscape: (() -> Bool)?
  /// The box itself, from the window's top left; a click beside it is one outside.
  @ObservationIgnored fileprivate var frame = CGRect.zero
}

/// Dialogs, alerts and sheets over a window, inside its bounds, as on the web. The window behind is dimmed and
/// blurred by the compositor, and gets no clicks, keys or commands until the overlay closes.
@MainActor final class WebOverlay {
  /// The innermost last.
  private(set) static var open: [WebOverlay] = []
  private static var monitor: Any?

  /// The window in use, for what no view presents.
  static var front: NSWindow? {
    WebGallery.window ?? NSApp.keyWindow?.root ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
  }

  /// Off while an operation must finish: Escape and clicks outside do nothing.
  var closable: Bool
  private let role: WebOverlayRole
  let model = WebOverlayModel()
  private let view: WebOverlayView
  private let hosting: WebOverlayHost
  private let parent: WebOverlay?
  private let onClose: () -> Void
  private weak var restoreTo: NSResponder?

  /// `source` is a view inside the window, or inside the dialog this one is nested in.
  init?(
    role: WebOverlayRole, width: CGFloat?, closable: Bool = true, in window: NSWindow, from source: NSView? = nil,
    content: AnyView, environment: EnvironmentValues? = nil, onClose: @escaping () -> Void
  ) {
    let window = window.root
    guard let frame = window.contentView?.superview else { return nil }
    (self.role, self.closable, self.onClose) = (role, closable, onClose)
    parent = source.flatMap { source in Self.open.last { source.isDescendant(of: $0.view) } }
    restoreTo = Self.owner(of: window.firstResponder)
    view = WebOverlayView(frame: frame.bounds)
    view.autoresizingMask = [.width, .height]
    hosting = WebOverlayHost(rootView: AnyView(EmptyView()))
    hosting.safeAreaRegions = []
    hosting.sizingOptions = []
    hosting.frame = view.bounds
    hosting.autoresizingMask = [.width, .height]
    view.addSubview(hosting)
    view.dim(role)
    view.model = model
    view.onClickOutside = { [weak self] in
      if let self, self.closable, !self.model.ignoresOutsideClicks, self.role != .alert { self.onClose() }
    }
    update(content: content, width: width, environment: environment)
    // Toasts stay on top of dialogs.
    let toasts = frame.subviews.first { $0 is WebToastHost }
    frame.addSubview(view, positioned: toasts == nil ? .above : .below, relativeTo: toasts)
    Self.open.append(self)
    Self.watch()
    var outer = parent
    while let next = outer {
      next.model.nested += 1
      outer = next.parent
    }
    window.makeFirstResponder(view)
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      model.shown = true
      if view.window?.firstResponder === view, role != .app, model.focusesField || !model.hasDefaultAction { focusField() }
    }
    view.show()
  }

  /// Without an `environment` to pass on, the window's own appearance holds.
  func update(content: AnyView, width: CGFloat?, environment given: EnvironmentValues?) {
    let (role, model) = (role, model)
    let dismiss = WebDismissAction(owner: ObjectIdentifier(self)) { [weak self] in self?.onClose() }
    hosting.rootView = AnyView(
      WebOverlayRoot(role: role, width: width, model: model, content: content)
        .modifier(WebOverlayShortcuts(role: role))
        .transformEnvironment(\.self) { environment in
          if let given { environment = given }
          environment.webLineBreaks()
          environment.webOverlayRole = role
          environment.webOverlayModel = model
          environment.webPopupSpace = WebPopupSpace()
          environment.webPopupOpen = nil
          environment.webCurrentColor = nil
          environment.webJoin = .none
          environment.isEnabled = true
          environment.lineLimit = nil
          environment.multilineTextAlignment = .leading
          environment.webDismiss = dismiss
        })
  }

  /// Takes it off the screen. Dismissing goes through `onClose`, whose owner then calls this.
  func close() {
    guard let index = Self.open.firstIndex(where: { $0 === self }) else { return }
    Self.open.remove(at: index)
    Self.watch()
    var outer = parent
    while let next = outer {
      next.model.nested -= 1
      outer = next.parent
    }
    let window = view.window
    let focused = (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    if focused, let restoreTo, (restoreTo as? NSView)?.window === window { window?.makeFirstResponder(restoreTo) }
    model.shown = false
    view.inert = true
    // What a command runs next must not wait for the fade.
    Shortcuts.shared.dropScopes(in: view)
    view.hide { [hosting, view] in
      hosting.rootView = AnyView(EmptyView())
      view.removeFromSuperview()
    }
  }

  /// A text field's field editor stands in for the field; focus goes back to the field.
  private static func owner(of responder: NSResponder?) -> NSResponder? {
    if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder { return field }
    return responder
  }

  func focusField() {
    func field(in view: NSView) -> NSView? {
      if let text = view as? NSTextField, text.isEditable { return text }
      if let text = view as? NSTextView, text.isEditable { return text }
      return view.subviews.lazy.compactMap(field).first
    }
    if let field = field(in: hosting) { view.window?.makeFirstResponder(field) }
  }

  // MARK: Keys

  private static func watch() {
    if open.isEmpty {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    } else if monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { handle($0) ? nil : $0 }
    }
  }

  private static func handle(_ event: NSEvent) -> Bool {
    guard WebPopup.open.isEmpty, !Shortcuts.shared.recording,
      let top = open.last(where: { $0.view.window === event.window }), let window = event.window
    else { return false }
    if let input = window.firstResponder as? NSTextInputClient, input.hasMarkedText() { return false }
    switch event.keyCode {
    case 53:
      if event.isARepeat || WebFieldDraft.revert?() == true || top.model.onEscape?() == true { return true }
      if top.closable { top.onClose() }
      return true
    case 48:
      // Tab stays inside.
      DispatchQueue.main.async {
        guard open.last === top, (window.firstResponder as? NSView)?.isDescendant(of: top.view) != true else { return }
        window.makeFirstResponder(top.view)
        top.focusField()
      }
      return false
    default: return false
    }
  }
}

extension NSWindow {
  /// The window a popup belongs to in the end.
  var root: NSWindow { parent?.root ?? self }
}

/// Key equivalents reach only the innermost overlay, so a dialog below cannot answer Return.
private final class WebOverlayHost: NSHostingView<AnyView> {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    WebOverlay.isInnermost(self) ? super.performKeyEquivalent(with: event) : false
  }
}

extension WebOverlay {
  fileprivate static func isInnermost(_ hosting: NSView) -> Bool {
    open.last { $0.hosting.window === hosting.window }?.hosting === hosting
  }
}

/// Covers the whole window frame, title bar included, except the traffic lights.
private final class WebOverlayView: NSView {
  var inert = false
  var model: WebOverlayModel?
  var onClickOutside: () -> Void = {}
  private let backdrop = NSView()
  private var role = WebOverlayRole.dialog
  private var holes: [CGRect] = []

  override var acceptsFirstResponder: Bool { true }

  func dim(_ role: WebOverlayRole) {
    self.role = role
    backdrop.wantsLayer = true
    backdrop.frame = bounds
    backdrop.autoresizingMask = [.width, .height]
    addSubview(backdrop, positioned: .below, relativeTo: nil)
    if role == .media { return }
    backdrop.layerUsesCoreImageFilters = true
    let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: Self.blurRadius])
    backdrop.layer?.backgroundFilters = blur.map { [$0] }
  }

  /// The web's 4px, which is half that here.
  private static let blurRadius: CGFloat = 2

  private static var still: Bool { Debug.unseen || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func show() {
    guard !Self.still else { return }
    backdrop.alphaValue = 0
    NSAnimationContext.runAnimationGroup {
      $0.duration = 0.2
      backdrop.animator().alphaValue = 1
    }
  }

  func hide(then done: @escaping @MainActor () -> Void) {
    guard !Self.still, window != nil else { return done() }
    NSAnimationContext.runAnimationGroup {
      $0.duration = 0.2
      backdrop.animator().alphaValue = 0
    } completionHandler: {
      MainActor.assumeIsolated { done() }
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    tint()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    tint()
  }

  private func tint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color =
        switch role {
        case .media: NSColor.black.withAlphaComponent(0.75)
        case .sheet: Theme.ns(.background).withAlphaComponent(0.6)
        case .dialog, .alert, .command, .app: Theme.ns(.dialogBackdrop)
        }
      backdrop.layer?.backgroundColor = color.cgColor
    }
  }

  override func layout() {
    super.layout()
    guard let window, let frame = superview else { return }
    let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    // The traffic lights keep their spot from the top, so their holes move as the window resizes.
    holes = buttons.compactMap { window.standardWindowButton($0) }.filter { !$0.isHidden }
      .map { $0.convert($0.bounds, to: frame).insetBy(dx: -1, dy: -1) }
    let mask = CAShapeLayer()
    let path = CGMutablePath()
    path.addRect(bounds)
    for hole in holes { path.addRect(hole) }
    mask.path = path
    mask.fillRule = .evenOdd
    backdrop.layer?.mask = holes.isEmpty ? nil : mask
  }

  // Anything no control took stays here instead of reaching the window behind.
  override func mouseDown(with event: NSEvent) { onClickOutside() }
  override func rightMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // `point` is in the frame view's coordinates, as `holes` are.
    if inert || holes.contains(where: { $0.contains(point) }) { return nil }
    let fromTop = CGPoint(x: point.x, y: superview?.isFlipped == true ? point.y : bounds.height - point.y)
    return model?.frame.contains(fromTop) == true ? super.hitTest(point) ?? self : self
  }
}

private struct WebOverlayRoot: View {
  let role: WebOverlayRole
  let width: CGFloat?
  let model: WebOverlayModel
  let content: AnyView
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    GeometryReader { box in
      ZStack(alignment: alignment) {
        Color.clear
        popup(in: box.size)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.frame = $0 }
          .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
          .opacity(model.shown ? role == .app ? 1 : 1 - 0.1 * Double(model.nested) : 0)
          .padding(.top, role == .command ? WebCommandViewport.top(box.size.height) : 0)
      }
      .animation(still || Debug.unseen ? nil : .easeInOut(duration: 0.2), value: model.shown)
      .animation(still || Debug.unseen ? nil : .easeInOut(duration: 0.2), value: model.nested)
    }
  }

  private var alignment: Alignment {
    switch role {
    case .sheet(let edge): edge == .leading ? .leading : .trailing
    case .command: .top
    case .dialog, .alert, .media, .app: .center
    }
  }

  @ViewBuilder private func popup(in size: CGSize) -> some View {
    switch role {
    case .sheet(let edge):
      content
        .frame(width: min(Zoom.px(width ?? 448), size.width - Zoom.px(48)), height: size.height, alignment: .top)
        .offset(x: model.shown ? 0 : Zoom.px(32) * (edge == .leading ? -1 : 1))
    case .media:
      content.frame(maxWidth: size.width * 0.92, maxHeight: size.height * 0.92).fixedSize().scaleEffect(scale)
    case .command:
      WebHugHeight(limit: WebCommandViewport.limit(size.height)) { content }
        .frame(width: WebCommandViewport.width(size.width))
        .scaleEffect(scale)
    case .app:
      let insets = Self.appInsets(size)
      content
        .padding(Theme.borderWidth)
        .frame(
          width: min(Zoom.px(1280), size.width - 2 * insets.side), height: min(Zoom.px(960), size.height - insets.top - insets.side))
        .background(Theme.background)
        .clipShape(rounded(Theme.Radius.xl2))
        .outline(Theme.border, radius: Theme.Radius.xl2)
        .background { Color.clear.boxShadow(.xl2.opacity(0.4), radius: Theme.Radius.xl2) }
        .scaleEffect(model.shown ? 1 : 0.985)
        .padding(.top, insets.top).padding(.bottom, insets.side)
    case .dialog, .alert:
      content
        .frame(width: min(Zoom.px(width ?? 512), size.width - Zoom.px(32)))
        .frame(maxHeight: size.height - Zoom.px(32))
        .scaleEffect(scale, anchor: model.nested > 0 ? .top : .center)
        .offset(y: -Zoom.px(20) * CGFloat(model.nested))
    }
  }

  /// The top one also clears the traffic lights.
  private static func appInsets(_ size: CGSize) -> (side: CGFloat, top: CGFloat) {
    let side = Zoom.px(size.width >= Zoom.px(1024) ? 40 : 24)
    return (side, max(side, TitleBar.height))
  }

  private var scale: CGFloat { (1 - 0.1 * CGFloat(model.nested)) * (model.shown ? 1 : 0.98) }
}

/// `COMMAND_VIEWPORT_CLASS`: where the palette and the recent-thread list hang.
enum WebCommandViewport {
  static func top(_ height: CGFloat) -> CGFloat {
    max(min(height * 0.25, height * 0.9 - Zoom.px(420)), height * 0.1, Zoom.px(16)).rounded()
  }

  static func limit(_ height: CGFloat) -> CGFloat { min(Zoom.px(420), height * 0.9 - top(height)) }
  static func width(_ width: CGFloat) -> CGFloat { min(Zoom.px(576), width - Zoom.px(32)) }
}

/// A dialog holds back the window's commands. A page of its own decides which ones it lets through.
private struct WebOverlayShortcuts: ViewModifier {
  let role: WebOverlayRole

  func body(content: Content) -> some View {
    if role == .app { content } else { content.shortcutHandlers([:], modal: true) }
  }
}

// MARK: - Presenting

private struct WebOverlayAnchor: NSViewRepresentable {
  let role: WebOverlayRole
  let width: CGFloat?
  let closable: Bool
  let content: AnyView
  let close: () -> Void

  func makeNSView(context: Context) -> AnchorView { AnchorView() }

  func updateNSView(_ view: AnchorView, context: Context) {
    view.request = self
    view.environment = context.environment
    view.overlay?.closable = closable
    view.overlay?.update(content: content, width: width, environment: context.environment)
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
    view.request = nil
    view.overlay?.close()
  }

  final class AnchorView: NSView {
    var request: WebOverlayAnchor?
    var environment = EnvironmentValues()
    var overlay: WebOverlay?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, overlay == nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let request, let window, overlay == nil else { return }
        overlay = WebOverlay(
          role: request.role, width: request.width, closable: request.closable, in: window, from: self,
          content: request.content, environment: environment, onClose: { [weak self] in self?.request?.close() })
      }
    }
  }
}

extension View {
  /// The web's dialog, in place of `.sheet`: `WebDialog(…)` or any content, which closes it with `\.webDismiss`.
  /// `width` is the web's max width: md 448, lg 512, xl 576, 2xl 672, 3xl 768, 4xl 896.
  func webDialog(
    isPresented: Binding<Bool>, width: CGFloat = 512, closable: Bool = true, @ViewBuilder content: () -> some View
  ) -> some View {
    webOverlay(.dialog, isPresented, width: width, closable: closable, content: content)
  }

  func webDialog<Item>(
    item: Binding<Item?>, width: CGFloat = 512, closable: Bool = true, @ViewBuilder content: (Item) -> some View
  ) -> some View {
    webDialog(isPresented: item.present(), width: width, closable: closable) {
      if let value = item.wrappedValue { content(value) }
    }
  }

  /// The web's alert dialog, in place of `.alert` and `.confirmationDialog`. `actions` are `WebButton`s and
  /// `WebDialogAction`s; Cancel is added before them, unless `cancel` is nil.
  func webAlert(
    _ title: String, isPresented: Binding<Bool>, message: String? = nil, cancel: String? = "Cancel",
    @ViewBuilder actions: () -> some View
  ) -> some View {
    webOverlay(.alert, isPresented) {
      WebDialog(title, description: message, footer: {
        if let cancel { WebDialogClose(cancel) }
        actions()
      })
    }
  }

  /// An alert dialog with content of its own: a `WebDialog(…)`.
  func webAlert(
    isPresented: Binding<Bool>, width: CGFloat = 512, closable: Bool = true, @ViewBuilder content: () -> some View
  ) -> some View {
    webOverlay(.alert, isPresented, width: width, closable: closable, content: content)
  }

  /// A panel at the window's side: also a `WebDialog(…)`.
  func webSheet(
    isPresented: Binding<Bool>, edge: HorizontalEdge = .trailing, width: CGFloat = 448, closable: Bool = true,
    @ViewBuilder content: () -> some View
  ) -> some View {
    webOverlay(.sheet(edge), isPresented, width: width, closable: closable, content: content)
  }

  /// `AppRouteModal`. The content fills it and has its own header with a `WebAppModalClose`.
  func webAppModal(isPresented: Binding<Bool>, @ViewBuilder content: () -> some View) -> some View {
    webOverlay(.app, isPresented, content: content)
  }

  /// A picture or video over the darkened window.
  func webMediaDialog(isPresented: Binding<Bool>, @ViewBuilder content: () -> some View) -> some View {
    webOverlay(.media, isPresented, content: content)
  }

  private func webOverlay(
    _ role: WebOverlayRole, _ isPresented: Binding<Bool>, width: CGFloat? = nil, closable: Bool = true,
    @ViewBuilder content: () -> some View
  ) -> some View {
    background {
      if isPresented.wrappedValue {
        WebOverlayAnchor(role: role, width: width, closable: closable, content: AnyView(content())) {
          isPresented.wrappedValue = false
        }
      }
    }
  }
}

// MARK: - Parts

struct WebAppModalClose: View {
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    WebButton(icon: .x, label: "Close", size: .iconSm) { dismiss() }.webTooltip("Close (Esc)", side: .bottom)
  }
}

/// `DialogHeader`, `DialogPanel` and `DialogFooter` in one box, spaced as on the web. For dialogs, alerts and sheets.
struct WebDialog<Panel: View, Footer: View>: View {
  enum FooterStyle { case `default`, bare }

  let title: String?
  private var titleIcon: Lucide?
  private var steps: AnyView?
  private var isWizard = false
  let description: Text?
  let showsClose: Bool?
  let footerStyle: FooterStyle
  let panel: Panel
  let footer: Footer
  @Environment(\.webOverlayRole) private var role
  @Environment(\.webDismiss) private var dismiss

  init(
    _ title: String?, description: String? = nil, showsClose: Bool? = nil, footerStyle: FooterStyle = .default,
    @ViewBuilder panel: () -> Panel, @ViewBuilder footer: () -> Footer
  ) {
    self.init(title, description: description.map { Text($0) }, showsClose: showsClose, footerStyle: footerStyle, panel: panel, footer: footer)
  }

  init(
    _ title: String?, description: Text?, showsClose: Bool? = nil, footerStyle: FooterStyle = .default,
    @ViewBuilder panel: () -> Panel, @ViewBuilder footer: () -> Footer
  ) {
    (self.title, self.description, self.showsClose, self.footerStyle) = (title, description, showsClose, footerStyle)
    (self.panel, self.footer) = (panel(), footer())
  }

  /// An icon before the title.
  func titleIcon(_ icon: Lucide) -> Self {
    var copy = self
    copy.titleIcon = icon
    return copy
  }

  /// `wizard.tsx`: `WebWizardSteps` under the title, and a panel with a surface of its own.
  func wizard(@ViewBuilder steps: () -> some View = { EmptyView() }) -> Self {
    var copy = self
    (copy.steps, copy.isWizard) = (AnyView(steps()), true)
    return copy
  }

  private var hasPanel: Bool { Panel.self != EmptyView.self }
  private var hasFooter: Bool { Footer.self != EmptyView.self }
  private var hasHeader: Bool { title != nil || description != nil }
  private var isSheet: Bool { if case .sheet = role { true } else { false } }

  var body: some View {
    VStack(spacing: 0) {
      if hasHeader { header.fixedSize(horizontal: false, vertical: true) }
      if hasPanel { scroller.layoutPriority(-1) }
      if isSheet { Spacer(minLength: 0) }
      if hasFooter { bar.fixedSize(horizontal: false, vertical: true) }
    }
    .foregroundStyle(Theme.popoverForeground)
    .overlay(alignment: .topTrailing) {
      if showsClose ?? (role != .alert) {
        WebButton(icon: .x, label: "Close", size: .icon) { dismiss() }.padding(Zoom.px(8))
      }
    }
    .padding(isSheet ? 0 : Theme.borderWidth)
    .modifier(WebDialogSurface(role: role))
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if let title {
        HStack(spacing: Zoom.px(8)) {
          if let titleIcon { Icon(titleIcon, size: 16) }
          Text(title).textStyle(.xl.leading(times: TextStyle.snug), .semibold).accessibilityAddTraits(.isHeader)
        }
      }
      if let description { description.textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
      steps
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding([.horizontal, .top], Zoom.px(24))
    .padding(.bottom, Zoom.px(hasPanel ? 12 : 24))
  }

  private var scroller: some View {
    WebHugHeight(limit: .infinity) {
      WebScrollArea(fade: !isWizard) {
        VStack(alignment: .leading, spacing: Zoom.px(16)) { panel }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(24))
          .padding(.top, Zoom.px(isWizard ? 20 : hasHeader ? 4 : 24))
          .padding(.bottom, Zoom.px(isWizard ? 20 : hasFooter && footerStyle == .bare ? 4 : 24))
      }
    }
    .background { if isWizard { WebWizardSurface() } }
  }

  private var bar: some View {
    HStack(spacing: Zoom.px(8)) { footer }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.horizontal, Zoom.px(24)).padding(.vertical, Zoom.px(16))
      .padding(.top, footerStyle == .bare ? 0 : Theme.borderWidth)
      .background { if footerStyle == .default { Theme.muted.opacity(0.72).divider(.top) } }
  }
}

extension WebDialog where Panel == EmptyView {
  /// Name the argument: `footer: { … }`. A trailing closure is the panel.
  @_disfavoredOverload
  init(_ title: String?, description: String? = nil, showsClose: Bool? = nil, @ViewBuilder footer: () -> Footer) {
    self.init(title, description: description, showsClose: showsClose, panel: { EmptyView() }, footer: footer)
  }
}

extension WebDialog where Footer == EmptyView {
  init(_ title: String?, description: String? = nil, showsClose: Bool? = nil, @ViewBuilder panel: () -> Panel) {
    self.init(title, description: description, showsClose: showsClose, panel: panel, footer: { EmptyView() })
  }
}

private struct WebDialogSurface: ViewModifier {
  let role: WebOverlayRole?
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    if case .sheet(let edge) = role {
      content
        .padding(edge == .leading ? .trailing : .leading, Theme.borderWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
          Theme.popover.divider(edge == .leading ? .trailing : .leading).boxShadow(.lg.opacity(0.05))
        }
    } else {
      content
        .clipShape(rounded(Theme.Radius.xl2))
        .glass(.dialog, radius: Theme.Radius.xl2)
    }
  }
}

/// `DialogAction`: the button Return presses.
struct WebDialogAction: View {
  let title: String
  var variant = WebButtonVariant.default
  var size = WebButtonSize.default
  var loading = false
  let action: () -> Void
  @Environment(\.webOverlayModel) private var model

  init(
    _ title: String, variant: WebButtonVariant = .default, size: WebButtonSize = .default, loading: Bool = false,
    action: @escaping () -> Void
  ) {
    (self.title, self.variant, self.size, self.loading, self.action) = (title, variant, size, loading, action)
  }

  var body: some View {
    WebButton(title, variant: variant, size: size, loading: loading, action: action)
      .keyboardShortcut(.defaultAction)
      .onAppear { model?.hasDefaultAction = true }
  }
}

/// `DialogClose`: a button that only closes.
struct WebDialogClose: View {
  let title: String
  let variant: WebButtonVariant
  @Environment(\.webDismiss) private var dismiss

  init(_ title: String = "Cancel", variant: WebButtonVariant = .outline) { (self.title, self.variant) = (title, variant) }

  var body: some View { WebButton(title, variant: variant) { dismiss() } }
}

private struct WebIgnoresOutsideClicks: ViewModifier {
  @Environment(\.webOverlayModel) private var model
  func body(content: Content) -> some View { content.onAppear { model?.ignoresOutsideClicks = true } }
}

extension View {
  /// `disablePointerDismissal`, inside a dialog: a stray click beside it would lose what was typed.
  func webIgnoresOutsideClicks() -> some View { modifier(WebIgnoresOutsideClicks()) }

  /// `autoFocus` on a dialog's first text field, also when it has a `WebDialogAction`.
  func webAutoFocus() -> some View { modifier(WebAutoFocus()) }
}

private struct WebAutoFocus: ViewModifier {
  @Environment(\.webOverlayModel) private var model

  func body(content: Content) -> some View { content.onAppear { model?.focusesField = true } }
}

// MARK: - Confirm

/// The web's `LocalApi.confirm`: asks in an alert dialog and waits for the answer. Questions wait for each other.
extension WebOverlay {
  /// Presents `content` over the window in use until it calls `answer`; nil when closed or no window is open.
  static func ask<Answer: Sendable>(
    role: WebOverlayRole, width: CGFloat?, @ViewBuilder content: (@escaping (Answer) -> Void) -> some View
  ) async -> Answer? {
    guard let window = front else { return nil }
    var overlay: WebOverlay?
    let result = await withCheckedContinuation { (waiting: CheckedContinuation<Answer?, Never>) in
      var waiting: CheckedContinuation<Answer?, Never>? = waiting
      let answer = { (value: Answer?) in
        waiting?.resume(returning: value)
        waiting = nil
      }
      // No SwiftUI view presents it, so nothing hands the window's appearance down.
      let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      overlay = WebOverlay(
        role: role, width: width, in: window, content: AnyView(content { answer($0) }.environment(\.colorScheme, dark ? .dark : .light))
      ) { answer(nil) }
      if overlay == nil { answer(nil) }
    }
    overlay?.close()
    return result
  }
}

@MainActor enum WebConfirm {
  private static var queue: Task<Bool, Never>?

  /// The line that ends in a question mark becomes the title, the rest the description.
  static func ask(_ message: String, variant: WebButtonVariant = .default, confirm: String = "Confirm") async -> Bool {
    let before = queue
    let task = Task { @MainActor in
      _ = await before?.value
      return await show(message, variant: variant, confirm: confirm)
    }
    queue = task
    return await task.value
  }

  private static func show(_ message: String, variant: WebButtonVariant, confirm: String) async -> Bool {
    let copy = copy(message)
    return await WebOverlay.ask(role: .alert, width: nil) { answer in
      WebDialog(copy.title, description: copy.description, footer: {
        WebDialogClose()
        if variant == .default {
          WebDialogAction(confirm) { answer(true) }
        } else {
          WebButton(confirm, variant: variant) { answer(true) }
        }
      })
    } ?? false
  }

  /// `resolveConfirmDialogCopy`.
  static func copy(_ message: String) -> (title: String, description: String?) {
    let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let some = { (text: String) in
      let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty ? nil : text
    }
    var lines = message.components(separatedBy: "\n")
    if let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix("?") }) {
      let title = lines.remove(at: index).trimmingCharacters(in: .whitespaces)
      return (title, some(lines.joined(separator: "\n")))
    }
    // Not a question mark inside a URL.
    if let mark = message.range(of: #"\?(?=\s|$)"#, options: .regularExpression) {
      return (String(message[..<mark.upperBound]), some(String(message[mark.upperBound...])))
    }
    return ("Confirm action", some(message) ?? "This action requires your confirmation.")
  }
}
