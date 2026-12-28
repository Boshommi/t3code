import AppKit
import SwiftUI
import T3Core

extension Debug {
  /// `T3_OPEN_SETTINGS_SHEET=mcp-server|pairing-link|link-environment|add-provider|sidebar-rows|…` opens that
  /// dialog once its page (`T3_OPEN_SETTINGS`) appears.
  static func settingsSheet(_ name: String) -> Bool { environment["T3_OPEN_SETTINGS_SHEET"] == name }
}

/// Settings and Usage over the window (`AppRouteModal`, `_chat.settings.tsx`).
struct SettingsDialog: ViewModifier {
  let state: AppState
  /// The window's commands. Those that lead somewhere else close Settings first.
  let handlers: [String: () -> Bool]
  private let settings = SettingsModel.shared
  /// The server and thread open when Settings opened; pairing a server there selects the new one.
  @State private var before: (key: String?, tag: String?)?

  init(state: AppState, handlers: [String: () -> Bool]) { (self.state, self.handlers) = (state, handlers) }

  func body(content: Content) -> some View {
    let isOpen = settings.page != nil
    content
      .webAppModal(isPresented: Binding(get: { isOpen }, set: { if !$0 { settings.close() } })) {
        SettingsModalContent(state: state).shortcutHandlers(through, modal: true)
      }
      .onReceive(NotificationCenter.default.publisher(for: .showSettings)) { settings.open($0.object as? SettingsPage) }
      // What was just asked for replaces the thread behind.
      .onReceive(NotificationCenter.default.publisher(for: .showIssues)) { _ in leave() }
      .onReceive(NotificationCenter.default.publisher(for: .showPullRequests)) { _ in leave() }
      .onReceive(NotificationCenter.default.publisher(for: .showWorkflows)) { _ in leave() }
      .onReceive(NotificationCenter.default.publisher(for: .closeSettings)) { _ in settings.close() }
      .onChange(of: isOpen) { _, open in
        if open { before = (state.selectedKey, state.selectionTag) } else { restore() }
      }
  }

  private func leave() {
    before = nil
    settings.close()
  }

  private func restore() {
    guard let before else { return }
    self.before = nil
    // A thread opened while Settings was up (palette, notification) stays.
    guard state.current?.selectedThreadId == nil, state.current?.draftProjectId == nil else { return }
    if let key = before.key, state.environment(key) != nil { state.selectedKey = key }
    if let tag = before.tag, state.selectionTag != tag { state.select(tag: tag) }
  }

  private var through: [String: () -> Bool] {
    var through: [String: () -> Bool] = [:]
    for (command, run) in handlers {
      switch command {
      case "commandPalette.toggle", "usage.open", "theme.select", "themeEditor.toggle", "appearance.cycle", "sidebar.toggle": through[command] = run
      case "navigation.back":
        through[command] = {
          settings.close()
          return true
        }
      case "chat.new", "chat.newLocal", "chat.newWithoutProject", "thread.next", "thread.previous", "navigation.forward",
        _ where command.hasPrefix("thread.jump.") || command.hasPrefix("thread.recent."):
        through[command] = {
          guard run() else { return false }
          if !CommandPalettePresenter.shared.isOpen { settings.close() }
          return true
        }
      default: break
      }
    }
    return through
  }
}

private struct SettingsModalContent: View {
  let state: AppState
  private let settings = SettingsModel.shared
  /// The page on screen while the dialog fades out.
  @State private var last = SettingsPage.general

  init(state: AppState) { self.state = state }

  var body: some View {
    let page = settings.page ?? last
    Group {
      if page == .usage {
        UsageView(state: state)
      } else {
        SettingsFrame(state: state, page: page)
      }
    }
    .font(Theme.Text.sm)
    .foregroundStyle(Theme.foreground)
    .onChange(of: settings.page, initial: true) { if let page = settings.page { last = page } }
  }
}

/// The 48 pixel bar with the title and the close button.
private struct SettingsHeader<Title: View, Actions: View>: View {
  let title: Title
  let actions: Actions

