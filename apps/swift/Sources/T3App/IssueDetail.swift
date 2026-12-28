import SwiftUI
import T3Core
import T3Net

/// One issue read from its tracker, and the writes to it
/// (apps/web/src/components/issue/IssueDetailPanel.tsx).
@MainActor @Observable
final class IssueModel {
  let environment: AppModel
  let ref: IssueRef
  private(set) var detail: JSON?
  private(set) var allowed = IssuePresentation.Access()
  /// Comments and events, oldest first.
  private(set) var timeline: [Entry] = []
  private(set) var olderCursor: String?
  private(set) var loadingOlder = false
  private(set) var linkedThreads: [JSON] = []
  private(set) var loading = false
  private(set) var busy = false
  var error: String?
  let candidates = IssueCandidates()
  @ObservationIgnored private var comments: [JSON] = []
  @ObservationIgnored private let changed: (JSON) -> Void

  struct Entry: Identifiable {
    let id: String
    let json: JSON
    let isComment: Bool
    let at: Double
  }

  init(environment: AppModel, ref: IssueRef, changed: @escaping (JSON) -> Void = { _ in }) {
    self.environment = environment
    self.ref = ref
    self.changed = changed
  }

  private var connection: RpcConnection? { environment.viewConnection }

  func load(refresh: Bool = false) async {
    guard let connection else { return }
    loading = true
    defer { loading = false }
    async let threads: Void = loadLinkedThreads()
    async let scopes: Void = SessionScopes.shared.load(connection)
    do {
      let answer = try await connection.call("issues.detail", payload: ref.detail(refresh: refresh))
      await scopes
      apply(answer)
      error = nil
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
    await threads
  }

  private func apply(_ answer: JSON) {
    detail = answer
    if let connection {
      allowed = IssuePresentation.access(answer, canWrite: SessionScopes.shared.allows("source-control:write", on: connection))
    }
    comments = answer["comments"]?.array ?? []
    olderCursor = answer["commentsCursor"]?.string
    order()
    changed(answer)
  }

  private func order() {
    let at = { (json: JSON) in json["createdAt"]?.string.flatMap(Sidebar.parse) ?? 0 }
    let entries =
      comments.map { Entry(id: "c\($0.id ?? "")", json: $0, isComment: true, at: at($0)) }
      + (detail?["events"]?.array ?? []).map { Entry(id: "e\($0.id ?? "")", json: $0, isComment: false, at: at($0)) }
    timeline = entries.enumerated().sorted {
      $0.element.at == $1.element.at ? $0.offset < $1.offset : $0.element.at < $1.element.at
    }.map(\.element)
  }

  /// The detail carries the newest comments; pages walk backwards from there.
  func loadOlder() async {
    guard let connection, let cursor = olderCursor, !loadingOlder else { return }
    loadingOlder = true
    defer { loadingOlder = false }
    do {
      let page = try await connection.call("issues.comments", payload: ref.comments(cursor: cursor))
      guard olderCursor == cursor else { return }
      let seen = Set(comments.compactMap(\.id))
      comments = (page["comments"]?.array ?? []).filter { !seen.contains($0.id ?? "") } + comments
      olderCursor = page["nextCursor"]?.string
      order()
      error = nil
    } catch {
      self.error = IssueFailure.describe(error)
    }
  }

  // MARK: Writes

  @discardableResult
  func write(_ method: String, _ payload: JSON) async -> Bool {
    guard let connection, !busy else { return false }
    busy = true
    defer { busy = false }
    do {
      _ = try await connection.call(method, payload: payload)
      error = nil
    } catch {
      self.error = IssueFailure.describe(error)
      return false
    }
    // The write is done whether or not this read works.
    do { apply(try await connection.call("issues.detail", payload: ref.detail(refresh: true))) } catch {
      self.error = "Saved, but the issue could not be read again: \(IssueFailure.describe(error))"
    }
    return true
  }

  func loadCandidates() async {
    guard let connection else { return }
    await candidates.load([(connection, ref.scopeRef)])
  }

  // MARK: Threads

  private var listsThreads: Bool { environment.capabilities["issueLinkedThreads"]?.bool == true }

  func loadLinkedThreads() async {
    guard listsThreads, let connection else {
      linkedThreads = (environment.snapshot?["threads"]?.array ?? []).filter { thread in
        (thread["issues"]?.array ?? []).contains(where: ref.matches)
      }
      return
    }
    if let answer = try? await connection.call("issues.linkedThreads", payload: ref.linkedThreads) {
      linkedThreads = answer["threads"]?.array ?? []
    }
  }

  var canLink: Bool { connection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }

  func setLinked(_ linked: Bool, threadId: String) async {
    guard let connection, let detail else { return }
    let command =
      linked
      ? ref.link(
        threadId: threadId, url: detail["url"]?.string ?? "", displayKey: detail["displayKey"]?.string ?? ref.key,
        title: detail["title"]?.string ?? ref.key)
      : ref.unlink(threadId: threadId)
    do {
      try await IssueLinks.dispatch(command, connection)
      error = nil
      await loadLinkedThreads()
    } catch {
      self.error = "Could not \(linked ? "link" : "unlink") the issue: \(IssueFailure.describe(error))"
    }
  }

  /// A new thread's draft about this issue; the thread links to it once sent.
  func startThread(projectId: String) {
    guard let detail else { return }
    let url = detail["url"]?.string ?? ""
    environment.startDraft(projectId: projectId)
    IssueDraftLink.pending = .init(
      ref: ref, url: url, displayKey: detail["displayKey"]?.string ?? ref.key, title: detail["title"]?.string ?? ref.key)
    let prompt = "Work on \(IssuePresentation.displayKey(detail)): \(detail["title"]?.string ?? "")\n\(url)\n"
    // The next composer on screen is the draft's, once this update has replaced the thread's.
    DispatchQueue.main.async { ComposerInbox.deliver(text: prompt) }
  }
}

struct IssueDetailView: View {
  let state: AppState?
  @State private var model: IssueModel
  let back: (() -> Void)?
  let done: (() -> Void)?
  @State private var editing: Editing?
  @State private var picking: Picking?
  @State private var picked: Set<String> = []
  @State private var choosingThread = false

