import SwiftUI
import T3Core

/// Everything about one provider: how it is doing, its account, how it starts, and its models
/// (ProviderInstanceDetail.tsx).
struct ProviderDetailView: View {
  let model: AppModel
  let row: ProviderInstanceRow
  let projectIds: [String]
  let readOnly: Bool
  /// This client asked for an update whose answer is still out.
  let dispatching: Bool
  let runUpdate: (String?) -> Void
  let removed: () -> Void
  @State private var feed = ProviderSetupFeed()
  @State private var saves = ProviderInstanceSaves()
  @State private var enteringKey = false
  @State private var nameSave = SaveFeedback()
  @State private var usageSave = SaveFeedback()
  @State private var fieldSaves: [String: SaveFeedback] = [:]
  @FocusState private var commandFocused: Bool

  /// `DEFAULT_UNIFIED_SETTINGS.textGenerationModelSelection`.
  static let defaultTextGeneration: JSON = [
    "instanceId": "codex", "model": "gpt-6-luna", "options": [["id": "reasoningEffort", "value": "low"]],
  ]

  private var instance: JSON { row.instance }
  private var live: JSON? { row.live }
  private var definition: ProviderDefinition? { ProviderDefinition.find(row.driver) }
  private var environment: [JSON] { instance["environment"]?.array ?? [] }
  private var signInKey: ProviderDefinition.SignInKey? { definition?.signInKey }
  private var enablement: ProviderEnablement { .init(model: model, row: row, projectIds: projectIds) }
  private var runtime: ProviderRuntime { .init(row: row, install: feed.install) }

  var body: some View {
    let enablement = enablement
    let version = ProviderStatus.version(live, enabled: enablement.enabled, dispatching: dispatching)
    VStack(alignment: .leading, spacing: Zoom.px(24)) {
      header(enablement, version)
      alerts(enablement, version)
      accountCard
      launch
      SettingsSection("Appearance") { appearance }
      if row.driver == "acpRegistry", let live, live["installed"]?.bool == true {
        AcpSessionsSection(model: model, instanceId: row.id, provider: live, readOnly: readOnly)
      }
      if row.known { ProviderModelsSection(model: model, row: row, canManage: !readOnly, upsert: upsert) }
    }
    .padding(.vertical, Zoom.px(16))
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .followsSetup(
      feed, model, row.id, auth: row.codexManaged || row.driver == "antigravity" || canManageAccount,
      install: row.codexManaged || row.driver == "antigravity" || live?["setup"]?["canInstall"]?.bool == true)
  }

  // MARK: Header

