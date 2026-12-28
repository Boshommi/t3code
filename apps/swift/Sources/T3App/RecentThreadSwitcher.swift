import AppKit
import SwiftUI
import T3Core

/// RecentThreadSwitcher.tsx: `thread.recent.next` / `previous`. A tap switches to the last
/// thread; with Ctrl held, the list shows after 200 ms and Tab walks it until Ctrl is released.
@MainActor @Observable final class RecentThreadSwitcher {
  static let shared = RecentThreadSwitcher()

  /// Opened threads by selection tag, newest first.
  @ObservationIgnored var visits: [String] = []
  private(set) var open: RecentThreads?
  private(set) var rows: [ThreadRow] = []
  @ObservationIgnored private var state: AppState?
  @ObservationIgnored private var commit: (String) -> Void = { _ in }
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var blur: NSObjectProtocol?
  @ObservationIgnored private var delay: Task<Void, Never>?
  @ObservationIgnored private var float: WebFloat?
  /// The press that opened or moved the list, so the second monitor to see it ignores it.
  @ObservationIgnored private var handled: TimeInterval = 0

  /// `covered`: Settings hides the open thread, so it can be switched to as well.
  func step(backwards: Bool, state: AppState, covered: Bool, commit: @escaping (String) -> Void) -> Bool {
    let event = NSApp.currentEvent
    if open != nil {
      if handled != event?.timestamp { tab(backwards: backwards, state: state) }
      handled = event?.timestamp ?? 0
      return true
    }
    let threads = state.sidebar.flatMap(\.everyThread)
    let list = RecentThreads.list(visits: visits, fill: threads.map { ($0.id, $0.activityAt ?? 0) })
    guard let next = RecentThreads(
      order: list.order, ownCount: list.ownCount, covered: covered || list.order.first != state.selectionTag, backwards: backwards)
    else { return true }
    // Only Ctrl is held for the list; any other binding, or the menu, switches at once.
    guard event?.type == .keyDown, event?.modifierFlags.contains(.control) == true else {
      if let tag = next.choice() { commit(tag) }
      return true
    }
    let byId = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    rows = next.order.compactMap { byId[$0] }
    self.commit = commit
    self.state = state
    handled = event?.timestamp ?? 0
    open = next
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp]) { [weak self] event in
      if event.type == .leftMouseDown || event.type == .leftMouseUp { return self?.press(event) ?? event }
      return self?.handle(event) == true ? nil : event
    }
    blur = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.close() }
    }
    delay = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      if !Task.isCancelled { self?.show(state) }
    }
    return true
  }

  /// `T3_OPEN_ORGANISER=recent`: the list without a held key, for screenshots.
  func preview(_ state: AppState) {
    let threads = state.sidebar.flatMap(\.everyThread)
    let list = RecentThreads.list(visits: visits, fill: threads.map { ($0.id, $0.activityAt ?? 0) })
    open = RecentThreads(order: list.order, ownCount: list.ownCount, covered: false, backwards: false)
    let byId = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    rows = open?.order.compactMap { byId[$0] } ?? []
    show(state)
  }

  private func show(_ state: AppState) {
    open?.show()
    if float == nil { float = WebFloat(clickThrough: false) { RecentThreadList(state: state) } }
  }

  private func tab(backwards: Bool, state: AppState) {
    open?.tab(backwards: backwards)
    show(state)
  }

  func choose(_ index: Int? = nil) {
    let tag = open?.choice(index)
    let commit = commit
    close()
    if let tag { commit(tag) }
  }

  func close() {
    delay?.cancel()
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let blur { NotificationCenter.default.removeObserver(blur) }
    (monitor, blur, open, rows) = (nil, nil, nil, [])
    float?.close()
    float = nil
    (state, commit) = (nil, { _ in })
  }

  /// A press before the list shows cancels it. Ctrl is held, so without this one on the list would ask for a context menu.
  private func press(_ event: NSEvent) -> NSEvent {
    guard float != nil else {
      close()
      return event
    }
    return NSEvent.mouseEvent(
      with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags.subtracting(.control), timestamp: event.timestamp,
      windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) ?? event
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.contains(.control) else {
      choose()
      return event.type == .keyDown
    }
    guard event.type == .keyDown else { return false }
    if event.timestamp == handled { return true }
    switch KeyStroke.namedKeys[event.keyCode] {
    case "Escape": close()
    case "Enter": choose()
    case "Tab":
      handled = event.timestamp
      if let state { tab(backwards: event.modifierFlags.contains(.shift), state: state) }
    // Any other binding of the two commands reaches `step`; other keys wait for the list to close.
    default: return false
    }
    return true
  }
}

