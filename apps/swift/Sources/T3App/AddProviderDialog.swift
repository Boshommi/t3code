import SwiftUI
import T3Core

/// AddProviderInstanceDialog.tsx: pick a provider or another agent, then name and configure it. Codex can instead start
/// a ChatGPT account that T3 Code manages.
struct AddProviderDialog: View {
  let model: AppModel
  /// False where the new provider's page opens next, which has its own sign-in.
  var signsIn = false
  let created: (String) -> Void
  @Environment(\.webDismiss) private var dismiss
  @State private var step = 0
  @State private var choice: Choice
  /// The tile Back returns to after an agent was opened from the list below the tiles.
  @State private var tile: String
  @State private var drafts: [String: Draft] = [:]
  @State private var usesChatGpt = false
  @State private var advancedOpen = false
  @State private var attempted = false
  @State private var saving = false
  @State private var saveError: String?
  @State private var preparing: String?
  @State private var next: Next?
  @FocusState private var nameFocused: Bool

  /// What is being added: a built-in provider, or one of the ways to add another agent.
  enum Choice {
    case provider(String), agent(JSON), command(deepSeek: Bool), agentId

    var key: String {
      switch self {
      case .provider(let driver): driver
      case .agent(let agent): "agent:\(agent["id"]?.string ?? "")"
      case .command(let deepSeek): deepSeek ? "command-dsh" : "command"
      case .agentId: "agentId"
      }
    }
    var driver: String { if case .provider(let driver) = self { driver } else { "acpRegistry" } }
  }

  private enum Next { case chatGpt, signIn(id: String, name: String) }

  struct Draft {
    /// Nil while the name is the suggested one.
    var label: String?
    var accentColor: String?
    /// Nil while the ID follows the name.
    var instanceId: String?
    var config: JSON?
    var environment: [JSON] = []

    init(_ choice: Choice) {
      switch choice {
      case .provider, .agentId: break
      case .agent(let agent):
        var config: [String: JSON] = ["agentId": agent["id"] ?? .null, "distribution": "auto"]
        if let icon = AcpRegistrySearch.officialIconURL(agent["icon"]?.string) { config["registryIconUrl"] = .string(icon.absoluteString) }
        self.config = .object(config)
      case .command(let deepSeek):
        config = deepSeek
          ? ["source": "local", "commandPath": "dsh", "commandArgs": ["--profile", "acp"]] : ["source": "local", "commandArgs": []]
      }
    }
  }

  init(model: AppModel, signsIn: Bool = false, created: @escaping (String) -> Void) {
    (self.model, self.signsIn, self.created) = (model, signsIn, created)
    let added = Self.added(model)
    let options = Self.options(model)
    let first = options.first { !added.contains($0.driver) } ?? options.first
    _choice = State(initialValue: .provider(first?.driver ?? "codex"))
    _tile = State(initialValue: first?.driver ?? "codex")
  }

  /// Drivers an administrator's policy leaves out are not offered.
  private static func allows(_ model: AppModel, _ driver: String) -> Bool {
    let allowed = model.config["managedPolicy"]?["limits"]?["providers"]?["allowedDrivers"]?.array
    return allowed?.contains { $0.string == driver } ?? true
  }

  private static func options(_ model: AppModel) -> [ProviderDefinition] {
    let all = ProviderDefinition.all.filter { $0.driver != "acpRegistry" && allows(model, $0.driver) }
    return all.filter(\.featured) + all.filter { !$0.featured }
  }

  private static func added(_ model: AppModel) -> Set<String> {
    Set(ProviderInstanceRow.rows(settings: model.serverSettings, live: model.config["providers"]?.array ?? []).map(\.driver))
  }

  // MARK: The entry being edited

