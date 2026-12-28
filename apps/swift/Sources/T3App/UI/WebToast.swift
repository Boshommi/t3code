import AppKit
import SwiftUI

/// One notification of the web's `toastManager`.
struct WebToast: Identifiable {
  enum Kind { case plain, success, error, info, warning, loading }

  struct Action: Identifiable {
    let id = UUID()
    let title: String
    let variant: WebButtonVariant
    let run: @MainActor () -> Void

    init(_ title: String, variant: WebButtonVariant = .default, run: @escaping @MainActor () -> Void) {
      (self.title, self.variant, self.run) = (title, variant, run)
    }
  }

  let id = UUID()
  var kind: Kind
  var title: String
  var description: String?
  /// Right to left: the first is the main one.
  var actions: [Action] = []
  /// `stackedThreadToast`: actions below the text instead of beside it.
  var stacked = false
  /// Shown behind "Show details" under the description.
  var details: String?
  /// Seconds; nil stays until closed.
  var timeout: Double?
  var onClose: (@MainActor () -> Void)?
}

/// The web's `toastManager`: up to three notifications at the top right of the window in use, the newest in front.
@MainActor enum WebToasts {
  fileprivate static let model = WebToastModel()

  /// Loading toasts stay until updated or closed, the others for 5 seconds.
  @discardableResult static func show(
    _ kind: WebToast.Kind = .plain, _ title: String, description: String? = nil, actions: [WebToast.Action] = [],
    stacked: Bool = false, details: String? = nil, timeout: Double? = 5, onClose: (@MainActor () -> Void)? = nil
  ) -> UUID {
    let toast = WebToast(
      kind: kind, title: title, description: description, actions: actions, stacked: stacked, details: details,
      timeout: kind == .loading ? nil : timeout, onClose: onClose)
    model.add(toast)
    return toast.id
  }

  /// Changes a toast in place, a loading one to its outcome; its time starts again.
  static func update(
    _ id: UUID, _ kind: WebToast.Kind, _ title: String, description: String? = nil, actions: [WebToast.Action] = [],
    timeout: Double? = 5
  ) {
    model.update(id) {
      ($0.kind, $0.title, $0.description, $0.actions) = (kind, title, description, actions)
      $0.timeout = kind == .loading ? nil : timeout
    }
  }

  static func close(_ id: UUID) { model.remove(id) }
}

