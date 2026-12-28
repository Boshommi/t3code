import SwiftUI
import T3Core

/// RightPanelTabs.tsx as the issues page uses it: the open issues as tabs, over the one in front.
struct IssuePanel<Content: View>: View {
  let tab: IssuesPresenter.Tab
  let state: AppState
  /// The width it shares with the list.
  let room: CGFloat
  @ViewBuilder let content: (IssuesPresenter.Tab) -> Content
  /// 0 until the edge is dragged: half the window.
  @AppStorage("issuePanelWidth") private var stored = 0.0
  @State private var live: Double?
  @State private var start: Double?
  @State private var window: CGFloat = 0

  private var presenter: IssuesPresenter { .shared }

  private var width: CGFloat {
    let wanted = live ?? (stored > 0 ? stored : (window / 2).rounded(.down))
    return max(360, min(wanted, room - 360, window * 0.8))
  }

  var body: some View {
    VStack(spacing: 0) {
      strip
      content(tab).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(.leading, Theme.borderWidth)
    .frame(width: width)
    .background(Theme.background)
    .overlay(alignment: .leading) {
      ZStack(alignment: .leading) {
        Rectangle().fill(Theme.border).frame(width: Theme.borderWidth)
        Color.clear.frame(width: 8).contentShape(Rectangle()).offset(x: -4)
          .pointerStyle(.columnResize)
          .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
              .onChanged { drag in
                let from = start ?? width
                start = from
                live = from - drag.translation.width
              }
              .onEnded { _ in
                stored = width
                (live, start) = (nil, nil)
              })
      }
    }
    .background { WindowWidth { window = $0 } }
  }

  private var strip: some View {
    WebScrollArea(.horizontal) {
      HStack(spacing: Zoom.px(4)) {
        ForEach(presenter.tabs) { IssuePanelTab(tab: $0, environment: state.environment($0.environment), active: $0.id == tab.id) }
      }
      .padding(.horizontal, Zoom.px(8))
      .frame(height: TitleBar.height)
    }
    .frame(height: TitleBar.height)
    .background { WindowDragArea() }
  }
}

private struct IssuePanelTab: View {
  let tab: IssuesPresenter.Tab
  let environment: AppModel?
  let active: Bool
  @State private var hovering = false

  private var presenter: IssuesPresenter { .shared }

  var body: some View {
    let look = tab.entry.map { IssueStateLook($0["state"]) }
    let title = tab.entry?["displayKey"]?.string ?? (Int(tab.ref.key) == nil ? tab.ref.key : "#\(tab.ref.key)")
    HStack(spacing: Zoom.px(4)) {
      Button { presenter.close([tab.id]) } label: {
        ZStack {
          if hovering {
            Icon(.x, size: 12).foregroundStyle(Theme.mutedForeground)
          } else {
            Icon(look?.icon ?? .circleDot, size: 12).foregroundStyle(look?.color ?? Theme.mutedForeground)
          }
        }
        .frame(width: Zoom.px(16), height: Zoom.px(16)).contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
      .accessibilityLabel("Close \(title)")
      Text(title).textStyle(.xs).lineLimit(1)
        .foregroundStyle(active || hovering ? Theme.foreground : Theme.mutedForeground)
    }
    .padding(.leading, Zoom.px(6)).padding(.trailing, Zoom.px(8))
    .frame(height: Zoom.px(24))
    .modifier(WebMaxWidth(limit: 144))
    .background(active ? Theme.accent : hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.md))
    .contentShape(Rectangle())
    .onTapGesture { presenter.show(tab) }
    .onHover { hovering = $0 }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { presenter.show(tab) }
    .webTooltip(tab.entry?["title"]?.string, side: .bottom)
    .webContextMenu {
      let ids = presenter.tabs.map(\.id)
      let index = ids.firstIndex(of: tab.id) ?? 0
      WebMenuItem("Close") { presenter.close([tab.id]) }
      WebMenuItem("Close others", disabled: ids.count < 2) { presenter.close(Set(ids).subtracting([tab.id])) }
      WebMenuItem("Close to the right", disabled: index + 1 >= ids.count) { presenter.close(Set(ids.dropFirst(index + 1))) }
      WebMenuItem("Close all") { presenter.close(Set(ids)) }
      WebMenuDivider()
      IssueLinks.menu(tab.entry, ref: tab.ref, environment: environment)
    }
  }
}

/// The width of the window a view is in.
private struct WindowWidth: NSViewRepresentable {
  let report: (CGFloat) -> Void

  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ view: Probe, context: Context) { view.report = report }

  final class Probe: NSView {
    var report: ((CGFloat) -> Void)?
    private var observer: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      observer.map(NotificationCenter.default.removeObserver)
      guard let window else { return }
      observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.tell() }
      }
      DispatchQueue.main.async { [weak self] in self?.tell() }
    }

    private func tell() { if let window { report?(window.frame.width) } }
  }
}
