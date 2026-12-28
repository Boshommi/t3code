import SwiftUI
import T3Core

/// Settings → Maintenance (`MaintenanceSettingsPanel`).
struct MaintenanceSettingsView: View {
  let scope: SettingsScope
  @State private var databases: [String: JSON] = [:]

  var body: some View {
    let project = scope.project != nil
    SettingsSection("Updates") {
      SettingsToggleRow(
        "Provider update checks",
        description:
          "Check installed provider CLIs for newer available versions and fetch model catalog updates. When off, new models may not appear.",
        setting: "enableProviderUpdateChecks")
      SettingsToggleRow(
        "Continue threads after restarts",
        description: "Automatically resume interrupted threads after an update, crash, or machine restart on the selected environments.",
        setting: "continueThreadsAfterServerUpdate")
    }
    .modifier(EnvironmentFeeds(models: scope.models, method: "server.getDatabaseStorage", values: $databases))
    SettingsSection("Background activity") {
      BackgroundActivityRow(scope: scope)
      if scope.has("keepAwakeWhileAgentsWork") {
        SettingsToggleRow(
          "Keep awake while agents work",
          description:
            "Stop the computer from going to sleep while agents are working, and let it sleep once they finish. Closing a laptop lid still puts it to sleep.",
          setting: "keepAwakeWhileAgentsWork")
      }
    }
    if !project, scope.supports("storageCleanup") {
      SettingsSection("Artifacts and logs") {
        age(
          "browserArtifactsAfterDays", "Delete old browser artifacts",
          "Delete saved browser captures after this many days. Older capture links will no longer open.")
        age(
          "logsAfterDays", "Delete old rotated logs",
          "Delete inactive rotated log files after this many days. Current logs are kept.")
      }
    }
    CleanupRunSection(scope: scope)
    DatabaseSection(scope: scope, stored: databases)
    if !project, scope.has("usageHistoryRetentionDays") { UsageHistorySection(scope: scope) }
    SettingsSection("Diagnostics") {
      if !project, scope.supports("agentFeedback") { agentFeedback }
      SettingsRow(
        "Diagnostics",
        description: scope.models.count > 1
          ? "Inspect processes, resource use, and logs on one environment at a time."
          : "Inspect processes, resource use, and logs on this environment."
      ) {
        WebButton("View diagnostics", variant: .outline, size: .sm) { SettingsModel.shared.open(.diagnostics) }
      }
    }
  }

  private func age(_ key: String, _ title: String, _ detail: String) -> some View {
    SettingsRow(title, description: detail) {
      if scope.isMixed("storageCleanup", key) { Text("Mixed across selected machines") }
    } control: {
      RetentionControl(label: title, days: scope.value("storageCleanup", key).int) { days in
        scope.write("storageCleanup", key, days.map { .number(Double($0)) } ?? .null)
      }
      .settingsLock(scope.lock("storageCleanup"))
    }
  }

  private var agentFeedback: some View {
    let mode = scope.value("agentFeedback", "mode").string ?? "on-request"
    return ServerChoiceRow(
      title: "Agent feedback",
      description: scope.isMixed("agentFeedback", "mode")
        ? "The selected environments use different modes."
        : mode == "off"
          ? "Agents send no feedback to the T3 team."
          : mode == "auto"
            ? "Agents also report T3 Code problems they hit on their own, such as a T3 tool that failed."
            : "When you ask, agents show you a short report about T3 Code and send it to the T3 team if you approve.",
      key: "agentFeedback", field: "mode",
      options: [.init("off", "Off"), .init("on-request", "When I ask"), .init("auto", "Automatic")])
  }
}

// MARK: - Background activity (BackgroundActivitySettings.tsx)

private struct BackgroundActivityRow: View {
  let scope: SettingsScope
  @State private var configuring = false

  private static let key = "backgroundActivity"
  static let labels = ["balanced": "Balanced", "performance": "Performance", "battery-saver": "Battery saver"]
  private static let details = [
    "balanced": "Pauses probes for idle clients, locked hosts, or low power mode.",
    "performance": "Allows scoped background probes while any subscribed client remains connected.",
    "battery-saver": "Also pauses background probes when the host or client is on battery.",
  ]