  private struct Editing {
    var title: String
    var body: String
  }

  private enum Picking: Identifiable {
    case labels, assignees
    var id: Self { self }
  }

  /// `back` returns to the list in a narrow window; `done` closes a sheet.
  init(
    state: AppState?, environment: AppModel, ref: IssueRef, changed: @escaping (JSON) -> Void = { _ in },
    back: (() -> Void)? = nil, done: (() -> Void)? = nil
  ) {
    self.state = state
    _model = State(initialValue: IssueModel(environment: environment, ref: ref, changed: changed))
    self.back = back
    self.done = done
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if let error = model.error {
        Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(8))
      }
      if let detail = model.detail {
        ScrollView {
          VStack(alignment: .leading, spacing: Zoom.px(20)) {
            heading(detail)
            description(detail)
            properties(detail)
            threads
            pullRequests(detail)
            activity(detail)
            if model.allowed.comment { IssueCommentComposer(model: model, audiences: detail["commentAudiences"]?.bool == true) }
          }
          .padding(Zoom.px(20))
          .frame(maxWidth: Zoom.px(860), alignment: .leading)
          .frame(maxWidth: .infinity)
        }
      } else if model.error == nil {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Button("Try Again") { Task { await model.load() } }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(Theme.background)
    .task { await model.load() }
  }

  // MARK: Toolbar

