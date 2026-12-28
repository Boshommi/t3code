import AppKit
import SwiftUI
import T3Core

/// ChatHeader.tsx's breadcrumb: the project, a parent thread, then the title with its menu.
struct ThreadHeader: View {
  let thread: ThreadModel
  let projectTitle: String
  let openParent: (String) -> Void
  @State private var renaming = false
  @State private var draft = ""
  @State private var menuOpen = false
  @State private var hovering = false
  @FocusState private var editing: Bool

  private var app: AppModel? { thread.app }
  private var parent: String? { thread.extras.isSubagent ? thread.parentThreadId : nil }

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      if let app, let projectId = thread.projectId, !projectTitle.isEmpty {
        ProjectCrumb(app: app, projectId: projectId, title: projectTitle)
        CrumbSlash()
      }
      if let parent {
        let title = app?.threadShell(parent)?["title"]?.string ?? "Parent thread"
        // `max-w-32` keeps room for the subagent's own title.
        Button { openParent(parent) } label: { Text(title).lineLimit(1) }
          .buttonStyle(.webInline(.muted)).frame(maxWidth: Zoom.px(160)).fixedSize(horizontal: true, vertical: false)
          .webTooltip(title, side: .bottom).accessibilityLabel("Open parent thread: \(title)")
        CrumbSlash()
      }
      if renaming { field } else { title.padding(.leading, -0.5) }
      if let origin = app?.shell(thread.threadId)?["linkOrigin"]?["label"]?.string {
        WebBadge("From \(origin)", variant: .info, size: .sm)
          .webTooltip("Started by an agent on \(origin) through a linked environment.", side: .bottom)
      }
      Spacer(minLength: 0)
    }
    .textStyle(.sm, .medium)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { Color.clear.contentShape(Rectangle()).webContextMenu { menu } }
  }

  private var title: some View {
    let text = thread.deleted ? "Deleted thread" : thread.title
    return Button {
      // The second click of a double click renames instead.
      if NSApp.currentEvent?.clickCount ?? 1 > 1 {
        menuOpen = false
        beginRename()
      } else {
        menuOpen.toggle()
      }
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(text).lineLimit(1).foregroundStyle(Theme.foreground)
        Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).opacity(hovering || menuOpen ? 1 : 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .disabled(thread.deleted)
    .onHover { hovering = $0 }
    .webMenu(
      isOpen: $menuOpen, placement: WebPopupPlacement(side: .bottom, align: .start, offset: 4),
      options: WebMenuOptions(minWidth: 128, maxWidth: 384, style: .context)
    ) { menu }
    .webTooltip(text, side: .bottom, describes: false)
    .accessibilityLabel("Thread actions for \(text)")
  }

  private var field: some View {
    TextField("", text: $draft)
      .textFieldStyle(.plain).foregroundStyle(Theme.foreground)
      .focused($editing)
      .padding(.horizontal, Zoom.px(4))
      .background {
        rounded(Theme.Radius.sm).strokeBorder(Theme.ring.opacity(editing ? 1 : 0.5), lineWidth: Theme.borderWidth)
      }
      .onSubmit(commit)
      .onExitCommand { renaming = false }
      .onChange(of: editing) { if !editing { commit() } }
      .task {
        editing = true
        // The field editor exists only after focus lands.
        await Task.yield()
        NSApp.keyWindow?.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
      }
      .accessibilityLabel("Thread title")
  }

  private var menu: [WebMenuEntry] {
    guard let state = AppState.shown, let row = state.row(state.selectionTag), row.threadId == thread.threadId else { return [] }
    // Renaming happens in place here.
    let groups = ThreadActions(state: state, row: row).groups.map { group in
      group.map { item in
        guard item.id == "rename" else { return item }
        var item = item
        item.run = beginRename
        return item
      }
    }
    return WebMenuBuilder.buildExpression(groups)
  }

  private func beginRename() {
    draft = thread.title
    renaming = true
  }

  private func commit() {
    guard renaming else { return }
    renaming = false
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else {
      WebToasts.show(.warning, "Thread title cannot be empty")
      return
    }
    guard title != thread.title, let app else { return }
    Task { await app.perform(.rename(title), threadId: thread.threadId) }
  }
}

