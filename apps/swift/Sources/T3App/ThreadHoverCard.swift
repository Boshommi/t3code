import AppKit
import SwiftUI
import T3Core

/// What SidebarThreadRow.tsx `SidebarThreadTooltip` shows for one thread.
struct ThreadHoverCardInfo: Equatable {
  struct PullRequest: Equatable {
    let number: Int
    let title: String
    let state: String?

    init(_ link: JSON) {
      let snapshot = link["snapshot"]
      number = link["number"]?.int ?? 0
      title = snapshot?["title"]?.string ?? link["repository"]?.string ?? ""
      let open = snapshot?["state"]?.string == "open"
      state = open && snapshot?["isDraft"]?.bool == true ? "draft" : snapshot?["state"]?.string
    }
  }

  var title = ""
  var context: RowContext?
  var branch: String?
  var worktree: String?
  var model: String?
  var driver: String?
  var previousProviders: [String] = []
  var usageLimit = false
  var failed = false
  /// Stacks keep together.
  var pullRequests: [[PullRequest]] = []

  fileprivate init() {}

  /// Read from the shell snapshot only when a card opens, so rows stay small.
  @MainActor init(_ row: ThreadRow, model: AppModel, context: RowContext) {
    let thread = model.snapshot?["threads"]?.array?.first { $0.id == row.threadId }
    title = row.title
    self.context = context
    branch = row.branch
    // formatWorktreePathForDisplay
    worktree = row.worktreePath.flatMap { $0.split(separator: "/").last.map(String.init) }
    let selection = ComposerSettings(
      modelSelection: thread?["modelSelection"] ?? .null, runtimeMode: "", interactionMode: "")
    let runtime = thread?["runtime"]
    let instanceId = runtime?["providerInstanceId"]?.string ?? selection.instanceId
    let provider = model.providers.first { $0.id == instanceId }
    driver = provider?.driver
    self.model = selection.model.isEmpty ? nil : selection.label(in: model.providers)
    let history: [String] = (thread?["providerInstanceHistory"]?.array ?? []).compactMap { $0.string }
    for id in history where id != instanceId {
      previousProviders.append(model.providers.first { $0.id == id }?.name ?? id)
    }
    failed = runtime?["lastError"]?.string?.isEmpty == false
    usageLimit = runtime?["lastErrorClass"]?.string == "usage_limit"
    pullRequests = PullRequestChains.groups(thread?["pullRequests"]?.array ?? []).map { $0.map(PullRequest.init) }
  }
}

