import SwiftUI
import T3Core

/// The frame of everything written under a diff line.
private struct PullRequestLineCard: ViewModifier {
  var dashed = false

  func body(content: Content) -> some View {
    content
      .padding(Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.background, in: rounded(Theme.Radius.xl))
      .overlay {
        rounded(Theme.Radius.xl).stroke(Theme.border.opacity(0.7), style: StrokeStyle(lineWidth: Theme.borderWidth, dash: dashed ? [3, 3] : []))
      }
      .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
  }
}

/// `ReviewThreadCard`: a conversation on a line, answered and settled in place.
struct PullRequestThreadCard: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let state: PullRequestFilesState
  let thread: JSON
  @State private var isOpen = true
  @State private var older: [JSON] = []
  /// Where the next page starts; empty once the last one is read.
  @State private var cursor: String?
  @State private var loadingMore = false

  private var id: String { thread.id ?? "" }

  var body: some View {
    let comments = (thread["comments"]?.array ?? []) + older
    let count = thread["commentCount"]?.int ?? comments.count
    let resolved = thread["isResolved"]?.bool == true
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Icon(resolved ? .circleCheck : .circle, size: 14).foregroundStyle(resolved ? Theme.successForeground : Theme.mutedForeground)
        PullRequestLinkText("\(resolved ? "Resolved" : "Open") · \(PullRequestLook.plural(count, "comment"))") { isOpen.toggle() }
          .accessibilityValue(isOpen ? "expanded" : "collapsed")
        if thread["isOutdated"]?.bool == true { Text("Outdated").fixedSize() }
        Spacer(minLength: 0)
        if handoffs.app != nil, let detail = model.detail {
          let finding = PullRequestFinding.thread(thread)
          Button { handoffs.fix(finding, of: detail) } label: {
            WebButtonLabel(
              title: handoffs.running == finding.key ? "Preparing..." : "Fix in a thread", icon: .hammer, variant: .ghost, size: .compact, iconSize: 12)
          }
          .buttonStyle(.web(.ghost, size: .compact))
          .disabled(handoffs.running != nil || !handoffs.canCheckOut(detail))
        }
        PullRequestResolveButton(model: model, thread: thread, size: .compact)
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if isOpen {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          ForEach(comments, id: \.id) { comment in article(comment.setting("kind", "review-comment")) }
        }
        .padding(.top, Zoom.px(8))
        if let next = cursor ?? thread["nextCommentsCursor"]?.string, !next.isEmpty {
          WebButton(loadingMore ? "Loading..." : "Load more comments", variant: .ghost, size: .xs) { Task { await loadMore(next) } }
            .disabled(loadingMore).padding(.top, Zoom.px(8))
        }
        if model.canReply { reply.padding(.top, Zoom.px(8)) }
      }
    }
    .modifier(PullRequestLineCard())
  }

  private func article(_ comment: JSON) -> some View {
    PullRequestHovering { hovering in
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(8)) {
          PullRequestActor(actor: comment["author"])
          PullRequestTime(iso: comment["createdAt"]?.string).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          Spacer(minLength: 0)
          PullRequestReactionBar(model: model, comment: comment)
        }
        PullRequestCommentBody(model: model, comment: comment, hovering: hovering)
      }
    }
  }

  @ViewBuilder private var reply: some View {
    if let text = state.replies[id] {
      let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        PullRequestTextBox(
          model: model, placeholder: "Reply", text: Binding { state.replies[id] ?? "" } set: { state.replies[id] = $0 }, size: .sm, autofocus: true,
          submit: send)
        HStack(spacing: Zoom.px(8)) {
          Spacer(minLength: 0)
          WebButton("Cancel", variant: .ghost, size: .xs) { state.replies[id] = nil }
          WebButton("Reply", size: .xs, action: send).disabled(empty || model.busy)
        }
      }
      .onExitCommand { state.replies[id] = nil }
    } else {
      WebButton("Reply", variant: .ghost, size: .xs) { state.replies[id] = "" }
    }
  }

  private func send() {
    let text = state.replies[id] ?? ""
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty, !model.busy else { return }
    Task {
      let sent = await model.mutate("replyToThread", model.ref.reply(thread: id, body: body), failure: "Reply could not be posted")
      if sent, state.replies[id] == text { state.replies[id] = nil }
    }
  }

  private func loadMore(_ next: String) async {
    loadingMore = true
    defer { loadingMore = false }
    do {
      let result = try await model.connection.pullRequests("threadComments", model.ref.threadComments(id, cursor: next))
      let known = Set(((thread["comments"]?.array ?? []) + older).compactMap(\.id))
      older += (result["comments"]?.array ?? []).filter { !known.contains($0.id ?? "") }
      cursor = result["nextCursor"]?.string ?? ""
    } catch {
      WebToasts.show(.error, "More comments could not be loaded")
    }
  }
}

/// `PendingReviewCommentCard`: a line comment waiting for the review to be submitted. A click changes it.
struct PullRequestDraftCard: View {
  let model: PullRequestModel
  let draft: ReviewCommentDraft
  @State private var editing: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        Icon(.messageSquare, size: 14)
        Text("Pending. Sent when you submit the review")
        Spacer(minLength: 0)
        WebButton(icon: .trash2, label: "Discard this comment", variant: .ghost, size: .iconXs, iconSize: 14) {
          model.setDrafts(model.drafts.filter { $0.id != draft.id })
        }
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if let text = editing {
        PullRequestMarkdownEditor(
          model: model, text: Binding { text } set: { editing = $0 }, label: "Edit comment", saving: false, save: { save(text) },
          cancel: { editing = nil })
      } else {
        PullRequestHovering { hovering in
          HStack(alignment: .top, spacing: Zoom.px(4)) {
            Text(draft.body).textStyle(.sm.leading(times: 1.625)).foregroundStyle(Theme.foreground).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
            PullRequestEditButton(label: "Edit comment", shown: hovering) { editing = draft.body }
          }
        }
      }
    }
    .modifier(PullRequestLineCard(dashed: true))
  }

  private func save(_ text: String) {
    model.setDrafts(model.drafts.map { held in
      var held = held
      if held.id == draft.id { held.body = text }
      return held
    })
    editing = nil
  }
}

/// DiffCommentAnnotation.tsx: writes one line comment into the pending review.
struct PullRequestLineEditor: View {
  let model: PullRequestModel
  let add: (String) -> Void
  let cancel: () -> Void
  @State private var text = ""

  var body: some View {
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      PullRequestTextBox(model: model, placeholder: "Add a comment…", text: $text, size: .sm, autofocus: true) { if !body.isEmpty { add(body) } }
      HStack(spacing: Zoom.px(4)) {
        Text("⌘ + Enter to send").textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.7))
        Spacer(minLength: 0)
        WebButton("Cancel", variant: .ghostMuted, size: .xs, action: cancel)
        WebButton("Add to review", size: .xs) { add(body) }.disabled(body.isEmpty)
      }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .onExitCommand(perform: cancel)
  }
}
