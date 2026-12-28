import SwiftUI
import T3Core

/// Description, comments, reviews, line conversations and commits, with the
/// reviewers and labels beside them (PullRequestSummary.tsx, PullRequestTimeline.tsx).
struct PullRequestConversation: View {
  let model: PullRequestModel
  /// Opens a thread's file in the Files tab.
  let openFile: (String) -> Void
  let openCommit: (String) -> Void
  /// The web's `t3code:pull-request-comment-order:v1`.
  @AppStorage("t3code:pull-request-comment-order:v1") private var order = "newest"

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          description
          HStack {
            Text("Conversation").font(.ui(.headline))
            Spacer()
            Picker("Order", selection: $order) {
              Text("Newest first").tag("newest")
              Text("Oldest first").tag("oldest")
            }
            .labelsHidden().fixedSize()
          }
          if order == "newest" { composer }
          if model.activity == nil {
            ProgressView().controlSize(.small)
          } else if model.activity?["commentsTruncated"]?.bool == true {
            Text("Only the latest comments are shown. Open the pull request on its host for the rest.")
              .font(.ui(.caption)).foregroundStyle(.secondary)
          }
          ForEach(entries) { entry in EntryView(model: model, entry: entry, openFile: openFile, openCommit: openCommit) }
          if order != "newest" { composer }
        }
        .padding()
      }
      Divider()
      ScrollView { PullRequestPeople(model: model).padding(Zoom.px(12)) }.frame(width: Zoom.px(220))
    }
  }

  private var description: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        let text = model.detail?["body"]?.string ?? ""
        if text.isEmpty {
          Text("No description.").foregroundStyle(.secondary)
        } else {
          MarkdownView(text: text).textSelection(.enabled)
        }
        PullRequestReactionBar(
          model: model, subject: nil, reactions: model.activity?["reactions"]?.array ?? [], canReact: model.canReact(nil))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder private var composer: some View {
    if model.canComment { PullRequestCommentComposer(model: model) }
  }

  struct Entry: Identifiable {
    enum Content {
      case comment(JSON), thread(JSON), commit(JSON)
    }
    let id: String
    let date: Double
    let content: Content
  }

  private var entries: [Entry] {
    let activity = model.activity
    let threads = model.threads
    let threaded = Set(threads.flatMap { $0["comments"]?.array ?? [] }.compactMap(\.id))
    let time = { (iso: JSON?) in iso?.string.flatMap(Sidebar.parse) ?? 0 }
    var entries: [Entry] = (activity?["comments"]?.array ?? []).compactMap { comment in
      guard let id = comment.id, !threaded.contains(id) else { return nil }
      return Entry(id: id, date: time(comment["createdAt"]), content: .comment(comment))
    }
    entries += threads.compactMap { thread in
      thread.id.map { Entry(id: "thread:\($0)", date: time(thread["comments"]?.array?.first?["createdAt"]), content: .thread(thread)) }
    }
    entries += (activity?["commits"]?.array ?? []).compactMap { commit in
      commit["oid"]?.string.map { Entry(id: $0, date: time(commit["committedDate"]), content: .commit(commit)) }
    }
    // Stable: hosts return equal timestamps in their own order.
    let sorted = entries.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
    return order == "newest" ? sorted.reversed() : sorted
  }

  private struct EntryView: View {
    let model: PullRequestModel
    let entry: Entry
    let openFile: (String) -> Void
    let openCommit: (String) -> Void

    var body: some View {
      switch entry.content {
      case .comment(let comment):
        PullRequestCommentView(model: model, comment: comment, kind: comment["kind"]?.string)
          .padding(Zoom.px(10))
          .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Zoom.px(8)))
      case .thread(let thread):
        PullRequestThreadCard(model: model, thread: thread, openFile: openFile)
      case .commit(let commit):
        let author = commit["authors"]?.array?.first
        HStack(spacing: Zoom.px(6)) {
          Image(systemName: "smallcircle.filled.circle").foregroundStyle(.secondary)
          Button(String((commit["oid"]?.string ?? "").prefix(7))) { openCommit(commit["oid"]?.string ?? "") }
            .buttonStyle(.link).font(Theme.Text.mono).help("Show this commit's changes")
          Text(commit["messageHeadline"]?.string ?? "").lineLimit(1)
          Spacer()
          Text(author?["login"]?.string ?? author?["name"]?.string ?? "").foregroundStyle(.secondary)
          Text(PullRequestDetailView.date(commit["committedDate"]?.string ?? "")).foregroundStyle(.secondary)
        }
        .font(.ui(.caption))
      }
    }
  }
}

