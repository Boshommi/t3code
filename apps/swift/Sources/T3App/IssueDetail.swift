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
  /// Why the last read failed.
  private(set) var error: String?
  /// Titles of the sections folded away.
  var folded: Set<String> = []
  /// Comments shown past their first lines.
  var unfolded: Set<String> = []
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
    } catch {
      if !(error is CancellationError) { WebToasts.show(.error, "Older comments could not be read") }
    }
  }

  // MARK: Writes

  /// `failure` is the toast's title.
  @discardableResult
  func write(_ method: String, _ payload: JSON, failure: String) async -> Bool {
    guard let connection, !busy else { return false }
    busy = true
    defer { busy = false }
    do {
      _ = try await connection.call(method, payload: payload)
    } catch {
      WebToasts.show(.error, failure, description: IssueFailure.describe(error))
      return false
    }
    // The write is done whether or not this read works.
    do { apply(try await connection.call("issues.detail", payload: ref.detail(refresh: true))) } catch {
      self.error = IssueFailure.describe(error)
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
      await loadLinkedThreads()
    } catch {
      WebToasts.show(.error, "Could not \(linked ? "link" : "unlink") the issue", description: IssueFailure.describe(error))
    }
  }
}

struct IssueDetailView: View {
  let model: IssueModel
  /// The list row it was opened from, shown until the issue is read.
  let entry: JSON?
  let state: AppState?
  /// The thread it is shown beside.
  var thread: ThreadModel?
  /// Closes the sheet it is in.
  var done: (() -> Void)?
  @State private var titleDraft: String?
  @State private var bodyDraft: String?
  @FocusState private var titleFocused: Bool

  private var ref: IssueRef { model.ref }

  var body: some View {
    Group {
      if let detail = model.detail {
        loaded(detail)
      } else if let error = model.error, !model.loading {
        unavailable(error)
      } else {
        IssueDetailGhost(entry: entry)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task { if model.detail == nil || model.error != nil { await model.load() } }
  }

  private func unavailable(_ error: String) -> some View {
    WebEmpty("Could not load this issue", icon: .circleDot, description: error) {
      HStack(spacing: Zoom.px(8)) {
        WebButton("Retry", icon: .refreshCw, variant: .outline, size: .sm) { Task { await model.load() } }
        if let url = Self.url(entry) {
          WebButton("Open on \(IssueText.trackerName(ref.tracker))", icon: .externalLink, variant: .outline, size: .sm) {
            NSWorkspace.shared.open(url)
          }
        }
      }
    }
  }

  static func url(_ json: JSON?) -> URL? {
    json?["url"]?.string.flatMap(URL.init(string:)).flatMap { ["https", "http"].contains($0.scheme) ? $0 : nil }
  }

  private func loaded(_ detail: JSON) -> some View {
    let composes = detail["capabilities"]?["comment"]?.bool == true
    return WebScrollArea {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
        heading(detail)
        IssueSection("Description", model: model) {
          if model.allowed.edit, bodyDraft == nil {
            IssueEditButton(label: "Edit description") { bodyDraft = detail["body"]?.string ?? "" }
          }
        } content: {
          description(detail)
        }
        properties(detail)
        pullRequests(detail)
        activity(detail)
      }
      .padding(.bottom, composes ? Zoom.px(128) : 0)
    }
    .overlay(alignment: .bottom) {
      if composes {
        IssueCommentComposer(
          model: model, blocked: model.allowed.comment ? nil : model.allowed.blocked ?? "You cannot comment here.",
          audiences: detail["commentAudiences"]?.bool == true)
      }
    }
  }

  // MARK: Heading

  @ViewBuilder private func heading(_ detail: JSON) -> some View {
    let look = IssueStateLook(detail["state"])
    let key = detail["displayKey"]?.string ?? ref.key
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(4)) {
        Text(detail["scope"]?.string ?? "").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        Button { Self.url(detail).map { _ = NSWorkspace.shared.open($0) } } label: {
          HStack(spacing: 0) {
            Text(key).textStyle(.xs, .medium)
            Icon(.externalLink, size: 10)
          }
          .foregroundStyle(look.color)
        }
        .buttonStyle(.webInline()).fixedSize()
        .accessibilityLabel("Open \(key) on \(IssueText.trackerName(ref.tracker))")
        Spacer(minLength: 0)
        stateControl(detail, look)
        IssueThreadLinks(model: model, thread: thread, done: done)
        Button { Task { await model.load(refresh: true) } } label: { WebRefreshIcon(refreshing: model.loading, size: 14, color: Theme.mutedForeground) }
          .buttonStyle(.web(.ghost, size: .iconXs)).disabled(model.loading)
          .accessibilityLabel("Refresh issue")
      }
      .frame(height: Zoom.px(28))
      if let error = model.error, !model.loading {
        WebCallout("Could not refresh this issue", description: error, variant: .error).padding(.top, Zoom.px(8))
      }
      title(detail).padding(.top, Zoom.px(4))
      IssueMetaLine {
        ActorLabel(actor: detail["author"])
        RelativeTimeText(iso: detail["createdAt"]?.string, prefix: "opened ").textStyle(.xs)
        if let closed = detail["closedAt"]?.string { RelativeTimeText(iso: closed, prefix: "closed ").textStyle(.xs) }
        if detail["writable"]?.bool != true { Text("Read-only").textStyle(.xs) }
      }
      .frame(minHeight: Zoom.px(20)).padding(.top, Zoom.px(8))
      if let url = detail["url"]?.string, state != nil {
        WorkflowRunsAbout(subject: url, ref: ref, environments: state?.environments ?? [], state: state)
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(4))
  }

