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

/// An issue beside the thread it is linked to.
struct IssueSheet: View {
  let thread: ThreadModel
  let close: () -> Void
  @State private var model: IssueModel

  init(environment: AppModel, ref: IssueRef, thread: ThreadModel, close: @escaping () -> Void) {
    (self.thread, self.close) = (thread, close)
    _model = State(initialValue: IssueModel(environment: environment, ref: ref))
  }

  var body: some View {
    IssueDetailView(model: model, entry: nil, state: nil, thread: thread, done: close)
      .padding(.top, Zoom.px(44))
      .overlay(alignment: .topTrailing) { WebButton(icon: .x, label: "Close", action: close).padding(Zoom.px(8)) }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Theme.background.divider(.leading))
  }
}

/// A result in `IssuePickerDialog`.
private struct IssuePickerItem: Identifiable {
  let id: String
  let title: String
  let detail: String
  let linked: Bool
  var disabled = false
  var hint = ""
  let mark: AnyView
  let action: () -> Void
}

/// ThreadLinkPicker.tsx: rows under a search field in a dialog, moved through with the arrow keys.
private struct IssuePickerDialog: View {
  let placeholder: String
  @Binding var query: String
  let busy: Bool
  let items: [IssuePickerItem]
  /// Shown over the results: an error, or that there are none.
  let note: String?
  @State private var highlighted: String?
  @FocusState private var focused: Bool

  private var current: String? { items.contains { $0.id == highlighted } ? highlighted : items.first?.id }

  var body: some View {
    let current = current
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(6.5)) {
        ZStack { if busy { WebSpinner(size: 16) } else { Icon(.search, size: 16) } }
          .foregroundStyle(Theme.mutedForeground).opacity(0.8)
        TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(Theme.placeholder))
          .textFieldStyle(.plain).textStyle(.sm).foregroundStyle(Theme.foreground).tint(Theme.foreground)
          .focused($focused).focusEffectDisabled()
          .onKeyPress(.downArrow) { move(1) }
          .onKeyPress(.upArrow) { move(-1) }
          .onSubmit { if let item = items.first(where: { $0.id == current }), !item.disabled { item.action() } }
      }
      .padding(.horizontal, Zoom.px(18)).frame(height: Zoom.px(48))
      ScrollViewReader { reader in
        WebScrollArea {
          LazyVStack(alignment: .leading, spacing: 0) {
            if let note {
              Text(note).textStyle(.sm).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center)
                .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(24)).frame(maxWidth: .infinity)
            }
            ForEach(items) { item in
              IssuePickerRow(item: item, highlighted: item.id == current).onHover { if $0 { highlighted = item.id } }
            }
          }
          .padding(Zoom.px(8))
        }
        .onChange(of: highlighted) { if let highlighted { reader.scrollTo(highlighted) } }
      }
      .frame(height: Zoom.px(320))
    }
    .padding(1)
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dialog, radius: Theme.Radius.xl2)
    .onAppear { focused = true }
  }

  private func move(_ step: Int) -> KeyPress.Result {
    guard let index = items.firstIndex(where: { $0.id == current }) else { return .ignored }
    highlighted = items[(index + step + items.count) % items.count].id
    return .handled
  }
}

private struct IssuePickerRow: View {
  let item: IssuePickerItem
  let highlighted: Bool

  var body: some View {
    Button(action: item.action) {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        item.mark.foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(16), height: Zoom.px(20))
        VStack(alignment: .leading, spacing: 0) {
          Text(item.title).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
          if !item.detail.isEmpty { Text(item.detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if item.linked {
          HStack(spacing: Zoom.px(4)) {
            Icon(.check, size: 14)
            Text("Linked").textStyle(.xs)
          }
          .foregroundStyle(Theme.mutedForeground).frame(height: Zoom.px(20))
        }
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .background(highlighted ? Theme.foreground.opacity(0.09) : .clear, in: rounded(Theme.Radius.md))
      .opacity(item.disabled ? 0.64 : 1)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).disabled(item.disabled)
    .accessibilityHint(item.hint)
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
    let items = shown.map { row in
      let held = linked.contains(row.id)
      return IssuePickerItem(
        id: row.id, title: row.title, detail: row.project, linked: held, disabled: pending || held,
        mark: AnyView(Icon(.messageSquare, size: 16))
      ) { change(row.id, linked: true) }
    }
    return IssuePickerDialog(
      placeholder: "Search threads or projects...", query: $query, busy: false, items: items,
      note: items.isEmpty ? "No active threads found." : nil)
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
    IssuePickerDialog(
      placeholder: "Search issues or paste a link", query: $query, busy: loading,
      items: entries.compactMap { entry in IssueRef(entry).map { item(entry, $0) } },
      note: error ?? thread.error
        ?? (!entries.isEmpty ? nil : loading ? "Searching…" : query.isEmpty ? "No open issues in this project." : "Nothing matches that.")
    )
    .task(id: query) {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
      if !Task.isCancelled { await search() }
    }
  }

  private func item(_ entry: JSON, _ ref: IssueRef) -> IssuePickerItem {
    let linked = thread.issueLinks.contains(where: ref.matches)
    return IssuePickerItem(
      id: entry["url"]?.string ?? ref.key, title: entry["title"]?.string ?? "", detail: IssuePresentation.displayKey(entry), linked: linked,
      hint: linked ? "Unlinks this issue" : "Links this issue", mark: AnyView(IssueStateGlyph(state: entry["state"] ?? .null))
    ) {
      Task {
        await thread.dispatch(
          linked
            ? ref.unlink(threadId: thread.threadId)
            : ref.link(
              threadId: thread.threadId, url: entry["url"]?.string ?? "", displayKey: entry["displayKey"]?.string ?? ref.key,
              title: entry["title"]?.string ?? ref.key))
      }
    }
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
