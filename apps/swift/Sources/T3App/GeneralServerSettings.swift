import SwiftUI
import T3Core

extension AppModel {
  /// Older servers report no value for a setting they don't have.
  func hasSetting(_ key: String) -> Bool { serverSettings[key] != nil }

  func settingChoice(_ key: String, default fallback: String) -> Binding<String> {
    Binding(
      get: { self.serverSettings[key]?.string ?? fallback },
      set: { value in Task { await self.updateSettings(SettingsPatch.set(key, .string(value))) } })
  }
}

/// The server-stored parts of Settings → General.
struct GeneralServerSettingsSections: View {
  let model: AppModel

  var body: some View {
    let settings = model.serverSettings
    newThreads(settings)
    if model.hasSetting("snoozePresets") { SnoozePresetsSection(model: model) }
    limits(settings)
    autoSettle(settings)
    ThreadOrganisationSettingsSection(model: model)
    textGeneration(settings)
    SettingsSection("Behavior") {
      SettingsRow(
        "Response streaming",
        description: settings["responseStreamingMode"]?.string == "turn"
          ? "Text appears once the agent finishes its turn." : "Each paragraph or code block appears as soon as it is complete."
      ) {
        Picker("Response streaming", selection: model.settingChoice("responseStreamingMode", default: "paragraph")) {
          Text("By paragraph").tag("paragraph")
          Text("Whole turn").tag("turn")
        }
        .settingsPicker()
      }
      SettingsToggleRow(
        "Continue threads after restarts",
        description: "Automatically resume interrupted threads after an update, crash, or machine restart.",
        isOn: model.settingToggle("continueThreadsAfterServerUpdate"))
      if model.hasSetting("keepAwakeWhileAgentsWork") {
        SettingsToggleRow(
          "Keep awake while agents work",
          description:
            "Stop the computer from going to sleep while agents are working, and let it sleep once they finish. Closing a laptop lid still puts it to sleep.",
          isOn: model.settingToggle("keepAwakeWhileAgentsWork"))
      }
      background(settings)
    }
    SettingsSection("Updates") {
      SettingsToggleRow(
        "Provider update checks",
        description:
          "Check installed provider CLIs for newer available versions and fetch model catalog updates. When off, new models may not appear.",
        isOn: model.settingToggle("enableProviderUpdateChecks"))
      if model.hasSetting("autoUpdateProviders") {
        SettingsToggleRow("Automatically update provider CLIs", isOn: model.settingToggle("autoUpdateProviders"))
      }
    }
    PrivacySettingsSection(model: model)
  }

  @ViewBuilder private func newThreads(_ settings: JSON) -> some View {
    SettingsSection("New threads") {
      SettingsRow("Default model", description: "The model new threads start with.") {
        ModelSelectionPicker(
          title: "Default model", model: model, selection: settings["defaultModelSelection"], noneLabel: "Automatic"
        ) { value in Task { await model.updateSettings(SettingsPatch.set("defaultModelSelection", value ?? .null)) } }
        .settingsPicker()
      }
      if model.hasSetting("fallbackModelSelection") {
        SettingsRow("Fallback model", description: "Used when a thread's model isn't available.") {
          ModelSelectionPicker(
            title: "Fallback model", model: model, selection: settings["fallbackModelSelection"], noneLabel: "None"
          ) { value in Task { await model.updateSettings(SettingsPatch.set("fallbackModelSelection", value ?? .null)) } }
          .settingsPicker()
        }
      }
      SettingsRow("Permissions") {
        Picker("Permissions", selection: model.settingChoice("defaultRuntimeMode")) {
          ForEach(ComposerSettings.runtimeModes, id: \.id) { Text($0.label).tag($0.id) }
        }
        .settingsPicker()
      }
      SettingsRow("Workspace") {
        Picker("Workspace", selection: model.settingChoice("defaultThreadEnvMode")) {
          Text("Default").tag("")
          Text("Project folder").tag("local")
          Text("New worktree").tag("worktree")
        }
        .settingsPicker()
      }
      SettingsRow("Add project starts in", description: "Leave empty to use “~/” when Add Project opens.") {
        SettingsTextField(value: settings["addProjectBaseDirectory"]?.string ?? "", placeholder: "~/") { value in
          await model.updateSettings(SettingsPatch.set("addProjectBaseDirectory", .string(SettingsPatch.trimmed(value))))
        }
      }
    }
    SettingsSection("Worktrees") {
      if model.capabilities["worktreesDirectory"]?.bool == true {
        SettingsRow(
          "Worktree location",
          description:
            "Folder where new worktrees are created, on any drive, such as ~/worktrees. Existing worktrees stay where they are. Leave empty to create them inside each project, in .t3/worktrees."
        ) {
          SettingsTextField(value: settings["worktreesDirectory"]?.string ?? "", placeholder: "Default") { value in
            await model.updateSettings(SettingsPatch.set("worktreesDirectory", .string(SettingsPatch.trimmed(value))))
          }
        }
      }
      SettingsToggleRow(
        "Start from remote",
        description:
          "Uses the latest commit of the base branch’s tracked remote branch, even if its name differs. Otherwise uses the same-named branch on origin. Uses your local branch if that remote branch is missing.",
        isOn: model.settingToggle("newWorktreesStartFromOrigin"))
      SettingsRow("Submodules") {
        Picker("Submodules", selection: model.settingChoice("worktreeSubmodules")) {
          Text("Default").tag("")
          Text("All, recursively").tag("recursive")
          Text("Top level only").tag("top-level")
          Text("None").tag("none")
        }
        .settingsPicker()
      }
    }
  }