  init(@ViewBuilder title: () -> Title, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
    (self.title, self.actions) = (title(), actions())
  }

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      title.font(Theme.Text.sm.weight(.medium)).lineLimit(1)
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(4)) {
        actions
        WebAppModalClose()
      }
    }
    .padding(.leading, Zoom.px(20)).padding(.trailing, Zoom.px(8))
    .frame(height: Zoom.px(48))
    .divider(.bottom)
  }
}

private struct SettingsFrame: View {
  let state: AppState
  let page: SettingsPage
  private let settings = SettingsModel.shared
  @State private var searching = false

  init(state: AppState, page: SettingsPage) { (self.state, self.page) = (state, page) }

  var body: some View {
    GeometryReader { box in
      // The web's breakpoint is the window's width, not the dialog's.
      let compact = box.size.width + Zoom.px(48) < Zoom.px(768)
      ZStack(alignment: .leading) {
        content.padding(.leading, Zoom.px(compact ? 56 : 240))
        SettingsNav(state: state, page: page, compact: compact, searching: $searching)
          .frame(width: compact && searching ? box.size.width : Zoom.px(compact ? 56 : 240))
      }
    }
  }

  private var content: some View {
    VStack(spacing: 0) {
      SettingsHeader {
        Text("Settings").foregroundStyle(Theme.mutedForeground)
        Text("/").font(Theme.Text.sm).foregroundStyle(Theme.iconMuted).accessibilityHidden(true)
        Text(page.title)
      } actions: {
        if page == .general { RestoreDeviceDefaultsButton() }
      }
      if let scope = SettingsScope(state, page: page, settings: settings) {
        ScrollViewReader { scroller in
          SettingsPageView(scope: scope)
            // A page for another scope starts over, so no draft crosses to it.
            .id("\(page.rawValue) \(page.deviceOnly ? "" : "\(settings.machine ?? "") \(settings.project ?? "")")")
            .task(id: settings.target) { await reveal(scroller) }
        }
        .environment(\.settingsScope, scope)
        .environment(scope.model)
        .environment(\.rpcConnection, scope.model.viewConnection)
        .task(id: scope.models.map(\.key)) { for model in scope.models { await SessionAccess.shared.load(model) } }
      } else {
        Spacer(minLength: 0)
      }
    }
  }

  /// Scrolls to the row a search result named; it marks itself while it is the target.
  private func reveal(_ scroller: ScrollViewProxy) async {
    guard let target = settings.target else { return }
    // Two turns: the page, then a folded section around the row.
    try? await Task.sleep(for: .milliseconds(60))
    let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Debug.unseen
    withAnimation(still ? nil : .easeInOut(duration: 0.3)) { scroller.scrollTo(SettingsTargetID(title: target), anchor: .center) }
    try? await Task.sleep(for: .milliseconds(1300))
    if !Task.isCancelled, settings.target == target { settings.target = nil }
  }
}

// MARK: - Navigation (SettingsSidebarNav.tsx)

private struct SettingsNav: View {
  let state: AppState
  let page: SettingsPage
  /// An icon rail; searching spreads it over the page.
  let compact: Bool
  @Binding var searching: Bool
  @State private var query = ""
  @State private var highlighted = 0
  @State private var keys = SettingsNavKeys()
  @FocusState private var focused: Bool
  @Environment(\.webOverlayModel) private var overlay
  private let settings = SettingsModel.shared

  init(state: AppState, page: SettingsPage, compact: Bool, searching: Binding<Bool>) {
    (self.state, self.page, self.compact) = (state, page, compact)
    _searching = searching
  }

  private var hasSecrets: Bool { state.environments.contains { $0.config["featureFlags"]?["secretProviders"]?.bool == true } }
  private var groups: [(heading: String?, pages: [SettingsPage])] {
    SettingsPage.groups.map { group in (group.heading, group.pages.filter { $0 != .secrets || hasSecrets }) }
  }
  private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
  private var rail: Bool { compact && !searching }

