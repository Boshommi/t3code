import AppKit
import SwiftUI

enum WebSide { case top, bottom, leading, trailing }
enum WebAlign { case start, center, end }

/// Where a popup sits next to its anchor, like the web's positioner. Works in screen points with y going down.
struct WebPopupPlacement: Equatable {
  var side = WebSide.bottom
  var align = WebAlign.center
  var offset: CGFloat = 4
  var alignOffset: CGFloat = 0
  /// Kept free at the screen's edges.
  var margin: CGFloat = 5

  func resolve(size: CGSize, anchor: CGRect, bounds: CGRect) -> (frame: CGRect, side: WebSide) {
    let bounds = bounds.insetBy(dx: margin, dy: margin)
    let length = side.vertical ? size.height : size.width
    let side = length > room(side, anchor, bounds) && room(side.opposite, anchor, bounds) > room(side, anchor, bounds)
      ? side.opposite : side
    let size = CGSize(
      width: min(size.width, side.vertical ? bounds.width : max(0, room(side, anchor, bounds))),
      height: min(size.height, side.vertical ? max(0, room(side, anchor, bounds)) : bounds.height))
    let offset = Zoom.px(offset)
    var origin =
      switch side {
      case .bottom: CGPoint(x: 0, y: anchor.maxY + offset)
      case .top: CGPoint(x: 0, y: anchor.minY - offset - size.height)
      case .trailing: CGPoint(x: anchor.maxX + offset, y: 0)
      case .leading: CGPoint(x: anchor.minX - offset - size.width, y: 0)
      }
    let shift = Zoom.px(alignOffset)
    func aligned(_ low: CGFloat, _ high: CGFloat, _ length: CGFloat) -> CGFloat {
      switch align {
      case .start: low + shift
      case .center: (low + high - length) / 2 + shift
      case .end: high - length - shift
      }
    }
    if side.vertical {
      origin.x = min(max(aligned(anchor.minX, anchor.maxX, size.width), bounds.minX), max(bounds.minX, bounds.maxX - size.width))
    } else {
      origin.y = min(max(aligned(anchor.minY, anchor.maxY, size.height), bounds.minY), max(bounds.minY, bounds.maxY - size.height))
    }
    return (CGRect(origin: origin, size: size), side)
  }

  private func room(_ side: WebSide, _ anchor: CGRect, _ bounds: CGRect) -> CGFloat {
    let offset = Zoom.px(offset)
    return switch side {
    case .bottom: bounds.maxY - anchor.maxY - offset
    case .top: anchor.minY - bounds.minY - offset
    case .trailing: bounds.maxX - anchor.maxX - offset
    case .leading: anchor.minX - bounds.minX - offset
    }
  }
}

extension WebSide {
  var vertical: Bool { self == .top || self == .bottom }

  var opposite: WebSide {
    switch self {
    case .top: .bottom
    case .bottom: .top
    case .leading: .trailing
    case .trailing: .leading
    }
  }
}

/// What a popup's content knows of its surroundings.
struct WebPopupSpace: Equatable {
  var maxHeight = CGFloat.infinity
  var anchorWidth: CGFloat = 0
}

extension EnvironmentValues {
  @Entry var webPopupSpace = WebPopupSpace()
  /// Closes the popup, dialog or sheet around the view.
  @Entry var webDismiss = WebDismissAction()
}

struct WebDismissAction: Equatable {
  var owner: ObjectIdentifier?
  var run: @MainActor () -> Void = {}

  @MainActor func callAsFunction() { run() }
  static func == (a: Self, b: Self) -> Bool { a.owner == b.owner }
}

/// One popup in its own borderless window, so it can leave the bounds of the window it belongs to.
@MainActor final class WebPopup {
  enum Kind {
    /// Owns the keyboard and swallows clicks outside, as a modal menu.
    case menu
    /// Closes on a click outside, which still lands.
    case popover
    /// Never takes a click or a key: tooltips. Hover cards take clicks.
    case tooltip, card
  }

  /// Open menus and popovers, the innermost last.
  private(set) static var open: [WebPopup] = []
  private static var card: WebPopup?
  private static var monitor: Any?
  private static var observers: [NSObjectProtocol] = []
  /// Room around the surface for its shadow.
  fileprivate static let margin: CGFloat = 60

