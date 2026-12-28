import AppKit
import ServiceManagement
import SwiftUI
import T3Core

/// Settings → General (`GeneralSettingsPanel`).
struct GeneralSettingsView: View {
  let state: AppState

  var body: some View {
    let prefs = ClientPrefs.shared
    let sidebar = { state.environments.forEach { $0.refreshSidebar() } }
    SettingsSection("Notifications") {
      SettingsRow(
        "Thread notifications",
        description: "System alerts when a thread finishes, fails, or needs input or approval. Applies to this device while T3 Code is open."
      ) {
        SettingsSelect(
          "Thread notifications", selection: prefs.choice("notificationMode"),
          options: [
            .init("off", "Off"), .init("notifications", "Notifications only"), .init("sound", "Sound only"),
            .init("notifications-and-sound", "Notifications with sound"),
          ], width: 224)
      }
      .onChange(of: prefs["notificationMode"]) { if ClientPrefs.string("notificationMode").hasPrefix("notifications") { ThreadNotifier.authorize() } }
      SettingsRow("Only when a thread needs you", description: "Approvals, questions and failures. Finished turns stay quiet.") {
        WebSwitch(isOn: prefs.toggle("notificationsOnlyWhenNeeded"), label: "Only when a thread needs you")
          .disabled(prefs["notificationMode"] == "off")
      }
      SettingsToggleRow(
        "In-app notifications",
        description: "Show a toast when another thread finishes, fails, or needs input or approval while this app has focus.",
        isOn: prefs.toggle("inAppNotificationsEnabled"))
    }
    SettingsSection("Sidebar") {
      SettingsRow(
        "Project grouping", description: "Combine matching repositories across environments.",
        reset: prefs.isDefault("sidebarProjectGroupingMode") ? nil : { prefs.reset("sidebarProjectGroupingMode") }
      ) { WebSwitch(isOn: grouping, label: "Project grouping") }
      .onChange(of: prefs["sidebarProjectGroupingMode"]) { sidebar() }
      ClientChoiceRow(
        title: "Project order", description: "Order of projects in the sidebar project picker and command palette.", key: "sidebarProjectSortOrder",
        options: [.init("updated_at", "Last user message"), .init("created_at", "Created at"), .init("manual", "Manual")], width: 176,
        changed: sidebar)
      ClientToggleRow(
        title: "Working section",
        description:
          "Fold working and monitoring threads into a Working section. They return to the top of the inbox when they need you. The boring sidebar in Labs has no Working section.",
        key: "sidebarWorkingShelfEnabled", changed: sidebar)
    }
    SettingsSection("Confirmations") {
      ClientToggleRow(
        title: "Unpin confirmation", description: "Ask before unpinning a thread from the pinned section.", key: "confirmThreadUnpin")
      ClientToggleRow(
        title: "Archive confirmation",
        description: "Require a second click on the inline archive action before a thread is archived.", key: "confirmThreadArchive")
      ClientToggleRow(
        title: "Delete confirmation", description: "Ask before deleting a thread and its chat history.", key: "confirmThreadDelete")
      ClientToggleRow(
        title: "Terminal close confirmation", description: "Ask before closing terminals and stopping their running processes.",
        key: "confirmTerminalClose")
      ClientChoiceRow(
        title: "Quit shortcut", description: "Hold mode also quits on two quick presses.", key: "confirmQuit",
        options: [.init("direct", "Direct"), .init("hold", "Hold"), .init("double-click", "Double press")])
    }
    SettingsSection("Display") {
      ClientChoiceRow(
        title: "Time format", description: "System default follows your browser or OS clock preference.", key: "timestampFormat",
        options: [.init("locale", "System default"), .init("12-hour", "12-hour"), .init("24-hour", "24-hour")])
    }
    TelemetrySettingsSection(state: state)
    ThisMacSettingsSection()
  }

  /// The switch keeps which way of grouping was on before.
  private var grouping: Binding<Bool> {
    let prefs = ClientPrefs.shared
    let last = "sidebarProjectGroupingLastMode"
    return Binding(
      get: { prefs["sidebarProjectGroupingMode"] != "separate" },
      set: { on in
        if !on { UserDefaults.standard.set(ClientPrefs.string("sidebarProjectGroupingMode"), forKey: last) }
        prefs["sidebarProjectGroupingMode"] = .string(on ? UserDefaults.standard.string(forKey: last) ?? "repository" : "separate")
      })
  }
}

/// What only this app can do on a Mac; the web has no such settings.
private struct ThisMacSettingsSection: View {
  @AppStorage("terminalShell") private var shell = ""
  @State private var openAtLogin = SMAppService.mainApp.status == .enabled
  @State private var error: String?

  var body: some View {
    SettingsSection("This Mac") {
      SettingsToggleRow(
        "Open at login", description: error ?? "Start T3 Code when you log in.", isOn: Binding(get: { openAtLogin }, set: { set($0) }))
      SettingsRow("Terminal shell", description: "An executable name or full path for new terminals. Leave empty for the server’s default.") {
        SettingsTextField(value: shell, placeholder: "Default") { shell = $0 }
      }
    }
  }

