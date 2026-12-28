import AppKit
import SwiftUI

/// AppSidebarLayout.tsx: one resizable sidebar beside the content, over it in a narrow window,
/// and the toggle that stays put in the traffic lights' row either way.
struct AppShell<Sidebar: View, Detail: View>: View {
  let sidebar: Sidebar
  let detail: Detail
  let state: AppState
  @Bindable private var model = SidebarModel.shared

  init(state: AppState, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
    self.state = state
    self.sidebar = sidebar()
    self.detail = detail()
  }

  var body: some View {
    GeometryReader { window in
      let total = window.size.width / Zoom.shared.factor
      let narrow = total < SidebarModel.sheetBelow
      let width = min(max(model.width, SidebarModel.minWidth), max(SidebarModel.minWidth, total - SidebarModel.minContentWidth))
      let beside = model.open && !narrow
      ZStack(alignment: .topLeading) {
        HStack(spacing: 0) {
          if beside {
            sidebar.frame(width: Zoom.px(width))
            Rectangle().fill(Theme.border).frame(width: 1).accessibilityHidden(true)
          }
          detail
            .environment(\.headerLeadingInset, beside ? nil : TitleBar.contentInsetBesideToggle)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        if beside {
          SidebarRail(model: model, shown: width).offset(x: Zoom.px(width) - Zoom.px(8))
        } else if !narrow {
          RestoreHandle { toggle(narrow: false) }.frame(maxHeight: .infinity).offset(x: Zoom.px(8))
        }
        if narrow, model.sheet {
          Color.black.opacity(0.32).contentShape(Rectangle()).onTapGesture { model.sheet = false }
            .accessibilityLabel("Close sidebar").accessibilityAddTraits(.isButton)
          HStack(spacing: 0) {
            sidebar.frame(width: Zoom.px(min(SidebarModel.defaultWidth, total - 48)))
            Rectangle().fill(Theme.border).frame(width: 1)
          }
        }
        SidebarToggleButton(open: narrow ? model.sheet : model.open) { toggle(narrow: narrow) }
          .frame(height: TitleBar.height)
          .padding(.leading, TitleBar.toggleInset)
        if model.scopeMenuOpen, beside || model.sheet { SidebarScopeMenu(state: state).ignoresSafeArea() }
      }
      .onChange(of: narrow, initial: true) { _, now in
        model.narrow = now
        model.sheet = false
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .background { Theme.background.ignoresSafeArea() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in model.fullScreen = true }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in model.fullScreen = false }
  }

  private func toggle(narrow: Bool) { SidebarModel.shared.toggle(narrow: narrow) }
}

extension SidebarModel {
  /// Snaps unless Settings → Appearance → Panel animations sets a duration, as the web does.
  func toggle(narrow: Bool? = nil) {
    let ms = ClientSettings.panelAnimationDurationMs
    let animated = ms > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(animated ? .easeOut(duration: Double(ms) / 1000) : nil) {
      if narrow ?? self.narrow { sheet.toggle() } else { open.toggle() }
      scopeMenuOpen = false
    }
  }
}

/// `SidebarRail`: 16 px around the sidebar's edge. Dragging resizes, far past the minimum hides,
/// a double click restores the standard width.
private struct SidebarRail: View {
  let model: SidebarModel
  let shown: Double
  @State private var start: Double?
  @State private var hovered = false

  var body: some View {
    Color.clear.frame(width: Zoom.px(16)).frame(maxHeight: .infinity)
      .overlay { if hovered || start != nil { Rectangle().fill(Theme.border).frame(width: 2) } }
      .contentShape(Rectangle())
      // The header row stays free for its buttons.
      .padding(.top, TitleBar.height)
      .pointerStyle(.frameResize(position: .trailing))
      .onHover { hovered = $0 }
      .onTapGesture(count: 2) { model.width = SidebarModel.defaultWidth }
      .gesture(
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
          .onChanged { drag in
            let from = start ?? shown
            start = from
            let next = from + drag.translation.width / Zoom.shared.factor
            if next < SidebarModel.minWidth / 2 {
              start = nil
              model.open = false
            } else {
              model.width = max(SidebarModel.minWidth, next.rounded())
            }
          }
          .onEnded { _ in start = nil })
      .accessibilityHidden(true)
  }
}

/// The hidden sidebar's edge: dragging it out brings the sidebar back.
private struct RestoreHandle: View {
  let restore: () -> Void
  @State private var hovered = false

  var body: some View {
    Color.clear.frame(width: Zoom.px(16), height: Zoom.px(64))
      .overlay { if hovered { Capsule().fill(Theme.border).frame(width: Zoom.px(4), height: Zoom.px(32)) } }
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: .trailing))
      .onHover { hovered = $0 }
      .gesture(DragGesture(coordinateSpace: .global).onEnded { if $0.translation.width >= Zoom.px(48) { restore() } })
      .accessibilityHidden(true)
  }
}