  private var driver: String { choice.driver }
  private var driverLabel: String { ProviderDriver.label(driver) ?? driver }
  private var draft: Draft { drafts[choice.key] ?? Draft(choice) }
  private var taken: Set<String> { NewProvider.takenIds(model.serverSettings) }
  private var suggestedLabel: String {
    switch choice {
    case .provider(let driver): NewProvider.defaultName(driver, taken: taken)
    case .agent(let agent): agent["name"]?.string ?? ""
    case .command(let deepSeek): deepSeek ? "DeepSeek Harness" : ""
    case .agentId: ""
    }
  }
  private var label: String { draft.label ?? suggestedLabel }
  private var instanceId: String {
    if let typed = draft.instanceId { return SettingsPatch.trimmed(typed) }
    // The suggestion already carries the free number, which the ID would otherwise repeat.
    let name = if case .provider = choice { draft.label ?? driverLabel } else { label }
    return NewProvider.id(driver: driver, label: SettingsPatch.trimmed(name), taken: taken)
  }
  private var idProblem: String? { NewProvider.idProblem(instanceId, taken: taken) }
  private var nameProblem: String? {
    let name = SettingsPatch.trimmed(label)
    if name.isEmpty { return idProblem == nil && instanceId == driver ? nil : "Enter a name." }
    return idProblem == nil && instanceId != driver && name == ProviderDriver.label(driver)
      ? "T3 Code uses the name \(name) for the provider itself. Choose another one for this account." : nil
  }
  private var requiredProblem: String? {
    let text = { (key: String) in SettingsPatch.trimmed(draft.config?[key]?.string ?? "") }
    return switch choice {
    case .command: text("commandPath").isEmpty ? "Enter the command that starts the agent." : nil
    case .agentId:
      text("agentId").wholeMatch(of: /[a-z0-9][a-z0-9._-]*/) == nil
        ? "Enter the agent's ID as the ACP Registry lists it, such as devin." : nil
    default: nil
    }
  }
  private var choiceName: String {
    switch choice {
    case .provider: driverLabel
    case .agent(let agent): agent["name"]?.string ?? ""
    case .command(let deepSeek): deepSeek ? "DeepSeek Harness" : "Local command"
    case .agentId: "Registry ID"
    }
  }
  private var canManage: Bool { SessionAccess.shared.allows("providers:manage", on: model) }

  private func update(_ change: (inout Draft) -> Void) {
    saveError = nil
    var draft = draft
    change(&draft)
    drafts[choice.key] = draft
  }

  var body: some View {
    switch next {
    case .chatGpt: AddChatGptAccountDialog(model: model, created: created)
    case .signIn(let id, let name): ProviderSignInStep(model: model, instanceId: id, name: name)
    case nil: wizard
    }
  }

  private var wizard: some View {
    let options = Self.options(model)
    return WebDialog("Add provider", description: "Add an account or configure a provider on \(model.label).", footerStyle: .bare) {
      if step == 0 {
        VStack(alignment: .leading, spacing: Zoom.px(24)) {
          if !options.isEmpty { tiles(options) }
          if Self.allows(model, "acpRegistry") {
            AcpRegistrySearch(
              model: model, preparing: $preparing, onPrepared: { open(.agent($0)) }, onManual: { open(.agentId) },
              onLocal: { open(.command(deepSeek: $0)) })
          }
        }
      } else {
        details
      }
      if let saveError { WebCallout(nil, description: saveError, variant: .error) }
      else if !canManage { WebCallout(nil, description: "This session can view providers but can't change their settings.", variant: .info) }
    } footer: {
      WebButton(step == 0 ? "Cancel" : "Back", variant: .ghost, size: .sm) { if step == 0 { dismiss() } else { step = 0 } }.disabled(saving)
      if step == 1 {
        WebButton(saving ? "Adding…" : usesChatGpt && driver == "codex" ? "Continue" : "Add provider", size: .sm, loading: saving) { save() }
          .disabled(saving || !canManage).keyboardShortcut(.defaultAction)
      } else if !options.isEmpty {
        WebButton("Next", size: .sm) { open(.provider(tile)) }.disabled(preparing != nil).keyboardShortcut(.defaultAction)
      }
    }
    .wizard {
      WebWizardSteps(
        steps: ["Provider", "Details"], current: step, summaries: [choiceName, nil],
        disabled: { saving || preparing != nil || ($0 == 1 && options.isEmpty) }
      ) { next in
        guard next != step else { return }
        if next == 0 { step = 0 } else { open(.provider(tile)) }
      }
    }
  }

  private func open(_ next: Choice) {
    if next.key != choice.key { (advancedOpen, attempted) = (false, false) }
    (choice, saveError, step) = (next, nil, 1)
    nameFocused = true
  }

  // MARK: Provider

  private func tiles(_ options: [ProviderDefinition]) -> some View {
    let added = Self.added(model)
    return LazyVGrid(columns: [GridItem(.flexible(), spacing: Zoom.px(12)), GridItem(.flexible())], spacing: Zoom.px(12)) {
      ForEach(options, id: \.driver) { option in
        ProviderTile(option: option, added: added.contains(option.driver), selected: tile == option.driver) { tile = option.driver }
      }
    }
    .disabled(preparing != nil)
    .accessibilityElement(children: .contain).accessibilityLabel("Provider")
  }

  // MARK: Details