  private func header(_ enablement: ProviderEnablement, _ version: ProviderStatus.Version) -> some View {
    HStack(spacing: Zoom.px(12)) {
      ProviderInstanceMark(row: row)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(8)) {
          Text(row.name).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).lineLimit(1).accessibilityAddTraits(.isHeader)
          if let badge = definition?.badge { WebBadge(badge, variant: .warning, size: .sm) }
        }
        HStack(spacing: 0) {
          Text(version.progress ?? ProviderStatus.summary(live, enabled: enablement.enabled).headline)
          if !hasAccountRows, enablement.enabled, live?["auth"]?["status"]?.string == "authenticated",
            let email = live?["auth"]?["email"]?.string, !email.isEmpty
          {
            Text(" · ")
            RedactedText(email)
          }
          if let label = ProviderStatus.installedVersion(live) { Text(" · \(label)").monospacedDigit() }
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Zoom.px(8)) {
        if !readOnly, !row.isDefault || row.explicit != nil || !programActions.isEmpty {
          SettingsMoreMenu(name: row.name) {
            for action in programActions {
              WebMenuItem(action.label, role: action.destructive ? .destructive : nil, disabled: feed.signingIn, action: action.run)
            }
            WebMenuDivider()
            if !row.isDefault || row.explicit != nil {
              WebMenuItem(row.isDefault ? "Reset to defaults" : "Remove provider", role: .destructive) { Task { await remove() } }
            }
          }
        }
        ProviderEnableControl(row: row, enablement: enablement, locked: readOnly, set: setEnabled)
      }
    }
    .padding(.horizontal, Zoom.px(16) + Theme.borderWidth)
  }

  private struct ProgramAction {
    let label: String
    var destructive = false
    let run: @MainActor () -> Void
  }

  /// Reinstalls or removes the provider's program. Managed Codex installs with its sign-in.
  private var programActions: [ProgramAction] {
    guard !readOnly, !row.codexManaged, row.driver == "antigravity" || live?["setup"]?["canInstall"]?.bool == true else { return [] }
    var actions: [ProgramAction] = []
    if runtime.offerIsOptional, let offer = runtime.offer {
      actions.append(ProgramAction(label: offer) {
        Task {
          await model.settingsCall(
            "provider.install.start", ProviderSetupPayload.instance(row.id), failure: "Could not install \(runtime.name)",
            fallback: "Provider setup failed. Try again.")
        }
      })
    }
    if runtime.canRemove { actions.append(ProgramAction(label: "Remove downloaded runtime", destructive: true) { Task { await removeRuntime() } }) }
    return actions
  }

  private func removeRuntime() async {
    let question = "Remove the downloaded \(runtime.name) runtime from \(model.label)?\nGoogle sign-in and thread history are kept."
    guard await WebConfirm.ask(question, variant: .destructive, confirm: "Remove") else { return }
    let result = await model.settingsCall(
      "provider.install.remove", ProviderSetupPayload.instance(row.id), failure: "Could not remove the runtime",
      fallback: "Provider setup failed. Try again.")
    if result != nil { WebToasts.show(.success, "Removed the downloaded runtime") }
  }

  // MARK: Notices

  @ViewBuilder private func alerts(_ enablement: ProviderEnablement, _ version: ProviderStatus.Version) -> some View {
    let summary = ProviderStatus.summary(live, enabled: enablement.enabled)
    let tone = ProviderStatus.tone(live, enabled: enablement.enabled)
    let offInEnvironment = enablement.projectScoped && hasAccountRows && !row.enabled
    let urlAuth = readOnly ? nil : live?["auth"]?["action"].flatMap { $0["url"]?.string == nil ? nil : $0 }
    let problem = (tone == Theme.warning || tone == Theme.destructive) && !fixedByAccountRow && !version.isReinstall && version.progress == nil
    if enablement.projectScoped || urlAuth != nil || problem || version.advisory != nil || version.restartNotice != nil {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if enablement.projectScoped {
          Text("The switch applies to this project. Everything below applies to the whole environment.")
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        if offInEnvironment {
          WebCallout(nil, icon: .info, description: "\(row.name) is off for this environment. Turn it on there to install it or sign in.", variant: .info) {
            WebButton("Turn on", variant: .outline, size: .xs) { Task { await upsert(instance.setting("enabled", true)) } }.disabled(readOnly)
          }
        }
        if let urlAuth, let url = urlAuth["url"]?.string {
          WebCallout("Sign in to continue", icon: .logIn, description: urlAuth["message"]?.string, variant: .warning) {
            WebButton("Continue authentication", icon: .externalLink, variant: .outline, size: .xs) {
              openExternal(url)
              Task { await acceptURL(urlAuth) }
            }
          }
          .detail { Text(url).textStyle(.xs, mono: true) }
        } else if problem {
          let missing = ProviderStatus.missingProgram(row)
          let callout = WebCallout(
            missing?.title ?? summary.headline, icon: .triangleAlert, description: missing?.detail ?? summary.detail,
            variant: tone == Theme.destructive ? .error : .warning, firstLine: true
          ) {
            if missing != nil, !readOnly { WebButton("Edit command", variant: .outline, size: .xs) { commandFocused = true } }
          }
          if let install = missing?.install { callout.detail { ManualCommand(command: install, name: row.name, installs: true) } } else { callout }
        }
        if let advisory = version.advisory { advisoryCallout(advisory, version, summary.detail) }
        if let notice = version.restartNotice { WebCallout(nil, icon: .info, description: notice, variant: .info) }
      }
      .padding(.horizontal, Zoom.px(16) + Theme.borderWidth)
    }
  }

  private func advisoryCallout(_ advisory: ProviderStatus.Advisory, _ version: ProviderStatus.Version, _ detail: String?) -> some View {
    let strong = version.isIncompatible || version.isReinstall
    let updating = version.progress != nil
    let run = readOnly ? nil : version.run
    let manual = advisory.command.flatMap { run == nil || version.problem != nil ? $0 : nil }
    let callout = WebCallout(
      advisory.title, icon: strong ? .triangleAlert : advisory.checkFailed ? .info : .circleArrowUp, description: advisory.detail,
      variant: strong ? .warning : .info
    ) {
      if let run {
        WebButton(updating ? "Updating" : run.label, icon: .download, variant: .outline, size: .xs, loading: updating) { runUpdate(run.target) }
      }
    }
    return Group {
      if manual != nil || version.problem != nil || (version.isReinstall && detail != nil) {
        callout.detail {
          VStack(alignment: .leading, spacing: Zoom.px(10)) {
            if version.isReinstall, let detail { Text(inlineCode: detail, style: .xs).textStyle(.xs) }
            if let problem = version.problem { Text(inlineCode: problem, style: .sm).foregroundStyle(Theme.warning) }
            if let manual { ManualCommand(command: manual, name: row.name) }
          }
        }
      } else {
        callout
      }
    }
  }

  private func acceptURL(_ action: JSON) async {
    let result = await model.settingsCall(
      "server.acceptAcpRegistryUrlAuth", ["instanceId": .string(row.id), "elicitationId": action["elicitationId"] ?? .null],
      failure: "Could not continue authentication", fallback: "The authentication request expired.")
    if result?["accepted"]?.bool == false {
      WebToasts.show(.warning, "Authentication request expired", description: "Refresh the provider and start the authentication flow again.")
    }
  }

  // MARK: Account

  private var canManageAccount: Bool {
    live?["setup"]?["canAuthenticate"]?.bool == true || (row.driver == "acpRegistry" && live?["installed"]?.bool == true)
  }

  /// The account rows offer the install or the sign-in.
  private var fixedByAccountRow: Bool {
    guard !readOnly, let live else { return false }
    return live["installed"]?.bool == true
      ? live["auth"]?["status"]?.string == "unauthenticated" && canManageAccount : live["setup"]?["canInstall"]?.bool == true
  }

  private var usesKey: Bool { signInKey.map { key in enteringKey || environment.contains { $0["name"]?.string == key.name } } ?? false }

  private var hasAccountRows: Bool {
    if row.driver == "antigravity" || row.codexManaged { return true }
    if readOnly { return usesKey }
    return live?["setup"]?["canInstall"]?.bool == true || canManageAccount || signInKey != nil
  }

  @ViewBuilder private var accountCard: some View {
    let fields = launchFields(signIn: true)
    let usage = UsageAccess.sentence(row.driver)
    if hasAccountRows || !fields.isEmpty || usage != nil {
      SettingsCard {
        accountRows
        ForEach(fields) { fieldRow($0) }.modifier(ReadOnly(readOnly))
        if let usage {
          SettingsRow("Show in Usage", description: usage) {
            WebSwitch(
              isOn: Binding(
                get: { instance["usageAccess"]?.string == "allowed" },
                set: { on in Task { await usageSave.track { await upsert(instance.setting("usageAccess", on ? "allowed" : "denied")) } } }),
              label: "Show \(row.name) in Usage"
            )
            .disabled(readOnly)
          }
          .saveMark(usageSave)
        }
      }
    }
  }

  @ViewBuilder private var accountRows: some View {
    let canInstall = live?["setup"]?["canInstall"]?.bool == true
    if row.driver == "antigravity" {
      ProviderInstallSection(model: model, row: row, feed: feed).disabled(readOnly)
      if let live, live["installed"]?.bool == true || canManageAccount {
        ProviderAuthSection(model: model, instanceId: row.id, provider: live, feed: feed).disabled(readOnly)
      }
    } else if row.codexManaged {
      CodexManagedSetup(
        model: model, row: row, feed: feed, readOnly: readOnly,
        useExisting: { Task { await upsert(instance.setting("config", (instance["config"] ?? [:]).setting("setupMode", "existing"))) } })
    } else if readOnly {
      keyRow
    } else if canInstall || usesKey || canManageAccount {
      if canInstall { ProviderInstallSection(model: model, row: row, feed: feed) }
      if usesKey {
        keyRow
      } else if let live, canManageAccount {
        ProviderAuthSection(
          model: model, instanceId: row.id, provider: live, feed: feed, signInKey: signInKey.map { ($0, { enteringKey = true }) })
      }
    } else if let signInKey {
      SettingsRow("Account", description: keyOnlyStatus) {
        WebButton(signInKey.action, variant: .outline, size: .sm) { enteringKey = true }
      }
    }
  }

  private var keyOnlyStatus: String? {
    if row.driver == "cursor", live?["setup"]?["canAuthenticate"]?.bool == false { return "Uses the CURSOR_API_KEY set on \(model.label)." }
    return live.flatMap { $0["enabled"]?.bool == false ? ProviderAccount(provider: $0, auth: nil).summary(place: nil) : nil }
  }

  @ViewBuilder private var keyRow: some View {
    if let signInKey, usesKey {
      ProviderSignInKeyRow(
        model: model, key: signInKey, environment: environment, onChange: saveEnvironment, onClose: { enteringKey = false }
      )
      .modifier(ReadOnly(readOnly))
    }
  }

  // MARK: Launch settings

  private var launch: some View {
    SettingsSection("Launch settings") {
      if row.codexManaged {
        CodexManagedRuntimeFields(provider: live, feed: feed)
      } else if row.known {
        ForEach(launchFields(signIn: false)) { fieldRow($0) }
        if row.driver == "acpRegistry", row.config("source") == "local" {
          CommandArgumentsEditor(args: (instance["config"]?["commandArgs"]?.array ?? []).compactMap(\.string)) { args in
            await upsert(instance.setting("config", (instance["config"] ?? [:]).setting("commandArgs", .array(args.map(JSON.string)))))
          }
        }
      } else {
        SettingsRow(
          "Not supported",
          description: (row.driver == "grok" ? live?["unavailableReason"]?.string : nil)
            ?? "This provider uses `\(row.driver)`, which this version of T3 Code doesn't include. Its settings are kept.")
      }
      // The sign-in key has a row of its own.
      ProviderEnvironmentEditor(model: model, environment: environment.filter { $0["name"]?.string != signInKey?.name }) { generic in
        await saveEnvironment(environment.filter { $0["name"]?.string == signInKey?.name } + generic)
      }
    }
    .modifier(ReadOnly(readOnly))
  }

  private func launchFields(signIn: Bool) -> [ProviderDriver.Field] {
    ProviderDriver.fields(row.driver, config: instance["config"]).filter { $0.signIn == signIn }
  }

  private func fieldRow(_ field: ProviderDriver.Field) -> some View {
    let save = fieldSaves[field.key] ?? SaveFeedback()
    let commit = { (value: String) in
      fieldSaves[field.key] = save
      let config = ProviderDriver.config(instance["config"], setting: field, to: value)
      await save.track { await upsert(instance.setting("config", config)) }
    }
    return SettingsRow(field.title, description: field.description) {
      ProviderFieldControl(model: model, field: field, config: instance["config"], commit: commit) { secret in
        fieldSaves[field.key] = save
        await save.track { await upsert(instance.setting("config", (instance["config"] ?? [:]).setting(field.key, secret))) }
      }
      .focused($commandFocused, equals: field.key == "binaryPath")
    }
    .wideControl(field.options.isEmpty && !field.short)
    .saveMark(save)
  }

  private var appearance: some View {
    SettingsRow("Display name", description: "Shown in the model picker and in threads.") {
      HStack(spacing: Zoom.px(8)) {
        ProviderAccentColorControl(name: row.name, value: SettingsPatch.normalizedAccentColor(instance["accentColor"]?.string)) { hex in
          Task { await nameSave.track { await upsert(instance.setting("accentColor", SettingsPatch.normalizedAccentColor(hex).map(JSON.string))) } }
        }
        WebDraftInput(ProviderDriver.label(row.driver) ?? "Instance label", value: instance["displayName"]?.string ?? "", size: .sm) { text in
          let name = SettingsPatch.trimmed(text)
          Task { await nameSave.track { await upsert(instance.setting("displayName", name.isEmpty ? nil : .string(name))) } }
        }
        .frame(width: Zoom.px(224))
        .accessibilityLabel("Display name")
      }
      .modifier(ReadOnly(readOnly))
    }
    .saveMark(nameSave)
  }

  // MARK: Writing

  @discardableResult private func upsert(_ next: JSON) async -> Bool {
    await saves.save(next, from: instance) { merged in
      // Turning off the provider that writes short texts falls back to the default model.
      let clears = ProviderInstanceRow(id: row.id, driver: row.driver, explicit: merged, isDefault: row.isDefault, live: nil).enabled == false
        && row.enabled && model.serverSettings["textGenerationModelSelection"]?["instanceId"]?.string == row.id
        && SessionAccess.shared.allows("settings:write", on: model)
      return await model.saveSettings(
        SettingsPatch.providerInstance(
          "upsert", instanceId: row.id, instance: merged,
          patch: clears ? ["textGenerationModelSelection": Self.defaultTextGeneration] : [:]),
        failure: "Could not save provider settings")
    }
  }

  private func saveEnvironment(_ next: [JSON]) async -> Bool {
    await upsert(instance.setting("environment", next.isEmpty ? nil : .array(next)))
  }

  private func setEnabled(_ enabled: Bool?) {
    Task {
      if enablement.projectScoped {
        await model.saveSettings(SettingsPatch.projectProviderEnabled(
          current: model.serverSettings["projectSettingsOverrides"], projectIds: projectIds, instanceId: row.id, enabled: enabled))
      } else if let enabled {
        await upsert(instance.setting("enabled", .bool(enabled)))
      }
    }
  }

  private func remove() async {
    let question = row.isDefault
      ? "Reset the \(row.name) provider to its defaults?\nIts saved settings, including any custom command, will be removed.\(ProviderDriver.enabledByDefault(row.driver) ? "" : " It will also be turned off.")"
      : "Remove the \(row.name) provider?\nIts saved settings, including any custom command, will be removed."
    guard await WebConfirm.ask(question, variant: .destructive, confirm: row.isDefault ? "Reset" : "Remove") else { return }
    let saved = await model.saveSettings(
      SettingsPatch.providerInstance("remove", instanceId: row.id),
      failure: row.isDefault ? "Could not reset provider" : "Could not remove provider")
    guard saved else { return }
    WebToasts.show(.success, row.isDefault ? "\(row.name) reset to its defaults" : "Removed \(row.name)")
    guard !row.isDefault else { return }
    removed()
    guard row.driver == "acpRegistry", row.config("source") != "local", let agent = row.config("agentId") else { return }
    do { _ = try await model.setupCall("server.uninstallAcpRegistryManagedBinary", ["agentId": .string(agent)]) } catch {
      WebToasts.show(
        .warning, "Provider removed, but its installed files remain",
        description: setupErrorMessage(error, fallback: "Managed binary cleanup failed."))
    }
  }
}

