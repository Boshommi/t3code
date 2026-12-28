import Foundation

/// RPC inputs the transcript's cards send. `t3-parity timeline-payloads`
/// prints `catalog` so `harness/check-commands.ts` can decode each one.
public enum TimelinePayload {
  public static func secretAnswer(threadId: String, itemId: String, answer: JSON) -> JSON {
    ["threadId": .string(threadId), "turnItemId": .string(itemId), "answer": answer]
  }

  /// `packages/contracts/src/secretRequest.ts`: `""` keys the value of a request without fields.
  /// Nil while a required value is missing; an optional field left empty is omitted.
  public static func savedSecret(_ inputs: [SecretRequest.Input], values: [String: String]) -> JSON? {
    var saved: [String: JSON] = [:]
    for input in inputs {
      let value = (values[input.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty { saved[input.key] = .string(value) } else if !input.optional { return nil }
    }
    guard !saved.isEmpty else { return nil }
    if inputs.count == 1, let secret = saved[""] { return ["type": "save", "secret": secret] }
    return ["type": "save", "values": .object(saved)]
  }

  public static func secretReference(provider: String, reference: String) -> JSON {
    [
      "type": "reference",
      "reference": [
        "provider": .string(provider), "reference": .string(reference.trimmingCharacters(in: .whitespacesAndNewlines)),
      ],
    ]
  }

  public static let decline: JSON = ["type": "decline"]

  /// `threadHandoff.cancel` with an item declines that request.
  public static func declineHandoff(threadId: String, itemId: String) -> JSON {
    ["threadId": .string(threadId), "turnItemId": .string(itemId)]
  }

  public static func feedbackAnswer(threadId: String, itemId: String, send: Bool, includeConversation: Bool) -> JSON {
    [
      "threadId": .string(threadId), "turnItemId": .string(itemId), "answer": send ? "send" : "decline",
      "includeConversation": .bool(includeConversation),
    ]
  }

  public static func mcpSignIn(threadId: String, providerThreadId: String, server: String, callbackUrl: String? = nil) -> JSON {
    var input: [String: JSON] = [
      "threadId": .string(threadId), "providerThreadId": .string(providerThreadId), "server": .string(server),
    ]
    if let callbackUrl { input["callbackUrl"] = .string(callbackUrl.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return .object(input)
  }

  public static func readFile(cwd: String, path: String) -> JSON { ["cwd": .string(cwd), "relativePath": .string(path)] }

  public static var catalog: [(method: String, payload: JSON)] {
    let fields = SecretRequest(["fields": [["name": "user", "label": "User", "secret": false], ["name": "key", "label": "Key", "optional": true]]])
    let single = SecretRequest(["label": "Key"])
    let secret = { (answer: JSON) in ("secrets.answerRequest", secretAnswer(threadId: "t", itemId: "i", answer: answer)) }
    return [
      secret(savedSecret(single.inputs, values: ["": " s "])!),
      secret(savedSecret(fields.inputs, values: ["user": "me", "key": ""])!),
      secret(secretReference(provider: "one_password", reference: "op://vault/item/field")), secret(decline),
      ("peerLinks.answerRequest", secretAnswer(threadId: "t", itemId: "i", answer: decline)),
      ("threadHandoff.cancel", declineHandoff(threadId: "t", itemId: "i")),
      ("agentFeedback.answerRequest", feedbackAnswer(threadId: "t", itemId: "i", send: true, includeConversation: true)),
      ("agentFeedback.answerRequest", feedbackAnswer(threadId: "t", itemId: "i", send: false, includeConversation: false)),
      ("provider.mcpSignIn.start", mcpSignIn(threadId: "t", providerThreadId: "p", server: "linear")),
      (
        "provider.mcpSignIn.complete",
        mcpSignIn(threadId: "t", providerThreadId: "p", server: "linear", callbackUrl: "http://localhost:1/cb?code=x")
      ),
      ("projects.readFile", readFile(cwd: "/repo", path: "/repo/src/a.ts")),
    ]
  }
}

/// A `secret_request` turn item. Values typed into it live only in its card.
public struct SecretRequest: Equatable, Sendable {
  public struct Input: Equatable, Identifiable, Sendable {
    /// The field's name, or `""` for a request without fields.
    public let key: String
    public let label: String
    public let placeholder: String
    public let secret: Bool
    public let optional: Bool
    public var id: String { key }
  }

  public let label: String
  public let reason: String
  public let status: String
  /// The agent's commands can read a file answer for a day, so its card must not promise more.
  public let deliversFile: Bool
  public let hasFields: Bool
  public let inputs: [Input]
  /// The http(s) page the reason or the request names.
  public let page: URL?

  public init(_ item: JSON) {
    label = item["label"]?.string ?? "Secret"
    reason = (item["reason"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    status = item["secretStatus"]?.string ?? "pending"
    deliversFile = item["delivery"]?.string == "file"
    let fields = item["fields"]?.array
    hasFields = fields != nil
    inputs =
      fields.map { fields in
        fields.compactMap { field in
          guard let name = field["name"]?.string else { return nil }
          let optional = field["optional"]?.bool == true
          return Input(
            key: name, label: (field["label"]?.string ?? name) + (optional ? " (optional)" : ""),
            placeholder: field["placeholder"]?.string ?? "", secret: field["secret"]?.bool != false, optional: optional)
        }
      } ?? [
        Input(
          key: "", label: item["label"]?.string ?? "Secret", placeholder: item["placeholder"]?.string ?? "Paste the secret",
          secret: true, optional: false)
      ]
    page = Self.page(item["url"]?.string ?? Self.onlyLink(in: reason))
  }

  public var privacyLabel: String { deliversFile ? "Agent access for 24h" : "Hidden from agent" }

  public var privacyNote: String {
    guard deliversFile else { return "Stored securely, never shown to the agent" }
    return "Kept out of chat, in \(hasFields ? "private files" : "a private file") this agent's commands can read for 24 hours"
  }

  public var outcome: String {
    switch status {
    case "saved": "Saved securely and kept private"
    case "declined": "Declined"
    case "pending": "Waiting for an answer in the original thread"
    default: "Request ended"
    }
  }

  static func page(_ text: String?) -> URL? {
    guard let url = text.flatMap(URL.init(string:)), let host = url.host, !host.isEmpty,
      ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    else { return nil }
    return url
  }

  /// The reason's link, when it names just one.
  static func onlyLink(in reason: String) -> String? {
    let links = reason.matches(of: /https?:\/\/[^\s<>"'`\[\]()]+/).map { match in
      var link = String(match.output)
      while let last = link.last, ".,;:!?*_".contains(last) { link.removeLast() }
      return link
    }
    return Set(links).count == 1 ? links[0] : nil
  }
}

/// A secret manager the environment can read an answer from (`configuredSecretSources`).
public struct AnswerSecretSource: Hashable, Identifiable, Sendable {
  public let id: String
  public let label: String

  public static let placeholder = "op://vault/item/field"
  public static let invalid = "Use a 1Password reference like op://vault/item/field."

  /// Only 1Password's syntax is known here; other kinds are left out as on the web.
  public static func configured(_ config: JSON) -> [AnswerSecretSource] {
    guard config["featureFlags"]?["secretProviders"]?.bool == true, config["secretRequestReferences"]?.bool == true
    else { return [] }
    return (config["settings"]?["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { id, provider in
      guard provider["kind"]?.string == "one_password",
        provider["config"]?["account"]?.string?.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,252}/) != nil
      else { return nil }
      return AnswerSecretSource(id: id, label: provider["label"]?.string ?? "1Password")
    }
  }

  public static func isReference(_ text: String) -> Bool {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.utf16.count <= 1024
      && value.wholeMatch(
        of: /op:\/\/[A-Za-z0-9._-](?:[A-Za-z0-9 ._-]*[A-Za-z0-9._-])?(?:\/[A-Za-z0-9._-](?:[A-Za-z0-9 ._-]*[A-Za-z0-9._-])?){2,3}(?:\?[a-z-]+=[A-Za-z0-9_-]+)?/
      ) != nil
  }
}