@MainActor @Observable fileprivate final class WebToastModel {
  struct Entry: Identifiable {
    var toast: WebToast
    var height: CGFloat = 0
    /// Slides out before it is dropped.
    var leaving = false
    var arrived = false
    var remaining = 0.0
    var id: UUID { toast.id }
  }

  private(set) var entries: [Entry] = []
  private(set) var expanded = false
  @ObservationIgnored private var host: WebToastHost?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var startedAt: Double?
  @ObservationIgnored private var observers: [NSObjectProtocol] = []

  func add(_ toast: WebToast) {
    pause()
    entries.insert(Entry(toast: toast, remaining: toast.timeout ?? 0), at: 0)
    attach()
    DispatchQueue.main.async { [weak self] in self?.change(toast.id) { $0.arrived = true } }
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [
        .announcement: [toast.title, toast.description].compactMap(\.self).joined(separator: ". "),
        .priority: (toast.kind == .error ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
      ])
    resume()
  }

  func update(_ id: UUID, _ change: (inout WebToast) -> Void) {
    pause()
    self.change(id) {
      change(&$0.toast)
      $0.remaining = $0.toast.timeout ?? 0
    }
    resume()
  }

  func remove(_ id: UUID) {
    guard let entry = entries.first(where: { $0.id == id }), !entry.leaving else { return }
    pause()
    change(id) { $0.leaving = true }
    entry.toast.onClose?()
    resume()
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(0.5))
      self?.entries.removeAll { $0.id == id }
      if self?.entries.isEmpty == true { self?.detach() }
    }
  }

  func measured(_ id: UUID, _ height: CGFloat) { change(id) { $0.height = height } }

  func hover(_ inside: Bool) {
    guard expanded != inside else { return }
    expanded = inside
    inside ? pause() : resume()
  }

  private func change(_ id: UUID, _ change: (inout Entry) -> Void) {
    if let index = entries.firstIndex(where: { $0.id == id }) { change(&entries[index]) }
  }

  // MARK: Time

  /// Time counts only while the window is in front and the pointer is elsewhere.
  private func pause() {
    timer?.cancel()
    timer = nil
    guard let startedAt else { return }
    self.startedAt = nil
    let spent = CACurrentMediaTime() - startedAt
    for index in entries.indices where entries[index].toast.timeout != nil { entries[index].remaining -= spent }
  }

  private func resume() {
    let waiting = entries.filter { $0.toast.timeout != nil && !$0.leaving }
    guard startedAt == nil, !expanded, NSApp.isActive || Debug.unseen, let next = waiting.min(by: { $0.remaining < $1.remaining })
    else { return }
    startedAt = CACurrentMediaTime()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0, next.remaining)))
      if !Task.isCancelled { self?.remove(next.id) }
    }
  }

  // MARK: Window

  private func attach() {
    let window = NSApp.keyWindow.map(Self.root) ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    guard let frame = (WebGallery.window ?? window)?.contentView?.superview else { return }
    if host?.superview === frame { return }
    host?.removeFromSuperview()
    let host = WebToastHost(model: self)
    host.frame = frame.bounds
    host.autoresizingMask = [.width, .height]
    frame.addSubview(host, positioned: .above, relativeTo: nil)
    self.host = host
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.pause() }
      },
      center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.resume() }
      },
    ]
  }

  private func detach() {
    host?.removeFromSuperview()
    host = nil
    expanded = false
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  private static func root(_ window: NSWindow) -> NSWindow { window.parent.map(root) ?? window }

  // MARK: Layout

  static let gap: CGFloat = 12
  static let limit = 3

  struct Place {
    var y: CGFloat = 0
    var scale: CGFloat = 1
    /// Nil is its own height.
    var height: CGFloat?
    var index = 0
  }

  /// Collapsed, the ones behind peek out below the front one; expanded they form a list.
  var places: [UUID: Place] {
    var places: [UUID: Place] = [:]
    let front = entries.first { !$0.leaving }?.height ?? 0
    var (index, offset) = (0, CGFloat(0))
    for entry in entries {
      let gap = Zoom.px(Self.gap) * CGFloat(index)
      if expanded || index == 0 {
        places[entry.id] = Place(y: offset + gap, index: index)
      } else {
        let scale = max(0, 1 - 0.1 * CGFloat(index))
        places[entry.id] = Place(y: gap + (1 - scale) * front, scale: scale, height: front, index: index)
      }
      if entry.leaving { continue }
      offset += entry.height
      index += 1
    }
    return places
  }

  /// The height of the whole stack.
  var extent: CGFloat {
    let places = places
    return entries.filter { !$0.leaving }.prefix(Self.limit).map { entry in
      let place = places[entry.id] ?? Place()
      return place.y + (place.height ?? entry.height) * place.scale
    }.max() ?? 0
  }
}

/// Holds the stack over the window; everything outside it goes to the window below.
final class WebToastHost: NSView {
  private let model: WebToastModel

  fileprivate init(model: WebToastModel) {
    self.model = model
    super.init(frame: .zero)
    let hosting = NSHostingView(rootView: WebToastStack(model: model).webLineBreaks())
    hosting.safeAreaRegions = []
    hosting.sizingOptions = []
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    let edge = Zoom.px(32)
    // The close buttons stick out by 5 pixels.
    let stack = CGRect(x: bounds.width - edge - Zoom.px(360), y: Zoom.px(84), width: Zoom.px(360), height: model.extent)
      .insetBy(dx: -Zoom.px(6), dy: -Zoom.px(6))
    return stack.contains(local) ? super.hitTest(point) : nil
  }
}

private struct WebToastStack: View {
  let model: WebToastModel
  @Environment(\.accessibilityReduceMotion) private var still

  var body: some View {
    let places = model.places
    ZStack(alignment: .top) {
      Color.clear.frame(height: model.extent).contentShape(Rectangle())
      ForEach(model.entries.reversed()) { entry in
        let place = places[entry.id] ?? .init()
        let limited = place.index >= WebToastModel.limit
        WebToastCard(model: model, toast: entry.toast, hidden: place.index > 0 && !model.expanded, height: place.height)
          .scaleEffect(place.scale, anchor: .top)
          .offset(x: entry.arrived && !entry.leaving ? 0 : Zoom.px(392), y: place.y)
          .opacity(entry.leaving || limited ? 0 : 1)
          .allowsHitTesting(!entry.leaving && !limited)
          .accessibilityHidden(limited)
      }
    }
    .frame(width: Zoom.px(360), alignment: .top)
    .onHover { model.hover($0) }
    .animation(motion, value: places.values.map(\.y).reduce(0, +) + (model.expanded ? 1 : 0))
    .animation(motion, value: model.entries.map { $0.arrived && !$0.leaving })
    .padding(.top, Zoom.px(84)).padding(.trailing, Zoom.px(32))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .accessibilityElement(children: .contain).accessibilityLabel("Notifications")
  }

