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
  /// Number keys pick an option here; only one card may listen.
  var takesKeys = false

  var body: some View {
    switch request.kind {
    case .approval(let approval):
      ApprovalCard(id: request.id, approval: approval, gone: request.gone, thread: thread)
    case .input(let questions):
      QuestionCard(request: request, questions: questions, thread: thread, takesKeys: takesKeys)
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

/// ComposerPendingUserInputPanel.tsx: one question at a time, its options as rows led by the
/// number key that picks them.
struct QuestionCard: View {
  let request: PendingRequest
  let questions: [UserInputQuestion]
  let thread: ThreadModel
  var takesKeys = false
  @State private var index = 0
  @State private var drafts: [String: UserInputQuestion.Draft] = [:]
  @State private var sending = false
  @State private var keys = NumberKeys()

  private var question: UserInputQuestion? { questions.indices.contains(index) ? questions[index] : questions.last }
  private var last: Bool { index >= questions.count - 1 }

  var body: some View {
    RequestCardSurface(
      icon: .messageCircleQuestion, title: question.flatMap { $0.header.isEmpty ? nil : $0.header } ?? "The agent has a question",
      trailing: questions.count > 1 ? "\(index + 1)/\(questions.count)" : "", tint: Theme.info
    ) {
      if let question {
        Text(MarkdownCache.inline(question.question)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if request.gone {
          GoneNote()
        } else {
          form(question)
          footer(question)
        }
      }
    }
    .disabled(sending)
    .onAppear { listen() }
    .onChange(of: takesKeys) { listen() }
    .onDisappear { keys.stop() }
  }

  private func form(_ question: UserInputQuestion) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if question.multiSelect, !question.options.isEmpty {
        Text(question.minSelections.map { "Choose at least \($0)" } ?? "Choose any that apply")
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      ForEach(Array(question.options.enumerated()), id: \.element.id) { offset, option in
        OptionRow(
          number: offset < 9 ? offset + 1 : nil, option: option, multiple: question.multiSelect,
          selected: question.isSelected(option.value, in: drafts[question.id])
        ) { pick(option.value) }
      }
      if question.allowCustomAnswer {
        TextField(
          question.options.isEmpty ? "Your answer" : "Or type an answer",
          text: Binding(
            get: { drafts[question.id]?.custom ?? question.initialAnswer ?? "" },
            set: { drafts[question.id] = question.typing($0, in: drafts[question.id]) }), axis: .vertical
        )
        .textFieldStyle(.roundedBorder).lineLimit(1...5)
        .onSubmit { advance() }
      }
    }
  }

  private func footer(_ question: UserInputQuestion) -> some View {
    HStack(spacing: Zoom.px(8)) {
      if index > 0 { Button("Back") { index -= 1 }.buttonStyle(.bordered) }
      Button(last ? "Submit" : "Next") { advance() }
        .buttonStyle(.borderedProminent)
        .disabled(last ? UserInputQuestion.answers(questions, drafts) == nil : !answered(question))
      if request.dismissible {
        Button("Dismiss") {
          sending = true
          Task {
            await thread.dismiss(request: request.id)
            sending = false
          }
        }
        .buttonStyle(.bordered)
      }
      if sending { ProgressView().controlSize(.small) }
    }
  }

  private func answered(_ question: UserInputQuestion) -> Bool {
    question.required == false || question.answer(drafts[question.id]) != nil
  }

  private func pick(_ value: String) {
    guard let question, !request.gone, !sending else { return }
    drafts[question.id] = question.toggling(value, in: drafts[question.id])
    guard !question.multiSelect, !last else { return }
    let shown = index
    // Long enough to see which option was taken.
    Task {
      try? await Task.sleep(for: .milliseconds(200))
      if index == shown { index += 1 }
    }
  }

  private func advance() {
    guard let question, answered(question), !sending else { return }
    guard last else { return index += 1 }
    guard let answers = UserInputQuestion.answers(questions, drafts) else { return }
    sending = true
    Task {
      await thread.answer(request: request.id, answers: answers)
      sending = false
    }
  }

  private func listen() {
    keys.stop()
    guard takesKeys, !request.gone else { return }
    keys.start { number in
      // A thread and the one open beside it can both ask; the focused side answers.
      guard thread.beside == SideComposerFocus.shared.focused, let question, question.options.indices.contains(number - 1) else { return false }
      pick(question.options[number - 1].value)
      return true
    }
  }
}

private struct OptionRow: View {
  let number: Int?
  let option: UserInputQuestion.Option
  let multiple: Bool
  let selected: Bool
  let pick: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: pick) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(10)) {
        Text(number.map(String.init) ?? "·").font(.scaled(11, weight: .medium, design: .monospaced))
          .foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground)
          .frame(width: Zoom.px(20), height: Zoom.px(20))
          .background(Theme.muted, in: RoundedRectangle(cornerRadius: Zoom.px(5)))
        VStack(alignment: .leading, spacing: 2) {
          Text(option.label).fontWeight(.medium)
          if !option.description.isEmpty, option.description != option.label {
            Text(option.description).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if selected || multiple {
          Icon(selected ? .check : .square, size: 14)
            .foregroundStyle(selected ? Theme.info : Theme.mutedForeground)
        }
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .background(
        selected ? Theme.info.opacity(0.12) : hovering ? Color.primary.opacity(0.05) : .clear,
        in: RoundedRectangle(cornerRadius: Zoom.px(8)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// 1–9 while nothing is being typed, and ⌥1–⌥9 from the composer.
@MainActor private final class NumberKeys {
  private var monitor: Any?
  private static let codes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

  func start(_ pick: @escaping (Int) -> Bool) {
    stop()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let typing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
      guard let number = Self.codes[event.keyCode], held == (typing ? .option : []), NSApp.keyWindow is NSPanel == false,
        NSApp.keyWindow?.attachedSheet == nil
      else { return event }
      return MainActor.assumeIsolated { pick(number) } ? nil : event
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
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
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(8)) {
        Text("\(request.isApproval ? "Approval" : "Answer") needed from \(request.title)").fontWeight(.medium).lineLimit(1)
        Spacer(minLength: 0)
        Button("Open chat") { open(request.threadId) }.buttonStyle(.link)
      }
      .font(Theme.Text.xs)
      if let child {
        ForEach(child.pendingRequests) { RequestCard(request: $0, thread: child) }
        if let error = child.error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      }
    }
    .padding(Zoom.px(12))
    .background { Color.clear.glass(.composer, radius: Theme.Radius.xl2) }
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