  let kind: Kind
  let panel: NSPanel
  var placement: WebPopupPlacement
  /// Handles keys before anything else; returns whether it did.
  var onKey: ((NSEvent) -> Bool)?
  /// A press that opened the popup dragged on, or ended, at this screen point.
  var onDrag: ((_ point: CGPoint, _ ended: Bool) -> Void)?
  private let onClose: () -> Void
  private let anchor: () -> CGRect?
  private weak var parent: NSWindow?
  private let hosting: NSHostingView<Root>
  private var content: AnyView
  private var environment: EnvironmentValues
  private var size = CGSize.zero
  private var closed = false

  init(
    kind: Kind, placement: WebPopupPlacement, parent: NSWindow, takesKeys: Bool = false, content: AnyView,
    environment: EnvironmentValues, anchor: @escaping () -> CGRect?, onClose: @escaping () -> Void
  ) {
    (self.kind, self.placement, self.parent, self.content, self.environment) = (kind, placement, parent, content, environment)
    (self.anchor, self.onClose) = (anchor, onClose)
    self.environment.webLineBreaks()
    panel = Panel(takesKeys: takesKeys)
    hosting = NSHostingView(rootView: Root(content: content, environment: environment, space: WebPopupSpace(), resized: { _ in }))
    hosting.sizingOptions = .intrinsicContentSize
    hosting.autoresizingMask = [.width, .height]
    // As the window's content view it would resize the window itself.
    let container = NSView()
    container.addSubview(hosting)
    panel.contentView = container
    panel.appearance = parent.effectiveAppearance
    panel.ignoresMouseEvents = kind == .tooltip || Debug.unseen
    if Debug.unseen { panel.alphaValue = 0 }
    place()
    parent.addChildWindow(panel, ordered: .above)
    if kind == .menu || kind == .popover {
      Self.open.append(self)
      Self.watch()
    }
    if kind == .card { Self.card = self }
    if takesKeys { panel.makeKey() }
    if kind != .menu { fade(to: 1, from: 0) }
  }

  func update(content: AnyView, environment: EnvironmentValues) {
    (self.content, self.environment) = (content, environment)
    self.environment.webLineBreaks()
    hosting.rootView = root(space)
  }

  func close() {
    guard !closed else { return }
    closed = true
    // The levels above it, submenus among them, cannot outlive it.
    if let index = Self.open.firstIndex(where: { $0 === self }) {
      for popup in Self.open[(index + 1)...].reversed() { popup.close() }
      Self.open.removeAll { $0 === self }
    }
    Self.watch()
    if Self.card === self { Self.card = nil }
    if panel.isKeyWindow { parent?.makeKey() }
    if kind == .menu {
      remove()
    } else {
      panel.ignoresMouseEvents = true
      fade(to: 0) { self.remove() }
    }
    onClose()
  }

  private func remove() {
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
  }