  private var motion: Animation? { still || Debug.unseen ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.5) }
}

private struct WebToastCard: View {
  let model: WebToastModel
  let toast: WebToast
  let hidden: Bool
  let height: CGFloat?
  @State private var open = false

  private static let longError = 180

  var body: some View {
    let copyable = toast.kind == .error ? toast.description : nil
    let trailing = copyable != nil || !toast.actions.isEmpty
    let stacked = toast.stacked && !toast.actions.isEmpty
    let layout = stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Zoom.px(8))) : AnyLayout(HStackLayout(spacing: Zoom.px(6)))
    layout {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(alignment: .top, spacing: Zoom.px(8)) {
          icon
          Text(toast.title).textStyle(.sm, .medium)
        }
        .padding(.trailing, stacked || trailing ? 0 : Zoom.px(24))
        if let description = toast.description { text(description) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.trailing, stacked ? Zoom.px(20) : 0)
      if trailing {
        HStack(spacing: Zoom.px(6)) {
          if let copyable { WebToastCopy(text: copyable) }
          ForEach(toast.actions.reversed()) { action in
            WebButton(action.title, variant: action.variant, size: .xs) { action.run() }
          }
        }
        .fixedSize()
      }
    }
    .padding(.vertical, Zoom.px(stacked ? 10 : 12))
    .padding(.leading, Zoom.px(14)).padding(.trailing, Zoom.px(!stacked && trailing ? 24 : 14))
    .padding(Theme.borderWidth)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.measured(toast.id, $0) }
    .opacity(hidden ? 0 : 1)
    .frame(width: Zoom.px(360), height: height, alignment: .top)
    .clipped()
    .background { WebToastSurface() }
    .overlay(alignment: .topTrailing) { WebToastOrb { WebToasts.close(toast.id) }.offset(x: Zoom.px(5), y: -Zoom.px(5)) }
    .foregroundStyle(Theme.popoverForeground)
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private var icon: some View {
    let glyph: (Lucide, Color)? =
      switch toast.kind {
      case .plain, .loading: nil
      case .success: (.circleCheck, Theme.success)
      case .error: (.circleAlert, Theme.destructive)
      case .info: (.info, Theme.info)
      case .warning: (.triangleAlert, Theme.warning)
      }
    if let (icon, color) = glyph {
      Icon(icon).foregroundStyle(color).frame(height: Zoom.px(20))
    } else if toast.kind == .loading {
      WebSpinner(size: 16, color: Theme.popoverForeground.opacity(0.8)).frame(height: Zoom.px(20))
    }
  }

  @ViewBuilder private func text(_ description: String) -> some View {
    let long = toast.kind == .error && description.count >= Self.longError
    Text(description).textStyle(.sm).lineLimit(long && !open ? 4 : nil).foregroundStyle(Theme.mutedForeground)
    if let details = toast.details, open { Text(details).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
    if long || toast.details != nil {
      Button { open.toggle() } label: {
        HStack(spacing: Zoom.px(4)) {
          Text(long ? (open ? "Show less" : "Show more") : open ? "Hide details" : "Show details").textStyle(.xs, .medium)
          Icon(open ? .chevronUp : .chevronDown, size: 14)
        }
      }
      .buttonStyle(.webInline(.muted))
    }
  }
}

private struct WebToastSurface: View {
  var body: some View {
    let radius = Zoom.px(8)
    Color.clear.glass(.dropdown, radius: radius).boxShadow(.xl.opacity(0.25), radius: radius)
  }
}

private struct WebToastCopy: View {
  let text: String
  @State private var copied = false

  var body: some View {
    WebButton(icon: copied ? .check : .copy, label: copied ? "Copied error" : "Copy error", variant: .ghostMuted, size: .iconMicro) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
    }
    .webTooltip(copied ? "Copied error" : "Copy error", describes: false)
    .task(id: copied) {
      guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
      copied = false
    }
  }
}

private struct WebToastOrb: View {
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Icon(.x, size: 12, strokeWidth: 2.25)
        .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
        .frame(width: Zoom.px(24), height: Zoom.px(24))
        .box(Theme.popover.opacity(hovering ? 1 : 0.92), border: Theme.border.opacity(0.6), radius: Zoom.px(12), shadow: .sm)
        .contentShape(Circle())
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }.webPointer()
    .accessibilityLabel("Dismiss notification")
  }
}
