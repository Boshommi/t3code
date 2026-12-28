import SwiftUI
import T3Core
import T3Net

/// Consent to read an agent's local usage files (client-runtime
/// state/usageAccess.ts). Servers skip agents without an answer and list them
/// in a summary's `accessRequests`, so until then their totals are empty.
enum UsageAccess {
  /// What showing an agent in Usage does; nil for one whose usage T3 Code can't read.
  static func sentence(_ driver: String) -> String? {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Counts its session history, and uses its sign-in to check limits."
    case "opencode": "Counts its usage history, and uses its Go key to check limits."
    case "cursor": "Gets your usage and limits from Grok Build."
    case "codex", "pi", "muse", "githubCopilot": "Counts its session history on your Usage page."
    default: nil
    }
  }

  static func reads(_ driver: String) -> String {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Session history and sign-in"
    case "opencode": "Usage database and Go key"
    case "cursor": "Account usage from Grok Build"
    default: "Session history"
    }
  }

  struct Prompt: Identifiable {
    let model: AppModel
    let environment: String
    let instanceId: String
    let driver: String
    let name: String
    let id: String
  }

  /// `unansweredUsageAccessRequests`: the summary's list, against the live
  /// settings, since a scan may have begun before the last answer.
  @MainActor static func prompts(_ model: AppModel, label: String, summary: JSON?) -> [Prompt] {
    let live = model.config["providers"]?.array ?? []
    guard !model.serverSettings.isNull, SessionAccess.shared.allows("providers:manage", on: model) else { return [] }
    return (summary?["accessRequests"]?.array ?? []).compactMap { request in
      guard let id = request["instanceId"]?.string, let driver = request["driver"]?.string,
        model.serverSettings["providerInstances"]?[id]?["usageAccess"] == nil,
        let provider = live.first(where: { $0["instanceId"]?.string == id }), provider["enabled"]?.bool == true
      else { return nil }
      return Prompt(
        model: model, environment: label, instanceId: id, driver: driver,
        name: provider["displayName"]?.string ?? ProviderDriver.label(driver) ?? driver, id: "\(model.key)\n\(id)")
    }
  }
}

/// "Show agent usage?" (UsageAccessDialog.tsx `UsageAccessQuestion`).
struct UsageAccessQuestion: View {
  let prompts: [UsageAccess.Prompt]
  let answered: () -> Void
  @State private var declined: Set<String> = []
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    let environments = Set(prompts.map(\.environment))
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Show agent usage?").font(.title3.weight(.semibold))
        Text("T3 Code reads these from each agent, system-wide. Pick which agents to allow.")
          .font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground)
      }
      SettingsCard {
        ForEach(prompts) { prompt in
          HStack(spacing: 12) {
            ProviderMarkView(driver: prompt.driver).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
              Text(environments.count > 1 ? "\(prompt.name) · \(prompt.environment)" : prompt.name).font(Theme.Text.sm.weight(.medium))
              Text(UsageAccess.reads(prompt.driver)).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
            }
            Spacer()
            SettingsSwitch(isOn: Binding(
              get: { !declined.contains(prompt.id) },
              set: { on in if on { declined.remove(prompt.id) } else { declined.insert(prompt.id) } }))
            .accessibilityLabel(prompt.name)
          }
          .padding(.horizontal, 14).padding(.vertical, 12)
        }
      }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      HStack {
        Spacer()
        Button("Don't allow") { Task { await answer(allowing: false) } }
        Button("Allow") { Task { await answer(allowing: true) } }
          .buttonStyle(.borderedProminent)
          .disabled(prompts.allSatisfy { declined.contains($0.id) })
      }
      .disabled(saving)
    }
    .frame(maxWidth: 420)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 32)
  }

  private func answer(allowing: Bool) async {
    saving = true
    defer { saving = false }
    error = nil
    // One at a time: each save rewrites one instance from the settings the last one returned.
    for prompt in prompts {
      let allowed = allowing && !declined.contains(prompt.id)
      let payload = SettingsPatch.usageAccess(
        settings: prompt.model.serverSettings, instanceId: prompt.instanceId, driver: prompt.driver, allowed: allowed)
      guard await prompt.model.updateSettings(payload) else {
        error = "Could not save usage access. \(prompt.model.actionError ?? "")"
        return
      }
    }
    answered()
  }
}