  var body: some View {
    let activity = BackgroundActivity(scope.model.serverSettings)
    let mixed = scope.isMixed(Self.key)
    let single = scope.models.count == 1 && scope.project == nil
    let option = activity.option
    SettingsRow(
      "Background activity",
      description: option == "advanced"
        ? "Uses custom intervals. Shared policy: \(Self.labels[activity.profile] ?? activity.profile)." : Self.details[activity.profile]
    ) {
      SettingsSelect(
        "Background activity",
        selection: Binding(
          get: { mixed ? "" : option },
          set: { next in
            if next == "advanced" { configuring = true } else {
              scope.set(Self.key, ["schemaVersion": 1, "profile": .string(next), "overrides": [:]])
            }
          }),
        options: BackgroundActivity.profiles.map { .init($0, Self.labels[$0] ?? $0) }
          + [.init("advanced", single ? "Advanced" : "Advanced (one environment)", disabled: !single)],
        placeholder: "Mixed")
      if option == "advanced", single {
        WebButton(icon: .settings2, label: "Configure background activity", variant: .outline, size: .iconSm) { configuring = true }
          .webTooltip("Configure background activity", describes: false)
      }
    }
    .setting(Self.key)
    .titleAccessory(
      Icon(.info, size: 14).foregroundStyle(Theme.mutedForeground)
        .webTooltip(
          "This shared policy gates background work such as Git refreshes and provider health probes after their individual intervals elapse."))
    .webDialog(isPresented: $configuring, width: 576) { BackgroundActivityDialog(model: scope.model) }
  }
}

private struct BackgroundActivityDialog: View {
  let model: AppModel
  @Environment(\.webDismiss) private var dismiss

  private static let pauses = [
    ("pauseWhenHostLocked", "Pause when host is locked"), ("pauseWhenHostLowPower", "Pause on host low power"),
    ("pauseWhenClientLowPower", "Pause on client low power"), ("pauseWhenOnBattery", "Pause on battery"),
  ]

  var body: some View {
    let activity = BackgroundActivity(model.serverSettings)
    WebDialog("Background Activity", description: "Tune the shared power policy and the background intervals that feed it.") {
      VStack(spacing: 0) {
        row("Shared policy", "Controls whether background work may run after a subscribed interval fires.") {
          SettingsSelect(
            "Shared policy",
            selection: Binding(get: { activity.profile }, set: { save(BackgroundActivity.policy(model.serverSettings, $0)) }),
            options: BackgroundActivity.profiles.map { .init($0, BackgroundActivityRow.labels[$0] ?? $0) })
        }
        interval("Git fetch interval", "Refresh remote branch status in the background.", "automaticGitFetchInterval", 0, 5, activity)
        interval(
          "Provider health interval",
          "Refresh provider availability, versions, and auth state. Model catalog updates follow Provider update checks.",
          "providerHealthRefreshInterval", 0, 30, activity)
        interval("Host power monitor", "Poll host power state while clients are active.", "hostPowerMonitorActiveInterval", 5, 5, activity)
        interval(
          "Idle host monitor", "Poll host power state when no foreground client is active.", "hostPowerMonitorIdleInterval", 5, 30, activity)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)], spacing: 0) {
          ForEach(Self.pauses, id: \.0) { key, label in
            HStack {
              Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
              Spacer(minLength: Zoom.px(12))
              WebSwitch(
                isOn: Binding(
                  get: { activity.values[key]?.bool ?? false },
                  set: { save(BackgroundActivity.override(model.serverSettings, key, .bool($0))) }), label: label)
            }
            .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
          }
        }
      }
      .padding(Theme.borderWidth)
      .outline(Theme.border, radius: Theme.Radius.lg)
    } footer: {
      WebButton("Reset all", variant: .outline) { save(SettingsPatch.set("backgroundActivity", SettingsCatalog.server["backgroundActivity"] ?? .null)) }
      WebDialogAction("Done") { dismiss() }
    }
  }

  private func save(_ payload: JSON) { Task { await model.updateSettings(payload) } }

  private func row(_ title: String, _ detail: String, @ViewBuilder control: () -> some View) -> some View {
    HStack(spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(detail).textStyle(.xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Zoom.px(8)) { control() }.fixedSize()
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    .divider(.bottom)
  }

  private func interval(_ title: String, _ detail: String, _ key: String, _ minimum: Int, _ step: Int, _ activity: BackgroundActivity)
    -> some View
  {
    let seconds = activity.seconds(key)
    return row(title, detail) {
      WebNumberField(
        "\(title) in seconds",
        value: Binding(get: { seconds }, set: { save(BackgroundActivity.override(model.serverSettings, key, .number(Double($0) * 1000))) }),
        in: minimum...86_400, step: step, size: .sm
      )
      .frame(width: Zoom.px(128))
      Text(seconds == 1 ? "second" : "seconds").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    }
  }
}