/// ThreadHoverCard.tsx
struct ThreadHoverCardView: View {
  let info: ThreadHoverCardInfo

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Text(info.title).textStyle(.xs.leading(15), .medium).foregroundStyle(Theme.foreground).lineLimit(1)
      VStack(alignment: .leading, spacing: Zoom.px(6)) { lines }
      .padding(.leading, Zoom.px(2))
      if !info.pullRequests.isEmpty { pullRequests }
    }
    .foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(12) + 1).padding(.vertical, Zoom.px(12) + 1)
    .background(Theme.popover, in: shape).overlay { shape.strokeBorder(Theme.foreground.opacity(0.1)) }
  }

  @ViewBuilder private var lines: some View {
    if let context = info.context {
      line(context.project.title) { ProjectIconView(info: context.project, size: 12) }
      line(context.environment) { MachineIcon(kind: context.machine, size: 12) }
    }
    if let branch = info.branch { line(branch, truncation: .middle) { Icon(.gitBranch, size: 12) } }
    if let worktree = info.worktree { line(worktree, truncation: .middle) { Icon(.folderGit2, size: 12) } }
    if let pressure = info.context?.pressure {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        Icon(.triangleAlert, size: 12).padding(.top, Zoom.px(2))
        Text(pressure).textStyle(.xs).fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(Theme.warning)
    }
    if let model = info.model {
      line(model) { ProviderMarkView(driver: info.driver ?? "").frame(width: Zoom.px(12), height: Zoom.px(12)).opacity(0.6) }
    }
    if !info.previousProviders.isEmpty {
      line("Handed off from \(info.previousProviders.joined(separator: ", "))") { Icon(.arrowRightLeft, size: 12) }
    }
    if info.failed {
      line(info.usageLimit ? "Usage limit reached" : "Error occurred", color: info.usageLimit ? Theme.warning : Theme.error) {
        Icon(.circleAlert, size: 12).foregroundStyle(info.usageLimit ? Theme.warning : Theme.error)
      }
    }
  }

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.md) }

  /// The web's `max-w-80`: the card fits its content up to this width.
  static var maxWidth: CGFloat { Zoom.px(320) }
  private static let previewLimit = 8

  private var pullRequests: some View {
    let count = info.pullRequests.reduce(0) { $0 + $1.count }
    var left = Self.previewLimit
    let shown = info.pullRequests.compactMap { chain -> [ThreadHoverCardInfo.PullRequest]? in
      let part = Array(chain.prefix(max(0, left)))
      left -= part.count
      return part.isEmpty ? nil : part
    }
    return VStack(alignment: .leading, spacing: Zoom.px(6)) {
      ForEach(shown.indices, id: \.self) { index in
        let chain = shown[index]
        if chain.count > 1 {
          VStack(alignment: .leading, spacing: Zoom.px(6)) {
            HStack(spacing: Zoom.px(8)) {
              Icon(.layers, size: 12)
              Text("Stack").textStyle(.xs).foregroundStyle(Theme.foreground)
              Text("\(chain.count) pull requests").textStyle(.xs).lineLimit(1)
            }
            rows(chain)
          }
          .padding(.vertical, Zoom.px(4))
          .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.border.opacity(0.6)).padding(.horizontal, -Zoom.px(6))
          }
        } else {
          rows(chain)
        }
      }
      if count > Self.previewLimit { Text("+\(count - Self.previewLimit) more").textStyle(.xs).padding(.leading, Zoom.px(4)) }
    }
    .padding(.top, Zoom.px(8) + 1).padding(.leading, Zoom.px(2))
    .overlay(alignment: .top) { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
  }

  private func rows(_ pulls: [ThreadHoverCardInfo.PullRequest]) -> some View {
    ForEach(pulls, id: \.number) { pull in
      HStack(spacing: Zoom.px(8)) {
        Icon(PullRequestMark.glyph(pull.state), size: 12).foregroundStyle(PullRequestBadge.color(pull.state))
        Text(verbatim: "#\(pull.number)").textStyle(.xs, mono: true).fixedSize()
        Text(pull.title).textStyle(.xs).foregroundStyle(Theme.foreground.opacity(0.75)).lineLimit(1)
      }
    }
  }

  private func line(
    _ text: String, truncation: Text.TruncationMode = .tail, color: Color? = nil, @ViewBuilder icon: () -> some View
  ) -> some View {
    HStack(spacing: Zoom.px(8)) {
      icon()
      // `MiddleTruncate` keeps the muted color.
      Text(text).textStyle(.xs).lineLimit(1).truncationMode(truncation)
        .foregroundStyle(color ?? (truncation == .middle ? Theme.mutedForeground : Theme.foreground.opacity(0.75)))
    }
  }
}

/// The one card the sidebar shows, in a borderless child window so it can
/// overhang the sidebar column. It opens once the pointer rests on a row for
/// 50ms (the web waits 150ms; the user asked for less), closes as soon as the
/// pointer leaves, and, like the web tooltip group's 400ms `timeout`, opens
/// at once on the next row while one was just showing. Scrolling, pressing,
/// a menu, a sheet or the window losing focus closes it until the pointer
/// moves on to another row.
@MainActor final class ThreadHoverCard {
  private static let restDelay = Duration.milliseconds(50)
  private static let instantWindow = Duration.milliseconds(400)

  private var panel: NSPanel?
  private var host: NSHostingController<ThreadHoverCardView>?
  private var opening: Task<Void, Never>?
  private var closing: Task<Void, Never>?
  private var hovered: String?
  private var shown: String?
  private var closedAt: ContinuousClock.Instant?
  /// Where the pointer was, and the row it was on, when a scroll or press closed the card.
  private var frozenAt: NSPoint?
  private var frozenRow: String?
  private var monitor: Any?
  private var observers: [NSObjectProtocol] = []
  /// The rows' width, which the card's leading edge sits beyond.
  var rowWidth: CGFloat = 0