struct CrumbSlash: View {
  var body: some View {
    Text("/").textStyle(.sm).foregroundStyle(Theme.mutedForeground).offset(x: -0.5, y: 0.5).accessibilityHidden(true)
  }
}

/// The breadcrumb's project: a click starts another thread there.
struct ProjectCrumb: View {
  let app: AppModel
  let projectId: String
  let title: String

  var body: some View {
    let project = app.project(projectId)
    Button { app.startDraft(projectId: projectId) } label: {
      HStack(spacing: Zoom.px(6)) {
        ProjectFavicon(
          title: title, icon: project?["projectIcon"],
          source: app.viewConnection.map { .init(connection: $0, root: project?["workspaceRoot"]?.string ?? "", path: nil) }, size: 14)
          .offset(y: 0.5)
        Text(title).lineLimit(1)
      }
    }
    .buttonStyle(.webInline(.muted)).fixedSize()
    .webTooltip("New thread in \(title)", side: .bottom)
  }
}

/// PanelLayoutControls.tsx: one of the header's ghost toggles.
struct HeaderToggle: View {
  let icon: Lucide
  let label: String
  let on: Bool
  var command: String?
  /// Why it is off, for a disabled toggle.
  var unavailable: String?
  let action: () -> Void

  var body: some View {
    let hint = unavailable ?? [label, command.flatMap { Shortcuts.shared.label($0) }.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
    WebToggle(icon: icon, label: label, isOn: Binding(get: { on }, set: { _ in action() }), variant: .ghost, size: .sm)
      .disabled(unavailable != nil)
      .webTooltip(hint, side: .bottom, describes: false)
  }
}

struct DetailsToggle: View {
  let key: String
  /// The card has room beside the chat.
  let inline: Bool

  var body: some View {
    let panels = ThreadPanelVisibility.shared
    HeaderToggle(
      icon: .squareMenu, label: "Toggle thread details", on: inline ? panels.inline(key) : panels.popover(key), command: "threadPanel.toggle"
    ) { panels.toggle(key, inline: inline) }
  }
}

/// `selectThreadPanelOpen`: whether each thread's details card shows, beside the chat and as a popover.
@MainActor @Observable final class ThreadPanelVisibility {
  static let shared = ThreadPanelVisibility()
  private static let key = "threadDetailsHidden"
  private var hidden = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
  private var popovers: Set<String> = []

  /// The older app-wide switch still decides for threads nobody has toggled.
  private let shownByDefault = UserDefaults.standard.object(forKey: "threadDetailsShown") as? Bool ?? true

  func inline(_ thread: String) -> Bool { hidden.contains(thread) != shownByDefault }

  func setInline(_ thread: String, _ shown: Bool) {
    if shown == shownByDefault { hidden.remove(thread) } else { hidden.insert(thread) }
    UserDefaults.standard.set(Array(hidden), forKey: Self.key)
  }

  func popover(_ thread: String) -> Bool { popovers.contains(thread) }
  func setPopover(_ thread: String, _ shown: Bool) { if shown { popovers.insert(thread) } else { popovers.remove(thread) } }

  func toggle(_ thread: String, inline: Bool) {
    if inline { setInline(thread, !self.inline(thread)) } else { setPopover(thread, !popover(thread)) }
  }

  /// An open popover moves beside the chat once the card fits there.
  func popoverBinding(_ thread: String, inline: Bool) -> Binding<Bool> {
    Binding(get: { !inline && self.popover(thread) }, set: { if !inline { self.setPopover(thread, $0) } })
  }
}
