import SwiftUI
import T3Core

/// Whether the window shows the Pull requests page, and the pull requests open in tabs beside its list.
@MainActor @Observable
final class PullRequestsPresenter {
  static let shared = PullRequestsPresenter()
  private(set) var isOpen = false
  private(set) var tabs: [PullRequestRef] = []
  private(set) var active: PullRequestRef?
  /// Keeps its tabs while closed.
  var panelOpen = false
  var maximized = false
  /// The tab a just opened pull request starts on.
  @ObservationIgnored var start = PullRequestDetailView.Tab.summary
  /// State glyphs of the tabs, from the list or the loaded pull request.
  private(set) var marks: [PullRequestRef: JSON] = [:]
  @ObservationIgnored private var before: (tag: String?, environment: String?, draft: String?)?

  func open(_ state: AppState, target: PullRequestRef? = nil) {
    if let target { show(target) }
    guard !isOpen else { return }
    before = (state.selectionTag, state.selectedKey, state.current?.draftProjectId)
    // Nothing stays selected behind the page, so picking the same thread again leaves it.
    state.current?.open(threadId: nil)
    state.current?.draftProjectId = nil
    IssuesPresenter.shared.dismissed()
    isOpen = true
  }

  /// Back to what was open before.
  func close(_ state: AppState) {
    isOpen = false
    guard let before else { return }
    self.before = nil
    guard state.selectionTag == nil, state.current?.draftProjectId == nil else { return }
    if let tag = before.tag {
      state.select(tag: tag)
    } else if let project = before.draft {
      (before.environment.flatMap(state.environment) ?? state.current)?.startDraft(projectId: project)
    }
  }

  /// A thread or draft was opened over the page.
  func dismissed() {
    isOpen = false
    before = nil
  }

  // MARK: Tabs

  func show(_ ref: PullRequestRef, entry: JSON? = nil) {
    if !tabs.contains(ref) { tabs.append(ref) }
    if let entry { mark(ref, entry) }
    active = ref
    panelOpen = true
  }

  func mark(_ ref: PullRequestRef, _ entry: JSON) {
    let mark: JSON = ["state": entry["state"] ?? .null, "isDraft": entry["isDraft"] ?? .null]
    if marks[ref] != mark { marks[ref] = mark }
  }

  func close(_ closing: [PullRequestRef]) {
    let index = active.flatMap(tabs.firstIndex) ?? 0
    tabs.removeAll(where: closing.contains)
    if let active, !tabs.contains(active) { self.active = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)] }
    if tabs.isEmpty { (panelOpen, maximized) = (false, false) }
  }
}

/// `T3_OPEN_PULL_REQUESTS=1` opens the page at launch and `T3_OPEN_PR=<projectId>|<host>|<repository>|<number>`
/// (+ `T3_PR_TAB=summary|guide|timeline|code|artifacts`) one pull request in it, for scripted checks.
struct PullRequestsEntry: ViewModifier {
  let state: AppState
  let model: AppModel
  @State private var scripted = false

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .showPullRequests)) { note in
        PullRequestsPresenter.shared.open(state, target: note.object as? PullRequestRef)
      }
      .task(id: model.phase == .live) {
        guard !scripted, model.phase == .live else { return }
        scripted = true
        PullRequestsPresenter.shared.start = Debug.environment["T3_PR_TAB"].flatMap(PullRequestDetailView.Tab.init) ?? .summary
        if let parts = Debug.environment["T3_OPEN_PR"]?.split(separator: "|").map(String.init), parts.count == 4, let number = Int(parts[3]) {
          let ref = PullRequestRef(projectId: parts[0], host: parts[1], repository: parts[2], number: number)
          PullRequestsPresenter.shared.open(state, target: ref)
        } else if Debug.environment["T3_OPEN_PULL_REQUESTS"] != nil {
          PullRequestsPresenter.shared.open(state)
        }
      }
  }
}

/// PullRequestsPage.tsx: the list, and the open pull requests in a panel beside it.
struct PullRequestsPage: View {
  let state: AppState
  let model: AppModel
  @State private var list: PullRequestListModel
  @State private var width: CGFloat = 1143
  @State private var windowWidth: CGFloat = 1400
  @State private var liveWidth: CGFloat?
  @State private var dragStart: CGFloat?
  @AppStorage("pullRequests.panelWidth") private var storedWidth = 0.0
  @Environment(\.headerLeadingInset) private var leadingInset
  private var presenter: PullRequestsPresenter { .shared }

  init(state: AppState, model: AppModel) {
    (self.state, self.model) = (state, model)
    _list = State(initialValue: PullRequestListModel(environment: model))
  }

  /// Half the window until dragged, leaving the list at least 360.
  private var panelWidth: CGFloat {
    let wanted = liveWidth ?? (storedWidth > 0 ? storedWidth : (windowWidth / 2).rounded(.down))
    return max(Zoom.px(320), min(wanted, width - Zoom.px(360)))
  }

