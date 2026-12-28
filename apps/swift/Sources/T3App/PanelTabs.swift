import SwiftUI
import T3Core

/// One thing the right panel can open, in the "+" menu and the empty panel (RightPanelTabs.tsx).
struct PanelAction: Identifiable {
  let title: String
  let icon: Lucide
  /// The letter that opens it while the menu or the empty panel is up.
  let key: String
  /// Nil when it can be opened; else why not.
  var problem: String?
  let run: () -> Void
  var id: String { key }
}

/// What a tab shows of the surface behind it.
struct PanelTabFace {
  var title: String
  var icon: Icon = .lucide(.globe2)
  var italic = false
  /// A dot over the icon: working, or asking for something.
  var dot: Dot?
  var tooltip: String?

  enum Icon { case lucide(Lucide), file(String) }
  enum Dot { case running, attention }
}

/// The panel's top row: its tabs, "+", and the arrows once they overflow.
struct PanelTabStrip: View {
  let panel: RightPanelModel
  let actions: [PanelAction]
  let profiles: [(id: String, name: String)]
  let face: (PanelTab) -> PanelTabFace
  let close: (Set<PanelTab>) -> Void
  let openProfile: (String) -> Void
  let menu: (PanelTab) -> [WebMenuEntry]
  @Binding var adding: Bool
  @State private var position = ScrollPosition()
  @State private var extent = Extent()
  @State private var frames = Frames()
  @State private var drag: (tab: PanelTab, x: CGFloat)?
  @Environment(\.headerLeadingInset) private var leadingInset

  private final class Frames { var byTab: [PanelTab: CGRect] = [:] }

  private struct Extent: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var view: CGFloat = 0
    var overflows: Bool { content > view + 1 }
  }

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      ScrollView(.horizontal) {
        HStack(spacing: Zoom.px(4)) {
          ForEach(panel.tabs, id: \.self) { tab in tabView(tab) }
          addMenu.id("add")
        }
        .frame(height: TitleBar.height)
        .coordinateSpace(.named("tabs"))
      }
      .scrollIndicators(.never)
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .scrollPosition($position)
      .onScrollGeometryChange(for: Extent.self) {
        .init(offset: $0.contentOffset.x, content: $0.contentSize.width, view: $0.containerSize.width)
      } action: { extent = $1 }
      .onChange(of: panel.active) { _, tab in
        if let tab, let frame = frames.byTab[tab], frame.minX < extent.offset || frame.maxX > extent.offset + extent.view {
          position.scrollTo(x: max(0, frame.minX - Zoom.px(8)))
        }
      }
      if extent.overflows {
        HStack(spacing: Zoom.px(2)) {
          arrow(.chevronLeft, "Scroll tabs left", -1).disabled(extent.offset <= 1)
          arrow(.chevronRight, "Scroll tabs right", 1).disabled(extent.offset + extent.view >= extent.content - 1)
        }
      }
    }
    .padding(.leading, panel.maximized ? leadingInset ?? Zoom.px(8) : Zoom.px(8))
    .padding(.trailing, Zoom.px(112))
    .frame(height: TitleBar.height)
    .background(WindowDragArea())
  }

  private func arrow(_ icon: Lucide, _ label: String, _ step: CGFloat) -> some View {
    WebButton(icon: icon, label: label, size: .iconXs) {
      let target = extent.offset + step * extent.view * 0.75
      withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(x: min(max(0, target), extent.content - extent.view)) }
    }
    .webTooltip(label, describes: false)
  }

  private func tabView(_ tab: PanelTab) -> some View {
    PanelTabView(
      face: face(tab), active: tab == panel.active, marked: panel.marked.contains(tab),
      select: {
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.shift) == true { return panel.mark(to: tab) }
        if event?.clickCount == 2 { panel.keep(tab) }
        panel.activate(tab)
      }, close: { close([tab]) }
    )
    .offset(x: drag?.tab == tab ? drag!.x : 0)
    .zIndex(drag?.tab == tab ? 1 : 0)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("tabs")) } action: { frames.byTab[tab] = $0 }
    .simultaneousGesture(
      DragGesture(minimumDistance: 5, coordinateSpace: .named("tabs"))
        .onChanged { value in
          drag = (tab, value.translation.width)
        }
        .onEnded { value in
          defer { drag = nil }
          guard let frame = frames.byTab[tab] else { return }
          let middle = frame.midX + value.translation.width
          let target = panel.tabs.filter { $0 != tab }.filter { (frames.byTab[$0]?.midX ?? 0) < middle }.count
          panel.move(tab, before: target)
        }
    )
    .webContextMenu {
      menu(tab)
      WebMenuItem(panel.marked.count > 1 && panel.marked.contains(tab) ? "Close selected tabs" : "Close") {
        close(panel.marked.contains(tab) ? panel.marked : [tab])
      }
      WebMenuItem("Close others", disabled: panel.tabs.count < 2) { close(Set(panel.tabs.filter { $0 != tab })) }
      WebMenuItem("Close to the right", disabled: panel.tabs.last == tab) {
        if let index = panel.tabs.firstIndex(of: tab) { close(Set(panel.tabs[(index + 1)...])) }
      }
      WebMenuItem("Close all") { close(Set(panel.tabs)) }
    }
  }

  private var addMenu: some View {
    WebMenu(
      placement: WebPopupPlacement(side: .bottom, align: .start, offset: 6), options: WebMenuOptions(minWidth: 160), isOpen: $adding,
      content: {
        actions.map { action in
          var entry = WebMenuEntry(
            title: action.title, icon: action.icon, shortcut: action.key, disabled: action.problem != nil, action: { action.run() })
          if action.key == "B", action.problem == nil {
            entry.submenu = {
              profiles.map { profile in WebMenuEntry(title: profile.name, action: { openProfile(profile.id) }) }
            }
          }
          return entry
        }
      }
    ) {
      WebButtonLabel(icon: .plus, variant: .ghostMuted, size: .iconXs)
    }
    .buttonStyle(.web(.ghostMuted, size: .iconXs))
    .accessibilityLabel("Add panel surface")
    .webTooltip(
      Shortcuts.shared.label("rightPanel.new", when: ["rightPanelOpen"]).map { "Add panel surface (\($0))" } ?? "Add panel surface",
      describes: false)
  }
}

