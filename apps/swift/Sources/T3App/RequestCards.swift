import AppKit
import SwiftUI
import T3Core
import T3Net

/// The card of a request that waits for the reader: a title over an inset panel.
struct RequestCardSurface<Trailing: View, Content: View>: View {
  let icon: Lucide
  let title: String
  var tint = Theme.mutedForeground
  @ViewBuilder var trailing: Trailing
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Icon(icon, size: 16).foregroundStyle(tint).accessibilityHidden(true)
        Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        Spacer(minLength: 0)
        trailing
      }
      .frame(minHeight: Zoom.px(36))
      .padding(.horizontal, Zoom.px(10))
      VStack(alignment: .leading, spacing: Zoom.px(10)) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Zoom.px(11)).padding(.top, Zoom.px(9)).padding(.bottom, Zoom.px(11))
        .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
    }
    .padding(Zoom.px(5))
    .box(Theme.card, border: Theme.border.opacity(0.6), radius: Theme.Radius.xl)
    .accessibilityElement(children: .contain).accessibilityLabel(title)
  }
}

extension RequestCardSurface where Trailing == EmptyView {
  init(icon: Lucide, title: String, @ViewBuilder content: () -> Content) {
    self.init(icon: icon, title: title, trailing: { EmptyView() }, content: content)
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

struct ApprovalCard: View {
  let id: String
  let approval: ApprovalRequest
  let gone: Bool
  let thread: ThreadModel
  @State private var explaining = false

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        Icon(.shield, size: 16).foregroundStyle(Theme.warning).padding(.top, Zoom.px(2)).accessibilityHidden(true)
        Text(approval.title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        if let app = approval.appName {
          Text(app).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1).padding(.top, Zoom.px(3))
        }
        Spacer(minLength: 0)
        if let explanation = approval.overrideExplanation {
          Button("Why am I being asked this?") { explaining = true }
            .buttonStyle(.webInline(.muted)).textStyle(.xs)
            .webTooltip(explanation, side: .top)
            .webPopover(isPresented: $explaining, side: .top, width: 320, padding: .compact) { Text(explanation).textStyle(.xs) }
        }
      }
      ApprovalDetail(approval: approval)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Zoom.px(11)).padding(.vertical, Zoom.px(9))
        .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
      if let reason = approval.reason {
        Text(reason).textStyle(.xs).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
      }
      if gone {
        Text("Provider process is gone. Interrupt or restart the run to respond.").textStyle(.xs).foregroundStyle(Theme.warningForeground)
      } else {
        HStack(spacing: Zoom.px(8)) {
          Spacer(minLength: 0)
          ApprovalActions(id: id, approval: approval, thread: thread)
        }
      }
    }
    .padding(Zoom.px(13))
    .box(Theme.card, border: Theme.border.opacity(0.6), radius: Theme.Radius.xl)
    .padding(.vertical, Zoom.px(6))
    .accessibilityElement(children: .contain).accessibilityLabel(approval.title)
  }
}

/// What an approval would run, as it will run.
private struct ApprovalDetail: View {
  let approval: ApprovalRequest

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if let hooks = approval.pushHooks {
        Text("Run this repository's push hooks?").textStyle(.xs).foregroundStyle(Theme.foreground)
        Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(2)) {
          row("Branch", code: hooks.branch)
          ForEach(Array(hooks.files.enumerated()), id: \.offset) { row("Hook file", code: $1) }
          ForEach(Array(hooks.commands.enumerated()), id: \.offset) { row("Configured hook", name: $1.name, code: $1.command) }
        }
      } else {
        ApprovalTextView(text: approval.prompt.isEmpty ? approval.title : approval.prompt, code: approval.kind == "command")
      }
    }
  }

  private func row(_ label: String, name: String = "", code: String) -> some View {
    GridRow {
      Text(label).textStyle(.xs).foregroundStyle(Theme.foreground.opacity(0.8)).gridColumnAlignment(.leading)
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        if !name.isEmpty { Text(name).textStyle(.xs) }
        Text(ApprovalTextView.styled(ApprovalText.parts(code).head)).textStyle(.xs, mono: true)
      }
      .foregroundStyle(Theme.foreground).textSelection(.enabled)
    }
  }
}

