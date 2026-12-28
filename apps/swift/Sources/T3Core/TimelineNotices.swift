import Foundation

/// The wording of timeline rows that are one line of status, from the web's
/// client-runtime presentation helpers.
public enum TimelineNotice {
  /// `providerErrorPresentation`: a title, what the provider said, and whether it is still trying.
  public struct Failure: Equatable, Sendable {
    public enum Tone: Sendable { case error, warning, quiet }
    public let title: String
    public var message = ""
    public var tone = Tone.error
  }

  static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }

  public static func failure(_ item: JSON, resetTime: (String) -> String?) -> Failure {
    let failure = item["failure"] ?? .null
    let limited = failure["class"]?.string == "usage_limit"
    let message = failure["message"]?.string ?? ""
    func limit() -> Failure {
      let at = failure["resetAt"]?.string.flatMap(resetTime)
      return Failure(title: at.map { "Usage limit reached. Retry after \($0)." } ?? "Usage limit reached.", tone: .warning)
    }
    let status = item["status"]?.string ?? ""
    guard let retry = item["retry"], retry.object != nil else {
      return limited ? limit() : Failure(title: item["title"]?.string ?? "Provider error", message: message)
    }
    let attempt = retry["attempt"]?.int ?? 1
    let progress = retry["maxAttempts"]?.int.map { "\(attempt)/\($0)" } ?? "\(attempt)"
    let retries = "\(progress) \(attempt == 1 ? "retry" : "retries")"
    switch status {
    case "running":
      let delay = retry["retryDelayMs"]?.number ?? 0
      let wait = delay < 1_000 ? "\(JSON.format(delay))ms" : "\(JSON.format((delay / 100).rounded() / 10))s"
      return Failure(
        title: "Retrying provider (\(progress))", message: message + (delay > 0 ? " Waiting \(wait) before retry." : ""),
        tone: .warning)
    case "completed":
      return Failure(title: "Provider recovered (\(retries))", message: message, tone: .quiet)
    case "failed":
      return limited ? limit() : Failure(title: "Provider error after \(retries)", message: message)
    default:
      return Failure(title: "Provider retry stopped (\(progress))", message: message, tone: .quiet)
    }
  }

  /// `12.3k`, as the context meter counts tokens.
  public static func tokens(_ value: Double) -> String {
    if value < 1_000 { return JSON.format(value.rounded()) }
    if value < 10_000 { return JSON.format((value / 100).rounded() / 10) + "k" }
    if value < 999_500 { return JSON.format((value / 1_000).rounded()) + "k" }
    return JSON.format((value / 100_000).rounded() / 10) + "m"
  }

  /// "Context compacted" and its token counts. `idle` is why T3 Code compacted unasked.
  public static func compaction(_ item: JSON, idle: String? = nil) -> (label: String, detail: String) {
    let label =
      switch item["status"]?.string {
      case "failed": "Context compaction failed"
      case "cancelled", "interrupted": "Context compaction stopped"
      case "pending", "running", "waiting": "Compacting context"
      default:
        switch idle {
        case "beforeCacheExpires": "Auto-compacted before cache expiry"
        case "onReturn": "Context compacted before sending"
        default: "Context compacted"
        }
      }
    let (before, after) = (item["beforeTokenCount"]?.number, item["afterTokenCount"]?.number)
    if let before, let after { return (label, "\(tokens(before)) → \(tokens(after)) tokens") }
    if let after { return (label, "\(tokens(after)) tokens") }
    return (label, item["status"]?.string == "failed" ? item["summary"]?.string ?? "" : "")
  }

  /// threadExecution.ts `providerStartingPhase`: an unknown phase keeps the plain label.
  public static func starting(provider: String?, phase: String?) -> String {
    guard let provider, !provider.isEmpty else { return "Starting" }
    return switch phase {
    case "plugins": "Loading \(provider) plugins"
    case "mcp": "Starting \(provider) MCP servers"
    case "hooks": "Loading \(provider) hooks"
    case "skills": "Loading \(provider) rules and skills"
    case "resume": "Resuming \(provider) session"
    case "connecting": "Connecting to \(provider)"
    default: "Starting \(provider)"
    }
  }

  /// The provider a run still waits on, with the step it reports (`summarizeThreadRun`).
  public static func startup(_ projection: JSON) -> (instanceId: String, driver: String?, phase: String?)? {
    guard let run = projection["runs"]?.array?.last(where: { ["starting", "running"].contains($0["status"]?.string ?? "") }),
      let instance = run["providerInstanceId"]?.string
    else { return nil }
    let session = projection["providerSessions"]?.array?.last { $0["providerInstanceId"]?.string == instance }
    let named = session?["startupPhaseThreadId"]?.string
    let phase = named == nil || named == projection["thread"]?.id ? session?["startupPhase"]?.string : nil
    let attempt = run["activeAttemptId"]?.string
    let turn = attempt == nil ? nil : projection["providerTurns"]?.array?.filter { $0["runAttemptId"]?.string == attempt }
      .max { ($0["ordinal"]?.number ?? 0) < ($1["ordinal"]?.number ?? 0) }
    if let status = turn?["status"]?.string {
      let answered = projection["turnItems"]?.array?.contains {
        $0["runId"]?.string == run.id && $0["providerTurnId"]?.string != nil && $0["type"]?.string != "user_message"
      }
      guard ["pending", "running"].contains(status), phase != nil, answered != true else { return nil }
    } else {
      let live = ["ready", "running", "waiting"].contains(session?["status"]?.string ?? "")
      guard phase != nil || !live else { return nil }
    }
    return (instance, session?["driver"]?.string, phase)
  }
}