  private func fade(to alpha: CGFloat, from: CGFloat? = nil, then done: (@MainActor () -> Void)? = nil) {
    guard !Debug.unseen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      done?()
      return
    }
    if let from { panel.alphaValue = from }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.15
      panel.animator().alphaValue = alpha
    } completionHandler: {
      MainActor.assumeIsolated { done?() }
    }
  }

  static func closeMenus() {
    if let first = open.first(where: { $0.kind == .menu }) { first.close() }
  }

  static func isOverCard(_ event: NSEvent) -> Bool {
    guard let card, let window = event.window else { return false }
    return card.contains(window.convertPoint(toScreen: event.locationInWindow))
  }

  /// The surface's frame in the app's window, from its top left.
  private var surface: CGRect? {
    guard var parent else { return nil }
    while let next = parent.parent { parent = next }
    let frame = panel.frame.insetBy(dx: Self.margin, dy: Self.margin)
    return CGRect(x: frame.minX - parent.frame.minX, y: parent.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
  }

  /// Whether the visible surface, not only its shadow, is under a screen point.
  func contains(_ point: CGPoint) -> Bool { panel.frame.insetBy(dx: Self.margin, dy: Self.margin).contains(point) }

  /// The open popup under a point of its window, for scripted input.
  static func hit(_ point: CGPoint, in window: NSWindow) -> (NSWindow, CGPoint)? {
    var root = window
    while let parent = root.parent { root = parent }
    let screen = CGPoint(x: root.frame.minX + point.x, y: root.frame.maxY - point.y)
    return (open + [card].compactMap(\.self)).last { $0.contains(screen) }.map { ($0.panel, $0.panel.convertPoint(fromScreen: screen)) }
  }

  // MARK: Layout

  private var space = WebPopupSpace()

  private func root(_ space: WebPopupSpace) -> Root {
    Root(content: content, environment: environment, space: space) { [weak self] in self?.resized($0) }
  }

  private func resized(_ size: CGSize) {
    guard abs(size.width - self.size.width) >= 1 || abs(size.height - self.size.height) >= 1 else { return }
    // Measuring again inside the layout pass that reports the size would find nothing.
    DispatchQueue.main.async { [weak self] in self?.place() }
  }

  func place() {
    guard !closed, let parent, let anchor = anchor() else {
      if !closed, panel.parent != nil { close() }
      return
    }
    guard let screen = (parent.screen ?? NSScreen.main)?.visibleFrame.flippedY else { return }
    let anchorRect = anchor.flippedY
    space = WebPopupSpace(anchorWidth: anchor.width)
    hosting.rootView = root(space)
    var ideal = hosting.fittingSize
    ideal.width -= Self.margin
    ideal.height -= Self.margin
    let (frame, _) = placement.resolve(size: ideal, anchor: anchorRect, bounds: screen)
    if frame.height < ideal.height {
      space.maxHeight = frame.height
      hosting.rootView = root(space)
    }
    size = CGSize(width: ideal.width, height: min(ideal.height, frame.height))
    let target = CGRect(origin: frame.origin, size: size).flippedY.insetBy(dx: -Self.margin, dy: -Self.margin)
    if panel.frame != target { panel.setFrame(target, display: true) }
    Debug.trace("popup \(kind) at \(surface.map { "\($0)" } ?? "")")
  }

  /// The content at the middle of the panel, reporting its size.
  private struct Root: View {
    let content: AnyView
    let environment: EnvironmentValues
    let space: WebPopupSpace
    let resized: (CGSize) -> Void

    var body: some View {
      content
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
        .environment(\.webPopupSpace, space)
        .environment(\.webJoin, .none)
        .environment(\.webPopupOpen, nil)
        .environment(\.webCurrentColor, nil)
        .environment(\.isEnabled, true)
        .environment(\.lineLimit, nil)
        .environment(\.multilineTextAlignment, .leading)
        .environment(\.self, environment)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding([.top, .leading], WebPopup.margin)
    }
  }

  private final class Panel: NSPanel {
    private let takesKeys: Bool

    init(takesKeys: Bool) {
      self.takesKeys = takesKeys
      super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
      isReleasedWhenClosed = false
      isOpaque = false
      backgroundColor = .clear
      hasShadow = false
      hidesOnDeactivate = false
      animationBehavior = .none
      isFloatingPanel = false
      collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
  }

  // MARK: Input

  /// While a menu is open every key belongs to it, not to the app's shortcuts.
  static var takesKeys: Bool { open.last?.kind == .menu }

  private static func watch() {
    guard !open.isEmpty else {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      return
    }
    guard monitor == nil else { return }
    let events: NSEvent.EventTypeMask = [
      .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown, .scrollWheel,
    ]
    monitor = NSEvent.addLocalMonitorForEvents(matching: events) { handle($0) ? nil : $0 }
    observers = [
      NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { closeMenus() }
      },
      NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated {
          for popup in open where popup.parent === window { popup.kind == .menu ? popup.close() : popup.place() }
        }
      },
      NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { open.first { $0.parent === window }?.close() }
      },
    ]
  }

  /// Returns whether the event goes no further.
  static func handle(_ event: NSEvent) -> Bool {
    guard let top = open.last else { return false }
    let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
    switch event.type {
    case .keyDown:
      if let input = NSApp.keyWindow?.firstResponder as? NSTextInputClient, input.hasMarkedText() { return false }
      if top.onKey?(event) == true { return true }
      if event.keyCode == 53 {
        top.close()
        return true
      }
      return top.kind == .menu && !top.panel.isKeyWindow
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      if let index = open.lastIndex(where: { $0.contains(point) }) {
        // A click in a popover closes the menus over it, and nothing else.
        guard index < open.count - 1, open[index].kind == .popover else { return false }
        let swallow = open[index + 1].kind == .menu
        open[index + 1].close()
        return swallow
      }
      let overAnchor = open[0].anchor()?.contains(point) == true
      let menu = open.contains { $0.kind == .menu }
      open[0].close()
      return menu || overAnchor
    case .leftMouseDragged, .leftMouseUp:
      if event.window !== top.panel { top.onDrag?(point, event.type == .leftMouseUp) }
      return false
    case .scrollWheel:
      if open.contains(where: { $0.contains(point) }) { return false }
      if open.contains(where: { $0.kind == .menu }) { return true }
      DispatchQueue.main.async { open.forEach { $0.place() } }
      return false
    default: return false
    }
  }
}

