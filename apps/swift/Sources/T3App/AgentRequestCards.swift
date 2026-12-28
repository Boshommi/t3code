import SwiftUI
import T3Core
import T3Net

/// Why an agent's card could not be answered. The error carries a reason; its words live in
/// packages/contracts/src/{secretRequest,agentFeedback}.ts. Anything unknown stays generic, so
/// no error can repeat what was typed.
enum AgentRequestFailure {
  static let secret = [
    "load_failed": "Could not load the secret request.",
    "not_found": "This secret request no longer exists.",
    "already_answered": "This secret request was already answered.",
    "fields_mismatch": "This request asks for different values. Update the app and try again.",
    "agent_stopped": "The agent that asked has stopped, so this secret can't be used.",
    "store_failed": "Could not store the secret.",
    "reference_unreadable": "Could not read the secret from the secret provider. Unlock it and try again, or enter the value.",
    "record_failed": "Saved the secret, but could not update the request.",
  ]
  static let feedback = [
    "load_failed": "Could not load the feedback report.",
    "not_found": "This feedback report no longer exists.",
    "already_answered": "This feedback report was already answered.",
    "feedback_off": "Agent feedback is off, so this report was not sent.",
    "record_failed": "Could not record your answer.",
  ]

  static func message(_ error: Error, _ reasons: [String: String], fallback: String) -> String {
    guard case RpcError.failure(let cause) = error else { return fallback }
    return find(cause, reasons) ?? fallback
  }

  private static func find(_ json: JSON, _ reasons: [String: String]) -> String? {
    if json["_tag"]?.string == "EnvironmentAuthorizationError" { return "This session may not answer this request." }
    if let reason = json["reason"]?.string, let message = reasons[reason] { return message }
    for child in json.array ?? json.object.map({ Array($0.values) }) ?? [] {
      if let found = find(child, reasons) { return found }
    }
    return nil
  }
}

/// SecretRequestCard.tsx: the reader types a value the agent asked for, or names where a
/// password manager keeps it. Typed values live in this view and nowhere else.
struct SecretRequestCard: View {
  let threadId: String
  let itemId: String
  let request: SecretRequest
  let sources: [AnswerSecretSource]
  @Environment(\.rpcConnection) private var connection
  @State private var values: [String: String] = [:]
  @State private var shown: Set<String> = []
  @State private var source: AnswerSecretSource?
  @State private var reference = ""
  @State private var sending = false
  @State private var error: String?

  /// A reference stands for one value, and the server takes it only from who manages providers.
  private var offered: [AnswerSecretSource] {
    request.hasFields || !SessionScopes.shared.allows("providers:manage", on: connection) ? [] : sources
  }

  private var badReference: Bool { !reference.isEmpty && !AnswerSecretSource.isReference(reference) }

  private var answer: JSON? {
    if let source { return AnswerSecretSource.isReference(reference) ? TimelinePayload.secretReference(provider: source.id, reference: reference) : nil }
    return TimelinePayload.savedSecret(request.inputs, values: values)
  }