  private var toolbar: some View {
    HStack(spacing: Zoom.px(8)) {
      if let back { SidebarIconButton(icon: "chevron.left", label: "Back to issues", action: back) }
      if let detail = model.detail {
        IssueStateGlyph(state: detail["state"] ?? .null)
        Text(IssuePresentation.displayKey(detail)).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle)
      }
      if model.loading || model.busy { ProgressView().controlSize(.small) }
      Spacer(minLength: 0)
      if let detail = model.detail {
        if !model.allowed.states.isEmpty { stateMenu(detail) }
        startMenu
        SidebarIconButton(icon: "arrow.clockwise", label: "Refresh issue") { Task { await model.load(refresh: true) } }
        if let url = detail["url"]?.string.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) {
          Link(destination: url) { Image(systemName: "arrow.up.right.square") }.help("Open in the tracker")
            .accessibilityLabel("Open in the tracker")
        }
      }
      if let done { Button("Done", action: done).keyboardShortcut(.cancelAction) }
    }
    .font(Theme.Text.sm)
    .padding(.horizontal, Zoom.px(16))
    .frame(height: Zoom.px(44))
  }

  private func stateMenu(_ detail: JSON) -> some View {
    Menu(detail["state"]?["name"]?.string ?? "State") {
      ForEach(model.allowed.states, id: \.self) { name in
        Button(name) { Task { await model.write("issues.setState", model.ref.setState(name)) } }
      }
    }
    .controlSize(.small).fixedSize().disabled(model.busy)
    .help("Move this issue")
  }

  /// The issue's own project, or any other on its server.
  private var startMenu: some View {
    let projects = (model.environment.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil }
    return Menu("Start Thread") {
      ForEach(projects, id: \.id) { project in
        Button(project["title"]?.string ?? "Untitled") { start(project.id ?? "") }
      }
    } primaryAction: {
      start(model.ref.projectId)
    }
    .controlSize(.small).fixedSize().disabled(!model.canLink)
    .help("Start a thread about this issue")
  }

  private func start(_ projectId: String) {
    model.startThread(projectId: projectId)
    done?()
  }

  // MARK: Content

  @ViewBuilder private func heading(_ detail: JSON) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      if editing != nil {
        TextField("Title", text: Binding(get: { editing?.title ?? "" }, set: { editing?.title = $0 }), axis: .vertical)
          .textFieldStyle(.roundedBorder).font(.ui(.title3))
      } else {
        HStack(alignment: .firstTextBaseline) {
          Text(detail["title"]?.string ?? "").font(.scaled(18, weight: .semibold)).textSelection(.enabled)
          Spacer(minLength: Zoom.px(8))
          if model.allowed.edit {
            Button("Edit") { editing = Editing(title: detail["title"]?.string ?? "", body: detail["body"]?.string ?? "") }
              .controlSize(.small)
          }
        }
      }
      let closed = detail["closedAt"]?.string.map { " · closed \(IssueText.ago($0))" } ?? ""
      Text("\(IssueText.person(detail["author"])) opened this \(IssueText.ago(detail["createdAt"]?.string))\(closed)")
        .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).help(IssueText.date(detail["createdAt"]?.string))
      if let blocked = model.allowed.blocked {
        Label(blocked, systemImage: "lock").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
  }

  @ViewBuilder private func description(_ detail: JSON) -> some View {
    let text = detail["body"]?.string ?? ""
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if let editing {
        TextEditor(text: Binding(get: { self.editing?.body ?? "" }, set: { self.editing?.body = $0 }))
          .font(Theme.Text.sm).frame(minHeight: Zoom.px(200)).issueFieldStyle()
        HStack {
          Spacer()
          Button("Cancel") { self.editing = nil }
          Button("Save") { save(editing, over: detail) }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || editing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      } else if text.isEmpty {
        Text("No description.").foregroundStyle(Theme.mutedForeground)
      } else {
        MarkdownView(text: text).textSelection(.enabled)
      }
      if editing == nil { IssueReactions(model: model, reactions: detail["reactions"], subjectId: nil) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Only what was edited is sent, so a title fix cannot undo someone else's description.
  private func save(_ edit: Editing, over detail: JSON) {
    let title = edit.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let newTitle = title == detail["title"]?.string ? nil : title
    let newBody = edit.body == detail["body"]?.string ? nil : edit.body
    guard newTitle != nil || newBody != nil else {
      editing = nil
      return
    }
    Task { if await model.write("issues.update", model.ref.update(title: newTitle, body: newBody)) { editing = nil } }
  }

  @ViewBuilder private func properties(_ detail: JSON) -> some View {
    let labels = detail["labels"]?.array ?? []
    let assignees = detail["assignees"]?.array ?? []
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if !labels.isEmpty || model.allowed.labels {
        property("Labels", editable: model.allowed.labels, pick: .labels) {
          if labels.isEmpty { Text("None").foregroundStyle(Theme.mutedForeground) }
          ForEach(labels.indices, id: \.self) { IssueLabelChip(label: labels[$0]) }
        }
      }
      if !assignees.isEmpty || model.allowed.assignees {
        property("Assignees", editable: model.allowed.assignees, pick: .assignees) {
          if assignees.isEmpty { Text("No one").foregroundStyle(Theme.mutedForeground) }
          Text(assignees.map { IssueText.person($0) }.joined(separator: ", "))
        }
      }
    }
    .font(Theme.Text.sm)
  }

  private func property(_ title: String, editable: Bool, pick: Picking, @ViewBuilder content: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
      Text(title).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(76), alignment: .leading)
      IssueFlow(spacing: Zoom.px(4)) { content() }
      Spacer(minLength: 0)
      if editable {
        Button("Edit \(title.lowercased())", systemImage: "pencil") { open(pick) }
          .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(model.busy)
          .popover(isPresented: Binding(get: { picking == pick }, set: { if !$0 { finish(pick) } }), arrowEdge: .bottom) { checklist(pick) }
      }
    }
  }

  private func open(_ pick: Picking) {
    let held = model.detail?[pick == .labels ? "labels" : "assignees"]?.array ?? []
    picked = Set(held.compactMap { pick == .labels ? $0["name"]?.string : $0["login"]?.string?.lowercased() })
    picking = pick
  }

  /// One write for all the picks, when the popover closes.
  private func finish(_ pick: Picking) {
    guard picking == pick, let detail = model.detail else { return }
    picking = nil
    let (ref, candidates) = (model.ref, model.candidates)
    let payload =
      pick == .labels
      ? IssueSelection.labels(detail, picked: picked, offered: candidates.labels.compactMap { $0["name"]?.string }).map { ref.update(labels: $0) }
      : IssueSelection.assignees(detail, picked: picked, offered: candidates.people).map { ref.update(assignees: $0) }
    if let payload { Task { await model.write("issues.update", payload) } }
  }

  private func checklist(_ pick: Picking) -> some View {
    let candidates = model.candidates
    let options =
      pick == .labels ? candidates.labels.map(IssueCandidates.labelOption) : candidates.people.map(IssueCandidates.personOption)
    // What the issue has but the tracker no longer offers stays here to be removed.
    let missing = picked.filter { id in !options.contains { $0.id == id } }.sorted()
    return IssueChecklist(
      placeholder: pick == .labels ? "Filter labels" : "Filter people", options: missing.map { .init(id: $0, title: $0) } + options,
      loading: candidates.loading, error: candidates.error, isPicked: picked.contains,
      toggle: { if picked.contains($0) { picked.remove($0) } else { picked.insert($0) } },
      search: { if pick == .assignees { await candidates.search($0) } }
    )
    .task { await model.loadCandidates() }
  }

  private var threads: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack {
        IssueSectionTitle("Linked threads")
        Spacer()
        Button("Link Thread…") { choosingThread = true }
          .controlSize(.small).disabled(!model.canLink)
          .popover(isPresented: $choosingThread, arrowEdge: .bottom) { threadPicker }
      }
      if model.linkedThreads.isEmpty { Text("No linked threads.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground) }
      ForEach(model.linkedThreads, id: \.id) { thread in
        let id = thread.id ?? ""
        HStack(spacing: Zoom.px(8)) {
          Button {
            model.environment.open(threadId: id)
            done?()
          } label: {
            Label(thread["title"]?.string ?? "Untitled", systemImage: "bubble.left.and.text.bubble.right").lineLimit(1)
          }
          .buttonStyle(.plain)
          if thread["archivedAt"]?.string != nil {
            Text("Archived").font(Theme.Text.xs2).foregroundStyle(Theme.mutedForeground)
          } else if thread["settled"]?.bool == true {
            Text("Settled").font(Theme.Text.xs2).foregroundStyle(Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          if model.canLink {
            SettingsIconButton(icon: "link.badge.minus", label: "Unlink from this thread") {
              Task { await model.setLinked(false, threadId: id) }
            }
          }
        }
        .font(Theme.Text.sm)
      }
    }
  }

  private var threadPicker: some View {
    let linked = Set(model.linkedThreads.compactMap(\.id))
    return IssueChecklist(
      placeholder: "Find a thread", options: model.environment.threadTitles.map { .init(id: $0.id, title: $0.title, detail: $0.project) },
      empty: "No threads on this server.", isPicked: linked.contains,
      toggle: { id in Task { await model.setLinked(!linked.contains(id), threadId: id) } })
  }

  @ViewBuilder private func pullRequests(_ detail: JSON) -> some View {
    let pulls = detail["linkedPullRequests"]?.array ?? []
    if !pulls.isEmpty {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        IssueSectionTitle("Linked pull requests")
        ForEach(pulls.indices, id: \.self) { index in
          let pull = pulls[index]
          HStack(spacing: Zoom.px(8)) {
            PullRequestStateBadge(state: pull["state"]?.string, draft: pull["isDraft"]?.bool == true)
            Button { open(pullRequest: pull) } label: {
              Text("\(pull["title"]?.string ?? "") ").foregroundStyle(Theme.foreground)
                + Text(verbatim: "\(pull["repository"]?.string ?? "")#\(pull["number"]?.int ?? 0)").foregroundStyle(Theme.mutedForeground)
            }
            .buttonStyle(.plain).lineLimit(1)
            if pull["closesIssue"]?.bool == true {
              Text("Closes this issue").font(Theme.Text.xs2).foregroundStyle(Theme.mutedForeground).fixedSize()
            }
          }
          .font(Theme.Text.sm)
        }
      }
    }
  }

  private func open(pullRequest pull: JSON) {
    if let url = pull["url"]?.string.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) { NSWorkspace.shared.open(url) }
  }

  // MARK: Activity

  @ViewBuilder private func activity(_ detail: JSON) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      IssueSectionTitle("Activity")
      if detail["commentsUnavailable"]?.bool == true {
        Text("Comments could not be loaded.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      if model.olderCursor != nil {
        Button("Load older comments") { Task { await model.loadOlder() } }.controlSize(.small).disabled(model.loadingOlder)
      }
      if model.timeline.isEmpty, detail["commentsUnavailable"]?.bool != true {
        Text("Nothing has happened here yet.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      LazyVStack(alignment: .leading, spacing: Zoom.px(12)) {
        ForEach(model.timeline) { entry in
          if entry.isComment { comment(entry.json) } else { event(entry.json) }
        }
      }
    }
  }

  private func comment(_ comment: JSON) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(8)) {
        Text(IssueText.person(comment["author"])).fontWeight(.medium)
        Text(IssueText.ago(comment["createdAt"]?.string)).foregroundStyle(Theme.mutedForeground)
          .help(IssueText.date(comment["createdAt"]?.string))
        if comment["internal"]?.bool == true {
          Text("Internal note").foregroundStyle(Theme.warning).padding(.horizontal, Zoom.px(6))
            .overlay { Capsule().strokeBorder(Theme.warning.opacity(0.5)) }
        }
      }
      .font(Theme.Text.xs)
      MarkdownView(text: comment["body"]?.string ?? "").textSelection(.enabled)
      IssueReactions(model: model, reactions: comment["reactions"], subjectId: comment.id)
    }
    .padding(Zoom.px(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.card.opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6)) }
  }

  @ViewBuilder private func event(_ event: JSON) -> some View {
    let line = "\(IssueText.person(event["actor"])) \(IssuePresentation.eventSentence(event)) · \(IssueText.ago(event["createdAt"]?.string))"
    Group {
      if let url = event["reference"]?["url"]?.string.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) {
        Link(line, destination: url).buttonStyle(.plain)
      } else {
        Text(line)
      }
    }
    .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(.leading, Zoom.px(12))
    .help(IssueText.date(event["createdAt"]?.string))
  }
}

