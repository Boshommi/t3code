import SwiftUI
import T3Core

/// `SidebarChromeFooter`: links to the app's other pages, then what the user may want to undo or know.
struct SidebarFooter: View {
  let state: AppState
  let back: (() -> Void)?

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      if let back {
        BackRow(action: back)
      } else {
        SidebarIconButton(icon: "", label: "Settings", glyph: .settings) { post(.showSettings) }
        SidebarIconButton(icon: "", label: "Pull requests", glyph: .gitPullRequestArrow) { post(.showPullRequests) }
        if state.environments.contains(where: \.servesIssues) {
          SidebarIconButton(icon: "", label: "Issues", glyph: .circleDot) { post(.showIssues) }
        }
        SidebarIconButton(icon: "", label: "Usage", glyph: .chartNoAxesColumn) { post(.showSettings, SettingsPage.usage) }
        if let base = state.current?.server.httpBase {
          // The year's page is drawn by the web client, which every server also serves.
          SidebarIconButton(icon: "", label: "Wrapped 2026", glyph: .gift) { NSWorkspace.shared.open(base.appending(path: "wrapped")) }
        }
      }
      if let model = state.environments.first(where: { $0.undoNotice != nil }), let notice = model.undoNotice {
        UndoNotice(notice: notice) { _ = model.undoLastAction() }
      } else {
        Spacer(minLength: 0)
      }
      HostPressureButton(state: state)
    }
    .padding(.horizontal, Zoom.px(8))
    .padding(.top, Zoom.px(4))
    .frame(height: Zoom.px(44), alignment: .top)
    .background { WindowDragArea() }
  }

  private func post(_ name: Notification.Name, _ object: Any? = nil) {
    SidebarModel.shared.sheet = false
    NotificationCenter.default.post(name: name, object: object)
  }
}

private struct BackRow: View {
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        Icon(.arrowLeft, size: 16)
        Text("Back").font(.scaled(14, weight: .medium))
        Spacer(minLength: 0)
      }
      .foregroundStyle(hovered ? Theme.InSidebar.foreground : SidebarTone.control)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
      .background(hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: rounded(Theme.Radius.md))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

/// SidebarThreadUndoNotice.tsx: "Settled, ⌘Z to undo" for the five seconds it can be undone, as much
/// of it as fits beside the icons.
private struct UndoNotice: View {
  let notice: String
  let undo: () -> Void

  var body: some View {
    let label = Shortcuts.shared.label("thread.undo").map { "\($0) to undo" } ?? "Undo"
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Zoom.px(4)) {
        Text("\(notice),").textStyle(.xs2.leading(24))
        button { Text(label).textStyle(.xs2.leading(24), .medium) }
      }
      button { Text(label).textStyle(.xs2.leading(24), .medium) }
      button { Icon(.undo2, size: 16) }
    }
    .foregroundStyle(Theme.InSidebar.sidebarMutedForeground).lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .trailing).frame(height: Zoom.px(24))
    .accessibilityElement(children: .ignore).accessibilityLabel("\(notice), \(label)")
    .accessibilityAddTraits(.isButton).accessibilityAction(.default, undo)
  }

  private func button(@ViewBuilder _ label: () -> some View) -> some View {
    Button(action: undo) { label().contentShape(Rectangle()) }.buttonStyle(.webInline())
  }
}
