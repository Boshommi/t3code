import SwiftUI

extension Debug {
  /// `T3_OPEN_SETTINGS_SHEET=mcp-server|pairing-link|link-environment|add-provider|sidebar-rows` opens that
  /// sheet once its page (`T3_OPEN_SETTINGS`) appears.
  static func settingsSheet(_ name: String) -> Bool { environment["T3_OPEN_SETTINGS_SHEET"] == name }
}

/// Rows the Settings search finds by name; choosing one opens its page (settingsSearch.ts).
enum SettingsRowIndex {
  private static let rows: [(page: SettingsPage, titles: [String])] = [
    (
      .general,
      [
        "Project grouping", "Project order", "Working section", "Follow-up behavior", "Open threads at your last message", "Thread groups", "Hidden tags", "Workflows",
        "Thread notifications", "Time format", "Unpin confirmation",
        "Archive confirmation", "Delete confirmation", "Default model", "Fallback model", "Permissions", "Workspace", "Add project starts in",
        "Worktree location", "Start from remote", "Submodules", "Snooze options", "Resume after usage limits", "Snooze until limits reset",
        "Switch accounts at limits", "Use Codex resets automatically", "Spread delegated tasks across accounts", "Compact idle threads",
        "Auto-settle merged threads", "Auto-settle inactive threads", "Keep threads with a PR", "Text generation model",
        "Thread title instructions", "Response streaming", "Continue threads after restarts", "Keep awake while agents work",
        "Background activity", "Provider update checks", "Automatically update provider CLIs", "Telemetry", "Agent feedback",
      ]
    ),
    (.appearance, ["Themes", "Sidebar thread rows", "Color scheme", "Chat width", "Panel animations"]),
    (.providers, ["Secret providers", "Environment variables", "Add provider"]),
    (.tools, ["MCP servers", "Found in your agents", "Skills"]),
    (.integrations, ["Agent browser access", "Open pull requests in T3 Code"]),
    (
      .sourceControl,
      [
        "GitHub accounts", "GitHub token", "Automatically pull", "Git fetch interval", "Default merge method", "Remove agent credits when merging",
        "Worktree branch naming", "Commit and pull request writing", "Follow pull request templates", "Review guides (beta)",
      ]
    ),
    (
      .storage,
      [
        "Reclaim freed database space", "Worktree cleanup", "Delete merged worktrees", "Delete inactive worktrees",
        "Keep worktrees with local changes", "Delete old browser artifacts", "Delete old rotated logs", "Keep usage history",
      ]
    ),
    (
      .connections,
      [
        "Rename environment", "Require approval for new devices", "Preview tunnel", "Clients", "Pairing links", "Linked environments",
        "Shared threads",
      ]
    ),
    (.usage, ["Usage limits", "Banked Codex resets"]),
    (.diagnostics, ["OpenTelemetry export", "Processes", "Traces"]),
  ]

  struct Hit: Identifiable {
    let page: SettingsPage
    let title: String
    var id: String { "\(page.rawValue) \(title)" }
  }

  static var all: [Hit] { rows.flatMap { page, titles in titles.map { Hit(page: page, title: $0) } } }

  static func hits(_ query: String) -> [Hit] {
    let words = query.split(separator: " ")
    guard !words.isEmpty else { return [] }
    return rows.flatMap { page, titles in
      titles.filter { title in words.allSatisfy { title.localizedStandardContains($0) } }.map { Hit(page: page, title: $0) }
    }
  }
}
