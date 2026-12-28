import AppKit
import SwiftUI
import T3Core

/// TimelineMinimap.tsx: one tick per prompt in the gutter left of the lane. Ticks of turns in view
/// are bright; the pointer fans them out and shows the prompt with the start of its reply; a click
/// jumps there. Wheel events fall through to the transcript, which is this view's superview.
///
/// AppKit owns events so hit testing passes through everywhere but the rail;
/// the drawing is SwiftUI over `PromptRailState`.
@MainActor final class PromptRailView: NSView {
  struct Item: Equatable {
    let id: String
    let userText: String
    var assistantText: String?
  }

  private let state = PromptRailState()
  private var items: [Item] = []
  private var gutter: CGFloat = 0
  private var zoom: CGFloat = 1
  /// Each prompt's row in the transcript table; prompts outside the loaded window are -1.
  private var rows: [Int] = []
  private var visibleRows: ClosedRange<Int>?
  private var tracking: NSTrackingArea?
  var select: (String) -> Void = { _ in }

  init() {
    super.init(frame: .zero)
    let host = NSHostingView(rootView: PromptRailContent(state: state))
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    addSubview(host)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func px(_ value: Double) -> CGFloat { value * zoom }

  // MARK: Inputs

  /// `gutter` is the room left of the lane, in CSS pixels.
  func update(items: [Item], rows: [Int], gutter: Double, zoom: CGFloat) {
    if items.count != self.items.count || gutter != self.gutter || zoom != self.zoom { needsLayout = true }
    self.items = items
    self.rows = rows
    self.gutter = gutter
    self.zoom = zoom
    if state.zoom != zoom { state.zoom = zoom }
    let (_, width) = PromptRail.hitStrip(sideGutter: gutter)
    let navigation = PromptRail.navigationInteractive(hitStripWidth: width)
    if state.navigationInteractive != navigation { state.navigationInteractive = navigation }
    let persistent = PromptRail.hasPersistentGutter(gutter)
    if state.persistent != persistent { state.persistent = persistent }
    if state.count != items.count {
      state.count = items.count
      if let active = state.active, active >= items.count { setActive(nil) }
    }
    if let active = state.active { state.preview = preview(active) }
    visibleRows.map { setVisible($0, atEnd: state.atEnd) }
  }

  /// The table rows in view; called on scroll, cheap when nothing changes.
  func setVisible(_ visible: ClosedRange<Int>, atEnd: Bool) {
    visibleRows = visible
    // A turn spans its prompt up to the next one, so a long reply keeps its tick lit.
    let first = rows.lastIndex { $0 >= 0 && $0 <= visible.lowerBound } ?? rows.firstIndex { visible.contains($0) }
    let last = rows.lastIndex { $0 >= 0 && $0 <= visible.upperBound }
    let inView = first.flatMap { first in last.map { first...max(first, $0) } }
    if state.inView != inView { state.inView = inView }
    let current = PromptRail.currentIndex(visible: visible, rowIndices: rows)
    if state.current != current { state.current = current }
    if state.atEnd != atEnd { state.atEnd = atEnd }
  }

  // MARK: Geometry

  /// Centered on the whole pane, its header above this view included.
  override func layout() {
    super.layout()
    let header = window?.contentView.map { max(0, $0.convert($0.bounds, to: nil).maxY - convert(bounds, to: nil).maxY) } ?? 0
    let pane = header + (paneHeight > 0 ? paneHeight : bounds.height)
    let height = px(PromptRail.height(itemCount: items.count, paneHeight: pane / zoom))
    let (left, width) = PromptRail.hitStrip(sideGutter: gutter)
    let rail = CGRect(x: px(left), y: (pane - height) / 2 - header, width: px(width), height: max(1, height))
    if state.rail != rail { state.rail = rail }
    window?.invalidateCursorRects(for: self)
  }

  /// The transcript and composer together; this view ends where its scroll view does.
  var paneHeight: CGFloat = 0 { didSet { if paneHeight != oldValue { needsLayout = true } } }

  private var stripRect: CGRect {
    guard state.rail.width > 0, items.count >= PromptRail.minItems else { return .null }
    return state.rail.insetBy(dx: 0, dy: -px(4))
  }

  private func navigationRect(previous: Bool) -> CGRect {
    guard state.navigationInteractive, items.count >= PromptRail.minItems else { return .null }
    let size = px(20)
    let y = previous ? state.rail.minY - px(6) - size : state.rail.maxY + px(6)
    return CGRect(x: state.rail.minX + px(4) - size / 2, y: y, width: size, height: size)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    let targets = [stripRect, navigationRect(previous: true), navigationRect(previous: false)]
    return targets.contains { $0.contains(local) } ? self : nil
  }

  override func resetCursorRects() {
    if !stripRect.isNull, stripRect.minX.isFinite, stripRect.minY.isFinite { addCursorRect(stripRect, cursor: .pointingHand) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // MARK: Pointer

  private func setActive(_ index: Int?) {
    guard state.active != index else { return }
    state.active = index
    state.preview = index.map(preview)
    setAccessibilityLabel("Jump to message: \(state.preview?.user ?? "User message")")
    window?.invalidateCursorRects(for: self)
  }

  private func preview(_ index: Int) -> PromptRailState.Preview {
    let item = items[index]
    return .init(
      index: index, user: PromptRail.compact(AssistantCitation.plain(item.userText)) ?? "User message",
      reply: PromptRail.replyPreview(item.assistantText))
  }

  private func pointerIndex(_ point: CGPoint) -> Int? {
    PromptRail.index(pointerY: point.y, railTop: state.rail.minY, railHeight: state.rail.height, itemCount: items.count)
  }

  private func track(_ event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let navigation = (navigationRect(previous: true).contains(point), navigationRect(previous: false).contains(point))
    if state.hoveredNavigation != navigation { state.hoveredNavigation = navigation }
    if stripRect.contains(point), NSEvent.pressedMouseButtons == 0 { setActive(pointerIndex(point)) } else if window?.firstResponder !== self { setActive(nil) }
  }

  override func mouseMoved(with event: NSEvent) { track(event) }
  override func mouseEntered(with event: NSEvent) { track(event) }

  override func mouseExited(with event: NSEvent) {
    state.hoveredNavigation = (false, false)
    if window?.firstResponder !== self { setActive(nil) }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    // The web blurs the rail after a click, so only Tab leaves it focused.
    defer { if window?.firstResponder === self { window?.makeFirstResponder(nil) } }
    guard let current = state.current ?? (items.isEmpty ? nil : 0) else { return }
    if navigationRect(previous: true).contains(point) {
      if current > 0 { select(items[current - 1].id) }
    } else if navigationRect(previous: false).contains(point) {
      if current + 1 < items.count, !state.atEnd { select(items[current + 1].id) }
    } else if stripRect.contains(point), let index = pointerIndex(point) {
      select(items[index].id)
    }
  }

  // MARK: Keyboard

  override var acceptsFirstResponder: Bool { items.count >= PromptRail.minItems }
  override var canBecomeKeyView: Bool { acceptsFirstResponder }

  /// A click selects without taking focus, as the web's `preventDefault`
  /// on mousedown does; Tab focuses it.
  override func becomeFirstResponder() -> Bool {
    guard NSApp.currentEvent?.type != .leftMouseDown else { return false }
    state.focused = true
    setActive(state.active ?? state.current ?? 0)
    return true
  }

  override func resignFirstResponder() -> Bool {
    state.focused = false
    setActive(nil)
    return true
  }

  override func keyDown(with event: NSEvent) {
    let last = items.count - 1
    switch event.specialKey {
    case .downArrow: setActive(min(last, (state.active ?? 0) + 1))
    case .upArrow: setActive(max(0, (state.active ?? 0) - 1))
    case .home: setActive(0)
    case .end: setActive(last)
    case _ where event.keyCode == 53 && state.active != nil: setActive(nil)
    case .carriageReturn, .enter: if let active = state.active { select(items[active].id) }
    default:
      if event.charactersIgnoringModifiers == " ", let active = state.active {
        select(items[active].id)
      } else {
        super.keyDown(with: event)
      }
    }
  }

  override func drawFocusRingMask() {}
}

@MainActor @Observable final class PromptRailState {
  struct Preview: Equatable {
    let index: Int
    let user: String
    let reply: String?
  }

  var count = 0
  var rail = CGRect.zero
  var active: Int?
  var current: Int?
  var inView: ClosedRange<Int>?
  var preview: Preview?
  var focused = false
  var persistent = true
  var atEnd = true
  var navigationInteractive = false
  var hoveredNavigation = (false, false)
  var zoom: CGFloat = 1
}

/// Drawn only; nothing here takes events.
private struct PromptRailContent: View {
  let state: PromptRailState

  private func px(_ value: CGFloat) -> CGFloat { value * state.zoom }

  var body: some View {
    let rail = state.rail
    let count = state.count
    if count >= PromptRail.minItems {
      let marks = PromptRail.markCount(itemCount: count, railHeight: rail.height / state.zoom)
      let mark = { PromptRail.markIndex($0, itemCount: count, markCount: marks) }
      let active = state.active.map(mark)
      let inView = state.inView.map { mark($0.lowerBound)...mark($0.upperBound) }
      let shown = state.persistent || state.active != nil || state.focused || state.hoveredNavigation != (false, false)
      ZStack(alignment: .topLeading) {
        ForEach(0..<marks, id: \.self) { index in
          tick(distance: active.map { abs(index - $0) }, inView: inView?.contains(index) == true)
            .offset(x: rail.minX, y: rail.minY + rail.height * PromptRail.topFraction(index, itemCount: marks) - px(1))
        }
        if state.focused {
          Rectangle().strokeBorder(Theme.ring.opacity(0.7), lineWidth: px(2))
            .frame(width: rail.width, height: rail.height)
            .offset(x: rail.minX, y: rail.minY)
        }
        navigationButton(previous: true, rail: rail)
        navigationButton(previous: false, rail: rail)
        if let preview = state.preview { card(preview, rail: rail, count: count) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .opacity(shown ? 1 : 0)
      .animation(.easeInOut(duration: 0.15), value: shown)
      .allowsHitTesting(false)
    }
  }

  private func tick(distance: Int?, inView: Bool) -> some View {
    Capsule()
      .fill(Theme.mutedForeground.opacity(distance == 0 ? 0.6 : 0.25))
      .overlay(Capsule().fill(Theme.foreground.opacity(0.55)).opacity(inView ? 1 : 0))
      .frame(width: px(24), height: px(2))
      .scaleEffect(x: PromptRail.tickScale(distanceFromActive: distance), y: 1, anchor: .leading)
      .animation(.easeInOut(duration: 0.15), value: distance)
      .animation(.easeInOut(duration: 0.15), value: inView)
  }

  private func navigationButton(previous: Bool, rail: CGRect) -> some View {
    let hovered = previous ? state.hoveredNavigation.0 : state.hoveredNavigation.1
    let enabled = state.current.map { previous ? $0 > 0 : $0 + 1 < state.count && !state.atEnd } ?? false
    let size = px(20)
    return Icon(previous ? .chevronUp : .chevronDown, size: 16)
      .foregroundStyle(Theme.foreground.opacity(0.9))
      .frame(width: size, height: size)
      .background(enabled ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
      .opacity(state.navigationInteractive && hovered ? (enabled ? 1 : 0.64) : 0)
      .animation(.easeInOut(duration: 0.15), value: hovered)
      .offset(x: rail.minX + px(4) - size / 2, y: previous ? rail.minY - px(6) - size : rail.maxY + px(6))
  }

  private func card(_ preview: PromptRailState.Preview, rail: CGRect, count: Int) -> some View {
    VStack(alignment: .leading, spacing: px(4)) {
      Text(preview.user).textStyle(.sm, .medium).foregroundStyle(Theme.popoverForeground).lineLimit(1)
      if let reply = preview.reply { Text(reply).textStyle(.sm).foregroundStyle(Theme.mutedForeground).lineLimit(3) }
    }
    .padding(px(12))
    .frame(width: px(320), alignment: .leading)
    .glass(.dropdown, radius: Theme.Radius.xl)
    .frame(height: 0)
    .offset(x: rail.minX + px(32), y: rail.minY + rail.height * PromptRail.topFraction(preview.index, itemCount: count))
  }
}
