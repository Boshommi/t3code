import AppKit
import SwiftUI
import T3Core

/// usePendingThreadRequests.ts: the reader's way through the questions of one request.
@MainActor @Observable final class QuestionFlow {
  let request: PendingRequest
  let questions: [UserInputQuestion]
  let thread: ThreadModel
  private(set) var index = 0
  private(set) var drafts: [String: UserInputQuestion.Draft] = [:]
  private(set) var sending = false
  @ObservationIgnored private var advancing: Task<Void, Never>?
  @ObservationIgnored private var monitor: Any?

  init?(request: PendingRequest, thread: ThreadModel) {
    guard case .input(let questions) = request.kind, !questions.isEmpty else { return nil }
    (self.request, self.questions, self.thread) = (request, questions, thread)
  }

  var question: UserInputQuestion { questions[min(index, questions.count - 1)] }
  var isLast: Bool { index >= questions.count - 1 }
  var enabled: Bool { !request.gone && !sending }
  var canAdvance: Bool {
    guard enabled else { return false }
    return isLast ? UserInputQuestion.answers(questions, drafts) != nil : question.required == false || question.answer(drafts[question.id]) != nil
  }

  /// The reader's own words, which the composer types while the question is open.
  var custom: String {
    get { drafts[question.id]?.custom ?? question.initialAnswer ?? "" }
    set {
      guard newValue != custom else { return }
      advancing?.cancel()
      drafts[question.id] = question.typing(newValue, in: drafts[question.id])
    }
  }

  var placeholder: String {
    !question.allowCustomAnswer ? "Choose an option above"
      : question.options.isEmpty ? "Type your answer" : "Type your own answer, or leave this blank to use the selected option"
  }

  func isSelected(_ option: UserInputQuestion.Option) -> Bool { question.isSelected(option.value, in: drafts[question.id]) }

  func pick(_ value: String) {
    guard enabled else { return }
    drafts[question.id] = question.toggling(value, in: drafts[question.id])
    guard !question.multiSelect else { return }
    advancing?.cancel()
    // Long enough to see which option was taken.
    advancing = Task {
      try? await Task.sleep(for: .milliseconds(200))
      if !Task.isCancelled { advance() }
    }
  }

  func advance() {
    advancing?.cancel()
    guard canAdvance else { return }
    guard isLast else {
      index += 1
      return
    }
    guard let answers = UserInputQuestion.answers(questions, drafts) else { return }
    sending = true
    Task {
      await thread.answer(request: request.id, answers: answers)
      sending = false
    }
  }

  func back() {
    advancing?.cancel()
    index = max(0, index - 1)
  }

  func dismiss() {
    advancing?.cancel()
    sending = true
    Task {
      await thread.dismiss(request: request.id)
      sending = false
    }
  }

  // MARK: Number keys

  private static let codes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

  /// 1–9 while nothing is being typed, and ⌥ or ⌃ with them from the composer.
  func listen() {
    stop()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let typing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
      guard let number = Self.codes[event.keyCode], typing ? held == .option || held == .control : held == [],
        NSApp.keyWindow is NSPanel == false, NSApp.keyWindow?.attachedSheet == nil
      else { return event }
      return MainActor.assumeIsolated { self?.take(number, repeating: event.isARepeat) == true } ? nil : event
    }
  }

  /// A thread and the one open beside it can both ask; the focused side answers.
  private func take(_ number: Int, repeating: Bool) -> Bool {
    guard thread.beside == SideComposerFocus.shared.focused, enabled, let option = question.options[safe: number - 1] else { return false }
    if !repeating { pick(option.value) }
    return true
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

/// ComposerPendingUserInputPanel.tsx: the question on the composer's top edge. Its own answer is typed in the composer.
struct QuestionPanel: View {
  let flow: QuestionFlow
  /// In front of the option numbers while the composer has the focus.
  var modifier = ""
  @State private var collapsed: String?

  var body: some View {
    let question = flow.question
    let open = collapsed != question.id
    VStack(spacing: 0) {
      header(question, open: open)
      if open {
        WebHugHeight(limit: Zoom.px(384)) {
          ScrollView { content(question) }.scrollBounceBehavior(.basedOnSize)
        }
        .id(question.id)
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Question")
  }

  private func header(_ question: UserInputQuestion, open: Bool) -> some View {
    HStack(spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(4)) {
        Text(question.header).foregroundStyle(Theme.mutedForeground).layoutPriority(1)
        if !open {
          Circle().fill(Theme.mutedForeground.opacity(0.5)).frame(width: Zoom.px(3), height: Zoom.px(3)).padding(.horizontal, Zoom.px(2))
          Text(question.question).foregroundStyle(Theme.secondaryLabel)
        }
      }
      .lineLimit(1).padding(.leading, Zoom.px(6))
      Spacer(minLength: 0)
      if flow.questions.count > 1 {
        Text("\(flow.index + 1)/\(flow.questions.count)").fontWeight(.medium).monospacedDigit()
          .foregroundStyle(Theme.mutedForeground).frame(minWidth: Zoom.px(24))
      }
      Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(open ? 0 : 180))
        .frame(width: Zoom.px(24), height: Zoom.px(24))
      if flow.request.dismissible {
        WebButton(icon: .x, label: "Dismiss question without answering", variant: .ghost, size: .iconXs) { flow.dismiss() }
          .disabled(flow.sending)
      }
    }
    .textStyle(.xs)
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(6))
    .contentShape(Rectangle())
    .onTapGesture { collapsed = open ? question.id : nil }
    .help(open ? "Hide the question and its options" : "Show the question and its options")
    .accessibilityAction(named: open ? "Hide the question and its options" : "Show the question and its options") {
      collapsed = open ? question.id : nil
    }
  }

  private func content(_ question: UserInputQuestion) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Group {
        if MarkdownCache.blocks(question.question).count > 1 {
          MarkdownView(text: question.question)
        } else {
          Text(MarkdownCache.inline(question.question)).textStyle(TextStyle(size: 14, lineHeight: 14 * TextStyle.relaxed))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .foregroundStyle(Theme.foreground.opacity(0.85)).textSelection(.enabled)
        .padding(.top, Zoom.px(2)).padding(.horizontal, Zoom.px(6))
        .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(question.options.enumerated()), id: \.element.id) { offset, option in
          QuestionOption(
            option: option, multiple: question.multiSelect, selected: flow.isSelected(option),
            shortcut: offset < 9 ? "\(modifier)\(offset + 1)" : nil
          ) { flow.pick(option.value) }
        }
      }
      .disabled(!flow.enabled)
      .padding(.top, Zoom.px(6))
      if flow.request.gone {
        Text("Provider process is gone. Interrupt or restart the run to respond.").textStyle(.xs)
          .foregroundStyle(Theme.warningForeground).padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(4))
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(4))
  }
}