/// One save at a time, each on top of the one before: a save replaces the whole instance (`rebaseProviderInstance`).
@MainActor final class ProviderInstanceSaves {
  private var latest: JSON?
  private var tail: Task<Bool, Never>?

  func save(_ next: JSON, from base: JSON, send: @escaping (JSON) async -> Bool) async -> Bool {
    let merged = Self.rebase(next, from: base, onto: latest ?? base)
    latest = merged
    let previous = tail
    let task = Task {
      _ = await previous?.value
      return await send(merged)
    }
    tail = task
    let saved = await task.value
    if tail == task { (latest, tail) = (nil, nil) }
    return saved
  }

  private static func rebase(_ next: JSON, from base: JSON, onto latest: JSON) -> JSON {
    guard let new = next.object, let old = base.object, var result = latest.object else { return next }
    for key in Set(new.keys).union(old.keys) where new[key] != old[key] {
      result[key] = key == "config" ? new[key].map { rebase($0, from: old[key] ?? [:], onto: result[key] ?? [:]) } : new[key]
    }
    return .object(result)
  }
}

/// `inert` with half the opacity.
private struct ReadOnly: ViewModifier {
  let on: Bool

  init(_ on: Bool) { self.on = on }

  func body(content: Content) -> some View { content.allowsHitTesting(!on).disabled(on).opacity(on ? 0.5 : 1) }
}