  private var details: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      if case .agent(let agent) = choice { agentHeader(agent) }
      if driver == "codex" {
        HStack(alignment: .top, spacing: Zoom.px(12)) {
          WebRadioCard(
            "Codex CLI", description: "Uses the Codex CLI on \(model.label) and its sign-in.", selected: !usesChatGpt, action: { usesChatGpt = false })
          WebRadioCard(
            "ChatGPT account", description: "T3 Code installs its own copy of Codex and signs it in with your browser.", selected: usesChatGpt,
            action: { usesChatGpt = true })
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      if hasSignedInAccount { multipleAccountsNote }
      if !usesChatGpt || driver != "codex" {
        SettingsCard {
          SettingsRow("Name", status: { if attempted { FieldProblem(nameProblem) } }) {
            WebInput("e.g. Work", text: Binding(get: { label }, set: { text in update { $0.label = text } }), size: .sm, invalid: attempted && nameProblem != nil)
              .focused($nameFocused).frame(width: Zoom.px(224)).accessibilityLabel("Name")
          }
          requiredFields
          SettingsRow("Accent color", description: "Optional marker shown in the picker.") {
            ProviderAccentColorControl(name: label.isEmpty ? driverLabel : label, value: draft.accentColor) { hex in update { $0.accentColor = hex } }
          }
        }
        advanced
      }
    }
  }

  private func agentHeader(_ agent: JSON) -> some View {
    HStack(spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(agent["name"]?.string ?? "").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        Text("Version \(agent["version"]?.string ?? "")").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Zoom.px(8)) {
        ForEach([("Docs", "website"), ("Source", "repository")], id: \.1) { title, key in
          if let url = agent[key]?.string, !url.isEmpty {
            WebButton(title, trailingIcon: .externalLink, variant: .outline, size: .sm) { openExternal(url) }
          }
        }
      }
    }
  }

  private var hasSignedInAccount: Bool {
    (driver == "codex" || driver == "claudeAgent") && (model.config["providers"]?.array ?? []).contains {
      $0["driver"]?.string == driver && $0["auth"]?["status"]?.string == "authenticated"
    }
  }

  private var multipleAccountsNote: some View {
    WebCallout(nil, icon: .info, variant: .info).detail {
      HStack(spacing: Zoom.px(4)) {
        Text("We do not recommend managing multiple \(driverLabel) accounts in T3 Code.")
        Button {
          openExternal("https://github.com/pingdotgg/t3code/blob/main/docs/user/faq.md#can-i-add-a-bunch-of-accounts-for-one-provider")
        } label: {
          HStack(spacing: Zoom.px(4)) {
            Text("More info")
            Icon(.externalLink, size: 12)
          }
        }
        .buttonStyle(.webInline())
      }
    }
  }

  private func fields(_ keys: [String]? = nil) -> [ProviderDriver.Field] {
    let all = ProviderDriver.fields(driver, config: draft.config)
    guard let keys else { return all }
    return keys.compactMap { key in all.first { $0.key == key } }
  }

  @ViewBuilder private var requiredFields: some View {
    switch choice {
    case .command:
      VStack(alignment: .leading, spacing: 0) {
        ForEach(fields(["commandPath"])) { fieldRow($0) }
        if attempted, let requiredProblem { FieldProblem(requiredProblem).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(12)) }
      }
      CommandArgumentsEditor(args: (draft.config?["commandArgs"]?.array ?? []).compactMap(\.string)) { args in
        update { $0.config = ($0.config ?? [:]).setting("commandArgs", .array(args.map(JSON.string))) }
        return true
      }
    case .agentId:
      VStack(alignment: .leading, spacing: 0) {
        ForEach(fields(["agentId"])) { fieldRow($0) }
        if attempted, let requiredProblem { FieldProblem(requiredProblem).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(12)) }
      }
    default: EmptyView()
    }
  }

  private var advanced: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Button { advancedOpen.toggle() } label: {
        HStack(spacing: Zoom.px(6)) {
          Icon(.chevronRight).rotationEffect(.degrees(advancedOpen ? 90 : 0))
          Text("Advanced")
        }
      }
      .buttonStyle(.web(.ghost, size: .sm))
      .accessibilityValue(advancedOpen ? "Expanded" : "Collapsed")
      if advancedOpen {
        SettingsCard {
          SettingsRow(
            "Instance ID", description: "How settings files refer to this provider. It can't be changed later.",
            status: { if attempted || draft.instanceId != nil { FieldProblem(idProblem) } }
          ) {
            WebInput(text: Binding(get: { draft.instanceId ?? instanceId }, set: { text in update { $0.instanceId = text } }), size: .sm)
              .frame(width: Zoom.px(224)).accessibilityLabel("Instance ID")
          }
          switch choice {
          case .provider: ForEach(fields()) { fieldRow($0) }
          case .agentId: ForEach(fields(["commandPath", "authMethodId"])) { fieldRow($0) }
          case .command:
            ProviderEnvironmentEditor(model: model, environment: draft.environment) { environment in
              update { $0.environment = environment }
              return true
            }
          case .agent: EmptyView()
          }
        }
      }
    }
  }

  private func fieldRow(_ field: ProviderDriver.Field) -> some View {
    SettingsRow(field.title, description: field.description) {
      ProviderFieldControl(model: model, field: field, config: draft.config) { value in
        update { $0.config = ProviderDriver.config($0.config, setting: field, to: value) }
      } commitSecret: { secret in
        update { $0.config = ($0.config ?? [:]).setting(field.key, secret) }
      }
    }
    .wideControl(field.options.isEmpty && !field.short)
  }

  // MARK: Saving

  private func save() {
    guard canManage, !saving else { return }
    if usesChatGpt, driver == "codex" { return next = .chatGpt }
    // A field that saves on blur puts its text in the draft first.
    NSApp.keyWindow?.makeFirstResponder(nil)
    Task {
      await Task.yield()
      guard idProblem == nil, nameProblem == nil, requiredProblem == nil else {
        attempted = true
        if idProblem != nil { advancedOpen = true }
        return
      }
      saving = true
      defer { saving = false }
      let (id, name, draft) = (instanceId, SettingsPatch.trimmed(label), draft)
      let instance = NewProvider.instance(
        driver: driver, id: id, label: label, accentColor: draft.accentColor, config: draft.config?.object ?? [:], environment: draft.environment)
      guard await model.updateSettings(SettingsPatch.providerInstance("create", instanceId: id, instance: instance)) else {
        saveError = model.actionError ?? "The settings update failed."
        model.actionError = nil
        return
      }
      created(id)
      let asksForSignIn = switch choice {
      case .provider(let driver): driver == "codex"
      case .agent, .agentId: true
      case .command: false
      }
      if signsIn, asksForSignIn { return next = .signIn(id: id, name: name) }
      WebToasts.show(.success, "\(name) added")
      dismiss()
    }
  }
}

