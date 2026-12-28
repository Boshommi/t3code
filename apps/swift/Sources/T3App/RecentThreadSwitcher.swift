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
  @ObservationIgnored private var commit: (String) -> Void = { _ in }
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var blur: NSObjectProtocol?
  @ObservationIgnored private var delay: Task<Void, Never>?
  /// The press that opened or moved the list, so the second monitor to see it ignores it.
  @ObservationIgnored private var handled: TimeInterval = 0

  /// `covered`: Settings hides the open thread, so it can be switched to as well.
  func step(backwards: Bool, state: AppState, covered: Bool, commit: @escaping (String) -> Void) -> Bool {
    let event = NSApp.currentEvent
    if open != nil {
      if handled != event?.timestamp { open?.tab(backwards: backwards) }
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
    handled = event?.timestamp ?? 0
    open = next
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
      self?.handle(event) == true ? nil : event
    }
    blur = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.close() }
    }
    delay = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      if !Task.isCancelled { self?.open?.show() }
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
    open?.show()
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
    commit = { _ in }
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
      open?.tab(backwards: event.modifierFlags.contains(.shift))
    // Any other binding of the two commands reaches `step`; other keys wait for the list to close.
    default: return false
    }
    return true
  }
}

struct RecentThreadOverlay: View {
  let state: AppState
  private let switcher = RecentThreadSwitcher.shared

  init(state: AppState) { self.state = state }

  var body: some View {
    if let open = switcher.open, open.shown {
      ZStack {
        // Takes outside presses, as the web's backdrop does.
        Color.clear.contentShape(Rectangle()).onTapGesture { switcher.close() }
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text("Recent threads").font(.scaled(11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
          ForEach(Array(switcher.rows.enumerated()), id: \.element.id) { index, thread in
            row(thread, highlighted: index == open.highlight) { switcher.choose(index) }
          }
          Divider().padding(.vertical, Zoom.px(4))
          HStack(spacing: Zoom.px(14)) {
            Text("⌃ Release to open")
            Text("Esc Cancel")
          }
          .font(.scaled(11)).foregroundStyle(.secondary).padding(.horizontal, Zoom.px(8)).padding(.bottom, Zoom.px(2))
        }
        .padding(Zoom.px(8))
        .frame(width: Zoom.px(420))
        .glassCard(cornerRadius: Zoom.px(14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent threads")
      }
    }
  }

  private func row(_ thread: ThreadRow, highlighted: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        if let status = RowStatus.glyph(thread) {
          Image(systemName: status.icon).font(.scaled(11)).foregroundStyle(highlighted ? .white : status.color)
            .accessibilityLabel(status.label)
        }
        Text(thread.title).lineLimit(1)
        Spacer(minLength: Zoom.px(8))
        if let project = thread.projectId.flatMap({ state.environment(thread.environment)?.project($0)?["title"]?.string }) {
          Text(project).font(.scaled(11)).foregroundStyle(highlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
            .lineLimit(1)
        }
      }
      .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .padding(.horizontal, Zoom.px(8)).frame(minHeight: Zoom.px(30))
      .background { if highlighted { RoundedRectangle(cornerRadius: Zoom.px(7)).fill(Theme.primary) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(highlighted ? .isSelected : [])
  }
}