// MARK: - Cleanup

extension AppModel {
  /// A stream whose latest value counts, for as long as the calling task lives.
  func follow(_ method: String, into apply: @escaping @MainActor (JSON) -> Void) async {
    guard let connection = viewConnection else { return }
    do {
      for try await values in connection.stream(method, payload: [:]) { if let last = values.last { apply(last) } }
    } catch {}
  }
}

/// Follows one stream on each of the scope's environments.
private struct EnvironmentFeeds: ViewModifier {
  let models: [AppModel]
  let method: String
  @Binding var values: [String: JSON]

  func body(content: Content) -> some View {
    content.background {
      ForEach(models, id: \.key) { model in
        Color.clear.task(id: model.key) { await model.follow(method) { values[model.key] = $0 } }
      }
    }
  }
}

/// `CleanupSection`: run the rules now, and what the last run did.
private struct CleanupRunSection: View {
  let scope: SettingsScope
  @State private var reports: [String: JSON] = [:]
  @State private var running = false

  private var supported: [AppModel] { scope.models.filter { $0.capabilities["storageCleanupRun"]?.bool == true } }

  var body: some View {
    let supported = supported
    if !supported.isEmpty {
      let several = supported.count > 1
      let hasRules = supported.contains(where: Self.hasRules)
      let done = supported.filter { reports[$0.key]?.object != nil }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        SettingsSection("Cleanup") {
          SettingsRow(
            "Delete now",
            description: hasRules
              ? supported.map { (several ? "\(scope.state.label($0)): " : "") + Self.summary(reports[$0.key]) }.joined(separator: "\n")
              : "Turn on a cleanup rule to use this."
          ) {
            WebButton(running ? "Deleting…" : "Delete now", variant: .outline, size: .sm) { Task { await run() } }
              .disabled(running || !hasRules || !supported.contains(where: canRun))
          }
        }
        if !done.isEmpty {
          SettingsFold(title: "Last run", summary: folded(done)) {
            ForEach(done, id: \.key) { model in results(reports[model.key] ?? .null, scope.state.label(model)) }
          }
        }
      }
      .modifier(EnvironmentFeeds(models: supported, method: "server.getStorageCleanupReport", values: $reports))
    }
  }

  private func canRun(_ model: AppModel) -> Bool { SessionAccess.shared.allows("settings:write", on: model) }

  private static func hasRules(_ model: AppModel) -> Bool {
    let enabled = { (rules: JSON?) in
      (rules?.object ?? [:]).contains { key, value in key != "worktreeKeepWhen" && (value.number != nil || value.bool == true) }
    }
    return enabled(model.serverSettings["storageCleanup"])
      || (model.serverSettings["projectSettingsOverrides"]?.object ?? [:]).values.contains {
        $0["worktreeCleanup"]?["mode"]?.string == "custom" && enabled($0["worktreeCleanup"]?["rules"])
      }
  }

  private static func counts(_ report: JSON) -> String {
    let counts = report["counts"]
    let failed = counts?["failed"]?.int ?? 0
    return "\(counts?["removed"]?.int ?? 0) removed, \(counts?["kept"]?.int ?? 0) kept" + (failed > 0 ? ", \(failed) failed" : "")
  }

  private static func summary(_ report: JSON?) -> String {
    guard let report else { return "Loading last run…" }
    guard report.object != nil else { return "Cleanup hasn't run yet." }
    let failed = report["counts"]?["failed"]?.int ?? 0
    let ago = IssueText.ago(report["finishedAt"]?.string)
    return "Last run \(ago == "now" ? "just now" : ago). \(SettingsFormat.bytes(report["bytesFreed"]?.number ?? 0)) recovered."
      + (failed > 0 ? " \(failed) \(failed == 1 ? "item" : "items") couldn't be removed." : "")
  }

  private func folded(_ done: [AppModel]) -> String {
    let all = done.map { Self.counts(reports[$0.key] ?? .null) }
    if scope.models.count <= 1 { return all[0] }
    if done.count == scope.models.count, Set(all).count == 1 { return "\(all[0]) on every machine" }
    return zip(done, all).map { "\(scope.state.label($0)): \($1)" }.joined(separator: " · ")
  }

  @ViewBuilder private func results(_ report: JSON, _ machine: String) -> some View {
    let entries = report["entries"]?.array ?? []
    let omitted = report["omittedCount"]?.int ?? 0
    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in CleanupEntryRow(entry: entry, machine: machine) }
    if omitted > 0 { note("\(machine): \(omitted.formatted()) more \(omitted == 1 ? "result" : "results").") }
    if entries.isEmpty, omitted == 0 { note("\(machine): Nothing needed cleanup.") }
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
  }

  private func run() async {
    running = true
    defer { running = false }
    for model in supported where canRun(model) {
      do {
        let report = try await model.setupCall("server.runStorageCleanup", [:])
        reports[model.key] = report
        if let failure = report["entries"]?.array?.first(where: { $0["outcome"]?.string == "failed" }) {
          WebToasts.show(.error, "Cleanup failed on \(scope.state.label(model))", description: failure["reason"]?.string)
        }
      } catch {
        WebToasts.show(
          .error, "Could not run cleanup on \(scope.state.label(model))", description: setupErrorMessage(error, fallback: "An error occurred."))
      }
    }
  }
}