  private func set(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      error = nil
    } catch {
      self.error = "macOS refused: \(error.localizedDescription)"
    }
    openAtLogin = SMAppService.mainApp.status == .enabled
  }
}

/// `TelemetrySettings`: the level of every environment this app is connected to.
private struct TelemetrySettingsSection: View {
  let state: AppState
  /// What an environment answered to a change, until its next config says the same.
  @State private var answered: [String: JSON] = [:]
  @State private var confirming: String?
  @State private var raising: Set<String> = []
  @State private var saving = false
  @State private var failed: [String] = []

  @MainActor private struct Host: @MainActor Identifiable {
    let model: AppModel
    let label: String
    let telemetry: JSON
    let writable: Bool
    var id: String { model.key }
    var tier: String { telemetry["effectiveTier"]?.string ?? "off" }
    var locked: Bool { telemetry["lockedBy"]?.string != nil }
    var editable: Bool { writable && !locked }
    var note: String? {
      if locked { return telemetry["lockDetail"]?.string.map { "Locked by \($0)" } ?? "Locked" }
      if !writable { return "Read-only" }
      return telemetry["paused"]?.bool == true ? "Paused until its login shell answers" : nil
    }
  }

  private static let tiers: [(id: String, label: String, detail: String)] = [
    ("off", "Off", "Sends no usage data, error reports or diagnostics."),
    ("minimal", "Minimal", "Sends basic usage data, such as the providers and models you use."),
    ("full", "Full", "Also sends error reports, performance data and custom model names."),
  ]
  private static func label(_ tier: String) -> String { tiers.first { $0.id == tier }?.label ?? tier }
  private static func rank(_ tier: String) -> Int { tiers.firstIndex { $0.id == tier } ?? 0 }

  private var hosts: [Host] {
    state.environments.compactMap { model in
      guard model.capabilities["telemetryTiers"]?.bool == true, let telemetry = answered[model.key] ?? model.config["telemetry"], !telemetry.isNull
      else { return nil }
      return Host(
        model: model, label: state.label(model), telemetry: telemetry, writable: SessionAccess.shared.allows("settings:write", on: model))
    }
  }

  var body: some View {
    let hosts = hosts
    if let first = hosts.first(where: { $0.model === state.current }) ?? hosts.first {
      let differing = hosts.filter { $0.id != first.id && ($0.tier != first.tier || $0.telemetry["paused"]?.bool == true) }
      SettingsSection("Privacy & telemetry") {
        SettingsRow(
          "Telemetry",
          description: (first.locked ? "\(first.note ?? "Locked")." : Self.tiers.first { $0.id == first.tier }?.detail ?? "")
            + " [Learn more](https://t3.codes/privacy-policy)"
        ) {
          if !failed.isEmpty { Text("Not changed: \(failed.joined(separator: ", ")).").foregroundStyle(Theme.error) }
          if !differing.isEmpty { list(differing) }
          if first.editable, differing.contains(where: \.editable) {
            WebButton("Apply everywhere", variant: .outline, size: .xs) { choose(first.tier, hosts) }
          }
        } control: {
          SettingsSelect(
            "Telemetry level", selection: Binding(get: { first.tier }, set: { if $0 != first.tier { choose($0, hosts) } }),
            options: Self.tiers.map { .init($0.id, $0.label) }
          )
          .disabled(!first.editable)
        }
      }
      .onChange(of: state.environments.map { $0.config["telemetry"] }) { answered = [:] }
      .webDialog(item: Binding(get: { confirming.map(Choice.init) }, set: { if $0 == nil { confirming = nil } }), width: 448, closable: !saving) {
        review($0.tier, hosts)
      }
    }
  }

  private struct Choice: Identifiable { let tier: String; var id: String { tier } }