/// One launch setting's control (ProviderSettingsForm.tsx).
struct ProviderFieldControl: View {
  let model: AppModel
  let field: ProviderDriver.Field
  let config: JSON?
  var size = WebInputSize.sm
  let commit: (String) async -> Void
  let commitSecret: (JSON) async -> Void

  var body: some View {
    let stored = config?[field.key]
    let current = stored?.string ?? ""
    if !field.options.isEmpty {
      let fallback = field.options.first?.value ?? ""
      WebSelect(
        field.title,
        selection: Binding(get: { current.isEmpty ? fallback : current }, set: { value in Task { await commit(value == fallback ? "" : value) } }),
        options: field.options.map { WebOption($0.value, $0.label) }, size: size == .sm ? .sm : .default, fill: true, align: .end
      )
      .frame(width: size == .sm ? Zoom.px(224) : nil)
    } else if field.secret || field.acceptsSecretReference {
      SecretSourceField(
        model: model, title: field.title, placeholder: field.placeholder, configured: !current.isEmpty,
        secret: stored.flatMap { $0["reference"] == nil ? nil : $0 }, size: size, commit: commit, commitSecret: commitSecret)
    } else {
      WebDraftInput(field.placeholder, value: current, size: size) { value in Task { await commit(value) } }
        .frame(width: field.short && size == .sm ? Zoom.px(224) : nil)
        .accessibilityLabel(field.title)
    }
  }
}

