import SwiftUI
import T3Core
import T3Net

@MainActor enum IssueLinks {
  static func dispatch(_ command: [String: JSON], _ connection: RpcConnection) async throws {
    var command = command
    command["commandId"] = .string(UUID().uuidString.lowercased())
    _ = try await connection.call("orchestration.dispatchCommand", payload: .object(command))
  }

  /// A new thread's draft about an issue; the thread links to it once sent.
  static func startThread(_ issue: JSON, ref: IssueRef, environment: AppModel, projectId: String) {
    let url = issue["url"]?.string ?? ""
    let title = issue["title"]?.string ?? ref.key
    environment.startDraft(projectId: projectId)
    IssueDraftLink.pending = .init(ref: ref, url: url, displayKey: issue["displayKey"]?.string ?? ref.key, title: title)
    let prompt = "Work on \(IssuePresentation.displayKey(issue)): \(title)\n\(url)\n"
    // The next composer on screen is the draft's, once this update has replaced the thread's.
    DispatchQueue.main.async { ComposerInbox.deliver(text: prompt) }
  }

  /// What an issue's row and tab offer besides opening it.
  @WebMenuBuilder static func menu(_ issue: JSON?, ref: IssueRef?, environment: AppModel?) -> [WebMenuEntry] {
    if let issue, let ref, let environment, let connection = environment.viewConnection {
      let projects = (environment.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil }
      if SessionScopes.shared.allows("orchestration:operate", on: connection) {
        WebMenuSub("Start thread", icon: .squarePen) {
          for project in projects.sorted(by: { left, _ in left.id == ref.projectId }) {
            WebMenuItem(project["title"]?.string ?? "Untitled") {
              startThread(issue, ref: ref, environment: environment, projectId: project.id ?? "")
            }
          }
        }
      }
    }
    if let url = IssueDetailView.url(issue) {
      WebMenuItem("Open on \(IssueText.trackerName(ref?.tracker ?? ""))", icon: .externalLink) { NSWorkspace.shared.open(url) }
      WebMenuItem("Copy link", icon: .copy) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
      }
    }
  }
}

/// The issue the draft on screen was started from. The thread it becomes links to it, unless the
/// prompt no longer names it.
@MainActor enum IssueDraftLink {
  struct Pending {
    let ref: IssueRef
    let url: String
    let displayKey: String
    let title: String
  }

  static var pending: Pending?

  static func attach(to threadId: String, prompt: String, connection: RpcConnection) async {
    guard let pending else { return }
    self.pending = nil
    guard !pending.url.isEmpty, prompt.contains(pending.url) else { return }
    // The thread has started either way; a missing link can be added from its details.
    try? await IssueLinks.dispatch(
      pending.ref.link(threadId: threadId, url: pending.url, displayKey: pending.displayKey, title: pending.title), connection)
  }
}

/// Rows under a search field, as the command palette draws them, in a dialog.
private struct IssuePickerDialog<Rows: View>: View {
  let placeholder: String
  @Binding var query: String
  let busy: Bool
  @ViewBuilder let rows: Rows
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        ZStack { if busy { WebSpinner(size: 16) } else { Icon(.search, size: 16) } }.foregroundStyle(Theme.mutedForeground)
        TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(Theme.placeholder))
          .textFieldStyle(.plain).textStyle(.sm).foregroundStyle(Theme.foreground).tint(Theme.foreground)
          .focused($focused).focusEffectDisabled()
      }
      .padding(.horizontal, Zoom.px(14)).frame(height: Zoom.px(44))
      .divider(.bottom)
      ScrollView { LazyVStack(alignment: .leading, spacing: 0) { rows }.padding(Zoom.px(8)) }
        .frame(height: Zoom.px(320))
    }
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dialog, radius: Theme.Radius.xl2)
    .onAppear { focused = true }
  }

  static func empty(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center)
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(24)).frame(maxWidth: .infinity)
  }
}

