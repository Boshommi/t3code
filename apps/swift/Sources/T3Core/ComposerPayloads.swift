import Foundation

/// What the composer may do in a thread now, from its projection.
public struct ThreadComposerState: Equatable, Sendable {
  public struct Approval: Equatable, Sendable {
    public let id: String
    /// False when the provider can no longer be answered, so there is nothing to decline.
    public let live: Bool
    public let supportsFeedback: Bool
  }

  /// threadWorkflows.ts `threadCanSteer`; a message sent otherwise queues.
  public var canSteer = true
  public var hasMessages = false
  /// The run behind the last response, which `/fork` forks from.
  public var forkRunId: String?
  public var forkThreadId: String?
  public var approvals: [Approval] = []

  public init() {}

  public init(_ projection: JSON) {
    let visible = projection["visibleTurnItems"]?.array ?? []
    hasMessages = visible.contains { $0["item"]?["type"]?.string == "user_message" }
    let last = visible.last {
      $0["item"]?["type"]?.string == "assistant_message" && $0["item"]?["status"]?.string == "completed"
        && $0["item"]?["runId"]?.string != nil
    }
    forkRunId = last?["item"]?["runId"]?.string
    forkThreadId = last?["sourceThreadId"]?.string ?? last?["item"]?["threadId"]?.string
    let approvalIds = Set(
      (projection["turnItems"]?.array ?? []).filter { $0["type"]?.string == "approval_request" }
        .compactMap { $0["requestId"]?.string })
    approvals = (projection["runtimeRequests"]?.array ?? []).compactMap { request in
      guard request["status"]?.string == "pending", let id = request.id, approvalIds.contains(id),
        let type = request["responseCapability"]?["type"]?.string, type != "not_resumable"
      else { return nil }
      return Approval(
        id: id, live: type == "live", supportsFeedback: request["responseCapability"]?["supportsFeedback"]?.bool == true)
    }
    canSteer = Self.canSteer(projection)
  }

  public static func canSteer(_ projection: JSON) -> Bool {
    let turns = QueueState.providerSession(projection)?["capabilities"]?["turns"]
    if let turns, turns["supportsActiveSteering"]?.bool != true,
      turns["supportsInterrupt"]?.bool != true || turns["supportsSteeringByInterruptRestart"]?.bool != true
    {
      return false
    }
    guard let run = QueueState.activeRun(projection), let runId = run.id else { return true }
    let items = (projection["turnItems"]?.array ?? []).filter { $0["runId"]?.string == runId }
    if items.contains(where: { $0["type"]?.string == "run_interrupt_request" && $0["status"]?.string != "cancelled" }) {
      return false
    }
    // `compactionBlocksSteering`: a `/compact` turn, or a provider that cannot steer while it compacts.
    let compaction = items.last { $0["type"]?.string == "compaction" }?["status"]?.string
    let message = (projection["messages"]?.array ?? []).first { $0.id == run["userMessageId"]?.string }
    let compactCommand =
      message?["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/compact"
      && message?["attachments"]?.array?.isEmpty != false
    if compactCommand, compaction == nil || compaction == "running" { return false }
    return compaction != "running" || turns?["activeSteeringDuringCompaction"]?.bool == true
  }
}

extension ThreadCommands {
  /// `/clear`'s armed session and the records behind the text's context links.
  public static func extending(_ command: [String: JSON], freshContext: Bool, records: [JSON]) -> [String: JSON] {
    var command = command
    if freshContext {
      command["freshContext"] = true
      // A fresh session starts its own turn and never steers.
      if command["deliveryIntent"]?.string == "steer" { command["deliveryIntent"] = "auto" }
      if command["dispatchMode"]?["type"]?.string == "steer_active" { command["dispatchMode"] = ["type": "queue_after_active"] }
    }
    if !records.isEmpty { command["context"] = context(records) }
    return command
  }

  /// `OrchestrationMessageContext`, at most `COMPOSER_CONTEXT_MAX_RECORDS`.
  public static func context(_ records: [JSON]) -> JSON { ["version": 1, "records": .array(Array(records.prefix(200)))] }

  /// threadRequests.ts `sendApprovalFeedback`.
  public static func decline(threadId: String, requestId: String, feedback: String?) -> [String: JSON] {
    var fields: [String: JSON] = ["requestId": .string(requestId), "decision": "decline"]
    if let feedback { fields["feedback"] = .string(feedback) }
    return command("runtime-request.respond", threadId, fields)
  }