  /// The pointer is at `location` (row-local, from the top left) on `row`.
  func hover(_ row: String, at location: CGPoint, info: @escaping () -> ThreadHoverCardInfo?) {
    installMonitor()
    // Rows under a sheet, a dialog or another app still report hover.
    guard let key = NSApp.keyWindow, key.attachedSheet == nil, key.sheetParent == nil else { return }
    let pointer = NSEvent.mouseLocation
    if NSEvent.pressedMouseButtons != 0 { return }
    if row == frozenRow || pointer == frozenAt { return }
    (frozenAt, frozenRow) = (nil, nil)
    closing?.cancel()
    closing = nil
    guard row != hovered else { return }
    hovered = row
    opening?.cancel()
    let window = NSApp.currentEvent?.window
    let top = pointer.y + location.y
    let leading = pointer.x - location.x + rowWidth + Zoom.px(4)
    let show = { [weak self] in
      guard let self, self.hovered == row, let info = info() else { return }
      self.show(row, info: info, leading: leading, top: top, in: window)
    }
    let recent = shown != nil || closedAt.map { ContinuousClock.now - $0 < Self.instantWindow } == true
    if recent {
      show()
    } else {
      opening = Task { @MainActor in
        try? await Task.sleep(for: Self.restDelay)
        if !Task.isCancelled { show() }
      }
    }
  }

  /// Leaving one row is usually entering the next in the same event, so the
  /// close waits a turn and the window is not ordered out and back in.
  func leave(_ row: String) {
    if frozenRow == row { frozenRow = nil }
    guard hovered == row else { return }
    hovered = nil
    opening?.cancel()
    closing = Task { @MainActor [weak self] in
      await Task.yield()
      if !Task.isCancelled { self?.hide() }
    }
  }

  func hide() {
    opening?.cancel()
    hovered = nil
    guard shown != nil, let panel else { return }
    shown = nil
    closedAt = .now
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
  }

  func tearDown() {
    hide()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  private func show(_ row: String, info: ThreadHoverCardInfo, leading: CGFloat, top: CGFloat, in window: NSWindow?) {
    let panel = self.panel ?? makePanel()
    // The current event can belong to the card itself.
    let parent = window.flatMap { $0 === panel ? nil : $0 } ?? panel.parent
    guard let window = parent ?? NSApp.keyWindow else { return }
    host?.rootView = ThreadHoverCardView(info: info)
    let fitted = host?.sizeThatFits(in: CGSize(width: ThreadHoverCardView.maxWidth, height: .infinity)) ?? .zero
    // A fractional width truncates the title.
    let size = CGSize(width: fitted.width.rounded(.up) + 1, height: fitted.height)
    var origin = CGPoint(x: leading, y: top - size.height)
    if let screen = window.screen?.visibleFrame { origin.y = max(origin.y, screen.minY) }
    panel.setFrame(CGRect(origin: origin, size: size), display: true)
    panel.invalidateShadow()
    if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
    panel.orderFront(nil)
    shown = row
  }

  /// `T3_HOVER_ROW=<title>` opens this row's card without a pointer, for scripted snapshots.
  func preview(_ info: ThreadHoverCardInfo, row: CGRect) {
    guard let window = NSApp.windows.first(where: \.isVisible) else { return }
    show("preview", info: info, leading: window.frame.minX + row.maxX + Zoom.px(4), top: window.frame.maxY - row.minY, in: window)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.transient, .ignoresCycle]
    let host = NSHostingController(rootView: ThreadHoverCardView(info: ThreadHoverCardInfo()))
    host.sizingOptions = []
    panel.contentViewController = host
    self.panel = panel
    self.host = host
    return panel
  }

  private func installMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      self?.dismiss()
      return event
    }
    // A menu, sheet or dialog covers the row without the row seeing the pointer leave.
    let names = [NSMenu.didBeginTrackingNotification, NSWindow.willBeginSheetNotification, NSWindow.didResignKeyNotification]
    observers = names.map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.dismiss() }
      }
    }
  }

  /// Closes the card until the pointer moves on to another row.
  private func dismiss() {
    frozenAt = NSEvent.mouseLocation
    guard let row = hovered ?? shown else { return }
    frozenRow = row
    hide()
    // The next card waits for the pointer to rest, not the instant window.
    closedAt = nil
  }
}