private struct IssueSectionTitle: View {
  let title: String
  init(_ title: String) { self.title = title }
  var body: some View { Text(title).font(.scaled(13, weight: .semibold)).foregroundStyle(Theme.foreground) }
}

extension View {
  func issueFieldStyle() -> some View {
    scrollContentBackground(.hidden).padding(Zoom.px(6))
      .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.border) }
  }
}

/// Lays chips out in lines.
struct IssueFlow: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    place(in: proposal.width ?? .infinity, subviews: subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, origin) in place(in: bounds.width, subviews: subviews).origins.enumerated() {
      subviews[index].place(
        at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }

  private func place(in width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
    var origins: [CGPoint] = []
    var (x, y, line, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
    for view in subviews {
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if x > 0, x + size.width > width { (x, y, line) = (0, y + line + spacing, 0) }
      origins.append(CGPoint(x: x, y: y))
      x += size.width + spacing
      line = max(line, size.height)
      widest = max(widest, x - spacing)
    }
    return (origins, CGSize(width: widest, height: y + line))
  }
}

/// pullRequestReactions.ts: the reactions there are, and a menu to add one.
private struct IssueReactions: View {
  let model: IssueModel
  let reactions: JSON?
  /// A comment's id; nil for the issue itself.
  let subjectId: String?