private struct QuestionOption: View {
  let option: UserInputQuestion.Option
  let multiple: Bool
  let selected: Bool
  let shortcut: String?
  let pick: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: pick) {
        HStack(alignment: .top, spacing: Zoom.px(10)) {
          Group { if multiple { WebCheckboxMark(isOn: selected) } else { WebRadioMark(isOn: selected) } }
            .frame(height: Zoom.px(20))
          VStack(alignment: .leading, spacing: Zoom.px(2)) {
            Text(option.label).textStyle(.sm, .medium)
            if !option.description.isEmpty, option.description != option.label {
              Text(option.description).textStyle(.xs2).foregroundStyle(Theme.secondaryLabel)
            }
          }
          .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          if let shortcut { WebKbd(shortcut).frame(minWidth: Zoom.px(24), minHeight: Zoom.px(20), alignment: .trailing) }
        }
        .foregroundStyle(Theme.foreground.opacity(selected ? 1 : 0.7))
        .padding(.leading, Zoom.px(6)).padding(.vertical, Zoom.px(6))
        .background(hovering && !selected && enabled ? Theme.muted.opacity(0.3) : .clear, in: rounded(Zoom.px(6)))
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
      .onHover { hovering = $0 }
      .opacity(enabled ? 1 : 0.5)
      .accessibilityAddTraits(selected ? .isSelected : [])
      if !option.preview.isEmpty {
        MarkdownView(text: option.preview, prose: .xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.foreground.opacity(0.7))
          .padding(.leading, Zoom.px(32)).padding(.trailing, Zoom.px(8)).padding(.bottom, Zoom.px(6))
      }
    }
  }
}

/// ComposerPrimaryActions.tsx with a question open: back, submit or next.
struct QuestionActions<Between: View>: View {
  let flow: QuestionFlow
  var connected = true
  /// Sits right before the primary button, as dictation does.
  @ViewBuilder let between: Between

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      if flow.index > 0 {
        WebButton(icon: .chevronLeft, label: "Previous question", variant: .outline, size: .iconSm) { flow.back() }
          .disabled(flow.sending)
      }
      between
      Button { flow.advance() } label: {
        Text(flow.sending ? "Submitting..." : flow.isLast ? "Submit" : "Next")
      }
      .buttonStyle(ComposerPillStyle())
      .disabled(!flow.canAdvance || !connected)
    }
  }
}

/// `messageActionPillClassName`.
struct ComposerPillStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }

  private struct Look: View {
    let configuration: Configuration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      configuration.label
        .textStyle(.sm, .medium).lineLimit(1).fixedSize()
        .foregroundStyle(Theme.messageActionForeground)
        .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(28))
        .background(hovering ? Theme.messageActionHover : Theme.messageAction, in: Capsule())
        .contentShape(Capsule())
        .compositingGroup().opacity(enabled ? 1 : 0.64)
        .onHover { hovering = $0 }
    }
  }
}

/// A subagent's question, answered from the thread that started it, where the composer is not its own.
struct QuestionCard: View {
  @State private var flow: QuestionFlow

  init(flow: QuestionFlow) { _flow = State(initialValue: flow) }

  var body: some View {
    @Bindable var flow = flow
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      QuestionPanel(flow: flow)
      HStack(spacing: Zoom.px(8)) {
        if flow.question.allowCustomAnswer { WebInput(flow.placeholder, text: $flow.custom).onSubmit { flow.advance() } } else { Spacer(minLength: 0) }
        QuestionActions(flow: flow) {}
      }
      .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
    }
  }
}
