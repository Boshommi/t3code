import SwiftUI
import T3Core

/// PullRequestMarkdownTextarea.tsx: a text area that completes `@user` and `#123` from the host.
struct PullRequestTextBox: View {
  let model: PullRequestModel
  let placeholder: String
  @Binding var text: String
  var size = WebTextArea.Size.default
  var rows: Int?
  var autofocus = false
  var submit: () -> Void = {}
  @State private var caret: Int?
  @State private var trigger: PullRequestTrigger?
  /// Set after Escape, and after inserting before punctuation, where the caret still sits on a trigger.
  @State private var dismissed: PullRequestTrigger?
  @State private var options: JSON = .null
  /// The sigil `options` answers.
  @State private var answered = ""
  @State private var failed = false
  @State private var highlighted = 0

  private var completions: [(token: String, title: String)] {
    guard let trigger, answered == trigger.sigil else { return [] }
    return trigger.completions(options)
  }

  private var isOpen: Bool { trigger != nil && trigger != dismissed }

  var body: some View {
    WebTextArea(placeholder, text: $text, size: size, rows: rows, onSubmit: submit)
      .environment(\.webTextCompletion, WebTextCompletion(caret: $caret, command: command))
      .environment(\.webTextAutofocus, autofocus)
      .webPopover(
        isPresented: Binding { isOpen } set: { if !$0 { dismissed = trigger } }, align: .start, width: trigger?.sigil == "@" ? 256 : 320,
        padding: .compact, takesKeys: false
      ) { list }
      .onChange(of: text) { detect() }
      .onChange(of: caret) { detect() }
      .task(id: trigger.map { $0.sigil + $0.query }) { await search() }
  }

  private var list: some View {
    let completions = completions
    return VStack(alignment: .leading, spacing: 0) {
      if completions.isEmpty {
        let people = trigger?.sigil == "@"
        Text(
          failed
            ? people ? "Couldn't search users on the host" : "Couldn't search the host"
            : answered != trigger?.sigil
              ? people ? "Searching users..." : "Searching..." : people ? "No matching users" : "No matching issues or change requests"
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
      }
      ForEach(Array(completions.enumerated()), id: \.element.token) { index, item in
        Button { insert(item.token) } label: {
          HStack(spacing: Zoom.px(8)) {
            if trigger?.sigil == "@" {
              let actor = options["authors"]?.array?.first { "@\($0["login"]?.string ?? "")" == item.token }
              PullRequestAvatar(actor: actor, size: 20)
              Text(item.token.dropFirst()).fontWeight(.medium).lineLimit(1)
            } else {
              Text(item.token).fontWeight(.medium).monospacedDigit().fixedSize()
            }
            Text(item.title).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            Spacer(minLength: 0)
          }
          .textStyle(.sm)
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
          .background(index == highlighted ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .onHover { if $0 { highlighted = index } }
        .accessibilityAddTraits(index == highlighted ? .isSelected : [])
      }
    }
    .padding(.horizontal, completions.isEmpty ? 0 : Zoom.px(-6))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func command(_ selector: Selector) -> Bool {
    guard isOpen else { return false }
    let completions = completions
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      dismissed = trigger
      return true
    case _ where completions.isEmpty: return false
    case #selector(NSResponder.moveDown(_:)): highlighted = (highlighted + 1) % completions.count
    case #selector(NSResponder.moveUp(_:)): highlighted = (highlighted - 1 + completions.count) % completions.count
    case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
      insert(completions[min(highlighted, completions.count - 1)].token)
    default: return false
    }
    return true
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
    failed = false
    if answered != trigger.sigil { options = .null }
    if !trigger.query.isEmpty, answered == trigger.sigil { try? await Task.sleep(for: .milliseconds(200)) }
    guard !Task.isCancelled else { return }
    let query = answered == trigger.sigil ? trigger.query : ""
    let payload = PullRequestRef.filterOptions(
      kind: trigger.sigil == "@" ? "authors" : "references", projectIds: [model.ref.projectId], host: model.ref.host,
      query: query, sigil: trigger.sigil == "@" ? nil : trigger.sigil)
    do {
      let result = try await model.connection.pullRequests("filterOptions", payload)
      guard !Task.isCancelled else { return }
      (options, answered) = (result, trigger.sigil)
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }

  private func insert(_ token: String) {
    guard let trigger else { return }
    let result = trigger.inserting(token, into: text)
    caret = result.cursor
    text = result.text
    dismissed = PullRequestTrigger.detect(result.text, cursor: result.cursor, sigils: model.completionSigils)
    self.trigger = dismissed
  }
}