  var body: some View {
    RequestCardSurface(icon: "key", title: request.label, trailing: request.privacyLabel, tint: Theme.info) {
      if !request.reason.isEmpty { Text(MarkdownCache.inline(request.reason)).fixedSize(horizontal: false, vertical: true) }
      if let page = request.page { Link(page.host ?? page.absoluteString, destination: page).help(page.absoluteString) }
      if !offered.isEmpty {
        Picker("Answer with", selection: $source) {
          Text("Type it here").tag(AnswerSecretSource?.none)
          ForEach(offered) { Text($0.label).tag(AnswerSecretSource?.some($0)) }
        }
        .fixedSize()
      }
      if let source {
        TextField("\(source.label) reference", text: $reference, prompt: Text(AnswerSecretSource.placeholder))
          .textFieldStyle(.roundedBorder).font(Theme.Text.mono).onSubmit(send)
        if badReference { Text(AnswerSecretSource.invalid).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      } else {
        ForEach(request.inputs) { field($0) }
      }
      Label(request.privacyNote, systemImage: "lock").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      if let error { Text(error).foregroundStyle(Theme.error) }
      HStack(spacing: Zoom.px(8)) {
        Button("Save securely", action: send).buttonStyle(.borderedProminent).disabled(answer == nil)
        Button("Decline") { submit(TimelinePayload.decline) }.buttonStyle(.bordered)
        if sending { ProgressView().controlSize(.small) }
      }
    }
    .disabled(sending)
  }

  private func field(_ input: SecretRequest.Input) -> some View {
    let text = Binding(get: { values[input.key] ?? "" }, set: { values[input.key] = $0 })
    let visible = !input.secret || shown.contains(input.key)
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if request.hasFields { Text(input.label).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground) }
      HStack(spacing: Zoom.px(6)) {
        Group {
          if visible {
            TextField(input.label, text: text, prompt: Text(input.placeholder)).autocorrectionDisabled()
          } else {
            SecureField(input.label, text: text, prompt: Text(input.placeholder))
          }
        }
        .labelsHidden().textFieldStyle(.roundedBorder).onSubmit(send)
        if input.secret {
          Button {
            if shown.remove(input.key) == nil { shown.insert(input.key) }
          } label: {
            Image(systemName: visible ? "eye.slash" : "eye").frame(width: Zoom.px(20))
          }
          .buttonStyle(.borderless)
          .help(visible ? "Hide" : "Show")
          .accessibilityLabel("\(visible ? "Hide" : "Show") \(input.label)")
        }
      }
    }
  }

  private func send() {
    if let answer { submit(answer) }
  }

  private func submit(_ answer: JSON) {
    guard let connection, !sending else { return }
    let typed = values
    (sending, error, values) = (true, nil, [:])
    Task {
      do {
        _ = try await connection.call(
          "secrets.answerRequest", payload: TimelinePayload.secretAnswer(threadId: threadId, itemId: itemId, answer: answer))
      } catch {
        values = typed
        self.error = AgentRequestFailure.message(
          error, AgentRequestFailure.secret, fallback: "Could not answer the request. Try again.")
      }
      sending = false
    }
  }
}

/// FeedbackRequestCard.tsx: everything a report would send, before it is sent.
struct FeedbackRequestCard: View {
  let threadId: String
  let itemId: String
  let item: JSON
  @Environment(\.rpcConnection) private var connection
  @State private var includesConversation = false
  @State private var sending = false
  @State private var error: String?

  private static let kinds = [
    "bug": "Bug", "confusing": "Confusing", "missing_capability": "Missing capability", "wrong_docs": "Wrong docs",
  ]

