import SwiftUI
import T3Core

/// ClientSettings keys this Mac keeps, under the web's names (contracts
/// settings.ts `ClientSettingsSchema`) and defaults.
extension ClientSettings {
  /// `updated_at` (last user message), `created_at`, or `manual`.
  static var projectSortOrder: String { UserDefaults.standard.string(forKey: "sidebarProjectSortOrder") ?? "updated_at" }
  /// `locale`, `12-hour` or `24-hour`.
  static var timestampFormat: String { UserDefaults.standard.string(forKey: "timestampFormat") ?? "locale" }
  static var confirmThreadArchive: Bool { UserDefaults.standard.object(forKey: "confirmThreadArchive") as? Bool ?? false }
  static var confirmThreadDelete: Bool { UserDefaults.standard.object(forKey: "confirmThreadDelete") as? Bool ?? true }
  static var confirmThreadUnpin: Bool { UserDefaults.standard.object(forKey: "confirmThreadUnpin") as? Bool ?? false }
  /// 0 (the default) snaps panels open and closed, as the web does.
  static var panelAnimationDurationMs: Int { UserDefaults.standard.integer(forKey: "panelAnimationDurationMs") }
  static var pullRequestLinksOpenInApp: Bool {
    UserDefaults.standard.object(forKey: "pullRequestLinksOpenInApp") as? Bool ?? true
  }

  /// timestampFormat.ts `formatShortTimestamp`: hour and minute, in the
  /// system's clock unless the setting forces 12- or 24-hour.
  static func formatTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    switch timestampFormat {
    case "12-hour": formatter.setLocalizedDateFormatFromTemplate("hmm a")
    case "24-hour": formatter.setLocalizedDateFormatFromTemplate("HHmm")
    default: formatter.timeStyle = .short
    }
    return formatter.string(from: date)
  }

  /// A date with the time in the chosen format, for lists such as pull request activity.
  static func formatDateTime(_ date: Date) -> String {
    "\(date.formatted(date: .abbreviated, time: .omitted)), \(formatTime(date))"
  }
}

/// Sidebar actions that ask first when the matching confirmation setting is on.
struct ThreadActionConfirmation: Identifiable {
  let action: ThreadAction
  let title: String
  let environment: String
  let threadId: String
  var id: String { threadId }

  var verb: String {
    switch action {
    case .archive: "Archive"
    case .unpin: "Unpin"
    default: "Continue"
    }
  }

  /// Nil when the action runs without asking.
  static func needed(for action: ThreadAction, title: String, environment: String, threadId: String)
    -> ThreadActionConfirmation?
  {
    switch action {
    case .archive where ClientSettings.confirmThreadArchive, .unpin where ClientSettings.confirmThreadUnpin:
      ThreadActionConfirmation(action: action, title: title, environment: environment, threadId: threadId)
    default: nil
    }
  }
}
