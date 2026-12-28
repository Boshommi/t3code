import Foundation

/// threadExecution.ts `presentProviderGoal` and `providerGoalControls`.
public enum ProviderGoal {
  public static func title(_ goal: JSON, working: Bool) -> String {
    let title =
      switch goal["status"]?.string {
      case "paused": "Goal paused"
      case "blocked": "Goal blocked"
      case "usage_limited": "Goal hit a usage limit"
      case "budget_limited": "Goal reached its token budget"
      case "complete": "Goal complete"
      default: working ? "Pursuing goal" : "Goal set"
      }
    var parts = [title]
    if let used = goal["tokensUsed"]?.number, used > 0 {
      parts.append(goal["tokenBudget"]?.number.map { "\(tokens(used)) / \(tokens($0)) tokens" } ?? "\(tokens(used)) tokens")
    }
    if let seconds = goal["timeUsedSeconds"]?.number, seconds >= 60 { parts.append(duration(Int(seconds))) }
    if let checks = goal["checks"]?.number, checks > 0 { parts.append("\(Int(checks)) check\(checks == 1 ? "" : "s")") }
    return parts.joined(separator: " · ")
  }

  public static func canResume(_ goal: JSON, driver: String?, busy: Bool) -> Bool {
    driver != "antigravity" && driver != "claudeAgent" && !busy && !["active", "complete"].contains(goal["status"]?.string)
  }

  /// orchestrationTiming.ts `formatDuration` from a minute up.
  private static func duration(_ seconds: Int) -> String {
    let (hours, minutes, rest) = (seconds / 3600, seconds % 3600 / 60, seconds % 60)
    return [hours > 0 ? "\(hours)h" : nil, minutes > 0 ? "\(minutes)m" : nil, rest > 0 || minutes > 0 ? "\(rest)s" : nil]
      .compactMap { $0 }.joined(separator: " ")
  }

  private static func tokens(_ count: Double) -> String {
    if count < 1000 { return "\(Int(count))" }
    let thousands = Int((count / 1000).rounded())
    return thousands < 1000 ? "\(thousands)k" : (count / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) + "m"
  }
}