/// ApprovalText.tsx: characters a screen would not draw are shown by name, and a note says when the
/// text runs past its box.
private struct ApprovalTextView: View {
  let text: String
  var code = true
  @State private var clipped = false
  @State private var endClipped = false

  var body: some View {
    let (head, hidden, tail) = ApprovalText.parts(text)
    box(head, clipped: $clipped)
    if hidden > 0 {
      note("… \(hidden.formatted()) \(hidden == 1 ? "character in the middle is" : "characters in the middle are") not shown. The text ends with:")
      box(tail, clipped: $endClipped).defaultScrollAnchor(.bottom)
      if clipped || endClipped { note("Scroll each part to read all of it.") }
    } else if clipped {
      note("Scroll to read all of it.")
    }
  }

  private func box(_ parts: [ApprovalText.Part], clipped: Binding<Bool>) -> some View {
    ScrollView {
      Text(Self.styled(parts)).textStyle(.xs.leading(20), mono: code)
        .foregroundStyle(code ? Theme.foreground : Theme.mutedForeground).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.height > Zoom.px(160) + 1 } action: { clipped.wrappedValue = $0 }
    }
    .frame(maxHeight: Zoom.px(160)).fixedSize(horizontal: false, vertical: true)
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.warningForeground) }

  static func styled(_ parts: [ApprovalText.Part]) -> AttributedString {
    parts.reduce(into: AttributedString()) { result, part in
      var piece = AttributedString(part.text)
      if part.named {
        piece.foregroundColor = Theme.warningForeground
        piece.backgroundColor = Theme.warningSurface
      }
      result += piece
    }
  }
}

/// ComposerPendingApprovalActions.tsx: decline and approve; the wider grants sit behind the dots.
private struct ApprovalActions: View {
  let id: String
  let approval: ApprovalRequest
  let thread: ThreadModel
  @State private var sending = false

  var body: some View {
    let main = approval.options.filter { ["accept", "decline"].contains($0.decision) }
    let more = approval.options.filter { option in
      !main.contains(option) && (!option.project || SessionScopes.shared.allows("settings:write", on: thread.connection))
    }
    Group {
      ForEach(main) { option in
        Button { respond(option) } label: {
          HStack(spacing: Zoom.px(6)) {
            if option.warning != nil { Icon(.triangleAlert, size: 12) }
            Text(option.label)
          }
        }
        .buttonStyle(.web(option.decision == "accept" ? .default : .outline, size: .smMultiline))
        .webTooltip(option.warning ?? "")
      }
      if !more.isEmpty {
        WebMenu(side: .top, align: .end) {
          for option in more {
            WebMenuItem(option.label, icon: option.warning == nil ? nil : .triangleAlert, description: option.warning) { respond(option) }
          }
        } label: { WebButtonLabel(icon: .ellipsis) }
        .buttonStyle(.web(.outline, size: .iconSm)).accessibilityLabel("More approval options")
      }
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
}

/// ChildThreadApprovals.tsx: a subagent's approval, answered from the thread that started it.
/// Its thread is followed only while this is on screen.
struct ChildRequestView: View {
  let request: ChildRequest
  let parent: ThreadModel
  let open: (String) -> Void
  @State private var child: ThreadModel?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(4)) {
        Text("Approval needed from").textStyle(.xs, .medium)
        Button(request.title) { open(request.threadId) }.buttonStyle(.webInline()).textStyle(.xs, .medium).lineLimit(1)
      }
      if let child {
        ForEach(child.pendingRequests) { pending in
          if case .approval(let approval) = pending.kind {
            ApprovalDetail(approval: approval)
            ForEach([approval.appName, approval.reason, approval.overrideExplanation].compactMap { $0 }, id: \.self) {
              Text($0).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            }
            if pending.gone {
              Text("Provider process is gone. Interrupt or restart the child thread to respond.").textStyle(.xs).foregroundStyle(Theme.warning)
            } else {
              HStack(spacing: Zoom.px(8)) { ApprovalActions(id: pending.id, approval: approval, thread: child) }
            }
          }
        }
        if let error = child.error { Text(error).textStyle(.xs).foregroundStyle(Theme.destructive) }
      }
    }
    .padding(Zoom.px(13)).frame(maxWidth: .infinity, alignment: .leading)
    .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
    .frame(maxWidth: Theme.chatContentMaxWidth).padding(.horizontal, Zoom.px(16))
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