  private var results: [SettingsCatalog.SearchItem] {
    let pages = Dictionary(uniqueKeysWithValues: (groups.flatMap(\.pages) + [.diagnostics]).map { ($0.rawValue, $0.title) })
    return SettingsCatalog.search(query, pages: pages, hidden: SettingsSearchLimits.missing)
  }

  var body: some View {
    VStack(spacing: 0) {
      list(isSearching ? results : [])
      if !compact { SettingsConnectRow() }
    }
    .padding(.trailing, Theme.borderWidth)
    .background(Theme.sidebar.divider(.trailing))
    .onAppear {
      keys.install { handle($0) }
      overlay?.onEscape = escape
    }
    .onDisappear {
      keys.remove()
      overlay?.onEscape = nil
    }
    .onChange(of: focused) { if focused { searching = true } else if !isSearching { searching = false } }
  }

  private func list(_ results: [SettingsCatalog.SearchItem]) -> some View {
    ScrollViewReader { scroller in
      WebScrollArea {
        VStack(alignment: .leading, spacing: 0) {
          if !rail { field.padding(.bottom, Zoom.px(8)) }
          if !isSearching {
            sections
          } else if results.isEmpty {
            Text("No settings found").textStyle(.xs).foregroundStyle(Theme.sidebarMutedForeground)
              .frame(maxWidth: .infinity).padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(24))
          } else {
            LazyVStack(spacing: Zoom.px(4)) {
              ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                SettingsResultRow(item: item, active: index == highlighted) { open(item) } hover: { highlighted = index }
                  .id(item.id)
              }
            }
          }
        }
        .padding(Zoom.px(8))
      }
      .onChange(of: highlighted) { if keys.moved, let item = results[safe: highlighted] { scroller.scrollTo(item.id) } }
    }
  }

  private var field: some View {
    SettingsNavHover { hovering in
      HStack(spacing: Zoom.px(8)) {
        Icon(.search).foregroundStyle(Theme.sidebarMutedForeground.opacity(0.8))
        TextField("", text: $query, prompt: Text("Search").foregroundStyle(hovering ? Theme.sidebarForeground : Theme.sidebarMutedForeground))
          .textFieldStyle(.plain).font(Theme.Text.sm.weight(.medium)).foregroundStyle(Theme.sidebarForeground)
          .focused($focused).accessibilityLabel("Search settings")
          .onChange(of: query) { highlighted = 0 }
        if isSearching {
          WebButton(icon: .x, label: "Clear settings search", variant: .ghostMuted, size: .iconMicro) {
            clear()
            focused = true
          }
        } else {
          WebKbd("/")
        }
      }
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
      .background(hovering ? Theme.sidebarRowHover : .clear, in: rounded(Theme.Radius.md))
    }
  }

  private var sections: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      if rail { SettingsNavRow(title: "Search settings", icon: .search, active: false, rail: true) { openSearch() } }
      ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          if let heading = group.heading, !rail {
            Text(heading).textStyle(.xs, .medium).foregroundStyle(Theme.sidebarMutedForeground.opacity(0.8))
              .padding(.horizontal, Zoom.px(8)).accessibilityAddTraits(.isHeader)
          }
          ForEach(group.pages) { item in
            SettingsNavRow(title: item.title, icon: item.icon, active: page.section == item, rail: rail) {
              keys.inList = true
              searching = false
              settings.open(item)
            }
          }
        }
        .padding(.top, rail && index > 0 ? Zoom.px(16) : 0)
        .overlay(alignment: .top) { if rail, index > 0 { Theme.sidebarBorder.frame(height: Theme.borderWidth) } }
      }
    }
  }

  private func openSearch() {
    searching = true
    DispatchQueue.main.async { focused = true }
  }

  private func clear() { (query, highlighted) = ("", 0) }

  private func open(_ item: SettingsCatalog.SearchItem) {
    guard let page = SettingsPage(rawValue: item.page) else { return }
    searching = false
    focused = false
    settings.open(page, target: item.target)
  }

  private func escape() -> Bool {
    if isSearching {
      clear()
      focused = true
      return true
    }
    guard compact, searching else { return false }
    (searching, focused) = (false, false)
    return true
  }

  /// "/" and ⌘F search; the arrows and Return walk the results, or the pages after a click on one.
  private func handle(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    let typing = event.window?.firstResponder is NSText
    if (event.charactersIgnoringModifiers == "f" && modifiers == .command) || (event.characters == "/" && modifiers.subtracting(.shift).isEmpty && !typing) {
      openSearch()
      return true
    }
    guard modifiers.isEmpty else { return false }
    let step = event.keyCode == 125 ? 1 : event.keyCode == 126 ? -1 : 0
    if focused, isSearching {
      let results = results
      guard !results.isEmpty, step != 0 || event.keyCode == 36 || event.keyCode == 76 else { return false }
      if step != 0 {
        keys.moved = true
        highlighted = (highlighted + step + results.count) % results.count
        DispatchQueue.main.async { keys.moved = false }
      } else if let item = results[safe: highlighted] {
        open(item)
      }
      return true
    }
    let pages = groups.flatMap(\.pages)
    if keys.inList, !typing, step != 0, let index = pages.firstIndex(of: page.section), let next = pages[safe: index + step] {
      settings.open(next)
      return true
    }
    return false
  }
}

