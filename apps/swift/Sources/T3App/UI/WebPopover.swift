import AppKit
import SwiftUI

// MARK: - Popover

/// `PopoverPopup` paddings; the web's `width` names are 256, 320 and 384 points.
enum WebPopoverPadding {
  case `default`, compact, none

  fileprivate var insets: (x: CGFloat, y: CGFloat) {
    switch self {
    case .default: (16, 16)
    case .compact: (12, 8)
    case .none: (0, 0)
    }
  }
}

extension View {
  /// The web's popover next to this view while `isPresented`. The content closes it with `\.webDismiss`.
  func webPopover(
    isPresented: Binding<Bool>, side: WebSide = .bottom, align: WebAlign = .center, offset: CGFloat = 4,
    width: CGFloat? = nil, padding: WebPopoverPadding = .default, takesKeys: Bool = true,
    @ViewBuilder content: @escaping () -> some View
  ) -> some View {
    environment(\.webPopupOpen, isPresented.wrappedValue)
      .background {
        if isPresented.wrappedValue {
          WebPopupAnchor(
            kind: .popover, placement: WebPopupPlacement(side: side, align: align, offset: offset), takesKeys: takesKeys,
            content: AnyView(
              WebPopoverBox(width: width, padding: padding, content: content())
                .environment(\.webDismiss, WebDismissAction { isPresented.wrappedValue = false })),
            close: { isPresented.wrappedValue = false })
        }
      }
  }

  func webPopover<Item>(
    item: Binding<Item?>, side: WebSide = .bottom, align: WebAlign = .center, offset: CGFloat = 4,
    width: CGFloat? = nil, padding: WebPopoverPadding = .default, @ViewBuilder content: @escaping (Item) -> some View
  ) -> some View {
    webPopover(
      isPresented: item.present(), side: side, align: align, offset: offset, width: width, padding: padding
    ) {
      if let value = item.wrappedValue { content(value) }
    }
  }
}

extension Binding {
  /// Whether an optional has a value; setting it to false clears it.
  @MainActor func present<Wrapped>() -> Binding<Bool> where Value == Wrapped? {
    Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
  }
}

private struct WebPopoverBox<Content: View>: View {
  let width: CGFloat?
  let padding: WebPopoverPadding
  let content: Content
  @Environment(\.webPopupSpace) private var space

  var body: some View {
    let insets = padding.insets
    WebHugHeight(limit: space.maxHeight) {
      ScrollView {
        content
          .frame(maxWidth: width == nil ? nil : .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(insets.x) + Theme.borderWidth)
          .padding(.vertical, Zoom.px(insets.y) + Theme.borderWidth)
      }
      .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
    }
    .frame(width: width.map(Zoom.px))
    .foregroundStyle(Theme.popoverForeground)
    .clipShape(rounded(Zoom.px(8)))
    .background { WebPopupSurface() }
  }
}

struct WebPopoverTitle: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).textStyle(.sm.leading(14), .semibold).accessibilityAddTraits(.isHeader)
  }
}

// MARK: - Tooltip

/// One tooltip or hover card at a time: opens after a rest, and at once right after another closed.
@MainActor private final class WebHoverClock {
  static let shared = WebHoverClock()
  private var owner: UUID?
  private var set: ((Bool) -> Void)?
  private var task: Task<Void, Never>?
  private var opened = false
  private var closedAt = -Double.infinity
  private var monitor: Any?

  func enter(_ id: UUID, delay: Double, _ set: @escaping (Bool) -> Void) {
    if owner == id { return stay(id) }
    close()
    (owner, self.set) = (id, set)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) {
      [weak self] event in
      // A card takes clicks and scrolls of its own.
      if !(event.type != .keyDown && WebPopup.isOverCard(event)) { self?.close(id) }
      return event
    }
    if CACurrentMediaTime() - closedAt < 0.4 { return open() }
    task = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      if !Task.isCancelled { self?.open() }
    }
  }

  /// Back over the trigger, or over its card, before it closed.
  func stay(_ id: UUID) { if owner == id, opened { task?.cancel() } }

  func leave(_ id: UUID, grace: Double = 0) {
    guard owner == id else { return }
    guard opened, grace > 0 else { return close() }
    task?.cancel()
    task = Task { [weak self] in
      try? await Task.sleep(for: .seconds(grace))
      if !Task.isCancelled { self?.close(id) }
    }
  }

  func close(_ id: UUID) { if owner == id { close() } }

  private func open() {
    // A trigger whose menu is open has nothing more to say.
    guard !WebPopup.takesKeys else { return }
    opened = true
    set?(true)
  }

  private func close() {
    task?.cancel()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    let set = opened ? set : nil
    if opened { closedAt = CACurrentMediaTime() }
    (owner, self.set, opened) = (nil, nil, false)
    set?(false)
  }
}

