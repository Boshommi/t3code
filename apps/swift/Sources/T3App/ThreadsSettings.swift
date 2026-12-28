import SwiftUI
import T3Core

/// Settings → Threads (`ThreadsSettingsPanel`).
struct ThreadsSettingsView: View {
  let scope: SettingsScope

  var body: some View {
    let project = scope.project != nil
    SettingsSection("New projects") {
      ServerTextRow(
        title: "Add project starts in", description: "Leave empty to use \"~/\" when the Add Project browser opens.",
        key: "addProjectBaseDirectory", placeholder: "~/", width: 288, size: .sm)
      if scope.has("ghqCloneLayout") {
        SettingsToggleRow(
          "Clone into host folders", description: "Clones go to github.com/owner/repo under the folder above, like ghq.",
          setting: "ghqCloneLayout")
      }
    }
    SettingsSection("New threads") {
      DefaultModelRows(scope: scope)
      ServerChoiceRow(
        title: "Permissions",
        description: project ? "Permissions for new threads in this project." : "Default permissions for new threads. Projects can override them.",
        key: "defaultRuntimeMode",
        options: [
          .init("approval-required", "Supervised", icon: .lock, description: "Ask before commands and file changes."),
          .init("auto-accept-edits", "Auto-accept edits", icon: .penLine, description: "Auto-approve edits, ask before other actions."),
          .init("auto", "Auto", icon: .shieldCheck, description: "Supported providers approve routine actions; others still ask."),
          .init("full-access", "Full access", icon: .shieldOff, description: "Allow commands and edits without prompts."),
        ])
      DefaultWorkspaceRow(scope: scope)
    }
    if !project, scope.has("snoozePresets") { SnoozeOptionsSection(scope: scope) }
    limits
    if scope.supports("threadAutoSettlement") { autoSettle }
    textGeneration
  }

  private var limits: some View {
    SettingsSection("Usage limits") {
      SettingsToggleRow(
        "Resume after usage limits",
        description: "Automatically resume threads when their usage limits reset. You can cancel auto-resume in each thread.",
        setting: "autoResumeLimitedThreads")
      SettingsToggleRow(
        "Snooze until limits reset",
        description: "Snooze threads until their usage limits reset. Enable auto-resume to continue the agent after the reset.",
        setting: "snoozeLimitedThreads")
      if scope.has("switchLimitedAccounts") {
        SettingsToggleRow(
          "Switch accounts at limits",
          description:
            "When an account reaches its usage limit, continue the thread on the account with the most quota left. Only accounts that can resume the thread are used.",
          setting: "switchLimitedAccounts")
      }
      if scope.has("autoResetCodexUsage") {
        SettingsToggleRow(
          "Use Codex resets automatically",
          description:
            "Spend a banked Codex reset credit when a session or weekly limit has 2% or less remaining. Applies to local accounts and connected usage hubs.",
          setting: "autoResetCodexUsage")
      }
      if scope.has("spreadDelegatedTasks") {
        SettingsToggleRow(
          "Spread delegated tasks across accounts",
          description:
            "Start each delegated task on the account with the most quota left among the accounts that share the thread's provider, instead of always the thread's own account.",
          setting: "spreadDelegatedTasks")
      }
    }
  }

  private var autoSettle: some View {
    let key = "sidebarAutoSettleAfterDays"
    let days = scope.value(key).int
    let mixed = scope.isMixed(key)
    let title = "Days of inactivity before auto-settle"
    return SettingsSection("Auto-settle") {
      SettingsToggleRow(
        "Auto-settle merged threads",
        description: "Settle a thread when its pull request merges. Closed pull requests still settle automatically.",
        setting: "sidebarAutoSettleOnMerge")
      SettingsRow("Auto-settle inactive threads", description: "Sidebar threads with no activity for this long settle automatically.") {
        WebSwitch(
          isOn: Binding(get: { days != nil }, set: { scope.set(key, $0 ? 7 : .null) }), label: "Auto-settle inactive threads", mixed: mixed)
      }
      .setting(key)
      if let days {
        SettingsRow(title, description: "Any new activity un-settles a thread automatically.") {
          SettingsTextField(value: mixed ? "" : String(days), placeholder: mixed ? "Mixed" : "", width: 96, size: .sm) { text in
            guard let value = Int(SettingsPatch.trimmed(text)) else { return }
            scope.set(key, .number(Double(min(max(value, 1), 90))))
          }
          .accessibilityLabel(title)
        }
        .setting(key)
        if scope.supports("threadAutoSettlementScope") {
          SettingsToggleRow(
            "Keep threads with a PR",
            description: "Inactivity does not settle threads with a pull request. Merge and close still do.",
            setting: "sidebarAutoSettleKeepPullRequests")
        }
      }
    }
  }