  private func limits(_ settings: JSON) -> some View {
    SettingsSection("Usage limits") {
      SettingsToggleRow(
        "Resume after usage limits",
        description: "Automatically resume threads when their usage limits reset. You can cancel auto-resume in each thread.",
        isOn: model.settingToggle("autoResumeLimitedThreads"))
      SettingsToggleRow(
        "Snooze until limits reset",
        description: "Snooze threads until their usage limits reset. Enable auto-resume to continue the agent after the reset.",
        isOn: model.settingToggle("snoozeLimitedThreads"))
      if model.hasSetting("switchLimitedAccounts") {
        SettingsToggleRow(
          "Switch accounts at limits",
          description:
            "When an account reaches its usage limit, continue the thread on the account with the most quota left. Only accounts that can resume the thread are used.",
          isOn: model.settingToggle("switchLimitedAccounts"))
      }
      if model.hasSetting("autoResetCodexUsage") {
        SettingsToggleRow(
          "Use Codex resets automatically",
          description:
            "Spend a banked Codex reset credit when a session or weekly limit has 2% or less remaining. Applies to local accounts and connected usage hubs.",
          isOn: model.settingToggle("autoResetCodexUsage"))
      }
      if model.hasSetting("spreadDelegatedTasks") {
        SettingsToggleRow(
          "Spread delegated tasks across accounts",
          description:
            "Start each delegated task on the account with the most quota left among the accounts that share the thread's provider, instead of always the thread's own account.",
          isOn: model.settingToggle("spreadDelegatedTasks"))
      }
      SettingsRow(
        "Compact idle threads",
        description:
          "When to compact an idle Claude thread over 200,000 tokens: after you return, just before its prompt cache expires, or never. Each Claude provider can override this."
      ) {
        Picker("Compact idle threads", selection: Binding(
          get: { SettingsPatch.idleCompactionMode(settings) },
          set: { mode in Task { await model.updateSettings(SettingsPatch.idleCompaction(mode, settings: settings)) } })
        ) {
          Text("When you return").tag("onReturn")
          Text("Before the cache expires (beta)").tag("beforeCacheExpires")
          if SettingsPatch.hasIdleCompactionModes(settings) { Text("Never").tag("off") }
        }
        .settingsPicker()
      }
    }
  }