  public static func startQueued(threadId: String, runId: String) -> [String: JSON] {
    command("queued-run.start", threadId, ["runId": .string(runId)])
  }

  /// `OrchestrationV2LimitRecoveryUpdate`: one switch at a time.
  public static func limitRecovery(threadId: String, runId: String, resetAt: String, autoResume: Bool? = nil, snooze: Bool? = nil)
    -> [String: JSON]
  {
    var recovery: [String: JSON] = ["runId": .string(runId), "resetAt": .string(resetAt)]
    if let autoResume { recovery["autoResume"] = .bool(autoResume) }
    if let snooze { recovery["snooze"] = .bool(snooze) }
    return command("thread.metadata.update", threadId, ["limitRecovery": .object(recovery)])
  }

  static var composerCatalog: [[String: JSON]] {
    let t = "thread-1"
    let record = ComposerReferences.thread(environmentId: "env-1", threadId: "t2", title: "Fix [the] login").record
    let message = send(
      threadId: t, messageId: "m1", text: "hi", attachments: [], serverResolved: true, activeRunId: "run-1", delivery: .steer)
    return [
      extending(message, freshContext: true, records: []), extending(message, freshContext: false, records: [record]),
      decline(threadId: t, requestId: "r1", feedback: "Use npm instead"), decline(threadId: t, requestId: "r1", feedback: nil),
      startQueued(threadId: t, runId: "run-2"),
      limitRecovery(threadId: t, runId: "run-1", resetAt: "2026-12-28T10:00:00.000Z", autoResume: true),
      limitRecovery(threadId: t, runId: "run-1", resetAt: "2026-12-28T10:00:00.000Z", snooze: false),
    ]
  }
}

/// `promptStash.*` and `secrets.*` inputs the composer sends.
public enum ComposerPayloads {
  /// promptStashStore.ts `MAX_STASH_ENTRY_ATTACHMENT_CHARS`.
  public static let stashAttachmentBudget = 2_700_000

  /// `partitionStashAttachments`: images past the budget are named instead of saved.
  public static func stashEntry(
    id: String, createdAt: String, prompt: String, images: [JSON], files: [JSON], records: [JSON], environmentId: String
  ) -> JSON {
    var used = 0
    var kept: [JSON] = []
    var dropped: [JSON] = []
    for image in images {
      let length = image["dataUrl"]?.string?.utf16.count ?? 0
      if used + length > stashAttachmentBudget {
        dropped.append(image["name"] ?? "image")
      } else {
        used += length
        kept.append(image)
      }
    }
    var entry: [String: JSON] = [
      "id": .string(id), "createdAt": .string(createdAt), "prompt": .string(prompt), "attachments": .array(kept),
      "droppedImageNames": .array(dropped),
    ]
    if !files.isEmpty { entry["files"] = .array(files) }
    if !records.isEmpty { entry["records"] = .array(records) }
    if !environmentId.isEmpty, !PastedSecret.references(in: prompt).isEmpty { entry["secretEnvironmentId"] = .string(environmentId) }
    return .object(entry)
  }

  public static func storeSecret(threadId: String, value: String) -> JSON {
    ["threadId": .string(threadId), "value": .string(value)]
  }

  /// Sample payloads by the RPC they are sent to, for schema checks.
  public static var catalog: JSON {
    let file = "/tmp/t3/secrets/files/0123456789abcdef0123456789abcdef"
    let record = ComposerReferences.thread(environmentId: "env-1", threadId: "t2", title: "Fix login").record
    return [
      ["method": "promptStash.save", "payload": ["entry": stashEntry(
        id: "s1", createdAt: "2026-12-28T10:00:00.000Z",
        prompt: PastedSecret.reference(name: "NPM_TOKEN", file: file),
        images: [["id": "a1", "name": "a.png", "mimeType": "image/png", "sizeBytes": 3, "dataUrl": "data:image/png;base64,AAAA"]],
        files: [["id": "f1", "name": "a.pdf", "mimeType": "application/pdf", "sizeBytes": 3, "attachmentId": "att-1", "environmentId": "env-1"]],
        records: [record], environmentId: "env-1")]],
      ["method": "secrets.storePasted", "payload": storeSecret(threadId: "t1", value: "npm_x")],
    ]
  }
}