private struct RecentThreadList: View {
  let state: AppState
  private let switcher = RecentThreadSwitcher.shared
  private let scroller = WebScroller()

  init(state: AppState) { self.state = state }

  var body: some View {
    if let open = switcher.open {
      let lookup = SidebarLookup(state)
      let height = Zoom.px(48) * CGFloat(switcher.rows.count)
      GeometryReader { box in
        ZStack(alignment: .top) {
          // Takes outside presses, as the web's backdrop does.
          Color.clear.contentShape(Rectangle()).onTapGesture { switcher.close() }
          WebHugHeight(limit: WebCommandViewport.limit(box.size.height)) {
            VStack(spacing: 0) {
              VStack(alignment: .leading, spacing: 0) {
                Text("Recent threads").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
                  .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28)).accessibilityAddTraits(.isHeader)
                WebScrollArea(scroller: scroller) {
                  VStack(spacing: 0) {
                    ForEach(Array(switcher.rows.enumerated()), id: \.element.id) { index, thread in
                      row(thread, lookup.context(thread), current: index == 0 && !open.covered, highlighted: index == open.highlight) {
                        switcher.choose(index)
                      }
                    }
                  }
                }
                .frame(idealHeight: height, maxHeight: height).layoutPriority(-1)
              }
              .padding(Zoom.px(8)).layoutPriority(-1)
              HStack(spacing: Zoom.px(12)) {
                PaletteHint(name: "⌃", action: "Release to open")
                PaletteHint(name: "Esc", action: "Cancel")
                Spacer(minLength: 0)
              }
              .paletteFooter()
            }
            .padding(Theme.borderWidth)
            .clipShape(rounded(Theme.Radius.xl2))
            .glass(.dialog, radius: Theme.Radius.xl2)
          }
          .frame(width: WebCommandViewport.width(box.size.width))
          .padding(.top, WebCommandViewport.top(box.size.height))
          .accessibilityElement(children: .contain).accessibilityLabel("Recent threads")
        }
      }
      .onChange(of: open.highlight, initial: true) { _, index in
        scroller.show(from: Zoom.px(48) * CGFloat(index), to: Zoom.px(48) * CGFloat(index + 1))
        announce(index, of: open.order.count)
      }
    }
  }

  /// Focus stays where it was, so the highlighted row is read out.
  private func announce(_ index: Int, of count: Int) {
    guard let thread = switcher.rows[safe: index] else { return }
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: "\(thread.title), \(index + 1) of \(count)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  private func row(
    _ thread: ThreadRow, _ context: RowContext, current: Bool, highlighted: Bool, action: @escaping () -> Void
  ) -> some View {
    let badge = ThreadBadge(thread, connection: context.connection)
    return Button(action: action) {
      HStack(spacing: Zoom.px(10)) {
        if thread.projectId != nil { ProjectIconView(info: context.project) }
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: Zoom.px(6)) {
            Text(thread.title).textStyle(.sm, .medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Group {
              if let badge {
                HStack(spacing: Zoom.px(4)) {
                  ThreadBadgeIcon(badge: badge)
                  Text(badge.label).textStyle(.xs, .medium)
                  if let since = badge.since { WorkingDuration(since: since).textStyle(.xs, .medium) }
                }
                .foregroundStyle(badge.color)
              } else {
                Text(current ? "Current" : RowTime.label(thread.activityAt, now: Date())).monospacedDigit().textStyle(.xs)
                  .foregroundStyle(Theme.mutedForeground)
              }
            }
            .fixedSize()
          }
          .frame(height: Zoom.px(20))
          HStack(spacing: Zoom.px(6)) {
            if thread.projectId != nil {
              Text(context.project.title).textStyle(.xs).lineLimit(1).layoutPriority(1)
              Text("·").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7))
            }
            MachineIcon(kind: context.machine, size: 14).foregroundStyle(Theme.iconMuted)
            Text(context.environment).textStyle(.xs).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            ProviderStack(drivers: context.drivers)
          }
          .foregroundStyle(Theme.secondaryLabel)
          .frame(height: Zoom.px(16))
        }
      }
      .foregroundStyle(highlighted ? Theme.accentForeground : Theme.foreground)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(48))
      .background(highlighted ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .accessibilityAddTraits(highlighted ? .isSelected : [])
  }
}
