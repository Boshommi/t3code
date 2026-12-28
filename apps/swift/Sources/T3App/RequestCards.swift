import AppKit
import SwiftUI
import T3Core
import T3Net

/// The surface of a card that waits for the reader inside the transcript.
struct RequestCardSurface<Content: View>: View {
  let icon: Lucide
  let title: String
  var trailing = ""
  var tint = Theme.warning
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      HStack(spacing: Zoom.px(8)) {
        Icon(icon, size: 14).foregroundStyle(tint).accessibilityHidden(true)
        Text(title).font(Theme.Text.sm.weight(.semibold)).lineLimit(2)
        Spacer(minLength: 0)
        if !trailing.isEmpty { Text(trailing).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).monospacedDigit() }
      }
      content
    }
    .font(Theme.Text.sm)
    .foregroundStyle(Theme.foreground)
    .padding(Zoom.px(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.xl).strokeBorder(tint.opacity(0.35)) }
  }
}

/// An approval or a question the agent is blocked on.
struct RequestCard: View {
  let request: PendingRequest
  let thread: ThreadModel

  var body: some View {
    switch request.kind {
    case .approval(let approval):
      ApprovalCard(id: request.id, approval: approval, gone: request.gone, thread: thread)
    case .input:
      if let flow = QuestionFlow(request: request, thread: thread) { QuestionCard(flow: flow) }
    }
  }
}

extension SessionScopes {
  /// Transcript rows read their connection from the environment, where it can be missing.
  func allows(_ scope: String, on connection: RpcConnection?) -> Bool {
    guard let connection else { return true }
    return allows(scope, on: connection)
  }
}

private struct GoneNote: View {
  var body: some View {
    Text("Provider process is gone. Interrupt or restart the run to respond.").foregroundStyle(Theme.mutedForeground)
  }
}

struct ApprovalCard: View {
  let id: String
  let approval: ApprovalRequest
  let gone: Bool
  let thread: ThreadModel
  @State private var sending = false

  var body: some View {
    RequestCardSurface(icon: .shieldQuestion, title: approval.title) {
      if let reason = approval.reason { Text(reason).fixedSize(horizontal: false, vertical: true) }
      if let hooks = approval.pushHooks { pushHooks(hooks) }
      if !approval.prompt.isEmpty {
        ScrollView { prompt }
        .frame(maxHeight: Zoom.px(220))
        .background(Theme.muted.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
      }
      if let explanation = approval.overrideExplanation {
        DisclosureGroup("Why it still asks in full access") {
          Text(explanation).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, Zoom.px(4))
        }
        .font(Theme.Text.xs)
      }
      if gone { GoneNote() } else { actions }
    }
  }

  private var prompt: some View {
    Text(Self.text(approval.prompt)).font(Theme.Text.mono).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(8))
  }

  private func pushHooks(_ hooks: ApprovalRequest.PushHooks) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if !hooks.branch.isEmpty { Text("Branch \(hooks.branch)") }
      ForEach(Array(hooks.commands.enumerated()), id: \.offset) { Text(Self.text($1)).font(Theme.Text.mono) }
      if !hooks.files.isEmpty {
        Text("From " + hooks.files.joined(separator: ", ")).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .textSelection(.enabled)
  }

  /// Decline and the plain approval are buttons; the wider grants sit behind "More".
  private var actions: some View {
    let options = approval.options.filter { !$0.project || SessionScopes.shared.allows("settings:write", on: thread.connection) }
    let accept = options.first { $0.decision == "accept" } ?? options.first { !$0.declines }
    let decline = options.first { $0.decision == "decline" } ?? options.first { $0.declines }
    let more = options.filter { $0.id != accept?.id && $0.id != decline?.id }
    return HStack(spacing: Zoom.px(8)) {
      if let accept { Button(accept.label) { respond(accept) }.buttonStyle(.borderedProminent).help(accept.warning ?? "") }
      if let decline { Button(decline.label) { respond(decline) }.buttonStyle(.bordered) }
      if !more.isEmpty {
        Menu("More") {
          ForEach(more) { option in
            Button(option.label) { respond(option) }
            if let warning = option.warning { Text(warning) }
          }
        }
        .menuStyle(.button).buttonStyle(.bordered).fixedSize()
      }
      if sending { ProgressView().controlSize(.small) }
    }
    .disabled(sending)
  }

  private func respond(_ option: ApprovalRequest.Option) {
    sending = true
    Task {
      await thread.respond(to: id, decision: option.decision)
      sending = false
    }
  }

  /// The request's text with characters that would not show named in the warning color.
  static func text(_ value: String) -> AttributedString {
    let (head, hidden, tail) = ApprovalText.parts(value)
    let join = { (parts: [ApprovalText.Part]) in
      parts.reduce(into: AttributedString()) { result, part in
        var piece = AttributedString(part.text)
        if part.named {
          piece.foregroundColor = Theme.warning
          piece.backgroundColor = Theme.warning.opacity(0.15)
        }
        result += piece
      }
    }
    guard hidden > 0 else { return join(head) }
    var gap = AttributedString("\n… \(hidden.formatted()) characters not shown …\n")
    gap.foregroundColor = Theme.warning
    return join(head) + gap + join(tail)
  }
}

/// ChildThreadApprovals.tsx: a subagent's request, answered from the thread that started it.
/// Its thread is followed only while this is on screen.
struct ChildRequestView: View {
  let request: ChildRequest
  let parent: ThreadModel
  let open: (String) -> Void
  @State private var child: ThreadModel?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: 0) {
        Text("\(request.isApproval ? "Approval" : "Answer") needed from ")
        Button(request.title) { open(request.threadId) }.buttonStyle(.webInline()).lineLimit(1)
      }
      .textStyle(.xs, .medium)
      if let child {
        ForEach(child.pendingRequests) { RequestCard(request: $0, thread: child) }
        if let error = child.error { Text(error).textStyle(.xs).foregroundStyle(Theme.destructiveForeground) }
      }
    }
    .padding(Zoom.px(12))
    .background(Theme.background, in: rounded(Theme.Radius.lg))
    .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border, lineWidth: Theme.borderWidth) }
    // A reconnect brings the parent a new connection, and this thread needs it too.
    .task(id: ObjectIdentifier(parent.connection)) {
      child?.stop()
      let model = parent.child(request.threadId)
      child = model
      model.start()
    }
    .onDisappear {
      child?.stop()
      child = nil
    }
  }
}

/// Over the composer while the request's own card is out of sight.
struct RequestAttentionRow: View {
  let request: PendingRequest
  let show: () -> Void

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      ComposerBannerRow(icon: request.noun == "Approval" ? .shieldQuestion : .messageCircleQuestion, iconColor: Theme.warning) {
        Text("\(request.noun) needed").fontWeight(.medium)
      } actions: {
        WebButton("Show", variant: .ghost, size: .xs, action: show)
      }
    }
    .textStyle(.xs)
    .padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(5))
    .background { Color.clear.glass(.composer, radius: Theme.Radius.xl2) }
  }
}

/// A waiting message, with who sent it when that was not the reader.
struct QueuedText: View {
  let entry: QueueState.Queued
  let threadTitle: (String) -> String?

  var body: some View {
    let sender = entry.author.label(threadTitle: threadTitle)
    let text = ComposerReferences.plain(AssistantCitation.plain(entry.text))
    (Text(sender.map { "\($0) · " } ?? "").foregroundStyle(Theme.mutedForeground) + Text(text))
      .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
  }
}
