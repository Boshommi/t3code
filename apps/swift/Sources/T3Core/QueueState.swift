import Foundation

/// Port of `deriveThreadQueueWorkflowState` in
/// packages/client-runtime/src/state/threadWorkflows.ts.
public struct QueueState: Equatable, Sendable {
  public struct Queued: Equatable, Sendable, Identifiable {
    public let runId: String
    public let messageId: String
    public let text: String
    public var id: String { runId }
  }

  public let activeRunId: String?
  public let queued: [Queued]
  public let isHeld: Bool
  public let canReorder: Bool
  public let canPromoteToSteer: Bool

  public static let empty = QueueState(
    activeRunId: nil, queued: [], isHeld: false, canReorder: false, canPromoteToSteer: false)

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
        runId: run.id ?? "", messageId: messageId, text: message?["text"]?.string ?? "Queued message")
    }
    return QueueState(
      activeRunId: active?.id,
      queued: queued,
      isHeld: runs.contains { status($0) == "queued" && $0["queueHeld"]?.bool == true },
      canReorder: capabilities?["supportsQueuedMessages"]?.bool == true,
      canPromoteToSteer: steerable
        && (capabilities?["supportsActiveSteering"]?.bool == true
          || capabilities?["supportsSteeringByInterruptRestart"]?.bool == true))
  }
}