  private var textGeneration: some View {
    let streaming = scope.value("responseStreamingMode").string
    return SettingsSection("Text generation") {
      ServerModelRow(
        title: "Text generation model",
        description:
          "For thread titles and other generated text. Source control has its own setting. Text generators from Providers also appear here.",
        key: "textGenerationModelSelection")
      if scope.has("promptSuggestionsEnabled") {
        SettingsToggleRow(
          "Suggest next prompt",
          description:
            "Show a predicted next message in the empty composer after a turn, for providers that support it. Tab uses it on web and desktop, Space on mobile. Each is an extra cached request on your plan. Open threads may need a restart to pick up a change.",
          setting: "promptSuggestionsEnabled")
      }
      SettingsAdvanced("Thread title instructions", "Response streaming") {
        ServerTextRow(
          title: "Thread title instructions", description: "Appended to the prompt for new and regenerated thread titles.",
          key: "threadTitleInstructions", placeholder: "Keep titles to a few words. Lead with the main subject.", multiline: true)
        ServerChoiceRow(
          title: "Response streaming",
          description: scope.isMixed("responseStreamingMode")
            ? "The selected targets use different streaming modes."
            : streaming == "turn"
              ? "Text appears once the agent finishes its turn." : "Each paragraph or code block appears as soon as it is complete.",
          key: "responseStreamingMode",
          options: [.init("turn", "Wait for the full response"), .init("paragraph", "Show finished paragraphs")], width: 224)
      }
    }
  }
}

/// SnoozePresetsSettings.tsx: the choices in every snooze menu.
private struct SnoozeOptionsSection: View {
  private struct Row: Identifiable {
    let id = UUID()
    var preset: JSON
  }

  let scope: SettingsScope
  /// Sorted by wake time when the page opens or another client saves; a row never moves while it is edited.
  @State private var rows: [Row] = []
  /// What this view saved last, which comes back as the setting.
  @State private var written: [JSON]?

  private static let key = "snoozePresets"
  private static let when: [WebOption<String>] = [
    .init("after", "In"), .init("today", "Today"), .init("tomorrow", "Tomorrow"), .init("monday", "Monday"), .init("tuesday", "Tuesday"),
    .init("wednesday", "Wednesday"), .init("thursday", "Thursday"), .init("friday", "Friday"), .init("saturday", "Saturday"),
    .init("sunday", "Sunday"),
  ]
  /// Offered in order when adding, without those already there.
  private static let candidates: [JSON] = SettingsPatch.defaultSnoozePresets + [
    ["kind": "after", "minutes": 30], ["kind": "at", "day": "saturday", "time": "09:00"], ["kind": "after", "minutes": 1440],
  ]

  private var saved: [JSON] { scope.value(Self.key).array ?? [] }

  var body: some View {
    SettingsSection("Snooze") {
      SettingsRow(
        "Snooze options", description: "Choices in every snooze menu, listed soonest first. Weekdays mean the next one after today.", stacked: true
      ) {
        TimelineView(.everyMinute) { context in list(context.date) }
      }
      .setting(Self.key)
    }
    .onChange(of: saved, initial: true) { _, saved in
      if saved != written { rows = saved.map { Row(preset: $0) }.sorted { wake($0.preset) < wake($1.preset) } }
      written = nil
    }
  }

  private func wake(_ preset: JSON) -> Date { SnoozePreset.resolve(preset, now: .now, calendar: .current, time: nil)?.until ?? .distantFuture }

