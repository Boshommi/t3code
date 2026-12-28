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

struct CardError: View {
  let message: String
  init(_ message: String) { self.message = message }

  var body: some View { Text(message).textStyle(.xs).foregroundStyle(Theme.destructive).padding(.horizontal, Zoom.px(4)) }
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
  @State private var explaining = false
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
    RequestCardSurface(icon: .keyRound, title: request.label, tint: Theme.warning) {
      Button { explaining = true } label: {
        HStack(spacing: Zoom.px(6)) {
          Icon(.shieldCheck, size: 14)
          Text(request.privacyLabel).textStyle(.xs).lineLimit(1)
        }
      }
      .buttonStyle(.webInline(.muted))
      .webTooltip(request.privacyNote, side: .top, align: .end)
      .webPopover(isPresented: $explaining, side: .top, align: .end, width: 256, padding: .compact) {
        Text(request.label).textStyle(.sm, .medium)
        Text(request.privacyNote).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
    } content: {
      if !request.reason.isEmpty || request.page != nil {
        Text(reason).textStyle(.sm).foregroundStyle(Theme.mutedForeground).tint(Theme.foreground).padding(.horizontal, Zoom.px(4))
          .webTooltip(request.page?.absoluteString ?? "", side: .bottom)
      }
      if request.hasFields {
        VStack(alignment: .leading, spacing: Zoom.px(8)) { ForEach(request.inputs) { field($0) } }
      }
      HStack(spacing: Zoom.px(6)) {
        if !offered.isEmpty {
          WebSelect(
            "Answer with", selection: $source,
            options: [.init(AnswerSecretSource?.none, "Type it here")] + offered.map { .init(AnswerSecretSource?.some($0), $0.label) })
        }
        if request.hasFields {
          Spacer(minLength: 0)
        } else if source != nil {
          WebInput(AnswerSecretSource.placeholder, text: $reference, mono: true, invalid: badReference).onSubmit(send)
        } else {
          ForEach(request.inputs) { field($0) }
        }
        HStack(spacing: Zoom.px(4)) {
          WebButton("Save securely", action: send).disabled(answer == nil)
          WebButton("Decline", variant: .ghostMuted) { submit(TimelinePayload.decline) }
        }
        .fixedSize()
      }
      if let error = error ?? (source != nil && badReference ? AnswerSecretSource.invalid : nil) { CardError(error) }
    }
    .disabled(sending)
  }

  /// The reason with its page as a link inside it, or after it.
  private var reason: AttributedString {
    var text = AttributedString(request.reason)
    guard let page = request.page else { return text }
    var link = AttributedString("\(page.host ?? page.absoluteString) ↗")
    (link.link, link.underlineStyle, link.foregroundColor) = (page, .single, Theme.foreground)
    link.font = TextStyle.sm.font(.medium)
    if let range = text.range(of: page.absoluteString) {
      text.replaceSubrange(range, with: link)
    } else {
      text += AttributedString(request.reason.isEmpty ? "" : " ") + link
    }
    return text
  }