  @ViewBuilder private func autoSettle(_ settings: JSON) -> some View {
    if model.capabilities["threadAutoSettlement"]?.bool == true {
      let days = settings["sidebarAutoSettleAfterDays"]?.int
      SettingsSection("Auto-settle") {
        SettingsToggleRow(
          "Auto-settle merged threads",
          description: "Settle a thread when its pull request merges. Closed pull requests still settle automatically.",
          isOn: model.settingToggle("sidebarAutoSettleOnMerge"))
        SettingsToggleRow(
          "Auto-settle inactive threads", description: "Sidebar threads with no activity for this long settle automatically.",
          isOn: Binding(
            get: { days != nil },
            set: { on in Task { await model.updateSettings(SettingsPatch.autoSettleAfterDays(on ? 7 : nil)) } }))
        if let days {
          SettingsRow("Days of inactivity before auto-settle", description: "Any new activity un-settles a thread automatically.") {
            DaysField(days: days, range: 1...90) { value in await model.updateSettings(SettingsPatch.autoSettleAfterDays(value)) }
          }
          if model.hasSetting("sidebarAutoSettleKeepPullRequests") {
            SettingsToggleRow(
              "Keep threads with a PR",
              description: "Inactivity does not settle threads with a pull request. Merge and close still do.",
              isOn: model.settingToggle("sidebarAutoSettleKeepPullRequests"))
          }
        }
      }
    }
  }

  private func textGeneration(_ settings: JSON) -> some View {
    SettingsSection("Text generation") {
      if let selection = settings["textGenerationModelSelection"], !selection.isNull {
        SettingsRow(
          "Text generation model",
          description: "For thread titles and other generated text. Source control has its own setting."
        ) {
          ModelSelectionPicker(title: "Text generation model", model: model, selection: selection) { value in
            guard let value, let instanceId = value["instanceId"]?.string, let id = value["model"]?.string else { return }
            Task { await model.updateSettings(SettingsPatch.textGenerationModel(instanceId: instanceId, model: id)) }
          }
          .settingsPicker()
        }
      }
      if model.hasSetting("threadTitleInstructions") {
        SettingsRow(
          "Thread title instructions", description: "Appended to the prompt for new and regenerated thread titles.", stacked: true
        ) {
          SettingsTextField(
            value: settings["threadTitleInstructions"]?.string ?? "",
            placeholder: "Keep titles to a few words. Lead with the main subject.", width: nil, multiline: true
          ) { value in await model.updateSettings(SettingsPatch.set("threadTitleInstructions", .string(SettingsPatch.trimmed(value)))) }
        }
      }
    }
  }

  @ViewBuilder private func background(_ settings: JSON) -> some View {
    let profile = settings["backgroundActivity"]?["profile"]?.string ?? "balanced"
    SettingsRow("Background activity", description: Self.profileDetail(profile)) {
      Picker(
        "Background activity",
        selection: Binding(
          get: { profile },
          set: { value in Task { await model.updateSettings(SettingsPatch.backgroundProfile(value)) } })
      ) {
        Text("Balanced").tag("balanced")
        Text("Performance").tag("performance")
        Text("Battery saver").tag("battery-saver")
        if profile == "custom" { Text("Custom").tag("custom") }
      }
      .settingsPicker()
    }
    SettingsRow("Git fetch interval", description: "Refresh remote branch status in the background.") {
      IntervalField(
        model: model, seconds: SettingsPatch.intervalSeconds(settings, "automaticGitFetchInterval"), patch: SettingsPatch.gitFetchInterval)
    }
    SettingsRow(
      "Provider health interval",
      description: "Refresh provider availability, versions, and auth state. Model catalog updates follow Provider update checks."
    ) {
      IntervalField(
        model: model, seconds: SettingsPatch.intervalSeconds(settings, "providerHealthRefreshInterval"),
        patch: SettingsPatch.providerHealthInterval)
    }
  }

  private static func profileDetail(_ profile: String) -> String? {
    switch profile {
    case "balanced": "Pauses probes for idle clients, locked hosts, or low power mode."
    case "battery-saver": "Also pauses background probes when the host or client is on battery."
    case "custom": "Uses custom intervals."
    default: nil
    }
  }
}

/// A whole number of days, saved on Return or when the field loses focus.
struct DaysField: View {
  let days: Int
  let range: ClosedRange<Int>
  let commit: (Int) async -> Void