private struct PanelTabView: View {
  let face: PanelTabFace
  let active: Bool
  let marked: Bool
  let select: () -> Void
  let close: () -> Void
  @State private var hovering = false
  @State private var overClose = false

  var body: some View {
    HStack(spacing: Zoom.px(2)) {
      Button(action: close) {
        ZStack {
          if hovering { Icon(.x, size: 12) } else { icon }
        }
        .frame(width: Zoom.px(16), height: Zoom.px(16))
        .background(overClose ? Theme.muted : .clear, in: rounded(Theme.Radius.sm))
        .overlay { if !hovering { dot } }
      }
      .buttonStyle(.webBare)
      .onHover { overClose = $0 }
      .accessibilityLabel("Close \(face.title)")
      Text(face.title).italic(face.italic).textStyle(.xs).truncationMode(.tail)
    }
    .lineLimit(1)
    .padding(.leading, Zoom.px(6)).padding(.trailing, Zoom.px(8))
    .frame(height: Zoom.px(24))
    .frame(maxWidth: Zoom.px(144))
    .fixedSize(horizontal: true, vertical: false)
    .foregroundStyle(active || hovering || marked ? Theme.foreground : Theme.mutedForeground)
    .background(
      marked ? Theme.primary.opacity(0.15) : active ? Theme.accent : hovering ? Theme.accent.opacity(0.6) : .clear,
      in: rounded(Theme.Radius.md))
    .overlay { if marked { rounded(Theme.Radius.md).strokeBorder(Theme.primary.opacity(0.5), lineWidth: Zoom.px(1)) } }
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .overlay { MiddleClick(action: close).accessibilityHidden(true) }
    .onHover { hovering = $0 }
    .webPointer()
    .webTooltip(face.tooltip ?? face.title, side: .bottom, describes: false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(face.title)
    .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { select() }
  }

  @ViewBuilder private var icon: some View {
    switch face.icon {
    case .lucide(let icon): Icon(icon, size: 12)
    case .file(let path): FileTypeIcon(path: path, size: 12)
    }
  }

  @ViewBuilder private var dot: some View {
    if let dot = face.dot {
      Circle().fill(dot == .running ? Theme.mutedForeground : Theme.info)
        .frame(width: Zoom.px(6), height: Zoom.px(6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .accessibilityLabel(dot == .running ? "running" : "needs input")
    }
  }
}

/// Closes a tab with the middle button; every other click passes through.
private struct MiddleClick: NSViewRepresentable {
  let action: () -> Void

  func makeNSView(context: Context) -> ClickView { ClickView() }
  func updateNSView(_ view: ClickView, context: Context) { view.action = action }

  final class ClickView: NSView {
    var action: () -> Void = {}
    override func hitTest(_ point: NSPoint) -> NSView? {
      NSApp.currentEvent?.type == .otherMouseDown || NSApp.currentEvent?.type == .otherMouseUp ? super.hitTest(point) : nil
    }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { action() } }
  }
}

/// The empty panel: every surface, with the letter that opens it.
struct PanelStart: View {
  let actions: [PanelAction]
  let profiles: [(id: String, name: String)]
  let openProfile: (String) -> Void
  @State private var highlighted: String?
  @FocusState private var focused: Bool

  private var available: [PanelAction] { actions.filter { $0.problem == nil } }

  var body: some View {
    VStack(spacing: Zoom.px(12)) {
      Text("Open a surface").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      VStack(spacing: Zoom.px(2)) { ForEach(actions) { row($0) } }
    }
    .frame(maxWidth: Zoom.px(320))
    .padding(.vertical, Zoom.px(24)).padding(.horizontal, Zoom.px(24))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.bottom, TitleBar.height)
    .contentShape(Rectangle())
    .focusable().focusEffectDisabled().focused($focused)
    .onAppear { focused = true }
    .onKeyPress(phases: .down) { press in
      switch press.key {
      case .downArrow: move(1)
      case .upArrow: move(-1)
      case .return:
        guard let action = available.first(where: { $0.id == highlighted }) else { return .ignored }
        action.run()
      default:
        guard press.modifiers.isEmpty, let action = available.first(where: { $0.key.lowercased() == press.characters }) else { return .ignored }
        action.run()
      }
      return .handled
    }
  }

  private func move(_ step: Int) {
    guard !available.isEmpty else { return }
    let index = available.firstIndex { $0.id == highlighted }
    highlighted = available[((index ?? (step > 0 ? -1 : 0)) + step + available.count) % available.count].id
  }

  private func row(_ action: PanelAction) -> some View {
    Button(action: action.run) {
      HStack(spacing: Zoom.px(10)) {
        Icon(action.icon, size: 16)
        Text(action.title).textStyle(.sm)
        Spacer(minLength: 0)
        WebKbd(action.key)
      }
      .padding(.horizontal, Zoom.px(10))
      .frame(height: Zoom.px(32))
      .foregroundStyle(Theme.foreground)
      .background(highlighted == action.id ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.control))
    }
    .buttonStyle(.webBare)
    .disabled(action.problem != nil)
    .opacity(action.problem == nil ? 1 : 0.5)
    .overlay(alignment: .trailing) {
      if action.key == "B", action.problem == nil {
        WebMenu(placement: WebPopupPlacement(side: .bottom, align: .end, offset: 6), options: WebMenuOptions(maxWidth: 224), content: {
          profiles.map { profile in WebMenuEntry(title: profile.name, action: { openProfile(profile.id) }) }
        }) {
          WebButtonLabel(icon: .chevronDown, variant: .ghostMuted, size: .iconXs)
        }
        .buttonStyle(.web(.ghostMuted, size: .iconXs))
        .accessibilityLabel("Open browser in a profile")
        .padding(.trailing, Zoom.px(32))
      }
    }
    .onHover { if action.problem == nil { highlighted = $0 ? action.id : highlighted == action.id ? nil : highlighted } }
    .webTooltip(action.problem, side: .leading)
  }
}
