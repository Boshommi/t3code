import Foundation

/// What the thread details card and the subagents panel read from a thread's
/// projection beyond its transcript.
public struct ThreadDetailsState: Equatable, Sendable {
  public struct Step: Equatable, Sendable, Identifiable {
    public let id: String
    public let text: String
    /// `pending`, `running` or `completed`.
    public let status: String
    public let durationMs: Double?
  }

  public struct ContextUsage: Equatable, Sendable {
    public let used: Double
    public let max: Double?
    public let input: Double?
    public let cached: Double?
    public let output: Double?
    public let reasoning: Double?
    public let autoCompactAt: Double?
    public var percent: Double? { max.flatMap { $0 > 0 ? min(100, used / $0 * 100) : nil } }
  }

  /// threadIssue `ThreadIssueLink`.
  public struct Issue: Equatable, Sendable, Identifiable {
    public let tracker: String
    public let displayKey: String
    public let title: String
    public let url: String
    public var id: String { url }
  }

  /// `presentRunStop`: a Stop the provider has not finished yet.
  public struct Stop: Equatable, Sendable {
    public let runId: String
    /// No answer in time, so Force stop is offered.
    public let unresponsive: Bool
    /// The run already ended; the Stop targeted its background work.
    public let background: Bool
  }

  /// `runs` (statuses only) and `subagents`, for `SubagentOverview`.
  public var subagentSource: JSON = .object([:])
  public var hasSubagents = false
  public var steps: [Step] = []
  public var context: ContextUsage?
  public var issues: [Issue] = []
  public var pullRequests: [JSON] = []
  public var tools = ToolOverrides()
  public var stop: Stop?
  public var isSideChat = false
  /// Where "Merge back" sends this fork's latest finished run.
  public var mergeTarget: String?
  public var mergeRunId: String?
  /// Provider sessions "Disconnect agent session" can end.
  public var sessionIds: [String] = []

  public init() {}

  public init(_ projection: JSON) {
    let list = { (key: String) in projection[key]?.array ?? [] }
    let thread = projection["thread"] ?? .null
    let runs = list("runs")
    let subagents = list("subagents")
    hasSubagents = !subagents.isEmpty
    if hasSubagents {
      subagentSource = [
        "runs": .array(runs.filter { $0["status"]?.string == "rolled_back" }.map {
          ["id": $0["id"] ?? .null, "status": "rolled_back"]
        }),
        "subagents": .array(subagents),
      ]
    }
    steps = Self.steps(runs: runs, plans: list("plans"))
    context = Self.context(projection, runs: runs)
    issues = (thread["issues"]?.array ?? []).compactMap { issue in
      guard let url = issue["url"]?.string else { return nil }
      let key = issue["displayKey"]?.string ?? issue["key"]?.string ?? ""
      return Issue(tracker: issue["tracker"]?.string ?? "", displayKey: key, title: issue["title"]?.string ?? key, url: url)
    }
    pullRequests = PullRequestChains.ordered(thread["pullRequests"]?.array ?? [])
    tools = ToolOverrides(thread["toolOverrides"])
    stop = Self.stop(runs: runs, items: list("turnItems"))
    let lineage = thread["lineage"]
    isSideChat = lineage?["sideChat"]?.bool == true
    if lineage?["relationshipToParent"]?.string == "fork" {
      let origin = thread["forkedFrom"]
      mergeTarget = origin?["type"]?.string == "run" ? origin?["threadId"]?.string : lineage?["parentThreadId"]?.string
      mergeRunId = Self.mergeBackRun(runs)
    }
    sessionIds = list("providerSessions").filter {
      !["stopped", "error"].contains($0["status"]?.string ?? "stopped")
    }.compactMap(\.id)
  }

  private static func ordinal(_ run: JSON) -> Double { run["ordinal"]?.number ?? -1 }

  /// threadWorkflows.ts `resolveLatestMergeBackRun`.
  static func mergeBackRun(_ runs: [JSON]) -> String? {
    let finished = runs.filter { ["waiting", "completed"].contains($0["status"]?.string ?? "") }
    guard let latest = finished.max(by: { ordinal($0) < ordinal($1) }) else { return nil }
    let newer = runs.contains {
      ordinal($0) > ordinal(latest) && ["preparing", "starting", "running"].contains($0["status"]?.string ?? "")
    }
    return newer ? nil : latest.id
  }

  /// session-logic.ts `findLatestTaskList`: an ended run's running step reads as not started.
  static func steps(runs: [JSON], plans: [JSON]) -> [Step] {
    let ordinals = Dictionary(runs.compactMap { run in run.id.map { ($0, ordinal(run)) } }, uniquingKeysWith: { $1 })
    let position = { (plan: JSON) in plan["runId"]?.string.flatMap { ordinals[$0] } ?? -1 }
    var latest: JSON?
    for plan in plans where plan["kind"]?.string == "todo_list" && plan["status"]?.string != "superseded" {
      if latest.map({ position(plan) >= position($0) }) ?? true { latest = plan }
    }
    guard let latest else { return [] }
    let live = { (run: JSON) in
      ["preparing", "queued", "starting", "running", "waiting"].contains(run["status"]?.string ?? "")
    }
    let reporter = latest["reportedByRunId"]?.string
    let run = runs.first { $0.id != nil && $0.id == reporter ?? latest["runId"]?.string }
    let current = run.map { live($0) || (reporter == nil && runs.contains(where: live)) } ?? true
    return (latest["steps"]?.array ?? []).enumerated().map { index, step in
      let status = step["status"]?.string ?? "pending"
      return Step(
        id: step.id ?? "\(index)", text: step["text"]?.string ?? "",
        status: status == "running" && !current ? "pending" : status, durationMs: step["durationMs"]?.number)
    }
  }