  private func list(_ hosts: [Host]) -> some View {
    VStack(spacing: Zoom.px(4)) {
      ForEach(hosts) { host in
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(12)) {
          Text(host.label).foregroundStyle(Theme.foreground).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          if let note = host.note { Text(note) }
          Text(Self.label(host.tier)).foregroundStyle(Theme.foreground).frame(width: Zoom.px(56), alignment: .trailing)
        }
      }
    }
  }

  private func raised(_ tier: String, _ hosts: [Host]) -> [Host] { hosts.filter { $0.editable && Self.rank($0.tier) < Self.rank(tier) } }

  private func choose(_ tier: String, _ hosts: [Host]) {
    failed = []
    if tier == "off" || !raised(tier, hosts).isEmpty {
      raising = Set(raised(tier, hosts).map(\.id))
      confirming = tier
    } else {
      Task { await apply(tier, to: hosts.filter { $0.editable && $0.tier != tier }) }
    }
  }

  private func review(_ tier: String, _ hosts: [Host]) -> some View {
    let raised = raised(tier, hosts)
    let targets = hosts.filter { host in host.editable && host.tier != tier && (!raised.contains { $0.id == host.id } || raising.contains(host.id)) }
    let unchanged = hosts.filter { !$0.editable && $0.tier != tier }.map { "\($0.label) (\($0.note ?? ""))" }
    return WebDialog(
      tier == "off" ? "Turn telemetry off?" : "Use \(Self.label(tier)) telemetry?",
      description: tier == "off"
        ? "T3 Code is open source. Telemetry tells us how many people use it and which providers and models they use."
        : Self.tiers.first { $0.id == tier }?.detail ?? ""
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if !raised.isEmpty {
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            Text("Also send more from").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            ForEach(raised) { host in
              WebCheckbox(
                host.label,
                isOn: Binding(get: { raising.contains(host.id) }, set: { if $0 { raising.insert(host.id) } else { raising.remove(host.id) } }))
            }
          }
        }
        Text(
          [
            targets.isEmpty ? nil : "Applies to: \(targets.map(\.label).joined(separator: ", ")).",
            unchanged.isEmpty ? nil : "Not changed: \(unchanged.joined(separator: ", ")).",
          ].compactMap { $0 }.joined(separator: " ")
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } footer: {
      WebDialogClose()
      WebDialogAction(tier == "off" ? "Turn off" : "Use \(Self.label(tier))", loading: saving) {
        Task {
          await apply(tier, to: targets)
          confirming = nil
        }
      }
    }
  }

  private func apply(_ tier: String, to hosts: [Host]) async {
    saving = true
    defer { saving = false }
    for host in hosts {
      do {
        answered[host.id] = try await host.model.setupCall("server.setTelemetryTier", AccessPayload.telemetryTier(tier))
      } catch {
        failed.append(host.label)
      }
    }
  }
}

// MARK: - Restore defaults (`useSettingsRestore`)

/// The header's "Restore device defaults" on General.
struct RestoreDeviceDefaultsButton: View {
  /// Each setting this app has, under the name the question lists it by.
  private static let settings: [(key: String, label: String)] = [
    ("appearanceContrast", "Contrast"), ("glassOpacity", "Glass opacity"), ("diffColorScheme", "Diff colors"), ("chatWidth", "Chat width"),
    ("panelAnimationDurationMs", "Panel animations"), ("timestampFormat", "Time format"), ("notificationMode", "Thread notifications"),
    ("notificationsOnlyWhenNeeded", "Only when a thread needs you"), ("inAppNotificationsEnabled", "In-app notifications"),
    ("sidebarProjectGroupingMode", "Project Grouping"), ("sidebarProjectSortOrder", "Project order"),
    ("sidebarWorkingShelfEnabled", "Working section"), ("fontFamilySans", "Interface font"), ("fontSizeInterface", "Interface font size"),
    ("fontFamilyComposer", "Prompt font"), ("fontSizePrompt", "Prompt font size"), ("fontFamilyCode", "Monospace font"),
    ("fontSizeCode", "Monospace font size"), ("fontFamilyTerminal", "Terminal font"), ("fontSizeTerminal", "Terminal font size"),
    ("diffIgnoreWhitespace", "Diff whitespace changes"), ("followUpBehavior", "Follow-up behavior"),
    ("sideThreadOpenTarget", "Open subagents and side chats in"), ("openThreadsAtLastUserMessage", "Open threads at your last message"),
    ("confirmThreadUnpin", "Unpin confirmation"), ("confirmThreadArchive", "Archive confirmation"),
    ("confirmTerminalClose", "Terminal close confirmation"), ("confirmThreadDelete", "Delete confirmation"), ("confirmQuit", "Quit shortcut"),
    ("pullRequestLinksOpenInApp", "Open pull requests in T3 Code"),
  ]

  var body: some View {
    let prefs = ClientPrefs.shared
    let changed = Self.settings.filter { !prefs.isDefault($0.key) }
    let (themes, fonts) = (ThemeStore.shared, FontSettings.shared)
    let theme = themes.lightId != ThemePalette.standard.id || themes.darkId != ThemePalette.standard.id
    let rows = SidebarRows.shared.customized
    let details = ThreadDetailsItems.shared.customized
    let labels = (theme ? ["Theme"] : []) + changed.map(\.label) + (rows ? ["Sidebar thread rows"] : []) + (details ? ["Thread details"] : [])
    WebButton("Restore device defaults", icon: .rotateCcw, variant: .ghostMuted, size: .xs) {
      Task {
        guard await WebConfirm.ask("Restore default settings?\nThis will reset: \(labels.joined(separator: ", ")).", variant: .destructive) else { return }
        if theme { themes.select(ThemePalette.standard.id) }
        if rows { SidebarRows.shared.set([:]) }
        if details { ThreadDetailsItems.shared.reset() }
        changed.forEach { prefs.reset($0.key) }
        // These keep their values in memory.
        (themes.contrast, themes.diffColors, themes.glassOpacity, themes.chatWidth) = (100, "red-green", 80, "comfortable")
        (fonts.interfaceFamily, fonts.composerFamily, fonts.codeFamily, fonts.terminalFamily) = ("", "", "", "")
        (fonts.interfaceSize, fonts.promptSize, fonts.codeSize, fonts.terminalSize) = (16, 14, 13, 12)
      }
    }
    .disabled(labels.isEmpty)
  }
}