@MainActor private final class SettingsNavKeys {
  private var monitor: Any?
  /// The highlight moved by key, so the list follows it.
  var moved = false
  /// A page was last picked with the pointer, and nothing else since.
  var inList = false

  func install(_ handle: @escaping (NSEvent) -> Bool) {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
      guard WebOverlay.open.count == 1, WebPopup.open.isEmpty, !Shortcuts.shared.recording, !CommandPalettePresenter.shared.isOpen,
        event.window?.root === event.window
      else { return event }
      return handle(event) ? nil : event
    }
  }

  func remove() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

/// Rows with a look for the pointer over them.
private struct SettingsNavHover<Content: View>: View {
  @ViewBuilder let content: (Bool) -> Content
  @State private var hovering = false

  var body: some View { content(hovering).contentShape(Rectangle()).onHover { hovering = $0 } }
}

/// `SidebarMenuButton`.
private struct SettingsNavRow: View {
  let title: String
  let icon: Lucide
  let active: Bool
  let rail: Bool
  let action: () -> Void

  var body: some View {
    SettingsNavHover { hovering in
      Button(action: action) {
        HStack(spacing: Zoom.px(8)) {
          Icon(icon).foregroundStyle(active || hovering ? Theme.sidebarForeground : Theme.sidebarIcon)
          if !rail { Text(title).textStyle(.sm, .medium).lineLimit(1) }
        }
        .foregroundStyle(active || hovering ? Theme.sidebarForeground : Theme.sidebarMutedForeground.opacity(0.8))
        .padding(.horizontal, Zoom.px(10))
        .frame(maxWidth: .infinity, minHeight: Zoom.px(32), maxHeight: Zoom.px(32), alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(SettingsNavButtonStyle(active: active, hovering: hovering))
      .accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }
  }
}

private struct SettingsNavButtonStyle: ButtonStyle {
  let active: Bool
  let hovering: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.webPointer().background(
      active ? Theme.sidebarRowSelected : configuration.isPressed ? Theme.sidebarRowActive : hovering ? Theme.sidebarRowHover : .clear,
      in: rounded(Theme.Radius.control))
  }
}

private struct SettingsResultRow: View {
  let item: SettingsCatalog.SearchItem
  let active: Bool
  let action: () -> Void
  let hover: () -> Void