/// One comment: who, when, what, its reactions, and editing in place.
struct PullRequestCommentView: View {
  let model: PullRequestModel
  let comment: JSON
  /// issue-comment, review or review-comment.
  let kind: String?
  @State private var editing: String?

  private var note: String? {
    switch (comment["reviewState"]?.string ?? "").uppercased().replacingOccurrences(of: "-", with: "_") {
    case "APPROVED": "approved"
    case "CHANGES_REQUESTED": "requested changes"
    case "DISMISSED": "review dismissed"
    case "COMMENTED": "reviewed"
    default: comment["path"]?.string
    }
  }

  var body: some View {
    let text = comment["body"]?.string ?? ""
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(6)) {
        Text(comment["author"]?["login"]?.string ?? "ghost").bold()
        if let note { Text(note).foregroundStyle(note == "approved" ? Theme.success : note == "requested changes" ? Theme.error : .secondary) }
        Spacer()
        if comment["editedAt"]?.string != nil { Text("edited").font(.ui(.caption)).foregroundStyle(.tertiary) }
        Text(PullRequestDetailView.date(comment["createdAt"]?.string ?? "")).font(.ui(.caption)).foregroundStyle(.secondary)
        menu(text)
      }
      if let draft = editing {
        PullRequestTextBox(
          model: model, placeholder: "Edit comment", text: Binding(get: { draft }, set: { editing = $0 }), focusOnAppear: true, submit: save)
        HStack {
          Spacer()
          Button("Cancel") { editing = nil }
          Button("Save", action: save).buttonStyle(.borderedProminent)
            .disabled(model.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft == text)
        }
      } else if !text.isEmpty {
        MarkdownView(text: text).textSelection(.enabled)
      }
      if let id = comment.id {
        PullRequestReactionBar(model: model, subject: id, reactions: comment["reactions"]?.array ?? [], canReact: model.canReact(kind))
      }
    }
  }

  @ViewBuilder private func menu(_ text: String) -> some View {
    let editable = model.canEdit(comment.setting("kind", kind.map(JSON.string)))
    let url = comment["url"]?.string.flatMap(URL.init(string:))
    if editable || url != nil || !text.isEmpty {
      Menu {
        if editable { Button("Edit") { editing = text } }
        if !text.isEmpty { Button("Copy text") { copyToPasteboard(text) } }
        if let url {
          Button("Copy link") { copyToPasteboard(url.absoluteString) }
          Link("Open on host", destination: url)
        }
      } label: {
        Image(systemName: "ellipsis")
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Comment actions")
    }
  }

  private func save() {
    guard let id = comment.id, let kind, let body = editing, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    Task {
      if await model.mutate("pullRequests.updateComment", model.ref.updateComment(id, kind: kind, body: body)) { editing = nil }
    }
  }
}

/// A line conversation with its replies. A resolved one folds to one line.
struct PullRequestThreadCard: View {
  let model: PullRequestModel
  let thread: JSON
  /// Nil inside the diff, where the file is already in view.
  var openFile: ((String) -> Void)?
  /// The reader's own choice, over the default of folding resolved conversations.
  @State private var unfolded: Bool?
  @State private var older: [JSON] = []
  @State private var cursor: String?
  @State private var loadingMore = false
  @State private var reply: String?

  private var resolved: Bool { thread["isResolved"]?.bool == true }