private struct IssuePickerRow<Mark: View>: View {
  let title: String
  let detail: String
  let linked: Bool
  let action: () -> Void
  @ViewBuilder let mark: Mark
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        mark
        VStack(alignment: .leading, spacing: 0) {
          Text(title).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
          if !detail.isEmpty { Text(detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if linked {
          Icon(.check, size: 14)
          Text("Linked").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .background(hovering && enabled ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
      .opacity(enabled ? 1 : 0.64)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
  }
}

/// IssueThreadLinks.tsx: the threads an issue is linked to, and the control that links it to one more.
struct IssueThreadLinks: View {
  let model: IssueModel
  let thread: ThreadModel?
  let done: (() -> Void)?
  @State private var picking = false
  @State private var query = ""
  @State private var pending = false

  var body: some View {
    let threads = model.linkedThreads
    let label = "Linked from \(threads.count) \(threads.count == 1 ? "thread" : "threads")"
    if !threads.isEmpty {
      WebMenu(align: .end) {
        for thread in threads {
          WebMenuItem(thread["title"]?.string ?? "Untitled thread", icon: .messageSquare) {
            model.environment.open(threadId: thread.id)
            done?()
          }
        }
      } label: {
        WebButtonLabel(title: "\(threads.count)", icon: .messageSquare, variant: .ghost, size: .xs, iconSize: 14)
      }
      .buttonStyle(.web(.ghost, size: .xs)).fixedSize()
      .webTooltip(label, describes: false).accessibilityLabel(label)
    }
    if model.canLink {
      let here = thread.map { $0.issueLinks.contains(where: model.ref.matches) }
      WebButton(
        icon: here == true ? .link2Off : .link2, label: here == true ? "Unlink from thread" : "Link to thread", size: .iconXs, iconSize: 14
      ) {
        if let thread, let here { change(thread.threadId, linked: !here) } else { (query, picking) = ("", true) }
      }
      .disabled(pending)
      .webTooltip(here.map { $0 ? "Unlink from this thread" : "Link to this thread" } ?? "Link to thread", describes: false)
      .webDialog(isPresented: $picking, width: 448) { picker }
    }
  }

  private var picker: some View {
    let needle = query.trimmingCharacters(in: .whitespaces)
    let shown = model.environment.threadTitles.filter {
      needle.isEmpty || "\($0.title) \($0.project)".localizedStandardContains(needle)
    }
    let linked = Set(model.linkedThreads.compactMap(\.id))
    return IssuePickerDialog(placeholder: "Search threads or projects...", query: $query, busy: false) {
      if shown.isEmpty { IssuePickerDialog<EmptyView>.empty("No active threads found.") }
      ForEach(shown, id: \.id) { row in
        let held = linked.contains(row.id)
        IssuePickerRow(title: row.title, detail: row.project, linked: held) { change(row.id, linked: true) } mark: {
          Icon(.messageSquare, size: 16)
        }
        .disabled(pending || held)
      }
    }
  }

  private func change(_ id: String, linked: Bool) {
    pending = true
    Task {
      await model.setLinked(linked, threadId: id)
      (pending, picking) = (false, false)
    }
  }
}

/// Finds an issue to link to a thread: the thread's own project's issues, by title, key or URL.
struct IssueLinkPicker: View {
  let thread: ThreadModel
  let environment: AppModel
  @State private var query = ""
  @State private var entries: [JSON] = []
  @State private var loading = true
  @State private var error: String?

  var body: some View {
    IssuePickerDialog(placeholder: "Search issues or paste a link", query: $query, busy: loading) {
      if let error = error ?? thread.error { IssuePickerDialog<EmptyView>.empty(error) }
      if entries.isEmpty, error == nil {
        IssuePickerDialog<EmptyView>.empty(loading ? "Searching…" : query.isEmpty ? "No open issues in this project." : "Nothing matches that.")
      }
      ForEach(entries, id: \.["url"]?.string) { entry in
        if let ref = IssueRef(entry) { row(entry, ref) }
      }
    }
    .task(id: query) {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
      if !Task.isCancelled { await search() }
    }
  }

  private func row(_ entry: JSON, _ ref: IssueRef) -> some View {
    let linked = thread.issueLinks.contains(where: ref.matches)
    return IssuePickerRow(title: entry["title"]?.string ?? "", detail: IssuePresentation.displayKey(entry), linked: linked) {
      Task {
        await thread.dispatch(
          linked
            ? ref.unlink(threadId: thread.threadId)
            : ref.link(
              threadId: thread.threadId, url: entry["url"]?.string ?? "", displayKey: entry["displayKey"]?.string ?? ref.key,
              title: entry["title"]?.string ?? ref.key))
      }
    } mark: {
      IssueStateGlyph(state: entry["state"] ?? .null)
    }
    .accessibilityHint(linked ? "Unlinks this issue" : "Links this issue")
  }

  private func search() async {
    loading = true
    defer { loading = false }
    var filters = IssueListFilters()
    let pasted = query.contains("https://")
    // An address names its issue itself; the list only tells which scopes this project reads.
    if !pasted { filters.query = query }
    do {
      let payload = filters.list(environment: "").setting("projectId", thread.projectId.map(JSON.string))
      let page = IssueListPage(try await thread.connection.call("issues.list", payload: payload))
      if pasted {
        guard let ref = IssueRef(address: query, scopes: page.scopes) else {
          (entries, error) = ([], "That is not an issue in this thread's project.")
          return
        }
        let detail = try await thread.connection.call("issues.detail", payload: ref.detail())
        (entries, error) = ([detail], nil)
        return
      }
      guard !Task.isCancelled else { return }
      let groups = IssueGroup.groups([("", page)], query: IssueListFilters.searchText(filters.query), sort: "updated")
      entries = groups.flatMap(\.rows).map(\.entry)
      error =
        groups.isEmpty
        ? "No tracker is connected for this project."
        : groups.first { $0.tracker["configured"]?.bool != true }?.tracker["detail"]?.string ?? page.errors.first?["message"]?.string
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
  }
}

/// The palette's and the menus' "Link Issue": the picker over the thread. The
/// notification's object, if any, is the `ThreadRow` to link; else the open thread.
struct IssueLinkSheet: ViewModifier {
  let state: AppState
  @State private var target: Target?

  private struct Target: Identifiable {
    let thread: ThreadModel
    let environment: AppModel
    var id: String { thread.threadId }
  }

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .linkIssue)) { note in
        if let row = note.object as? ThreadRow, state.selectionTag != row.id { state.open(row) }
        if let environment = state.current, let thread = environment.thread { target = Target(thread: thread, environment: environment) }
      }
      .webDialog(item: $target, width: 448) { IssueLinkPicker(thread: $0.thread, environment: $0.environment) }
  }
}