  var body: some View {
    let active = presenter.panelOpen ? presenter.active : nil
    HStack(spacing: 0) {
      if active == nil || !presenter.maximized {
        PullRequestsColumn(list: list, selected: active, panelControl: active == nil ? AnyView(toggle) : nil) { ref in
          presenter.show(ref, entry: list.entries?.first { PullRequestRef(entry: $0) == ref })
        }
        .frame(maxWidth: .infinity)
      }
      if let active { panel(active).frame(width: presenter.maximized ? nil : panelWidth) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { windowWidth = $0 }
    .background(Theme.background)
    .navigationTitle("Pull requests")
    .onChange(of: state.selectionTag) { _, tag in if tag != nil { presenter.dismissed() } }
    .onChange(of: state.current?.draftProjectId) { _, draft in if draft != nil { presenter.dismissed() } }
    .onChange(of: IssuesPresenter.shared.isOpen) { _, open in if open { presenter.dismissed() } }
    .shortcutHandlers([
      "navigation.back": {
        presenter.close(state)
        return true
      },
      "rightPanel.toggle": { togglePanel() },
      "rightPanel.toggleMaximized": {
        guard presenter.active != nil else { return false }
        if presenter.panelOpen { presenter.maximized.toggle() } else { (presenter.panelOpen, presenter.maximized) = (true, true) }
        return true
      },
      "rightPanel.close": {
        guard presenter.panelOpen, let active = presenter.active else { return false }
        presenter.close([active])
        return true
      },
    ])
  }

  @discardableResult private func togglePanel() -> Bool {
    guard presenter.active != nil else { return false }
    presenter.panelOpen.toggle()
    if !presenter.panelOpen { presenter.maximized = false }
    return true
  }

  private var toggle: some View {
    let available = presenter.active != nil
    let shortcut = Shortcuts.shared.label("rightPanel.toggle")
    return WebToggle(
      icon: .panelRight, label: "Toggle right panel", isOn: Binding { presenter.panelOpen } set: { _ in togglePanel() }, variant: .ghost,
      size: .sm
    )
    .disabled(!available)
    .webTooltip(available ? "Toggle right panel\(shortcut.map { " (\($0))" } ?? "")" : "Select a pull request first", side: .bottom)
  }

  // MARK: Panel

  private func panel(_ active: PullRequestRef) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ScrollView(.horizontal) {
          HStack(spacing: Zoom.px(4)) { ForEach(presenter.tabs) { PullRequestTabChip(ref: $0, active: $0 == active) } }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        let shortcut = Shortcuts.shared.label("rightPanel.toggleMaximized").map { " (\($0))" } ?? ""
        WebToggle(
          icon: presenter.maximized ? .minimize2 : .maximize2, label: presenter.maximized ? "Restore panel" : "Maximize panel",
          isOn: Binding { presenter.maximized } set: { presenter.maximized = $0 }, variant: .ghost, size: .sm
        )
        .webTooltip("\(presenter.maximized ? "Restore panel" : "Maximize panel")\(shortcut)", side: .bottom)
        .padding(.trailing, Zoom.px(4))
        toggle
      }
      .padding(.leading, presenter.maximized ? leadingInset ?? Zoom.px(8) : Zoom.px(8)).padding(.trailing, Zoom.px(13))
      .frame(height: TitleBar.height)
      .background { WindowDragArea() }
      if let connection = model.viewConnection {
        PullRequestDetailView(ref: active, connection: connection, environment: model.capabilities, app: model, initialTab: presenter.start)
          .id(active)
          .onAppear { presenter.start = .summary }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .overlay(alignment: .leading) {
      if !presenter.maximized {
        WebSeparator(.vertical).overlay(alignment: .leading) { resizeEdge }
      }
    }
    .shortcutAnchor("rightPanel")
  }

  private var resizeEdge: some View {
    Color.clear.frame(width: Zoom.px(8)).contentShape(.rect)
      .pointerStyle(.columnResize)
      .gesture(
        DragGesture(coordinateSpace: .global).onChanged { drag in
          let start = dragStart ?? panelWidth
          dragStart = start
          liveWidth = start - drag.translation.width
        }.onEnded { _ in
          if liveWidth != nil { storedWidth = panelWidth }
          (liveWidth, dragStart) = (nil, nil)
        })
      .accessibilityHidden(true)
  }
}

/// `RightPanelTab`: the state glyph turns into a close button under the pointer.
private struct PullRequestTabChip: View {
  let ref: PullRequestRef
  let active: Bool
  @State private var hovering = false
  private var presenter: PullRequestsPresenter { .shared }

  var body: some View {
    let mark = presenter.marks[ref].map { PullRequestLook.state($0) }
    HStack(spacing: Zoom.px(2)) {
      Button { presenter.close([ref]) } label: {
        Icon(hovering ? .x : mark?.icon ?? .gitPullRequestArrow, size: 12)
          .foregroundStyle(hovering ? Theme.foreground : mark?.color ?? Theme.mutedForeground)
          .frame(width: Zoom.px(16), height: Zoom.px(16))
      }
      .buttonStyle(.webBare)
      .accessibilityLabel("Close #\(ref.number)")
      Button { presenter.show(ref) } label: { Text(verbatim: "#\(ref.number)").textStyle(.xs).lineLimit(1) }
        .buttonStyle(.webBare)
        .accessibilityAddTraits(active ? .isSelected : [])
        .webTooltip("#\(ref.number)", describes: false)
    }
    .foregroundStyle(active || hovering ? Theme.foreground : Theme.mutedForeground)
    .padding(.leading, Zoom.px(6)).padding(.trailing, Zoom.px(8))
    .frame(maxWidth: Zoom.px(144)).frame(height: Zoom.px(24)).fixedSize()
    .background(active ? Theme.accent : hovering ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.md))
    .contentShape(Rectangle())
    .onTapGesture { presenter.show(ref) }
    .onHover { hovering = $0 }
    .webContextMenu {
      let tabs = presenter.tabs
      let after = tabs.firstIndex(of: ref).map { Array(tabs[($0 + 1)...]) } ?? []
      WebMenuItem("Close") { presenter.close([ref]) }
      WebMenuItem("Close others", disabled: tabs.count < 2) { presenter.close(tabs.filter { $0 != ref }) }
      WebMenuItem("Close to the right", disabled: after.isEmpty) { presenter.close(after) }
      WebMenuItem("Close all") { presenter.close(tabs) }
    }
  }
}
