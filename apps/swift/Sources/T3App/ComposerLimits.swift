import AppKit
import SwiftUI
import T3Core

/// AccountQuotaBadge.tsx: "12% left" or "Back in 3h" beside the model name,
/// only while the account runs low. The clock ticks only while a badge shows.
struct QuotaBadge: View {
  let limits: JSON?

  var body: some View {
    if QuotaAlert(limits, now: Date()) != nil {
      TimelineView(.everyMinute) { context in
        if let alert = QuotaAlert(limits, now: context.date) {
          Text(alert.label(now: context.date))
            .font(Theme.Text.xs.weight(.medium)).monospacedDigit().lineLimit(1)
            .foregroundStyle(alert.tint)
            .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2))
            .background(alert.tint.opacity(0.12), in: Capsule())
            .help(QuotaAlert.details(limits, now: context.date).joined(separator: "\n"))
        }
      }
      .fixedSize()
    }
  }
}

extension QuotaAlert {
  var tint: Color {
    if case .low = self { Theme.warning } else { Theme.error }
  }

  /// A menu is drawn once, so it names the time instead of counting down to it.
  func menuLabel(now: Date) -> String {
    switch self {
    case .low(let remaining): "\(remaining)% left"
    case .empty(nil): "limit reached"
    case .empty(let backAt?): "back \(Self.time(backAt, now: now))"
    }
  }
}

/// UsageLimitRecoveryBanner.tsx, plus a way onto another account of the same provider.
struct LimitStopBanner: View {
  let stop: LimitStop
  let thread: ThreadModel
  let app: AppModel
  @State private var saving = false

  private static let adminRequest =
    "I've reached the limit for using my ChatGPT plan in T3 Code. Could you increase our workspace's usage limits so I can continue?\n\nGo to admin.openai.com → Workspace → Usage limits. Thank you!"

  /// Ready accounts of the thread's provider that offer its model.
  private var accounts: [(provider: ProviderOption, model: ProviderOption.Model)] {
    guard let settings = thread.settings, let own = app.providers.first(where: { $0.id == settings.instanceId }) else { return [] }
    return app.providers.compactMap { provider in
      guard provider.id != own.id, provider.driver == own.driver, provider.ready, provider.available,
        let model = provider.models.first(where: { $0.id == settings.model })
      else { return nil }
      return (provider, model)
    }
  }

  var body: some View {
    // Redraws once, when the reset passes.
    TimelineView(.explicit([.distantPast] + [stop.resetDate].compactMap { $0 })) { _ in
      let now = Date()
      let passed = stop.resetDate.map { $0 <= now } ?? false
      ComposerNotice(icon: "gauge.with.dots.needle.67percent", title: stop.title, detail: stop.detail(now: now), tint: Theme.warning) {
        HStack(spacing: Zoom.px(12)) {
          if stop.canSchedule, thread.pendingRequests.isEmpty, let resetAt = stop.resetAt {
            let snoozed = stop.snoozed && !passed
            Button(stop.resumes ? "Cancel Auto-Resume" : passed ? "Resume Now" : "Resume at Reset") {
              save(resetAt, autoResume: !stop.resumes)
            }
            Button(snoozed ? "Wake Now" : "Snooze Until Reset") { save(resetAt, snooze: !snoozed) }
              .disabled(passed)
          }
          if !accounts.isEmpty {
            Menu("Switch Account") {
              ForEach(accounts, id: \.provider.id) { account in
                let quota = QuotaAlert(account.provider.limits, now: now).map { " (\($0.menuLabel(now: now)))" } ?? ""
                Button(account.provider.name + quota) { move(to: account.provider, model: account.model) }
              }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Your next message continues this thread on the account you pick")
          }
          if stop.workspaceLimit {
            Button("Copy Request for Admin") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(Self.adminRequest, forType: .string)
            }
          } else if stop.chatGptLimit {
            Button("View Usage") { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/#settings/Usage")!) }
          }
        }
        .disabled(saving || !app.allows("orchestration:operate"))
      }
    }
  }

  private func save(_ resetAt: String, autoResume: Bool? = nil, snooze: Bool? = nil) {
    saving = true
    Task {
      await thread.dispatch(
        ThreadCommands.limitRecovery(
          threadId: thread.threadId, runId: stop.runId, resetAt: resetAt, autoResume: autoResume, snooze: snooze))
      saving = false
    }
  }

  private func move(to provider: ProviderOption, model: ProviderOption.Model) {
    guard let settings = thread.settings else { return }
    var selection = settings.switching(to: model, of: provider)
    if let options = settings.modelSelection["options"] { selection = selection.setting("options", options) }
    Task { await thread.setModelSelection(selection) }
  }
}