  @ViewBuilder private func stateControl(_ detail: JSON, _ look: IssueStateLook) -> some View {
    let face = HStack(spacing: Zoom.px(4)) {
      Icon(look.icon, size: 14).foregroundStyle(look.color)
      Text(look.name).textStyle(.xs, .medium)
    }
    if model.allowed.states.isEmpty {
      face.foregroundStyle(Theme.foreground).fixedSize()
    } else {
      WebMenu(align: .end) {
        for name in model.allowed.states {
          let next = IssueStateLook((detail["states"]?.array ?? []).first { $0["name"]?.string == name })
          WebMenuItem(name) {
            Task { await model.write("issues.setState", ref.setState(name), failure: "The state could not be changed") }
          }
          .image { Icon(next.icon, size: 14).foregroundStyle(next.color) }
        }
      } label: {
        HStack(spacing: Zoom.px(4)) {
          face
          Icon(.chevronDown, size: 12).foregroundStyle(Theme.mutedForeground)
        }
      }
      .buttonStyle(.web(.outline, size: .xs)).fixedSize().disabled(model.busy)
      .accessibilityLabel("Issue state, \(look.name)")
    }
  }

  @ViewBuilder private func title(_ detail: JSON) -> some View {
    let title = detail["title"]?.string ?? ""
    if titleDraft != nil {
      HStack(spacing: Zoom.px(8)) {
        WebInput(text: Binding { titleDraft ?? "" } set: { titleDraft = $0 }).focused($titleFocused)
          .onSubmit { saveTitle(over: title) }
          .onExitCommand { titleDraft = nil }
          .accessibilityLabel("Issue title")
        WebButton("Save", size: .sm) { saveTitle(over: title) }
        WebButton("Cancel", variant: .outline, size: .sm) { titleDraft = nil }
      }
      .disabled(model.busy)
      .onAppear { titleFocused = true }
    } else {
      IssueHoverRow { hovering in
        HStack(spacing: Zoom.px(4)) {
          Text(title).textStyle(.base.leading(22), .semibold).foregroundStyle(Theme.foreground).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
          if model.allowed.edit { IssueEditButton(label: "Edit title") { titleDraft = title }.opacity(hovering ? 1 : 0.001) }
        }
      }
    }
  }

  private func saveTitle(over old: String) {
    let next = (titleDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !next.isEmpty, next != old else { return titleDraft = nil }
    Task { if await model.write("issues.update", ref.update(title: next), failure: "The issue could not be updated") { titleDraft = nil } }
  }

  // MARK: Description, labels, people

  @ViewBuilder private func description(_ detail: JSON) -> some View {
    let text = detail["body"]?.string ?? ""
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if bodyDraft != nil {
        IssueMarkdownEditor(text: Binding { bodyDraft ?? "" } set: { bodyDraft = $0 }, saving: model.busy) {
          bodyDraft = nil
        } save: {
          guard let next = bodyDraft, next != text else { return bodyDraft = nil }
          Task { if await model.write("issues.update", ref.update(body: next), failure: "The issue could not be updated") { bodyDraft = nil } }
        }
      } else {
        MarkdownView(text: text.allSatisfy(\.isWhitespace) ? "_No description provided._" : text).textSelection(.enabled)
      }
      IssueReactions(model: model, reactions: detail["reactions"], subjectId: nil)
    }
  }