/// Turns the provider on or off, for the selected project when there is one.
private struct ProviderEnableControl: View {
  let row: ProviderInstanceRow
  let enablement: ProviderEnablement
  let locked: Bool
  /// Nil goes back to the device's setting.
  let set: (Bool?) -> Void
  @State private var open = false

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      if enablement.overridden {
        HStack(spacing: 0) {
          Button { open.toggle() } label: { Icon(.layers, size: 12).foregroundStyle(Theme.primary) }
            .buttonStyle(.web(.ghostMuted, size: .iconMicro))
            .accessibilityLabel("Overridden for this project. Show where this value comes from")
            .webTooltip("Overridden for this project", describes: false)
            .webPopover(isPresented: $open, align: .end, width: 320, padding: .none) {
              VStack(spacing: 0) {
                layer("Project", enablement.mixed ? nil : enablement.switchedOn, effective: true)
                layer("Device", row.enabled, effective: false)
              }
              .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
            }
          SettingsResetButton("\(row.name) enablement", tooltip: "Reset to the device setting") { set(nil) }.disabled(locked)
        }
      }
      WebSwitch(
        isOn: Binding(get: { enablement.switchedOn }, set: { set($0) }), label: "Enable \(row.name)", mixed: enablement.mixed
      )
      .disabled(locked || row.driver == "grok")
    }
  }

  private func layer(_ title: String, _ on: Bool?, effective: Bool) -> some View {
    HStack(spacing: Zoom.px(6)) {
      Text(title).textStyle(.sm, effective ? .medium : .regular).frame(maxWidth: .infinity, alignment: .leading)
      Text(on.map { $0 ? "On" : "Off" } ?? "Mixed").textStyle(.sm)
      Icon(.check, size: 14).foregroundStyle(Theme.primary).opacity(effective ? 1 : 0)
    }
    .foregroundStyle(effective ? Theme.foreground : Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
    .background(Theme.foreground.opacity(effective ? 0.06 : 0), in: rounded(Theme.Radius.md))
  }
}

/// A command to run in a terminal, with its copy button.
struct ManualCommand: View {
  let command: String
  let name: String
  var installs = false

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Text(command).textStyle(.xs, mono: true).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.tail).textSelection(.enabled)
      WebButton(icon: .copy, label: installs ? "Copy install command" : "Copy update command", variant: .ghostMuted, size: .iconXs) {
        copyToPasteboard(command)
        WebToasts.show(
          .success, "\(name) \(installs ? "install" : "update") command copied",
          description: installs ? "Run it in a terminal, then refresh." : "Run it in a terminal when you are ready to update.")
      }
      .webTooltip("Copy command", describes: false)
    }
    .padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(2)).padding(.vertical, Zoom.px(2)).padding(Theme.borderWidth)
    .box(Theme.background.opacity(0.6), border: Theme.border.opacity(0.7), radius: Theme.Radius.md)
  }
}