/// A built-in provider in the grid.
private struct ProviderTile: View {
  let option: ProviderDefinition
  let added: Bool
  let selected: Bool
  let select: () -> Void
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let line = dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
    let fill = selected ? Theme.primary.opacity(dark ? 0.15 : 0.08)
      : dark ? .white.opacity(hovering ? 0.05 : 0.03) : hovering ? Theme.muted : Theme.card
    Button(action: select) {
      HStack(spacing: Zoom.px(12)) {
        ProviderMarkView(driver: option.driver).frame(width: Zoom.px(16), height: Zoom.px(16))
          .foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground)
          .frame(width: Zoom.px(20), height: Zoom.px(20))
        Text(option.label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let badge = option.badge { WebBadge(badge, variant: .warning, size: .sm) }
        if added { Text("Added").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
        if selected {
          Icon(.check, size: 14).foregroundStyle(Theme.primaryForeground)
            .frame(width: Zoom.px(20), height: Zoom.px(20)).background(Theme.primary, in: Circle())
        }
      }
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
      .frame(minHeight: Zoom.px(44)).contentShape(Rectangle())
      .background(fill, in: rounded(Theme.Radius.lg))
      .overlay {
        // A ring outside the box, or a thicker one inside it once picked.
        if selected { rounded(Theme.Radius.lg).strokeBorder(Theme.primary, lineWidth: 2 * Theme.borderWidth) }
        else { rounded(Theme.Radius.lg).inset(by: -Theme.borderWidth).strokeBorder(line, lineWidth: Theme.borderWidth) }
      }
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Signs a new provider in, installing its program first where that is missing (ProviderWizardAuthenticationStep.tsx).
private struct ProviderSignInStep: View {
  let model: AppModel
  let instanceId: String
  let name: String
  @State private var feed = ProviderSetupFeed()
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let row = ProviderInstanceRow.rows(settings: model.serverSettings, live: model.config["providers"]?.array ?? []).first { $0.id == instanceId }
    let provider = row?.live
    let account = provider.map { ProviderAccount(provider: $0, auth: feed.auth) }
    let signedIn = account?.signedIn == true
    let methods = feed.auth?["methods"]?.array
    let checking = provider.map {
      ProviderStatus.checkPending($0) || ($0["installed"]?.bool == true && !signedIn && !feed.authFailed && methods == nil)
    } ?? true
    let needsAccount = !checking && (methods?.isEmpty == false || feed.signingIn || signedIn || account?.status == "unauthenticated" || account?.healthy == false)
    let done = signedIn || (!checking && !needsAccount)
    WebDialog("Sign in to \(name)", footerStyle: .bare) {
      SettingsCard {
        if let row, let provider, provider["setup"]?["canInstall"]?.bool == true {
          ProviderInstallSection(model: model, row: row, feed: feed)
          ProviderAuthSection(model: model, instanceId: instanceId, provider: provider, feed: feed)
        } else if let provider, needsAccount {
          ProviderAuthSection(model: model, instanceId: instanceId, provider: provider, feed: feed)
        } else {
          SettingsRow("Account", status: { SignInStatus(checking ? "Checking how to sign in…" : "No sign-in needed. \(name) is ready.", busy: checking) }) {}
        }
      }
      .environment(\.settingsPlainCards, true)
      .frame(minHeight: Zoom.px(248), alignment: .top)
    } footer: {
      WebButton(done ? "Done" : "Skip for now", variant: done ? .default : .outline, size: .sm) { dismiss() }.disabled(feed.signingIn)
    }
    .wizard()
    .followsSetup(feed, model, instanceId, install: provider?["setup"]?["canInstall"]?.bool == true)
  }
}

/// AddCodexAccountDialog.tsx: names a ChatGPT account, then signs it in with a copy of Codex T3 Code installs.
struct AddChatGptAccountDialog: View {
  let model: AppModel
  let created: (String) -> Void
  @State private var name = "Personal"
  @State private var instanceId: String?
  @State private var pending = false
  @State private var error: String?
  @State private var feed = ProviderSetupFeed()
  @FocusState private var focused: Bool
  @Environment(\.webDismiss) private var dismiss

  private var title: String { "ChatGPT - \(SettingsPatch.trimmed(name))" }
  private var canManage: Bool { SessionAccess.shared.allows("providers:manage", on: model) }

  var body: some View {
    let row = instanceId.flatMap { id in
      ProviderInstanceRow.rows(settings: model.serverSettings, live: model.config["providers"]?.array ?? []).first { $0.id == id }
    }
    WebDialog(
      instanceId == nil ? "Add ChatGPT account" : title, description: "T3 Code installs its own copy of Codex, then signs in with your browser.",
      footerStyle: .bare
    ) {
      if instanceId != nil {
        SettingsCard {
          if let row, row.live?["setup"] != nil {
            CodexManagedSetup(model: model, row: row, feed: feed, autoStart: true)
          } else {
            SettingsRow("ChatGPT account", description: "Preparing sign-in.")
          }
        }
        .environment(\.settingsPlainCards, true)
      } else {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          SettingsRow("Account name", description: "Shown in the provider list and model picker.") {
            WebInput("e.g. Personal or Work", text: $name, size: .sm).onSubmit(create).focused($focused).disabled(pending)
              .accessibilityLabel("Account name").frame(width: Zoom.px(224))
          }
          if !canManage { WebCallout(nil, description: "This session can view providers but can't change their settings.", variant: .info) }
          if let error { WebCallout(nil, description: error, variant: .error) }
        }
        .onAppear { focused = true }
      }
    } footer: {
      if instanceId != nil {
        WebButton("Finish later", variant: .ghost, size: .sm) { dismiss() }
      } else {
        WebButton("Cancel", variant: .ghost, size: .sm) { dismiss() }
        WebButton(pending ? "Adding…" : "Add provider", size: .sm, loading: pending, action: create)
          .disabled(pending || SettingsPatch.trimmed(name).isEmpty || !canManage)
      }
    }
    .wizard()
    .modifier(FollowsNewInstance(model: model, feed: feed, instanceId: instanceId))
    .onChange(of: row?.live?["auth"]?["status"]?.string) { _, status in if status == "authenticated" { dismiss() } }
  }

  private func create() {
    guard !pending, canManage, !SettingsPatch.trimmed(name).isEmpty else { return }
    pending = true
    error = nil
    Task {
      let id = "codex_\(UUID().uuidString.lowercased())"
      if await model.updateSettings(SettingsPatch.managedCodexAccount(instanceId: id, name: name)) {
        created(id)
        instanceId = id
      } else {
        error = model.actionError ?? "The settings update failed."
        model.actionError = nil
      }
      pending = false
    }
  }
}

private struct FollowsNewInstance: ViewModifier {
  let model: AppModel
  let feed: ProviderSetupFeed
  let instanceId: String?

  func body(content: Content) -> some View {
    if let instanceId { content.followsSetup(feed, model, instanceId) } else { content }
  }
}