  var body: some View {
    let comments = thread["comments"]?.array ?? []
    let shown = comments + older.filter { extra in !comments.contains { $0.id == extra.id } }
    let open = unfolded ?? !resolved
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(6)) {
        Button { unfolded = !open } label: {
          HStack(spacing: Zoom.px(6)) {
            Image(systemName: open ? "chevron.down" : "chevron.right").imageScale(.small)
            Text(resolved ? "Resolved" : "Open").foregroundStyle(resolved ? Color.secondary : Theme.success)
            Text(count(shown.count)).foregroundStyle(.secondary)
            if thread["isOutdated"]?.bool == true { Text("Outdated").foregroundStyle(Theme.warning) }
            if !open, let first = shown.first {
              Text("\(first["author"]?["login"]?.string ?? "ghost"): \(first["body"]?.string ?? "")")
                .foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if let path = thread["path"]?.string, let openFile {
          Button(path + (thread["line"]?.int.map { ":\($0)" } ?? "")) { openFile(path) }
            .buttonStyle(.link).lineLimit(1).truncationMode(.middle).help("Show in Files")
        }
        Spacer(minLength: 0)
        if model.canResolve(thread) {
          Button(resolved ? "Unresolve" : "Resolve") {
            guard let id = thread.id else { return }
            Task {
              if await model.mutate("pullRequests.setThreadResolution", model.ref.resolve(thread: id, resolved: !resolved)) { unfolded = nil }
            }
          }
          .buttonStyle(.borderless).disabled(model.busy)
        }
      }
      .font(.ui(.caption))
      if open {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, comment in
          PullRequestCommentView(model: model, comment: comment, kind: "review-comment")
        }
        if (cursor ?? thread["nextCommentsCursor"]?.string)?.isEmpty == false {
          Button("Load more comments") { Task { await loadMore() } }.buttonStyle(.link).disabled(loadingMore)
        }
        replyBox
      }
    }
    .padding(Zoom.px(10))
    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Zoom.px(8)))
  }

  private func count(_ shown: Int) -> String {
    let total = max(shown, thread["commentCount"]?.int ?? 0)
    return "\(total) comment\(total == 1 ? "" : "s")"
  }

  @ViewBuilder private var replyBox: some View {
    if let draft = reply {
      PullRequestTextBox(
        model: model, placeholder: "Reply", text: Binding(get: { draft }, set: { reply = $0 }), minHeight: 54, focusOnAppear: true,
        submit: send)
      HStack {
        Spacer()
        Button("Cancel") { reply = nil }
        Button("Reply", action: send).buttonStyle(.borderedProminent)
          .disabled(model.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    } else if model.canReply {
      Button("Reply…") { reply = "" }.buttonStyle(.borderless)
    }
  }

  private func send() {
    guard let id = thread.id, let body = reply, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    Task { if await model.mutate("pullRequests.replyToThread", model.ref.reply(thread: id, body: body)) { reply = nil } }
  }

  private func loadMore() async {
    guard let id = thread.id, let next = cursor ?? thread["nextCommentsCursor"]?.string, !next.isEmpty else { return }
    loadingMore = true
    defer { loadingMore = false }
    do {
      let result = try await model.connection.call("pullRequests.threadComments", payload: model.ref.threadComments(id, cursor: next))
      older += result["comments"]?.array ?? []
      cursor = result["nextCursor"]?.string ?? ""
    } catch {
      model.report(error)
    }
  }
}

/// Apart from the conversation, so typing re-renders only this view.
private struct PullRequestCommentComposer: View {
  let model: PullRequestModel
  @State private var text: String

  init(model: PullRequestModel) {
    self.model = model
    _text = State(initialValue: PullRequestDrafts.read(model.ref).comment)
  }

  private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(alignment: .trailing, spacing: Zoom.px(6)) {
      PullRequestTextBox(model: model, placeholder: "Leave a comment", text: $text) { send(nil) }
      HStack {
        // Posts first, so a refused comment leaves the pull request as it was.
        if model.can("close") { Button(empty ? "Close pull request" : "Close with comment") { send("close") } }
        if model.can("reopen") { Button(empty ? "Reopen" : "Reopen with comment") { send("reopen") } }
        Button("Comment") { send(nil) }.buttonStyle(.borderedProminent).disabled(empty)
      }
      .disabled(model.busy)
    }
    .onChange(of: text) { PullRequestDrafts.update(model.ref) { $0.comment = text } }
  }

  private func send(_ action: String?) {
    let body = text
    guard !empty || action != nil else { return }
    Task {
      if !empty {
        guard await model.comment(body) else { return }
        if text == body { text = "" }
      }
      if let action { await model.run(action) }
    }
  }
}