  private static let emoji = [
    ("thumbs-up", "👍"), ("thumbs-down", "👎"), ("laugh", "😄"), ("hooray", "🎉"), ("confused", "😕"), ("heart", "❤️"), ("rocket", "🚀"),
    ("eyes", "👀"),
  ]

  var body: some View {
    let held = reactions?.array ?? []
    // Absent means the tracker has no reactions here, which differs from none yet.
    if reactions != nil, !held.isEmpty || model.allowed.react {
      HStack(spacing: Zoom.px(4)) {
        ForEach(held.indices, id: \.self) { index in
          let content = held[index]["content"]?.string ?? ""
          let mine = held[index]["viewerHasReacted"]?.bool == true
          Button("\(Self.emoji.first { $0.0 == content }?.1 ?? content) \(held[index]["count"]?.int ?? 0)") { react(content, !mine) }
            .buttonStyle(.plain).font(Theme.Text.xs)
            .padding(.horizontal, Zoom.px(7)).padding(.vertical, Zoom.px(2))
            .background(mine ? Theme.accent : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.border) }
            .disabled(!model.allowed.react || model.busy)
            .help((held[index]["actors"]?.array ?? []).compactMap(\.string).joined(separator: ", "))
            .accessibilityLabel("\(content.replacingOccurrences(of: "-", with: " ")), \(held[index]["count"]?.int ?? 0)")
        }
        if model.allowed.react {
          Menu {
            ForEach(Self.emoji, id: \.0) { content, emoji in
              let mine = held.contains { $0["content"]?.string == content && $0["viewerHasReacted"]?.bool == true }
              Button("\(emoji) \(content.replacingOccurrences(of: "-", with: " "))") { react(content, !mine) }
            }
          } label: {
            Image(systemName: "face.smiling")
          }
          .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().disabled(model.busy)
          .accessibilityLabel("Add reaction")
        }
      }
    }
  }

