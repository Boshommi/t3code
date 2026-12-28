import SwiftUI
import T3Core

/// A pull request composer: Markdown text with `@user` and `#123` completion
/// from the host (PullRequestMarkdownTextarea.tsx).
struct PullRequestTextBox: View {
  let model: PullRequestModel
  let placeholder: String
  @Binding var text: String
  var minHeight: CGFloat = 80
  var focusOnAppear = false
  var submit: () -> Void = {}
  @State private var selection: TextSelection?
  @State private var trigger: PullRequestTrigger?
  /// Set after inserting before punctuation, where the caret still sits on a trigger.
  @State private var dismissed: PullRequestTrigger?
  @State private var options: JSON = .null
  /// The sigil `options` answers.
  @State private var answered = ""
  @State private var highlighted = 0
  @FocusState private var focused: Bool

  private var completions: [(token: String, title: String)] {
    guard focused, let trigger, trigger != dismissed, answered == trigger.sigil else { return [] }
    return trigger.completions(options)
  }

  var body: some View {
    let completions = completions
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      TextEditor(text: $text, selection: $selection)
        .font(.ui(.body))
        .focused($focused)
        .scrollContentBackground(.hidden)
        .padding(Zoom.px(4))
        .frame(minHeight: Zoom.px(minHeight), maxHeight: Zoom.px(240))
        .fixedSize(horizontal: false, vertical: true)
        .background(alignment: .topLeading) {
          if text.isEmpty {
            Text(placeholder).foregroundStyle(.tertiary).font(.ui(.body))
              .padding(.horizontal, Zoom.px(9)).padding(.vertical, Zoom.px(4)).allowsHitTesting(false)
          }
        }
        .overlay { RoundedRectangle(cornerRadius: Zoom.px(6)).stroke(focused ? Theme.primary.opacity(0.6) : Theme.border) }
        .accessibilityLabel(placeholder)
        .onKeyPress(.downArrow) { move(1, completions.count) }
        .onKeyPress(.upArrow) { move(-1, completions.count) }
        .onKeyPress(.tab) { accept(completions) }
        .onKeyPress(.escape) {
          guard !completions.isEmpty else { return .ignored }
          dismissed = trigger
          return .handled
        }
        .onKeyPress(.return, phases: .down) { press in
          if press.modifiers.contains(.command) {
            submit()
            return .handled
          }
          return press.modifiers.isEmpty ? accept(completions) : .ignored
        }
      if !completions.isEmpty { suggestions(completions) }
    }
    .onChange(of: text) { detect() }
    .onChange(of: selection) { detect() }
    .onAppear { if focusOnAppear { focused = true } }
    .task(id: trigger.map { $0.sigil + $0.query }) { await search() }
  }

  private func suggestions(_ completions: [(token: String, title: String)]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(completions.enumerated()), id: \.element.token) { index, item in
        Button { insert(item.token) } label: {
          HStack(spacing: Zoom.px(6)) {
            Text(item.token).fontWeight(.medium)
            Text(item.title).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
          }
          .font(.ui(.callout))
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
          .background(index == highlighted ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == highlighted ? .isSelected : [])
      }
    }
    .padding(Zoom.px(4))
    .background(.background, in: RoundedRectangle(cornerRadius: Zoom.px(6)))
    .overlay { RoundedRectangle(cornerRadius: Zoom.px(6)).stroke(Theme.border) }
  }

  private var caret: Int? {
    guard case .selection(let range)? = selection?.indices, range.isEmpty, range.lowerBound <= text.endIndex else { return nil }
    return text.utf16.distance(from: text.startIndex, to: range.lowerBound)
  }

  private func detect() {
    let found = caret.flatMap { PullRequestTrigger.detect(text, cursor: $0, sigils: model.completionSigils) }
    if found != trigger {
      trigger = found
      highlighted = 0
    }
    if found != dismissed { dismissed = nil }
  }

  /// The unsearched list answers at once and narrows here; a pause in typing asks the host.
  private func search() async {
    guard let trigger else { return }
    if answered != trigger.sigil { options = .null }
    if !trigger.query.isEmpty, answered == trigger.sigil { try? await Task.sleep(for: .milliseconds(200)) }
    guard !Task.isCancelled else { return }
    let query = answered == trigger.sigil ? trigger.query : ""
    let payload = PullRequestRef.filterOptions(
      kind: trigger.sigil == "@" ? "authors" : "references", projectIds: [model.ref.projectId], host: model.ref.host,
      query: query, sigil: trigger.sigil == "@" ? nil : trigger.sigil)
    guard let result = try? await model.connection.call("pullRequests.filterOptions", payload: payload), !Task.isCancelled
    else { return }
    options = result
    answered = trigger.sigil
  }

  private func move(_ offset: Int, _ count: Int) -> KeyPress.Result {
    guard count > 0 else { return .ignored }
    highlighted = (highlighted + offset + count) % count
    return .handled
  }

  private func accept(_ completions: [(token: String, title: String)]) -> KeyPress.Result {
    guard completions.indices.contains(highlighted) else { return .ignored }
    insert(completions[highlighted].token)
    return .handled
  }

  private func insert(_ token: String) {
    guard let trigger else { return }
    let result = trigger.inserting(token, into: text)
    text = result.text
    let index = String.Index(utf16Offset: result.cursor, in: text)
    selection = TextSelection(insertionPoint: index)
    focused = true
    dismissed = PullRequestTrigger.detect(text, cursor: result.cursor, sigils: model.completionSigils)
    self.trigger = dismissed
  }
}

/// A button that asks once more in place before it runs (useInlineActionConfirm.ts).
struct ConfirmButton: View {
  let title: String
  var confirmTitle: String?
  var prominent = false
  let action: () -> Void
  @State private var armed = false

  init(_ title: String, confirm: String? = nil, prominent: Bool = false, action: @escaping () -> Void) {
    self.title = title
    confirmTitle = confirm
    self.prominent = prominent
    self.action = action
  }

  var body: some View {
    Group {
      if prominent || armed { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }
    .task(id: armed) {
      guard armed else { return }
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { armed = false }
    }
  }

  private var button: some View {
    Button(armed ? confirmTitle ?? "Confirm?" : title) {
      if armed {
        armed = false
        action()
      } else {
        armed = true
      }
    }
  }
}