  private func field(_ input: SecretRequest.Input) -> some View {
    let text = Binding(get: { values[input.key] ?? "" }, set: { values[input.key] = $0 })
    let visible = !input.secret || shown.contains(input.key)
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if request.hasFields {
        Text(input.label).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
      }
      WebInput(input.placeholder, text: text, secure: !visible, invalid: error != nil) {
        if input.secret {
          WebButton(icon: visible ? .eyeOff : .eye, label: "Show \(input.label)", size: .iconXs) {
            if shown.remove(input.key) == nil { shown.insert(input.key) }
          }
        }
      }
      .autocorrectionDisabled().onSubmit(send)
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

  var body: some View {
    let preview = item["preview"] ?? .null
    let conversation = item["conversationTrace"].flatMap { $0.object == nil ? nil : $0 }
    let trace = includesConversation ? conversation : preview["trace"]
    let allowed = SessionScopes.shared.allows("orchestration:operate", on: connection)
    RequestCardSurface(icon: .messageSquare, title: "Send this report to the T3 team?") {
      Text("This is everything that leaves your machine. Nothing is sent unless you press Send.")
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
      if let conversation {
        HStack(spacing: Zoom.px(12)) {
          VStack(alignment: .leading, spacing: 0) {
            Text("Include the conversation").textStyle(.sm).foregroundStyle(Theme.foreground)
            Text("Adds the text of your messages and the agent's replies in the last \(Self.count(Self.textTurns(conversation), "turn")).")
              .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          WebSwitch(isOn: $includesConversation, label: "Include the conversation", size: .sm)
        }
        .padding(.horizontal, Zoom.px(4))
      }
      FeedbackPreview(preview: preview, trace: trace.flatMap { $0.object == nil ? nil : $0 }).padding(.horizontal, Zoom.px(4))
      if let error {
        CardError(error)
      } else if !allowed {
        Text("Only someone who can run agents on this machine can send or decline it.")
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
      }
      HStack(spacing: Zoom.px(4)) {
        Spacer(minLength: 0)
        WebButton("Send") { answer(true) }
        WebButton("Don't send", variant: .ghostMuted) { answer(false) }
      }
      .disabled(!allowed)
    }
    .disabled(sending)
  }

  static func count(_ number: Int, _ noun: String) -> String { number == 1 ? noun : "\(number) \(noun)s" }

  /// The turns the message text spans, counted from the end.
  static func textTurns(_ trace: JSON) -> Int {
    let first = (trace["entries"]?.array ?? []).filter { $0["text"]?.string != nil }.compactMap { $0["turn"]?.int }.min()
    return first.map { (trace["turns"]?.int ?? 0) - $0 + 1 } ?? 0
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

/// What a report says, and the outline of the turns it is about.
struct FeedbackPreview: View {
  let preview: JSON
  let trace: JSON?
  @State private var open = false

  private static let kinds = [
    "bug": "Bug", "confusing": "Confusing", "missing_capability": "Missing capability", "wrong_docs": "Wrong docs",
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(4)) {
        row("Kind", Self.kinds[preview["kind"]?.string ?? ""] ?? "Other")
        row("About", preview["subject"]?.string)
        row("Expected", preview["expected"]?.string)
        row("Happened", preview["actual"]?.string)
        row("Did instead", preview["workaround"]?.string)
      }
      .textSelection(.enabled)
      if let trace {
        Button { open.toggle() } label: {
          HStack(spacing: Zoom.px(4)) {
            Icon(.chevronDown, size: 14)
            Text(Self.summary(trace)).textStyle(.xs)
          }
        }
        .buttonStyle(.webInline(.muted))
        if open {
          ScrollView {
            Text(Self.outline(trace)).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: Zoom.px(320)).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
    if let value, !value.isEmpty {
      GridRow {
        Text(label).textStyle(.sm).foregroundStyle(Theme.mutedForeground).gridColumnAlignment(.leading)
        Text(value).textStyle(.sm).foregroundStyle(Theme.foreground)
      }
    }
  }

  static func summary(_ trace: JSON) -> String {
    let (turns, texts) = (trace["turns"]?.int ?? 0, FeedbackRequestCard.textTurns(trace))
    let text = texts == 0 ? "no message text" : "message text of the last \(FeedbackRequestCard.count(texts, "turn"))"
    return "Outline of \(turns) recent turn\(turns == 1 ? "" : "s"), \(text)\(trace["truncated"]?.bool == true ? ", shortened to fit" : "")"
  }

  static func outline(_ trace: JSON) -> AttributedString {
    (trace["entries"]?.array ?? []).enumerated().reduce(into: AttributedString()) { result, next in
      let (index, entry) = next
      let what =
        entry["type"]?.string == "tool"
        ? [
          entry["tool"]?.string ?? "tool", entry["outcome"]?.string,
          entry["durationMs"]?.number.map { String(format: $0 < 10_000 ? "%.1f s" : "%.0f s", $0 / 1_000) },
        ].compactMap { $0 }.joined(separator: " · ")
        : "\(entry["type"]?.string == "user" ? "You" : "Agent") · \(entry["length"]?.int ?? 0) character\(entry["length"]?.int == 1 ? "" : "s")"
      result += AttributedString("\(index == 0 ? "" : "\n")Turn \(entry["turn"]?.int ?? 0) · \(what)")
      guard let text = entry["text"]?.string else { return }
      var body = AttributedString("\n\(text)")
      body.foregroundColor = Theme.foreground
      result += body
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
    guard isLink else { return "Move this thread to another machine?" }
    // Beside a `url`, the label is whatever answered there, so only the address is shown.
    return "Link \(item["url"]?.string ?? item["label"]?.string ?? "a machine") to this environment"
  }

  private var elsewhere: String {
    "Open this thread in the T3 Code web or desktop app to choose the machine\(isLink ? " and its access" : "")."
  }

  var body: some View {
    if isLink {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          if let reason = item["reason"]?.string, !reason.isEmpty { Text(reason).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
          note(elsewhere)
        }
        answers
      }
      .padding(Zoom.px(17)).frame(maxWidth: .infinity, alignment: .leading)
      .box(Theme.card, border: Theme.border.opacity(0.6), radius: Theme.Radius.xl)
    } else {
      RequestCardSurface(icon: .monitorUp, title: title) {
        note("It moves with its conversation and its code, uncommitted changes included. This copy becomes read-only.")
        note(elsewhere)
        answers
      }
    }
  }

  @ViewBuilder private var answers: some View {
    if let error { CardError(error) }
    if SessionScopes.shared.allows(isLink ? "access:write" : "orchestration:operate", on: connection) {
      HStack {
        Spacer(minLength: 0)
        WebButton(isLink ? "Decline" : "Not now", variant: .ghostMuted, size: isLink ? .xs : .default, action: decline).disabled(sending)
      }
    } else {
      note(
        isLink
          ? "Only a session that manages access here can answer this."
          : "Only someone who can run agents on this machine can move it or decline.")
    }
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }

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