private struct CleanupEntryRow: View {
  let entry: JSON
  let machine: String

  var body: some View {
    let (kind, outcome, path) = (entry["kind"]?.string, entry["outcome"]?.string, entry["path"]?.string)
    let name = kind == "worktree"
      ? (entry["threadId"]?.string == nil ? path : path.map { ($0 as NSString).lastPathComponent }) ?? "Worktrees"
      : kind == "logs" ? "Rotated logs" : "Browser artifacts"
    let facts = [("Machine", machine), ("Project", entry["projectPath"]?.string), ("Folder", path), ("Thread", entry["threadTitle"]?.string)]
    HStack(spacing: Zoom.px(32)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text(name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(entry["reason"]?.string ?? "").textStyle(.xs.leading(18))
          .foregroundStyle(outcome == "failed" ? Theme.destructive : Theme.mutedForeground)
        Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(4)) {
          ForEach(facts.filter { $0.1 != nil }, id: \.0) { label, value in
            GridRow {
              Text(label).textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground)
              Text(value ?? "").textStyle(.xs.leading(18), mono: label == "Project" || label == "Folder")
                .foregroundStyle(Theme.foreground.opacity(0.8))
            }
          }
        }
        .padding(.leading, Zoom.px(12)).divider(.leading, Theme.border.opacity(0.6)).padding(.top, Zoom.px(4))
      }
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      if !sizes.isEmpty { Text(sizes).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private var sizes: String {
    let (bytes, freed, files) = (entry["bytes"]?.number, entry["bytesFreed"]?.number, entry["files"]?.int)
    guard entry["outcome"]?.string == "removed" || (entry["outcome"]?.string == "kept" && (bytes != nil || freed != nil)) else { return "" }
    return [
      entry["kind"]?.string == "worktree" ? nil : files.map { "\($0.formatted()) \($0 == 1 ? "file" : "files")" },
      bytes.map { SettingsFormat.bytes($0) }, freed.map { "\(SettingsFormat.bytes($0)) freed" },
    ].compactMap { $0 }.joined(separator: " · ")
  }
}

// MARK: - Database (DatabaseStorageNotice.tsx)

/// Offers to reclaim the space on every machine whose database still holds at least 1 GiB of freed pages.
private struct DatabaseSection: View {
  let scope: SettingsScope
  let stored: [String: JSON]
  @State private var restarting: Set<String> = []
  @State private var confirming: String?

