import SwiftUI
import T3Core
import T3Net

enum IssueLinks {
  static func dispatch(_ command: [String: JSON], _ connection: RpcConnection) async throws {
    var command = command
    command["commandId"] = .string(UUID().uuidString.lowercased())
    _ = try await connection.call("orchestration.dispatchCommand", payload: .object(command))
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

/// A thread's linked issues with their live state, and the way to link another
/// (apps/web/src/components/chat/ThreadDetailsIssueRows.tsx). Draws nothing on servers without
/// issues, so a details panel can place it unconditionally. RootView provides the `AppModel`.
struct ThreadIssueRows: View {
  let thread: ThreadModel
  @Environment(AppModel.self) private var environment: AppModel?
  @State private var summaries: [IssueRef: JSON] = [:]
  @State private var reading: IssueRef?
  @State private var linking = false

  private var canLink: Bool { SessionScopes.shared.allows("orchestration:operate", on: thread.connection) }

  var body: some View {
    if let environment, environment.servesIssues {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(thread.issueLinks.indices, id: \.self) { index in
          if let ref = IssueRef(thread.issueLinks[index]) { row(thread.issueLinks[index], ref) }
        }
        if canLink {
          DetailsRow(icon: "smallcircle.filled.circle", title: thread.issueLinks.isEmpty ? "Link an issue" : "Link another issue") {
            linking = true
          }
          .popover(isPresented: $linking, arrowEdge: .leading) { IssueLinkPicker(thread: thread, environment: environment) }
        }
      }
      .task(id: thread.issueLinks) { await loadSummaries() }
      .sheet(item: $reading) { ref in
        IssueDetailView(state: nil, environment: environment, ref: ref, done: { reading = nil })
          .frame(minWidth: Zoom.px(720), minHeight: Zoom.px(560))
      }
    }
  }

  private func row(_ link: JSON, _ ref: IssueRef) -> some View {
    let issue = summaries[ref]
    let detail = [IssuePresentation.displayKey(link), issue?["state"]?["name"]?.string].compactMap { $0 }.joined(separator: " · ")
    return Button {
      if NSEvent.modifierFlags.contains(.command), let url = link["url"]?.string.flatMap(URL.init(string:)) {
        NSWorkspace.shared.open(url)
      } else {
        reading = ref
      }
    } label: {
      HStack(alignment: .top, spacing: Zoom.px(10)) {
        IssueStateGlyph(state: issue?["state"] ?? ["category": "open", "name": "Issue"]).frame(width: Zoom.px(16))
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(issue?["title"]?.string ?? link["title"]?.string ?? ref.key).lineLimit(1)
          Text(detail).font(.scaled(12)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .font(.scaled(13, weight: .medium)).foregroundStyle(Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(link["url"]?.string ?? "")
    .contextMenu {
      Button("Open Issue") { reading = ref }
      if let text = link["url"]?.string, let url = URL(string: text) {
        Button("Open in the Tracker") { NSWorkspace.shared.open(url) }
        Button("Copy Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
        }
      }
      if canLink {
        Divider()
        Button("Unlink Issue") { Task { await thread.dispatch(ref.unlink(threadId: thread.threadId)) } }
      }
    }
  }

  private func loadSummaries() async {
    await SessionScopes.shared.load(thread.connection)
    let scopes = Dictionary(grouping: thread.issueLinks.compactMap(IssueRef.init), by: \.scopeRef)
    for (scope, refs) in scopes {
      guard let answer = try? await thread.connection.call("issues.summaries", payload: scope.summaries(keys: refs.map(\.key)))
      else { continue }
      for issue in answer.array ?? [] {
        if let ref = refs.first(where: { $0.key == issue["key"]?.string }) { summaries[ref] = issue }
      }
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
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      TextField("Search issues or paste a link", text: $query).textFieldStyle(.roundedBorder).focused($focused)
      if let error = error ?? thread.error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(entries, id: \.["url"]?.string) { entry in
            if let ref = IssueRef(entry) { row(entry, ref) }
          }
        }
      }
      .frame(height: Zoom.px(260))
      .overlay {
        if loading, entries.isEmpty {
          ProgressView().controlSize(.small)
        } else if entries.isEmpty, error == nil {
          Text(query.isEmpty ? "No open issues in this project." : "Nothing matches that.")
            .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(12))
    .frame(width: Zoom.px(360))
    .onAppear { focused = true }
    .task(id: query) {
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
      if !Task.isCancelled { await search() }
    }
  }

  private func row(_ entry: JSON, _ ref: IssueRef) -> some View {
    let linked = thread.issueLinks.contains(where: ref.matches)
    return Button {
      Task {
        await thread.dispatch(
          linked
            ? ref.unlink(threadId: thread.threadId)
            : ref.link(
              threadId: thread.threadId, url: entry["url"]?.string ?? "", displayKey: entry["displayKey"]?.string ?? ref.key,
              title: entry["title"]?.string ?? ref.key))
      }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        IssueStateGlyph(state: entry["state"] ?? .null)
        VStack(alignment: .leading, spacing: 0) {
          Text(entry["title"]?.string ?? "").lineLimit(1)
          Text(IssuePresentation.displayKey(entry)).font(Theme.Text.xs2).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: 0)
        if linked { Image(systemName: "checkmark").accessibilityLabel("Linked") }
      }
      .padding(.vertical, Zoom.px(4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(linked ? "Unlink this issue" : "Link this issue")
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

/// The palette's and the menus' "Link Issue": the picker as a sheet over the thread. The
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
      .sheet(item: $target) { target in
        VStack(alignment: .trailing, spacing: 0) {
          IssueLinkPicker(thread: target.thread, environment: target.environment)
          Button("Done") { self.target = nil }.keyboardShortcut(.cancelAction).padding([.trailing, .bottom], Zoom.px(12))
        }
      }
  }
}