/// Reviewers with their standing verdicts, labels, checks and branch facts.
private struct PullRequestPeople: View {
  let model: PullRequestModel

  var body: some View {
    let detail = model.detail
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      section("Reviewers", add: model.canRequestReviewers ? .reviewers : nil) {
        let entries = PullRequestRules.reviewers(model.activity)
        let answered = Set(entries.compactMap { $0.login?.lowercased() })
        let waiting = (model.activity?["reviewers"]?.array ?? detail?["reviewers"]?.array ?? [])
          .compactMap { $0["login"]?.string }.filter { !answered.contains($0.lowercased()) }
        ForEach(entries) { entry in
          let (icon, color, label) = Self.verdict(entry)
          Label { Text(entry.login ?? "ghost") } icon: { Image(systemName: icon).foregroundStyle(color) }.help(label)
            .accessibilityLabel("\(entry.login ?? "ghost"), \(label)")
        }
        ForEach(waiting, id: \.self) { login in
          Label { Text(login) } icon: { Image(systemName: "circle.dotted").foregroundStyle(.secondary) }.help("Review requested")
        }
        if entries.isEmpty, waiting.isEmpty { Text("None").foregroundStyle(.secondary) }
      }
      if detail?["capabilities"]?["labels"]?.bool == true || detail?["labels"]?.array?.isEmpty == false {
        section("Labels", add: model.canChangeLabels ? .labels : nil) {
          let labels = detail?["labels"]?.array ?? []
          if labels.isEmpty { Text("None").foregroundStyle(.secondary) }
          ForEach(Array(labels.enumerated()), id: \.offset) { _, label in PullRequestLabelChip(label: label) }
        }
      }
      section("Checks", add: nil) {
        Text(PullRequestRules.describe(detail?["checks"]?.array ?? [])).foregroundStyle(.secondary)
      }
      if detail?["baseComparison"]?.string == "behind" {
        section("Branch", add: nil) {
          Text(detail?["behindBy"]?.int.map { "\($0) commit\($0 == 1 ? "" : "s") behind \(detail?["baseBranch"]?.string ?? "base")" } ?? "Behind its base branch")
            .foregroundStyle(.secondary)
        }
      }
      if model.canEditMaintainerEdits {
        Toggle("Allow edits from maintainers", isOn: Binding(
          get: { model.detail?["maintainerCanModify"]?.bool == true },
          set: { on in Task { await model.mutate("pullRequests.update", model.ref.update(maintainerCanModify: on)) } }))
        .toggleStyle(.checkbox).disabled(model.busy)
      }
    }
    .font(.ui(.callout))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func section(
    _ title: String, add: PullRequestCandidatePicker.Kind?, @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(5)) {
      HStack {
        Text(title).font(.ui(.caption).bold()).foregroundStyle(.secondary)
        Spacer()
        if let add { PullRequestCandidatePicker(model: model, kind: add) }
      }
      content()
    }
  }

  private static func verdict(_ entry: PullRequestRules.Reviewer) -> (String, Color, String) {
    switch entry.state {
    case "APPROVED": entry.outdated
      ? ("checkmark.circle", .secondary, "Approved an earlier commit") : ("checkmark.circle.fill", Theme.success, "Approved")
    case "CHANGES_REQUESTED": ("exclamationmark.circle.fill", Theme.error, entry.outdated ? "Requested changes on an earlier commit" : "Requested changes")
    default: ("text.bubble", .secondary, "Commented")
    }
  }
}