private struct WebHover<Popup: View>: ViewModifier {
  let kind: WebPopup.Kind
  let placement: WebPopupPlacement
  let delay: Double
  let grace: Double
  let enabled: Bool
  let popup: () -> Popup
  @State private var id = UUID()
  @State private var open = false

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        if inside, enabled {
          WebHoverClock.shared.enter(id, delay: delay) { open = $0 }
        } else {
          WebHoverClock.shared.leave(id, grace: grace)
        }
      }
      .background {
        if open {
          WebPopupAnchor(
            kind: kind, placement: placement,
            content: AnyView(
              popup()
                .onHover { inside in
                  guard kind == .card else { return }
                  if inside { WebHoverClock.shared.stay(id) } else { WebHoverClock.shared.leave(id, grace: grace) }
                }
                .environment(\.webDismiss, WebDismissAction { WebHoverClock.shared.close(id) })),
            close: { WebHoverClock.shared.close(id) })
        }
      }
      .onDisappear { WebHoverClock.shared.close(id) }
  }
}

/// The tooltip of something no view stands for, such as a word in a text view: `key` says which one the
/// pointer is on, nil for none.
struct WebTooltipAnchor: View {
  let key: Int?
  let text: String
  var variant = WebTooltipVariant.default
  @State private var id = UUID()
  @State private var open = false

  var body: some View {
    Color.clear
      .background {
        if open {
          WebPopupAnchor(
            kind: .tooltip, placement: WebPopupPlacement(side: .top, align: .center, offset: 4),
            content: AnyView(WebTooltipBox(variant: variant) { Text(text) }), close: { WebHoverClock.shared.close(id) })
        }
      }
      .onChange(of: key) { _, key in
        WebHoverClock.shared.leave(id)
        if key != nil { WebHoverClock.shared.enter(id, delay: 0.6) { open = $0 } }
      }
      .onDisappear { WebHoverClock.shared.close(id) }
  }
}

enum WebTooltipVariant { case `default`, glass, code, path }

/// The tooltip's box, for showing one without hover.
struct WebTooltipBox<Content: View>: View {
  var variant = WebTooltipVariant.default
  @ViewBuilder let content: Content

  var body: some View {
    let mono = variant == .code || variant == .path
    WebHugWidth(limit: Zoom.px(mono ? 480 : 320)) {
      content
        .textStyle(mono ? .xs2.leading(times: TextStyle.relaxed) : .xs.leading(times: TextStyle.snug), mono: mono)
        .padding(.horizontal, Zoom.px(8) + Theme.borderWidth).padding(.vertical, Zoom.px(4) + Theme.borderWidth)
    }
    .foregroundStyle(Theme.popoverForeground)
    .background {
      let radius = Zoom.px(6)
      if variant == .glass {
        Color.clear.glass(.dropdown, radius: radius).boxShadow(.xl.opacity(0.25), radius: radius)
      } else {
        Color.clear.box(Theme.popover, border: Theme.border, radius: radius, shadow: .md.opacity(0.05))
          .overlay { WebPopupEdge(radius: radius) }
      }
    }
  }
}

/// `before:shadow-[0_1px…]` of popups: the bottom edge darker in light, the top one lighter in dark.
struct WebPopupEdge: View {
  let radius: CGFloat
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    WebEdgeLine(shape: WebShape(radius: radius), offset: dark ? -1 : 1, inside: false)
      .fill(dark ? .white.opacity(0.06) : .black.opacity(0.04))
  }
}

extension View {
  /// The web's tooltip, in place of `.help`. VoiceOver reads the text as the hint, unless `describes` is off
  /// because the control's own label says the same. Nil shows none.
  func webTooltip(
    _ text: String?, shortcut: String? = nil, side: WebSide = .top, align: WebAlign = .center, offset: CGFloat = 4,
    variant: WebTooltipVariant = .default, describes: Bool = true
  ) -> some View {
    webTooltip(side: side, align: align, offset: offset, variant: variant, enabled: text?.isEmpty == false) {
      HStack(spacing: Zoom.px(4)) {
        Text(text ?? "")
        if let shortcut { WebKbd(shortcut) }
      }
    }
    .accessibilityHint(describes ? text ?? "" : "")
  }

  /// A tooltip with content of its own, built only while it shows.
  func webTooltip(
    side: WebSide = .top, align: WebAlign = .center, offset: CGFloat = 4, variant: WebTooltipVariant = .default,
    enabled: Bool = true, @ViewBuilder content: @escaping () -> some View
  ) -> some View {
    modifier(
      WebHover(
        kind: .tooltip, placement: WebPopupPlacement(side: side, align: align, offset: offset),
        delay: 0.6, grace: 0, enabled: enabled
      ) { WebTooltipBox(variant: variant, content: content) })
  }

  /// `PreviewCard`: rich content that opens on hover and stays while the pointer is over it.
  func webHoverCard(
    side: WebSide = .top, align: WebAlign = .start, offset: CGFloat = 6, delay: Double = 0.6, closeDelay: Double = 0.3,
    @ViewBuilder content: @escaping () -> some View
  ) -> some View {
    modifier(
      WebHover(
        kind: .card, placement: WebPopupPlacement(side: side, align: align, offset: offset), delay: delay, grace: closeDelay, enabled: true
      ) { WebHoverCardBox(content: content) })
  }
}

struct WebHoverCardBox<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content
      .padding(Theme.borderWidth)
      .foregroundStyle(Theme.popoverForeground)
      .clipShape(rounded(Zoom.px(8)))
      .box(Theme.popover, border: Theme.border, radius: Zoom.px(8), shadow: .lg)
  }
}
