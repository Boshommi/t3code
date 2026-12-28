import SwiftUI
import T3Core

/// PullRequestComposer.tsx: the button floating over every tab, and the comment or review it opens.
struct PullRequestComposer: View {
  enum Mode: String { case comment, review }

  let model: PullRequestModel
  @Binding var mode: Mode?
  @State private var last: Mode?

  private var shown: Mode {
    if !model.canReview { return .comment }
    if !model.canComment { return .review }
    return mode ?? last ?? (model.reviewStarted ? .review : .comment)
  }

  var body: some View {
    if model.canComment || model.canReview {
      let isOpen = Binding { mode != nil } set: { mode = $0 ? shown : nil }
      WebButton(icon: .messageSquare, label: "Comment or review", variant: .glass, size: .icon) { isOpen.wrappedValue.toggle() }
        .overlay(alignment: .topTrailing) {
          if !model.drafts.isEmpty {
            Text(model.drafts.count.formatted()).textStyle(.xs3, .semibold).monospacedDigit().foregroundStyle(Theme.primaryForeground)
              .padding(.horizontal, Zoom.px(4)).frame(minWidth: Zoom.px(14), minHeight: Zoom.px(14))
              .background(Theme.primary, in: Capsule())
              .offset(x: Zoom.px(4), y: Zoom.px(-4))
          }
        }
        .webPopover(isPresented: isOpen, side: .top, align: .end, offset: 8, width: 384) { popup }
        .onChange(of: mode) { if let mode { last = mode } }
        .padding(.trailing, Zoom.px(16)).padding(.bottom, Zoom.px(12))
    }
  }

  private var popup: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        if model.canComment, model.canReview {
          WebToggleGroup(
            selection: Binding { shown } set: { mode = $0 },
            options: [.init(.comment, "Comment"), .init(.review, model.drafts.isEmpty ? "Review" : "Review (\(model.drafts.count))")])
        } else {
          Text(shown == .review ? "Review pull request" : "Comment on pull request").textStyle(.lg.leading(18), .semibold)
        }
        Spacer(minLength: Zoom.px(8))
        if shown == .review, !model.drafts.isEmpty {
          WebButton(icon: .trash2, label: "Discard pending line comments", variant: .ghost, size: .iconXs, iconSize: 14) { model.setDrafts([]) }
            .disabled(model.busy)
        }
        WebButton(icon: .x, label: "Close composer", variant: .ghost, size: .iconXs, iconSize: 14) { mode = nil }
      }
      if shown == .review {
        PullRequestReviewForm(model: model) { mode = nil }
      } else {
        PullRequestCommentForm(model: model) { mode = nil }
      }
    }
  }
}

private struct PullRequestCommentForm: View {
  @Bindable var model: PullRequestModel
  let close: () -> Void
  @State private var armed = false

  private var empty: Bool { model.commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    let state = model.detail?["state"]?.string
    let action = state == "closed" && model.can("reopen") ? "reopen" : state == "open" && model.can("close") ? "close" : nil
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      PullRequestTextBox(model: model, placeholder: "Leave a comment", text: $model.commentText, rows: 3, autofocus: true) { post(then: nil) }
      HStack(spacing: Zoom.px(8)) {
        Spacer(minLength: 0)
        if action == "close" {
          Button {
            if armed { post(then: "close") }
            armed.toggle()
          } label: {
            WebButtonLabel(
              title: model.pending == "close" ? "Closing..." : armed ? "Confirm close?" : "Close with comment", icon: .gitPullRequestClosed,
              variant: .destructiveOutline, size: .xs)
          }
          .buttonStyle(.web(.destructiveOutline, size: .xs)).disabled(empty || model.busy)
        } else if action == "reopen" {
          WebButton(model.pending == "reopen" ? "Reopening..." : "Reopen with comment", icon: .gitPullRequestArrow, variant: .outline, size: .xs) {
            post(then: "reopen")
          }
          .disabled(empty || model.busy)
        }
        WebButton(model.pending == "comment" ? "Posting..." : "Comment", icon: .send, variant: .outline, size: .xs) { post(then: nil) }
          .disabled(empty || model.busy)
      }
    }
    .task(id: armed) {
      guard armed else { return }
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { armed = false }
    }
  }

  private func post(then action: String?) {
    let text = model.commentText
    guard !empty, !model.busy else { return }
    Task {
      guard await model.comment(text) else { return }
      if model.commentText == text { model.commentText = "" }
      if let action { await model.run(action) }
      close()
    }
  }
}

private struct PullRequestReviewForm: View {
  @Bindable var model: PullRequestModel
  let close: () -> Void
  @State private var verdict = "comment"

  private static let words: [(verdict: String, label: String, icon: Lucide)] = [
    ("comment", "Comment", .messageSquare), ("approve", "Approve", .check), ("request-changes", "Request changes", .circleX),
  ]

  var body: some View {
    let options = Self.words.filter { model.verdicts.contains($0.verdict) }
    let chosen = options.contains { $0.verdict == verdict } ? verdict : options.first?.verdict ?? "comment"
    let provider = model.detail?["provider"]?.string
    let needsSummary = chosen == "request-changes" && provider == "forgejo"
    let ready = PullRequestRules.canSubmit(verdict: chosen, summary: model.summary, comments: model.drafts.count, provider: provider)
    let optional = PullRequestRules.canSubmit(verdict: chosen, summary: "", comments: model.drafts.count, provider: provider)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      PullRequestTextBox(
        model: model,
        placeholder: optional
          ? "Summarize your review (optional)"
          : needsSummary ? "Summarize your review (required to request changes)" : "Summarize your review or add line comments",
        text: $model.summary, rows: 3, autofocus: true
      ) { if ready { submit(chosen) } }
      if chosen == "approve", model.detail?["viewerPermissions"]?["approvalAdvisory"]?.bool == true {
        Text(PullRequestLabels.approvalNote).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      HStack(spacing: Zoom.px(8)) {
        Spacer(minLength: 0)
        if options.count > 1 {
          WebSelect(
            "Review verdict", selection: Binding { chosen } set: { verdict = $0 },
            options: options.map { .init($0.verdict, $0.label, icon: $0.icon) }, size: .xs
          ).fixedSize()
        }
        WebButton(model.pending == "submitReview" ? "Submitting..." : "Submit review", size: .xs) { submit(chosen) }
          .disabled(!ready || model.busy)
      }
    }
  }

  private func submit(_ verdict: String) {
    guard !model.busy else { return }
    let text = model.summary
    Task {
      guard await model.review(verdict: verdict, body: text) else { return }
      if model.summary == text { model.summary = "" }
      close()
    }
  }
}