  @MainActor private struct Offer: @MainActor Identifiable {
    let model: AppModel
    let label: String
    let status: JSON
    var id: String { model.key }
    private var incremental: Bool { status["incrementalVacuumEnabled"]?.bool == true }
    var reclaimable: Bool {
      status[incremental ? "canReclaimIncremental" : "canReclaim"]?.bool == true && SessionAccess.shared.allows("settings:write", on: model)
    }
    var amount: String { String(format: "%.1f GiB", (status["reclaimableBytes"]?.number ?? 0) / 1_073_741_824) }
    var failure: String? { status["reclaimFailure"]?.string }
    var minutes: Int {
      max(1, Int((((status["databaseBytes"]?.number ?? 0) - (status["reclaimableBytes"]?.number ?? 0)) / 1_073_741_824 / 2).rounded(.up)))
    }
    var detail: String {
      if let failure { return "The last attempt failed: \(failure)" }
      let offline = "It will be offline for about \(minutes) min."
      return incremental
        ? "Shrinks on its own over time. Reclaiming it now restarts T3 Code there. \(offline)" : "Restarts T3 Code there. \(offline)"
    }
  }

  var body: some View {
    let offers = scope.models.compactMap { model -> Offer? in
      guard let status = stored[model.key], (status["reclaimableBytes"]?.number ?? 0) >= 1_073_741_824 else { return nil }
      return Offer(model: model, label: scope.state.label(model), status: status)
    }
    let asked = offers.first { $0.id == confirming }
    if !offers.isEmpty {
      SettingsSection("Database") {
        SettingsRow(
          "Reclaim freed database space",
          description: "These databases still hold space freed by history cleanup."
            + (offers.allSatisfy(\.reclaimable)
              ? ""
              : " If a machine shows a command, run it there. It restarts the background service. Quit the desktop app first if it hosts the environment."))
        ForEach(offers) { row($0) }
      }
      .webAlert(
        "Reclaim \(asked?.amount ?? "") on \(asked?.label ?? "")?",
        isPresented: Binding(get: { asked != nil }, set: { if !$0 { confirming = nil } }),
        message:
          "T3 Code on \(asked?.label ?? "") stops, rebuilds its database, and starts again. It will be offline for about \(asked?.minutes ?? 1) min. Running agents stop when it restarts."
      ) {
        WebButton("Restart and reclaim") {
          confirming = nil
          if let asked { Task { await reclaim(asked) } }
        }
      }
    }
  }

  @ViewBuilder private func row(_ offer: Offer) -> some View {
    let title = "\(offer.amount) on \(offer.label)"
    if offer.reclaimable {
      let waiting = restarting.contains(offer.id) && offer.failure == nil
      SettingsRow(title, description: offer.detail) {
        WebButton(waiting ? "Restarting…" : "Reclaim", variant: .outline, size: .sm) { confirming = offer.id }.disabled(waiting)
      }
    } else {
      let command = offer.status["compactCommand"]?.string ?? ""
      SettingsRow(title) {
        Text(command).textStyle(.xs, mono: true).textSelection(.enabled)
      } control: {
        WebButton("Copy command", variant: .outline, size: .sm) { copyToPasteboard(command) }
      }
    }
  }

  private func reclaim(_ offer: Offer) async {
    restarting.insert(offer.id)
    do {
      _ = try await offer.model.setupCall("server.reclaimDatabaseSpace", [:])
      WebToasts.show(
        .success, "Reclaiming \(offer.amount) on \(offer.label)",
        description: "T3 Code there restarts and is back in about \(offer.minutes) min.")
    } catch {
      restarting.remove(offer.id)
      WebToasts.show(
        .error, "Could not reclaim space on \(offer.label)", description: setupErrorMessage(error, fallback: "An error occurred."))
    }
  }
}

/// How long usage read from the agents stays; only this app has a control for it.
private struct UsageHistorySection: View {
  let scope: SettingsScope

  var body: some View {
    let key = "usageHistoryRetentionDays"
    let days = scope.value(key).int
    let choices = [30, 92, 180, 365]
    SettingsSection("Usage history") {
      SettingsRow(
        "Keep usage history",
        description: "How long the environment keeps the usage it read from your agents, such as Claude history that Claude itself deletes after 30 days."
      ) {
        SettingsSelect(
          "Keep usage history",
          selection: Binding(
            get: { scope.isMixed(key) ? -1 : days ?? 0 }, set: { scope.set(key, $0 == 0 ? "unlimited" : .number(Double($0))) }),
          options: Set(choices + (days.map { [$0] } ?? [])).sorted().map { .init($0, "\($0) days") } + [.init(0, "Unlimited")],
          placeholder: "Mixed")
      }
      .setting(key)
    }
  }
}