/// Banked resets by account, each used on request (UsageLimits.tsx `useResetCredit`).
struct ResetCreditsSection: View {
  let models: [(model: AppModel, label: String)]
  let hiddenDrivers: Set<String>
  @State private var confirming: Choice?
  @State private var busy: String?
  @State private var status: (id: String, text: String)?

  struct Choice: Identifiable {
    let model: AppModel
    let driver: String
    let account: String
    let title: String
    let detail: String
    let input: JSON
    let id: String
  }

  var body: some View {
    let choices = models.flatMap { Self.choices($0.model, label: models.count > 1 ? $0.label : nil) }
      .filter { !hiddenDrivers.contains($0.driver) }
    if !choices.isEmpty {
      SettingsSection("Banked resets") {
        ForEach(choices) { choice in
          SettingsRow("\(choice.account): \(choice.title)", description: choice.detail, status: {
            if let status, status.id == choice.id { Text(status.text) }
          }) {
            Button(busy == choice.id ? "Using…" : "Use reset") { confirming = choice }
              .controlSize(.small)
              .disabled(busy != nil || !SessionAccess.shared.allows("providers:manage", on: choice.model))
          }
        }
      }
      .alert(
        "Use a reset credit?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
        presenting: confirming
      ) { choice in
        Button("Cancel", role: .cancel) {}
        Button("Use credit") { Task { await use(choice) } }
      } message: { choice in
        Text("\(choice.account): \(choice.title). \(choice.detail) This can't be undone.")
      }
    }
  }

  private func use(_ choice: Choice) async {
    let id = choice.id
    busy = id
    defer { busy = nil }
    do {
      let result = try await choice.model.setupCall("provider.consumeResetCredit", choice.input)
      let outcomes = [
        "reset": "Limits reset.", "nothingToReset": "Nothing to reset right now.", "noCredit": "No reset credit is left.",
        "alreadyRedeemed": "This credit was already used.",
      ]
      status = (id, result["warning"]?.string ?? outcomes[result["outcome"]?.string ?? ""] ?? "Done.")
    } catch {
      status = (id, setupErrorMessage(error, fallback: "Could not use the reset credit."))
    }
  }

  private static func choices(_ model: AppModel, label: String?) -> [Choice] {
    var out: [Choice] = []
    func add(_ driver: String, _ account: String, _ limits: JSON?, hub: (source: String, account: String)?, instance: String?) {
      guard let credits = limits?["resetCredits"], (credits["availableCount"]?.int ?? 0) > 0 else { return }
      let name = label.map { "\(account) · \($0)" } ?? account
      func append(_ title: String, _ detail: String, _ creditId: String?) {
        guard let input = ProviderSetupPayload.consumeResetCredit(
          instanceId: instance, sourceId: hub?.source, accountId: hub?.account, creditId: creditId)
        else { return }
        out.append(Choice(model: model, driver: driver, account: name, title: title, detail: detail, input: input, id: "\(model.key)\n\(input)"))
      }
      let expiry = { (iso: String?) in
        UsageFormat.date(iso).map { " Expires \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""
      }
      if let options = credits["options"]?.array, !options.isEmpty {
        for option in options where (option["availableCount"]?.int ?? 0) > 0 {
          append(
            "\(option["label"]?.string ?? "Reset") (\(option["availableCount"]?.int ?? 0))",
            (option["description"]?.string ?? "") + expiry(option["expiresAt"]?.string), option["creditId"]?.string)
        }
      } else {
        let count = credits["availableCount"]?.int ?? 0
        append(
          "\(count) reset \(count == 1 ? "credit" : "credits")", "Refills this account's limits now." + expiry(credits["nextExpiresAt"]?.string),
          credits["nextCreditId"]?.string)
      }
    }
    for provider in model.config["providers"]?.array ?? [] where provider["enabled"]?.bool == true {
      let driver = provider["driver"]?.string ?? ""
      add(
        driver, provider["displayName"]?.string ?? ProviderDriver.label(driver) ?? driver, provider["usageLimits"], hub: nil,
        instance: provider["instanceId"]?.string)
    }
    for source in model.config["usageLimitSources"]?.array ?? [] {
      for account in source["accounts"]?.array ?? [] {
        let id = account["id"]?.string ?? ""
        add(
          account["driver"]?.string ?? "", account["email"]?.string.map(LimitAccount.initials) ?? id, account["usageLimits"],
          hub: (source.id ?? "", id), instance: nil)
      }
    }
    return out
  }
}