  private func react(_ content: String, _ reacted: Bool) {
    Task { await model.write("issues.react", model.ref.react(content, reacted: reacted, subjectId: subjectId)) }
  }
}

/// IssueCommentComposer.tsx. Where the issue has a customer, a comment is an internal note unless
/// the writer says otherwise.
private struct IssueCommentComposer: View {
  let model: IssueModel
  let audiences: Bool
  @State private var text = ""
  @State private var audience = "internal"
  /// Unsent comments, by issue, while the app runs.
  @MainActor private static var drafts: [String: String] = [:]

  private var key: String { "\(model.environment.key)|\(model.detail?["url"]?.string ?? "")" }
  private var body_: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if audiences {
        Picker("Audience", selection: $audience) {
          Text("Internal note").tag("internal")
          Text("Reply to customer").tag("public")
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
      }
      TextEditor(text: $text).font(Theme.Text.sm).frame(minHeight: Zoom.px(80)).issueFieldStyle()
        .accessibilityLabel("Comment")
      HStack {
        if audiences, audience == "public" {
          Text("The customer sees this reply.").font(Theme.Text.xs).foregroundStyle(Theme.warning)
        }
        Spacer()
        Button(audiences ? (audience == "public" ? "Reply to Customer" : "Add Internal Note") : "Comment", action: send)
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(body_.isEmpty || model.busy)
      }
    }
    .onAppear { text = Self.drafts[key] ?? "" }
    .onChange(of: text) { Self.drafts[key] = text.isEmpty ? nil : text }
  }

  private func send() {
    let sent = body_
    guard !sent.isEmpty else { return }
    Task {
      guard await model.write("issues.comment", model.ref.comment(sent, audience: audiences ? audience : nil)) else { return }
      if body_ == sent { text = "" }
      // The next comment starts as a note again, so a reply is always a choice.
      audience = "internal"
    }
  }
}
