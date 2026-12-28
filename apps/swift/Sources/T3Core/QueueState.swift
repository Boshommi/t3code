import Foundation

/// Port of `deriveThreadQueueWorkflowState` in
/// packages/client-runtime/src/state/threadWorkflows.ts.
public struct QueueState: Equatable, Sendable {
  public struct Queued: Equatable, Sendable, Identifiable {
    public let runId: String
    public let messageId: String
    public let text: String
    /// Stop reached the active run: a queued command can still go first, a steer cannot.
    public var stopBlocksPromotion = false
    /// A fresh session or a requested result needs its own turn: it may skip compaction, not steer.
    public var startsOwnTurn = false
    /// Who queued it, when that was not the reader (`UserMessage.Author`).
    public var author = UserMessage.Author.user
    public var id: String { runId }
  }

  public let activeRunId: String?
  public let queued: [Queued]
  public let isHeld: Bool
  public let canPromoteToSteer: Bool
  /// The active run is a compaction: promoting a queued message stops it instead of steering.
  public var promoteSkipsCompaction = false
  /// Nothing runs and the thread is open, so a queued run can start now (`queued-run.start`).
  public var canSendNow = false

  public static let empty = QueueState(activeRunId: nil, queued: [], isHeld: false, canPromoteToSteer: false)

  static let activeStatuses: Set<String> = ["preparing", "starting", "running", "waiting"]

  static func status(_ run: JSON) -> String { run["status"]?.string ?? "" }

  public static func activeRun(_ projection: JSON) -> JSON? {
    (projection["runs"]?.array ?? []).last { activeStatuses.contains(status($0)) }
  }

  static func providerSession(_ projection: JSON) -> JSON? {
    let threads = projection["providerThreads"]?.array ?? []
    let sessions = projection["providerSessions"]?.array ?? []
    let threadId = projection["thread"]?["id"]
    let providerThreadId = activeRun(projection)?["providerThreadId"].flatMap { $0.isNull ? nil : $0 }
      ?? projection["thread"]?["activeProviderThreadId"].flatMap { $0.isNull ? nil : $0 }
    let active = providerThreadId.flatMap { id in threads.first { $0.id == id.string } }
    let attached = active
      ?? threads.first { $0["appThreadId"] == threadId && !($0["providerSessionId"] ?? .null).isNull }
    if let sessionId = attached?["providerSessionId"], !sessionId.isNull {
      return sessions.first { $0["id"] == sessionId }
    }
    return sessions.last { status($0) != "stopped" && status($0) != "error" }
  }

  public static func derive(_ projection: JSON) -> QueueState {
    let runs = projection["runs"]?.array ?? []
    let messages = projection["messages"]?.array ?? []
    let active = activeRun(projection)
    let capabilities = providerSession(projection)?["capabilities"]?["turns"]
    let activeAttempt = active?["activeAttemptId"] ?? .null
    let steerable =
      active.map(status) == "running" && !activeAttempt.isNull
      && (projection["providerTurns"]?.array ?? []).contains {
        $0["runAttemptId"] == activeAttempt && status($0) == "running"
      }
    let activeMessage = active.flatMap { run in messages.first { $0["id"] == run["userMessageId"] } }
    let skipsCompaction = activeMessage.map(isCompaction) ?? false
    let stopRequested =
      active != nil && !skipsCompaction
      && (projection["turnItems"]?.array ?? []).contains {
        $0["type"]?.string == "run_interrupt_request" && $0["runId"] == active?["id"]
          && $0["status"]?.string != "cancelled"
      }
    // A steer submitted before the session attaches can wait for its provider turn.
    let canSteer = capabilities.map(supportsSteering)
    let isStarting = ["preparing", "starting"].contains(active.map(status) ?? "")
    let automatic = Set(
      messages.filter { $0["delegatedCompletion"] != nil || $0["notification"] != nil }.compactMap(\.id))
    let queuedRuns = runs.filter {
      status($0) == "queued" && !automatic.contains($0["userMessageId"]?.string ?? "")
    }
    func position(_ run: JSON) -> Double {
      let explicit = run["queuePosition"].flatMap { $0.isNull ? nil : $0.number }
      return explicit ?? run["ordinal"]?.number ?? 0
    }
    // Array.prototype.sort is stable; break ties by original index.
    let sorted = queuedRuns.enumerated().sorted { left, right in
      let byPosition = position(left.element) - position(right.element)
      if byPosition != 0 { return byPosition < 0 }
      let byOrdinal = (left.element["ordinal"]?.number ?? 0) - (right.element["ordinal"]?.number ?? 0)
      if byOrdinal != 0 { return byOrdinal < 0 }
      return left.offset < right.offset
    }.map(\.element)
    let queued = sorted.map { run in
      let messageId = run["userMessageId"]?.string ?? ""
      let message = messages.first { $0.id == messageId }
      return Queued(
        runId: run.id ?? "", messageId: messageId,
        // The agent gets a guest's message with attribution around it; people see the guest's words.
        text: message?["context"]?["guest"]?["text"]?.string ?? message?["text"]?.string ?? "Queued message",
        stopBlocksPromotion: stopRequested && message.map(isSlashCommand) != true,
        startsOwnTurn: run["freshContext"]?.bool == true || run["outputSchema"] != nil,
        author: message.map { UserMessage($0).author } ?? .user)
    }
    return QueueState(
      activeRunId: active?.id,
      queued: queued,
      isHeld: runs.contains { status($0) == "queued" && $0["queueHeld"]?.bool == true },
      canPromoteToSteer: skipsCompaction || (isStarting && canSteer != false) || (steerable && canSteer == true),
      promoteSkipsCompaction: skipsCompaction,
      canSendNow: active == nil && (projection["thread"]?["archivedAt"] ?? .null).isNull
        && (projection["thread"]?["deletedAt"] ?? .null).isNull)
  }

  /// `supportsSteering` over a session's `capabilities.turns`.
  static func supportsSteering(_ turns: JSON) -> Bool {
    turns["supportsActiveSteering"]?.bool == true
      || (turns["supportsInterrupt"]?.bool == true && turns["supportsSteeringByInterruptRestart"]?.bool == true)
  }

  private static func plainText(_ message: JSON) -> String? {
    guard (message["attachments"]?.array ?? []).isEmpty else { return nil }
    return message["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// `isCompactionCommandMessage`.
  static func isCompaction(_ message: JSON) -> Bool {
    message["role"]?.string == "user" && plainText(message)?.lowercased() == "/compact"
  }

  /// `isSlashCommand`: a message that only invokes a command, not a path like `/src/a.ts`.
  static func isSlashCommand(_ message: JSON) -> Bool {
    plainText(message)?.range(of: #"^/[A-Za-z0-9_:-]+(\s|$)"#, options: .regularExpression) != nil
  }
}