extension CGRect {
  /// Between AppKit's screen coordinates and ones with y going down.
  fileprivate var flippedY: CGRect { CGRect(x: minX, y: -maxY, width: width, height: height) }
}

/// Put behind a view, presents a popup next to it while it exists.
struct WebPopupAnchor: NSViewRepresentable {
  let kind: WebPopup.Kind
  let placement: WebPopupPlacement
  var takesKeys = false
  /// A point in the anchor instead of its bounds, for context menus.
  var point: CGPoint?
  let content: AnyView
  /// Runs with the popup as it opens.
  var configure: (WebPopup) -> Void = { _ in }
  let close: () -> Void

  func makeNSView(context: Context) -> AnchorView { AnchorView() }

  func updateNSView(_ view: AnchorView, context: Context) {
    view.request = self
    view.environment = context.environment
    if let popup = view.popup {
      popup.placement = placement
      popup.update(content: content, environment: context.environment)
    }
  }

  static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
    view.request = nil
    view.popup?.close()
  }

  final class AnchorView: NSView {
    fileprivate var request: WebPopupAnchor?
    fileprivate var environment = EnvironmentValues()
    fileprivate var popup: WebPopup?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else {
        popup?.close()
        return
      }
      // The anchor has its place only after this layout pass.
      DispatchQueue.main.async { [weak self] in self?.present() }
    }

    private func present() {
      guard popup == nil, let request, let window else { return }
      let popup = WebPopup(
        kind: request.kind, placement: request.placement, parent: window, takesKeys: request.takesKeys,
        content: request.content, environment: environment,
        anchor: { [weak self] in
          guard let self, let window = self.window, !isHiddenOrHasHiddenAncestor else { return nil }
          let rect = self.request?.point.map { CGRect(origin: $0, size: .zero) } ?? bounds
          return window.convertToScreen(convert(rect, to: nil))
        },
        onClose: { [weak self] in
          self?.popup = nil
          self?.request?.close()
        })
      self.popup = popup
      request.configure(popup)
    }
  }
}

// MARK: - Surface

/// `dropdown-glass`: the surface of menus, selects, popovers and comboboxes.
struct WebPopupSurface: View {
  var radius: CGFloat = 8
  var shadow = true
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let round = Zoom.px(radius)
    Color.clear.glass(.dropdown, radius: round)
      .background {
        if shadow { Color.clear.boxShadow(scheme == .dark ? .popupDark : .popup, radius: round) }
      }
  }
}

/// Hugs its content up to a width, then wraps it: CSS `max-width` on a box that shrinks to fit.
struct WebHugWidth: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let ideal = view.sizeThatFits(.unspecified)
    return ideal.width <= limit ? ideal : view.sizeThatFits(ProposedViewSize(width: limit, height: nil))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// Gives a scroll view the height of its content, up to a limit.
struct WebHugHeight: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: ideal.width, height: min(ideal.height, limit, proposal.height ?? .infinity))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