  var body: some View {
    SettingsTextField(value: String(days), width: 64) { text in
      guard let value = Int(text.trimmingCharacters(in: .whitespaces)) else { return }
      await commit(min(max(value, range.lowerBound), range.upperBound))
    }
    Text(days == 1 ? "day" : "days").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
  }
}

/// SnoozePresetsSettings.tsx: the choices in every snooze menu.
struct SnoozePresetsSection: View {
  let model: AppModel
  private static let days: [(id: String, label: String)] = [
    ("today", "Today"), ("tomorrow", "Tomorrow"), ("monday", "Monday"), ("tuesday", "Tuesday"), ("wednesday", "Wednesday"),
    ("thursday", "Thursday"), ("friday", "Friday"), ("saturday", "Saturday"), ("sunday", "Sunday"),
  ]

  private var presets: [JSON] { model.serverSettings["snoozePresets"]?.array ?? [] }

  var body: some View {
    let presets = presets
    SettingsSection("Snooze") {
      if presets != SettingsPatch.defaultSnoozePresets { SettingsGhostButton(title: "Reset") { save(SettingsPatch.defaultSnoozePresets) } }
      SettingsGhostButton(icon: "plus", action: { save(presets + [["kind": "after", "minutes": 120]]) }) { Text("Add option") }
        .disabled(presets.count >= SettingsPatch.maxSnoozePresets)
    } content: {
      SettingsRow(
        "Snooze options",
        description: presets.isEmpty
          ? "Menus offer only Custom…"
          : "Choices in every snooze menu, listed soonest first. Weekdays mean the next one after today.")
      ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in row(index, preset) }
    }
  }

  private func row(_ index: Int, _ preset: JSON) -> some View {
    let after = preset["kind"]?.string == "after"
    let minutes = preset["minutes"]?.int ?? 60
    let unit = minutes % 1440 == 0 ? 1440 : minutes % 60 == 0 ? 60 : 1
    return HStack(spacing: 8) {
      Picker("When", selection: Binding(
        get: { after ? "after" : preset["day"]?.string ?? "today" },
        set: { day in
          replace(index, day == "after" ? ["kind": "after", "minutes": 60] : ["kind": "at", "day": .string(day), "time": preset["time"] ?? "09:00"])
        })
      ) {
        Text("After").tag("after")
        ForEach(Self.days, id: \.id) { Text($0.label).tag($0.id) }
      }
      .settingsPicker()
      if after {
        SettingsTextField(value: String(minutes / unit), width: 56) { text in
          guard let amount = Int(text.trimmingCharacters(in: .whitespaces)), amount > 0 else { return }
          replace(index, Self.after(amount, unit))
        }
        Picker("Unit", selection: Binding(get: { unit }, set: { replace(index, Self.after(minutes / unit, $0)) })) {
          Text("minutes").tag(1)
          Text("hours").tag(60)
          Text("days").tag(1440)
        }
        .settingsPicker()
      } else {
        SettingsTextField(value: preset["time"]?.string ?? "09:00", placeholder: "HH:MM", width: 72, mono: true) { text in
          guard let time = Self.time(text) else { return }
          replace(index, ["kind": "at", "day": preset["day"] ?? "today", "time": .string(time)])
        }
        Text("24-hour time").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      Spacer(minLength: 0)
      SettingsIconButton(icon: "xmark", label: "Remove snooze option \(index + 1)", destructive: true) {
        var next = presets
        guard next.indices.contains(index) else { return }
        next.remove(at: index)
        save(next)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  /// At most 30 days, the server's limit.
  private static func after(_ amount: Int, _ unit: Int) -> JSON {
    ["kind": "after", "minutes": .number(Double(min(amount, 43_200 / unit) * unit))]
  }

  private static func time(_ text: String) -> String? {
    let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
    guard parts.count == 2, let hour = parts[0], let minute = parts[1], 0..<24 ~= hour, 0..<60 ~= minute else { return nil }
    return String(format: "%02d:%02d", hour, minute)
  }

  private func replace(_ index: Int, _ preset: JSON) {
    var next = presets
    guard next.indices.contains(index) else { return }
    next[index] = preset
    save(next)
  }

  private func save(_ presets: [JSON]) { Task { await model.updateSettings(SettingsPatch.set("snoozePresets", .array(presets))) } }
}

/// Privacy & telemetry for the environment (TelemetrySettings.tsx) and agent feedback.
struct PrivacySettingsSection: View {
  let model: AppModel
  /// What the environment answered to a change, until its next config says the same.
  @State private var answered: JSON?
  @State private var confirming: String?
  @State private var error: String?

  static let tiers: [(id: String, label: String, detail: String)] = [
    ("off", "Off", "Sends no usage data, error reports or diagnostics."),
    ("minimal", "Minimal", "Sends basic usage data, such as the providers and models you use."),
    ("full", "Full", "Also sends error reports, performance data and custom model names."),
  ]

  var body: some View {
    let telemetry = model.capabilities["telemetryTiers"]?.bool == true ? answered ?? model.config["telemetry"] : nil
    let feedback = model.capabilities["agentFeedback"]?.bool == true ? model.serverSettings["agentFeedback"]?["mode"]?.string ?? "on-request" : nil
    if telemetry != nil || feedback != nil {
      SettingsSection("Privacy & telemetry") {
        if let telemetry { row(telemetry) }
        if let feedback {
          SettingsRow("Agent feedback", description: Self.feedbackDetail(feedback)) {
            Picker("Agent feedback", selection: Binding(
              get: { feedback },
              set: { mode in Task { await model.updateSettings(SettingsPatch.set("agentFeedback", ["mode": .string(mode)])) } })
            ) {
              Text("Off").tag("off")
              Text("When I ask").tag("on-request")
              Text("Automatic").tag("auto")
            }
            .settingsPicker()
          }
        }
        if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).padding(.horizontal, 16).padding(.vertical, 8) }
      }
      .onChange(of: model.config["telemetry"]) { answered = nil }
      .onChange(of: model.key) { answered = nil }
      .alert(
        confirming == "off" ? "Turn telemetry off?" : "Use \(Self.label(confirming ?? "")) telemetry?",
        isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming
      ) { tier in
        Button("Cancel", role: .cancel) {}
        Button(tier == "off" ? "Turn off" : "Use \(Self.label(tier))") { Task { await set(tier) } }
      } message: { tier in
        let detail = tier == "off"
          ? "T3 Code is open source. Telemetry tells us how many people use it and which providers and models they use."
          : Self.tiers.first { $0.id == tier }?.detail ?? ""
        Text("\(detail) Applies to: \(model.label).")
      }
    }
  }

  private func row(_ telemetry: JSON) -> some View {
    let tier = telemetry["effectiveTier"]?.string ?? "off"
    let lock = telemetry["lockedBy"]?.string.map { _ in telemetry["lockDetail"]?.string.map { "Locked by \($0)." } ?? "Locked." }
    let detail = [
      Self.tiers.first { $0.id == tier }?.detail, lock, telemetry["paused"]?.bool == true ? "Paused until its login shell answers." : nil,
    ].compactMap { $0 }.joined(separator: " ")
    return SettingsRow("Telemetry", description: detail) {
      Picker("Telemetry level", selection: Binding(get: { tier }, set: { confirming = $0 })) {
        ForEach(Self.tiers, id: \.id) { Text($0.label).tag($0.id) }
        if !Self.tiers.contains(where: { $0.id == tier }) { Text(tier).tag(tier) }
      }
      .settingsPicker()
      .disabled(lock != nil || !SessionAccess.shared.allows("settings:write", on: model))
    }
  }

  private static func label(_ tier: String) -> String { tiers.first { $0.id == tier }?.label ?? tier }

  private static func feedbackDetail(_ mode: String) -> String {
    switch mode {
    case "off": "Agents send no feedback to the T3 team."
    case "auto": "Agents also report T3 Code problems they hit on their own, such as a T3 tool that failed."
    default: "When you ask, agents show you a short report about T3 Code and send it to the T3 team if you approve."
    }
  }

  private func set(_ tier: String) async {
    do {
      answered = try await model.setupCall("server.setTelemetryTier", AccessPayload.telemetryTier(tier))
      error = nil
    } catch {
      self.error = setupErrorMessage(error, fallback: "Couldn't change telemetry. Try again.")
    }
  }
}