  private func list(_ now: Date) -> some View {
    let resolved = rows.map { SnoozePreset.resolve($0.preset, now: now, calendar: .current, time: ClientSettings.formatTime) }
    let menu = SnoozePreset.all(.array(rows.map(\.preset)), now: now, time: ClientSettings.formatTime)
    let labels = menu.map(\.label)
    let order = menu.map { preset in labels.count { $0 == preset.label } > 1 ? "\(preset.label) \(preset.when)" : preset.label }
    return VStack(alignment: .leading, spacing: Zoom.px(6)) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        let wake = resolved[index]
        HStack(spacing: Zoom.px(8)) {
          fields(index, row.preset)
          Spacer(minLength: Zoom.px(8))
          Group {
            if let wake {
              if resolved[..<index].contains(where: { $0?.id == wake.id }) {
                Text("Duplicate of an option above")
              } else if resolved[..<index].contains(where: { $0?.until == wake.until }) {
                Text("Same time as an option above")
              } else {
                HStack(spacing: Zoom.px(8)) {
                  Text(wake.label).foregroundStyle(Theme.foreground)
                  Text(wake.when).monospacedDigit()
                }
              }
            } else {
              Text("Passed for today")
            }
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          WebButton(icon: .x, label: "Remove snooze option", variant: .ghostMuted, size: .iconSm) { save(rows.filter { $0.id != row.id }) }
        }
        .frame(height: Zoom.px(28))
      }
      Text(rows.isEmpty ? "Menus offer only Custom…" : "Menu now: \(order.joined(separator: " · "))")
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if rows.count < SettingsPatch.maxSnoozePresets {
        WebButton("Add option", icon: .plus, variant: .ghostMuted, size: .compact) {
          let next = Self.candidates.first { candidate in !rows.contains { $0.preset == candidate } }
          save(rows + [Row(preset: next ?? ["kind": "after", "minutes": 60])])
        }
      } else {
        Text("Up to \(SettingsPatch.maxSnoozePresets) options").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func fields(_ index: Int, _ preset: JSON) -> some View {
    let after = preset["kind"]?.string == "after"
    let minutes = preset["minutes"]?.int ?? 60
    let unit = minutes % 1440 == 0 ? 1440 : minutes % 60 == 0 ? 60 : 1
    SettingsSelect(
      "When",
      selection: Binding(
        get: { after ? "after" : preset["day"]?.string ?? "today" },
        set: { day in
          replace(index, day == "after" ? ["kind": "after", "minutes": 60] : ["kind": "at", "day": .string(day), "time": preset["time"] ?? "09:00"])
        }),
      options: Self.when
    )
    .frame(width: Zoom.px(144))
    if after {
      WebNumberField(
        "Amount", value: Binding(get: { minutes / unit }, set: { replace(index, Self.after($0, unit)) }),
        in: 1...(43_200 / unit), size: .sm
      )
      .frame(width: Zoom.px(128))
      SettingsSelect(
        "Unit", selection: Binding(get: { unit }, set: { replace(index, Self.after(minutes / unit, $0)) }),
        options: [(1, "minute"), (60, "hour"), (1440, "day")].map { .init($0.0, minutes / unit == 1 ? $0.1 : $0.1 + "s") }
      )
      .frame(width: Zoom.px(144))
    } else {
      Text("at").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      SnoozeTimeField(time: preset["time"]?.string ?? "09:00") {
        replace(index, ["kind": "at", "day": preset["day"] ?? "today", "time": .string($0)])
      }
    }
  }

  /// At most 30 days, the server's limit.
  private static func after(_ amount: Int, _ unit: Int) -> JSON { ["kind": "after", "minutes": .number(Double(min(amount, 43_200 / unit) * unit))] }

  private func replace(_ index: Int, _ preset: JSON) {
    guard rows.indices.contains(index), rows[index].preset != preset else { return }
    var next = rows
    next[index].preset = preset
    save(next)
  }

  private func save(_ next: [Row]) {
    rows = next
    written = next.map(\.preset)
    scope.set(Self.key, .array(next.map(\.preset)))
  }
}

/// `<input type="time">`: any way of writing a time, kept as HH:MM.
private struct SnoozeTimeField: View {
  let time: String
  let save: (String) -> Void

  var body: some View {
    SettingsTextField(value: shown, width: 128, size: .sm) { if let time = Self.parse($0) { save(time) } }
      .overlay(alignment: .trailing) {
        Icon(.clock, size: 14).foregroundStyle(Theme.foreground).padding(.trailing, Zoom.px(12)).allowsHitTesting(false)
      }
      .accessibilityLabel("Time")
  }

  private var shown: String {
    let parts = time.split(separator: ":").compactMap { Int($0) }
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("jjmm")
    return Calendar.current.date(bySettingHour: parts.first ?? 9, minute: parts.last ?? 0, second: 0, of: .now).map(formatter.string) ?? time
  }

  /// "9", "9.30", "0930" and "9:30 pm".
  private static func parse(_ text: String) -> String? {
    let text = text.lowercased()
    var parts = text.split { !$0.isNumber }.compactMap { Int($0) }
    if parts.count == 1, parts[0] > 99 { parts = [parts[0] / 100, parts[0] % 100] }
    guard var hour = parts.first else { return nil }
    let minute = parts.count > 1 ? parts[1] : 0
    if text.contains("p"), hour < 12 { hour += 12 } else if text.contains("a"), hour == 12 { hour = 0 }
    guard 0..<24 ~= hour, 0..<60 ~= minute else { return nil }
    return String(format: "%02d:%02d", hour, minute)
  }
}

/// `ProjectDefaultsSettings`: the model for new threads, and for an environment the one after it.
struct DefaultModelRows: View {
  let scope: SettingsScope

  var body: some View {
    let project = scope.project != nil
    ServerModelRow(
      title: "Model",
      description: project
        ? "Model for new threads in this project."
        : scope.value("defaultModelSelection").isNull
          ? "New threads use the current thread’s model or your last pick, then the model shown here. Projects can override this."
          : "Default model for new threads. Projects can override it.",
      key: "defaultModelSelection", shown: ComposerSettings.defaultModel(nil, providers: scope.model.providers))
    if !project, scope.has("fallbackModelSelection") {
      ServerModelRow(
        title: "Fallback model", description: "Used for new threads when the default model's provider is out of usage.",
        key: "fallbackModelSelection", noneLabel: "None")
    }
  }
}

struct DefaultWorkspaceRow: View {
  let scope: SettingsScope

  var body: some View {
    let project = scope.project != nil
    ServerChoiceRow(
      title: "Workspace",
      description: project ? "Where new threads in this project start." : "Where new threads start. Projects and their t3.json can override it.",
      key: "defaultThreadEnvMode", fallback: "local", options: [.init("local", "Current checkout"), .init("worktree", "New worktree")])
  }
}