  var body: some View {
    let preview = item["preview"] ?? .null
    let conversation = item["conversationTrace"]
    let trace = includesConversation ? conversation : preview["trace"]
    RequestCardSurface(icon: "paperplane", title: "Send this report to the T3 team?", tint: Theme.info) {
      Text("This is everything that leaves your machine. Nothing is sent unless you press Send.")
        .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(6)) {
        row("Kind", Self.kinds[preview["kind"]?.string ?? ""] ?? "Other")
        row("About", preview["subject"]?.string)
        row("Expected", preview["expected"]?.string)
        row("Happened", preview["actual"]?.string)
        row("Did instead", preview["workaround"]?.string)
      }
      .textSelection(.enabled)
      if conversation?.object != nil { Toggle("Include the conversation", isOn: $includesConversation).toggleStyle(.checkbox) }
      if let trace, trace.object != nil {
        DisclosureGroup("\(includesConversation ? "Conversation" : "Outline") of \(trace["turns"]?.int ?? 0) recent turns") {
          ScrollView {
            Text(Self.outline(trace)).font(Theme.Text.mono).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(8))
          }
          .frame(maxHeight: Zoom.px(220))
        }
      }
      if let error { Text(error).foregroundStyle(Theme.error) }
      HStack(spacing: Zoom.px(8)) {
        Button("Send") { answer(true) }.buttonStyle(.borderedProminent)
        Button("Don't send") { answer(false) }.buttonStyle(.bordered)
        if sending { ProgressView().controlSize(.small) }
      }
    }
    .disabled(sending)
  }

  @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
    if let value, !value.isEmpty {
      GridRow {
        Text(label).foregroundStyle(Theme.mutedForeground).gridColumnAlignment(.leading)
        Text(value).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  static func outline(_ trace: JSON) -> String {
    (trace["entries"]?.array ?? []).map { entry in
      let parts = [
        "Turn \(entry["turn"]?.int ?? 0)", entry["tool"]?.string ?? entry["type"]?.string, entry["outcome"]?.string,
        entry["durationMs"]?.number.map { "\(JSON.format(($0 / 100).rounded() / 10))s" },
        entry["length"]?.int.map { "\($0) characters" },
      ]
      return parts.compactMap { $0 }.joined(separator: " · ") + (entry["text"]?.string.map { "\n\($0)" } ?? "")
    }.joined(separator: "\n")
  }

  private func answer(_ send: Bool) {
    guard let connection else { return }
    (sending, error) = (true, nil)
    Task {
      do {
        _ = try await connection.call(
          "agentFeedback.answerRequest",
          payload: TimelinePayload.feedbackAnswer(
            threadId: threadId, itemId: itemId, send: send, includeConversation: send && includesConversation))
      } catch {
        self.error = AgentRequestFailure.message(
          error, AgentRequestFailure.feedback, fallback: "Could not send your answer. Try again.")
      }
      sending = false
    }
  }
}

/// A link or move an agent asked for. Granting either means choosing a machine and its access,
/// which this app has no picker for, so the card says where to do it and offers the way out.
struct MachineRequestCard: View {
  let threadId: String
  let itemId: String
  let item: JSON
  @Environment(\.rpcConnection) private var connection
  @State private var sending = false
  @State private var error: String?

  private var isLink: Bool { item["type"]?.string == "link_request" }

  private var title: String {
    // Beside a `url`, the label is whatever answered there, so only the address is shown.
    let target = item["url"]?.string ?? item["label"]?.string
    return isLink
      ? "Link \(target ?? "a machine") to this environment" : "Move this thread to \(item["label"]?.string ?? "another machine")"
  }

  var body: some View {
    RequestCardSurface(icon: isLink ? "link" : "arrow.right.arrow.left", title: title, tint: Theme.info) {
      if let reason = item["reason"]?.string ?? item["continuationPrompt"]?.string, !reason.isEmpty {
        Text(reason).fixedSize(horizontal: false, vertical: true)
      }
      Text("Open this thread in the T3 Code web or desktop app to choose the machine\(isLink ? " and its access" : "").")
        .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      if let error { Text(error).foregroundStyle(Theme.error) }
      if SessionScopes.shared.allows(isLink ? "access:write" : "orchestration:operate", on: connection) {
        Button(isLink ? "Decline" : "Not now", action: decline).buttonStyle(.bordered).disabled(sending)
      } else {
        Text(
          isLink
            ? "Only a session that manages access here can answer this."
            : "Only someone who can run agents on this machine can move it or decline."
        )
        .foregroundStyle(Theme.mutedForeground)
      }
    }
  }

  private func decline() {
    guard let connection else { return }
    (sending, error) = (true, nil)
    Task {
      do {
        _ = isLink
          ? try await connection.call(
            "peerLinks.answerRequest",
            payload: TimelinePayload.secretAnswer(threadId: threadId, itemId: itemId, answer: TimelinePayload.decline))
          : try await connection.call(
            "threadHandoff.cancel", payload: TimelinePayload.declineHandoff(threadId: threadId, itemId: itemId))
      } catch {
        self.error = "Could not answer the request. Try again."
      }
      sending = false
    }
  }
}