  /// contextWindow.ts `deriveLatestContextWindowSnapshot`, for the active provider thread.
  static func context(_ projection: JSON, runs: [JSON]) -> ContextUsage? {
    let time = { (json: JSON?, key: String) in json?[key]?.string.flatMap(Sidebar.parse) }
    let thread = projection["thread"] ?? .null
    let providerThread = projection["providerThreads"]?.array?.first {
      $0.id != nil && $0.id == thread["activeProviderThreadId"]?.string
    }
    let dropped = Set(runs.filter { $0["status"]?.string == "rolled_back" }.compactMap(\.id))
    let attempts = Set(
      (projection["attempts"]?.array ?? []).filter { dropped.contains($0["runId"]?.string ?? "") }.compactMap(\.id))
    var live: JSON?
    for turn in projection["providerTurns"]?.array ?? [] {
      guard let usage = turn["tokenUsage"], !usage.isNull, !attempts.contains(turn["runAttemptId"]?.string ?? ""),
        providerThread == nil || turn["providerThreadId"] == providerThread?["id"]
      else { continue }
      if live == nil || (time(usage, "updatedAt") ?? 0) >= (time(live, "updatedAt") ?? 0) { live = usage }
    }
    let reported = providerThread?["contextUsage"].flatMap { $0.isNull ? nil : $0 }
    let updatedAt = time(live, "updatedAt") ?? (reported == nil ? nil : time(providerThread, "updatedAt"))
    let compaction = (projection["turnItems"]?.array ?? []).last {
      $0["type"]?.string == "compaction" && $0["status"]?.string == "completed"
        && (providerThread == nil || ($0["providerThreadId"] ?? .null).isNull || $0["providerThreadId"] == providerThread?["id"])
    }
    // Usage reported before a compaction describes the context it discarded.
    if let compaction, let used = compaction["afterTokenCount"]?.number,
      let at = time(compaction, "completedAt") ?? time(compaction, "updatedAt"), updatedAt.map({ at > $0 }) ?? true
    {
      return ContextUsage(
        used: used, max: live?["maxTokens"]?.number ?? reported?["maxTokens"]?.number, input: nil, cached: nil,
        output: nil, reasoning: nil, autoCompactAt: nil)
    }
    guard let usage = live ?? reported, let used = usage["usedTokens"]?.number else { return nil }
    return ContextUsage(
      used: Swift.max(0, used), max: usage["maxTokens"]?.number, input: usage["inputTokens"]?.number,
      cached: usage["cachedInputTokens"]?.number, output: usage["outputTokens"]?.number,
      reasoning: usage["reasoningOutputTokens"]?.number, autoCompactAt: usage["autoCompactThreshold"]?.number)
  }

  static func stop(runs: [JSON], items: [JSON]) -> Stop? {
    let started = runs.filter { $0["status"]?.string != "queued" }
    let interruptible = started.filter { ["preparing", "starting", "running"].contains($0["status"]?.string ?? "") }
    let active = interruptible.max { ordinal($0) < ordinal($1) }
    guard let run = active ?? started.max(by: { ordinal($0) < ordinal($1) }), let runId = run.id else { return nil }
    var request: JSON?
    for item in items where item["runId"]?.string == runId && item["status"]?.string != "cancelled" {
      if item["type"]?.string == "run_interrupt_result" { return nil }
      if item["type"]?.string == "run_interrupt_request" { request = item }
    }
    guard let request else { return nil }
    let unresponsive = request["unresponsiveAt"].map { !$0.isNull } == true
    return active == nil && !unresponsive ? nil : Stop(runId: runId, unresponsive: unresponsive, background: active == nil)
  }
}

/// A shell's `pendingBackgroundTasks` entry: work a thread left running.
public struct BackgroundTask: Equatable, Sendable, Identifiable {
  public let id: String
  /// `subagent`, `command`, `monitor`, `background_task`, or a newer kind.
  public let kind: String
  public let label: String
  public let command: String?
  public let itemId: String?
  public let childThreadId: String?
  public let needsUser: Bool

  public static func tasks(_ shell: JSON?) -> [BackgroundTask] {
    (shell?["pendingBackgroundTasks"]?.array ?? []).compactMap { task in
      guard let id = task["taskId"]?.string else { return nil }
      let kind = task["kind"]?.string ?? "background_task"
      let fallback =
        id.hasPrefix("pull-request-watch:")
        ? "Watching a pull request"
        : ["subagent": "Subagent", "command": "Command", "monitor": "Monitor"][kind] ?? "Background task"
      let text = [task["description"]?.string, task["command"]?.string].compactMap { $0 }.first { !$0.isEmpty }
      return BackgroundTask(
        id: id, kind: kind, label: text ?? fallback, command: task["command"]?.string, itemId: task["itemId"]?.string,
        childThreadId: task["childThreadId"]?.string, needsUser: task["needsUserAction"]?.bool == true)
    }.sorted { $0.needsUser && !$1.needsUser }
  }
}
