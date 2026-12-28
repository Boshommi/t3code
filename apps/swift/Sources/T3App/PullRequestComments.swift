import SwiftUI
import T3Core

/// PullRequestMarkdownEditor.tsx: write or preview, then save.
struct PullRequestMarkdownEditor: View {
  let model: PullRequestModel
  @Binding var text: String
  let label: String
  var placeholder = ""
  var allowEmpty = false
  let saving: Bool
  let save: () -> Void
  let cancel: () -> Void
  @State private var preview = false

  private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    let blocked = saving || !model.canWrite || (empty && !allowEmpty)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      WebToggleGroup(selection: $preview, options: [.init(false, "Write"), .init(true, "Preview")]).disabled(saving)
      if preview {
        Group {
          if empty {
            Text("Nothing to preview.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          } else {
            MarkdownView(text: text)
          }
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      } else {
        PullRequestTextBox(model: model, placeholder: placeholder, text: $text, rows: 6, autofocus: true) { if !blocked { save() } }
          .disabled(saving)
          .accessibilityLabel(label)
      }
      HStack(spacing: Zoom.px(8)) {
        Spacer(minLength: 0)
        WebButton("Cancel", variant: .ghost, size: .xs, action: cancel).disabled(saving)
        WebButton(saving ? "Saving..." : "Save", variant: .outline, size: .xs, action: save).disabled(blocked)
      }
    }
    .onExitCommand { if !saving { cancel() } }
  }
}

/// A comment's words, with a pencil for the ones the viewer may change.
struct PullRequestCommentBody: View {
  let model: PullRequestModel
  let comment: JSON
  /// Long ones show their first 240 points (PullRequestCommentBody.tsx).
  var clips = false
  let hovering: Bool
  @State private var expanded = false
  @State private var height: CGFloat = 0

  static func isVisible(_ comment: JSON, _ model: PullRequestModel) -> Bool {
    PullRequestText.visible(comment["body"]?.string) != nil || model.canEdit(comment)
  }

  var body: some View {
    let id = comment.id ?? ""
    let text = comment["body"]?.string ?? ""
    if model.editing?.id == id {
      PullRequestMarkdownEditor(
        model: model, text: Binding { model.editing?.text ?? text } set: { model.editing = (id, $0) }, label: "Edit comment",
        saving: model.pending == "updateComment", save: { save(id) }, cancel: { model.editing = nil })
    } else {
      HStack(alignment: .top, spacing: Zoom.px(4)) {
        if clips { clipped(text) } else { markdown(text) }
        if model.canEdit(comment) {
          PullRequestEditButton(label: "Edit comment", shown: hovering) { model.editing = (id, text) }
        }
      }
    }
  }

  private func markdown(_ text: String) -> some View {
    MarkdownView(text: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func clipped(_ text: String) -> some View {
    let limit = Zoom.px(240)
    let long = height > limit
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      markdown(text)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(height: long && !expanded ? limit : nil, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
          if long, !expanded {
            LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .top, endPoint: .bottom)
              .frame(height: Zoom.px(40)).allowsHitTesting(false)
          }
        }
      if long {
        WebButton(expanded ? "Show less" : "Show full comment", variant: .ghostMuted, size: .xs) { expanded.toggle() }
      }
    }
  }

  private func save(_ id: String) {
    guard let kind = comment["kind"]?.string, let text = model.editing?.text else { return }
    Task {
      if await model.mutate("updateComment", model.ref.updateComment(id, kind: kind, body: text), failure: "Could not save the comment") {
        model.editing = nil
      }
    }
  }
}

/// PullRequestResolveThreadButton.tsx.
struct PullRequestResolveButton: View {
  let model: PullRequestModel
  let thread: JSON
  var size = WebButtonSize.xs

  var body: some View {
    if model.canResolve(thread), let id = thread.id {
      let resolved = thread["isResolved"]?.bool == true
      WebButton(resolved ? "Unresolve" : "Resolve", variant: .ghost, size: size) {
        Task {
          await model.mutate(
            "setThreadResolution", model.ref.resolve(thread: id, resolved: !resolved), failure: "The conversation could not be updated")
        }
      }
      .disabled(model.busy)
    }
  }
}

/// PullRequestMoreReplies.tsx.
struct PullRequestMoreReplies: View {
  let item: PullRequestConversationItem

  var body: some View {
    if item.hasMoreReplies {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text(item.moreReplies > 0 ? "\(item.moreReplies.formatted()) more repl\(item.moreReplies == 1 ? "y" : "ies")" : "More replies")
        if let url = item.url { PullRequestLinkText("View on host") { PullRequestLook.open(url) } }
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      .padding(.vertical, Zoom.px(4))
    }
  }
}

/// PullRequestActivityUnavailableState.tsx.
struct PullRequestActivityUnavailable: View {
  let model: PullRequestModel
  let error: String
  var compact = false

  var body: some View {
    VStack(spacing: Zoom.px(8)) {
      Text("Could not load pull request activity").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      Text(error).textStyle(.xs).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center).frame(maxWidth: Zoom.px(448))
      WebButton("Retry", icon: .refreshCw, variant: .outline, size: .sm) { Task { await model.refresh() } }
    }
    .padding(.vertical, Zoom.px(compact ? 12 : 40)).padding(.horizontal, Zoom.px(compact ? 0 : 16))
    .frame(maxWidth: .infinity, minHeight: compact ? nil : Zoom.px(192))
  }
}

/// `PullRequestConversationGhost`.
struct PullRequestConversationGhost: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      ForEach(0..<3, id: \.self) { _ in
        HStack(alignment: .top, spacing: Zoom.px(12)) {
          WebSkeleton().frame(width: Zoom.px(20), height: Zoom.px(20)).clipShape(Circle())
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            WebSkeleton().frame(width: Zoom.px(120), height: Zoom.px(12))
            WebSkeleton().frame(height: Zoom.px(12))
            WebSkeleton().frame(width: Zoom.px(320), height: Zoom.px(12))
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Loading pull request conversation")
  }
}