  var body: some View {
    let page = SettingsPage(rawValue: item.page) ?? .general
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        Icon(page.icon).foregroundStyle(active ? Theme.sidebarForeground : Theme.sidebarIcon)
        VStack(alignment: .leading, spacing: 0) {
          Text(item.title).textStyle(.sm, .medium).foregroundStyle(Theme.sidebarForeground).lineLimit(1)
          Text(page.title).textStyle(.xs2).foregroundStyle(Theme.sidebarMutedForeground.opacity(0.75)).lineLimit(1)
        }
      }
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8))
      .frame(maxWidth: .infinity, minHeight: Zoom.px(40), alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(SettingsNavButtonStyle(active: active, hovering: false))
    // Rows that move under a resting pointer take nothing.
    .onContinuousHover { if case .active = $0, !active, PointerMoves.shared.moved() { hover() } }
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// `T3ConnectSidebarSignIn` under the pages.
private struct SettingsConnectRow: View {
  var body: some View {
    if T3Connect.shared.phase == .signedOut {
      SettingsNavRow(title: "Sign in to T3 Connect", icon: .logIn, active: false, rail: false) {
        NotificationCenter.default.post(name: .showT3Connect, object: nil)
      }
        .padding(Zoom.px(8))
    }
  }
}

// MARK: - Pages

/// One page: what it applies to, then its sections.
private struct SettingsPageView: View {
  let scope: SettingsScope

  private var page: SettingsPage { scope.page }

  var body: some View {
    WebPage(width: page == .diagnostics ? .expanded : .readable, spacing: page == .diagnostics ? 40 : page == .projects && scope.project != nil ? 24 : 32) {
      if page == .labs { LabsNotice() }
      if !page.deviceOnly { SettingsScopeSentence(scope: scope) }
      sections
    }
  }

  @ViewBuilder private var sections: some View {
    let (state, model) = (scope.state, scope.model)
    switch page {
    case .general: GeneralSettingsView(state: state)
    case .appearance: AppearanceSettingsView(state: state)
    case .chat: ChatSettingsView()
    case .diffs: DiffsSettingsView()
    case .snapShot: SnapShotSettingsView()
    case .labs: LabsSettingsView(scope: scope)
    case .licenses: LicensesView(server: model.server.httpBase)
    case .keybindings: KeybindingsSettingsView(scope: scope)
    case .providers: ProvidersSettingsView(model: model, projectIds: scope.projectIds)
    case .tools: ToolsSettingsView(model: model, projectIds: scope.projectIds)
    case .threads: ThreadsSettingsView(scope: scope)
    case .browser: BrowserSettingsView(scope: scope)
    case .devices: DevicesSettingsView(scope: scope)
    case .scheduledTasks: ScheduledTasksView(scope: scope)
    case .projects: ProjectsSettingsView(scope: scope)
    case .sourceControl: SourceControlSettingsView(scope: scope)
    case .worktrees: WorktreesSettingsView(scope: scope)
    case .maintenance: MaintenanceSettingsView(scope: scope)
    case .connections: EnvironmentsSettingsView(state: state)
    case .access: AccessSettingsView(state: state)
    case .secrets: SecretsSettingsView(scope: scope)
    case .about: AboutSettingsView(state: state)
    case .diagnostics: DiagnosticsSettingsView(scope: scope).id(model.key)
    case .archived: ArchivedSettingsView(scope: scope)
    case .usage: EmptyView()
    }
  }
}

/// The web's settings this app doesn't have, by their search id.
enum SettingsSearchLimits {
  static let missing: Set<String> = [
    "host-request-notifications", "navigation-entries", "usage-limits-show-used", "language", "update-track", "welcome-page",
    "html-preview-width", "effort-display", "math-rendering", "word-wrap", "font-smoothing", "environment-identification", "composer-context",
    "shared-panel-width", "proactive-panels", "diff-layout", "default-diff-file-state",
    "composer-rich-text", "send-shortcut", "resize-image-attachments", "skills-in-slash-menu", "file-link-open-target", "tool-call-visibility",
    "screen-reader-announcements", "screen-reader-window-title",
    "boring-sidebar", "boring-sidebar-multiline", "thread-group-tint", "broadcast-mode", "thread-popout-windows", "fold-background-updates",
    "snap-shot-flash", "snap-shot-animations",
    "browser-recording-key-presses", "browser-recording-mouse-presses", "browser-auto-show-floating-preview",
    "load-balancing", "pull-request-routing", "publish-agent-activity",
  ]
}