  private func properties(_ detail: JSON) -> some View {
    let labels = detail["labels"]?.array ?? []
    let assignees = detail["assignees"]?.array ?? []
    let blocked = model.allowed.blocked
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      property("Labels", icon: .tag, spacing: 4, empty: labels.isEmpty) {
        ForEach(labels.indices, id: \.self) { IssueLabelChip(label: labels[$0], size: .default, maxWidth: 192) }
        if detail["capabilities"]?["labels"]?.bool == true {
          IssuePicker(
            model: model, kind: .labels, icon: .tag, label: "Change labels",
            blocked: model.allowed.labels ? nil : blocked ?? "Changing labels needs triage access on this tracker.")
        }
      }
      property("Assignees", icon: .users, spacing: 6, empty: assignees.isEmpty) {
        ForEach(assignees.indices, id: \.self) { ActorLabel(actor: assignees[$0]) }
        if detail["capabilities"]?["assignees"]?.bool == true {
          IssuePicker(
            model: model, kind: .assignees, icon: .userPlus, label: "Change assignees",
            blocked: model.allowed.assignees ? nil : blocked ?? "Changing assignees needs triage access on this tracker.")
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(12))
  }

  private func property(_ title: String, icon: Lucide, spacing: CGFloat, empty: Bool, @ViewBuilder content: () -> some View) -> some View {
    HStack(spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(6)) {
        Icon(icon, size: 14)
        Text(title).textStyle(.xs)
      }
      .foregroundStyle(Theme.mutedForeground)
      .frame(width: Zoom.px(96), alignment: .leading)
      IssueFlow(spacing: Zoom.px(spacing)) {
        if empty { Text("None").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: Zoom.px(24))
  }

  // MARK: Pull requests

  @ViewBuilder private func pullRequests(_ detail: JSON) -> some View {
    let pulls = detail["linkedPullRequests"]?.array ?? []
    if !pulls.isEmpty {
      IssueSection("Linked pull requests", model: model) {
        VStack(spacing: Zoom.px(4)) {
          ForEach(pulls.indices, id: \.self) { IssuePullRequestRow(pull: pulls[$0], scope: detail["scope"]?.string ?? "") }
        }
      }
    }
  }

  // MARK: Activity

  private func activity(_ detail: JSON) -> some View {
    let count = detail["commentCount"]?.int ?? 0
    return IssueSection(count > 0 ? "Activity (\(count.formatted()))" : "Activity", key: "Activity", model: model) {
      LazyVStack(alignment: .leading, spacing: Zoom.px(12)) {
        if model.olderCursor != nil {
          WebButton(model.loadingOlder ? "Loading…" : "Load older comments", variant: .outline, size: .sm) { Task { await model.loadOlder() } }
            .disabled(model.loadingOlder)
        }
        if detail["commentsUnavailable"]?.bool == true {
          note("Comments could not be loaded.")
        } else if model.timeline.isEmpty {
          note("Nothing has happened here yet.")
        }
        ForEach(model.timeline) { entry in
          if entry.isComment { IssueComment(model: model, comment: entry.json) } else { event(entry.json) }
        }
      }
    }
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }

  private func event(_ event: JSON) -> some View {
    IssueMetaLine {
      ActorLabel(actor: event["actor"])
      sentence(event)
      RelativeTimeText(iso: event["createdAt"]?.string).textStyle(.xs)
    }
    .padding(.horizontal, Zoom.px(4))
  }

  /// Its source is a button where the tracker named one.
  @ViewBuilder private func sentence(_ event: JSON) -> some View {
    let sentence = IssuePresentation.eventSentence(event)
    if let source = event["reference"], source.object != nil, let detail = event["detail"]?.string, let range = sentence.range(of: detail) {
      HStack(spacing: 0) {
        Text(sentence[..<range.lowerBound]).textStyle(.xs).fixedSize()
        Button { open(source) } label: { Text(detail).textStyle(.xs, .medium).lineLimit(1) }.buttonStyle(.webInline(.muted))
        Text(sentence[range.upperBound...]).textStyle(.xs).fixedSize()
      }
    } else {
      Text(sentence).textStyle(.xs)
    }
  }

  private func open(_ source: JSON) {
    if state != nil, source["kind"]?.string == "issue", let scope = source["repository"]?.string, let number = source["number"]?.int {
      IssuesPresenter.shared.show(
        .init(
          environment: model.environment.key,
          ref: IssueRef(projectId: ref.projectId, tracker: ref.tracker, host: ref.host, scope: scope, key: String(number))))
    } else if let url = Self.url(source) {
      NSWorkspace.shared.open(url)
    }
  }
}

/// `flex flex-wrap items-center`.
struct IssueFlow: Layout {
  let spacing: CGFloat
  /// Between lines, where it differs.
  var lineSpacing: CGFloat?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    place(in: proposal.width ?? .infinity, subviews: subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, frame) in place(in: bounds.width, subviews: subviews).frames.enumerated() {
      subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }

  private func place(in width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
    var frames: [CGRect] = []
    var (x, y, widest, height, first): (CGFloat, CGFloat, CGFloat, CGFloat, Int) = (0, 0, 0, 0, 0)
    func finish() {
      let line = frames[first...].map(\.height).max() ?? 0
      for index in first..<frames.count { frames[index].origin.y = y + (line - frames[index].height) / 2 }
      (y, first, x, height) = (y + line + (lineSpacing ?? spacing), frames.count, 0, y + line)
    }
    for view in subviews {
      let ideal = view.sizeThatFits(.unspecified)
      let size = ideal.width > width ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
      if x > 0, x + size.width > width + 0.5 { finish() }
      frames.append(CGRect(origin: CGPoint(x: x, y: 0), size: size))
      x += size.width + spacing
      widest = max(widest, x - spacing)
    }
    if first < frames.count { finish() }
    return (frames, CGSize(width: widest, height: height))
  }
}
