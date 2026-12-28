import AppKit
import SwiftUI
import T3Core

/// How a host with tokens and CLI logins signs in: its app, a token, then the logins on the server.
struct SourceControlCredentials: View {
  let model: AppModel
  let item: JSON
  let definition: SourceControlDefinition
  let credentials: SourceControlDefinition.Credentials
  let changed: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(24)) {
      if let app = credentials.appSignIn, item["appSignIn"]?.bool == true {
        AppSignInCard(model: model, definition: definition, app: app, account: someValue(item["auth"]?["account"])?.string, changed: changed)
        HStack(spacing: Zoom.px(12)) {
          Theme.border.frame(height: Theme.borderWidth)
          Text("Or use your own credentials").textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize()
          Theme.border.frame(height: Theme.borderWidth)
        }
      }
      TokenForm(model: model, definition: definition, credentials: credentials, changed: changed)
      if item["status"]?.string == "available" {
        HostAccountsForm(
          model: model, definition: definition, credentials: credentials, accounts: item["auth"]?["accounts"]?.array ?? [], changed: changed)
      }
    }
  }
}

/// `SourceControlHostSettings`: a host that is set up with a few fields.
struct SourceControlHostFields: View {
  let model: AppModel
  let definition: SourceControlDefinition
  let changed: () -> Void
  @State private var saving = false

  var body: some View {
    let saved = model.serverSettings["sourceControlHosts"]?[definition.kind]
    VStack(alignment: .leading, spacing: 0) {
      ForEach(definition.fields) { field in
        SettingsRow(field.title, description: field.description) {
          ProviderFieldControl(model: model, field: field, config: saved) { value in
            if value != saved?[field.key]?.string ?? "" { await save([field.key: .string(value)]) }
          } commitSecret: { secret in
            await save([field.key: secret])
          }
        }
        .wideControl()
      }
      if saved?.object?.values.contains(where: { $0.string != "" }) == true {
        WebButton("Remove", variant: .outline, size: .xs) {
          Task { await save((saved?.object ?? [:]).mapValues { _ in "" }) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, Zoom.px(8))
      }
    }
    .disabled(saving || !SessionAccess.shared.allows("settings:write", on: model))
  }

  private func save(_ fields: [String: JSON]) async {
    saving = true
    if await model.saveSettings(SettingsPatch.sourceControlHost(definition.kind, fields), failure: "Could not save \(definition.label) settings") {
      changed()
    }
    saving = false
  }
}

// MARK: - App sign-in

/// `SourceControlAppSignInSettings`: the forge app the server signs in to with a device code.
private struct AppSignInCard: View {
  let model: AppModel
  let definition: SourceControlDefinition
  let app: SourceControlDefinition.AppSignIn
  let account: String?
  let changed: () -> Void
  @State private var state = Phase.idle
  @State private var copied = false

  private enum Phase { case idle, starting, waiting(JSON), failed(String) }

  private var input: JSON { ProviderSetupPayload.sourceControlSignIn(kind: definition.kind, host: app.host) }

  var body: some View {
    let saved = model.serverSettings["sourceControlHosts"]?[definition.kind]
    let signedIn = saved?["signIns"]?[app.host]?.string?.isEmpty == false
    let failure: String? = if !signedIn, case .failed(let message) = state { message } else { nil }
    let prompt: JSON? = if !signedIn, case .waiting(let prompt) = state { prompt } else { nil }
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(12)) {
        mark(signedIn)
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text(app.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          subtitle(signedIn, waiting: prompt != nil, token: saved?["tokens"]?[app.host]).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        action(signedIn, waiting: prompt != nil)
      }
      .padding(Zoom.px(12))
      if let prompt { code(prompt) }
      if signedIn {
        band {
          Text("Reaches repositories in accounts and organizations that installed the app.").frame(maxWidth: .infinity, alignment: .leading)
          SettingsLink("Install on an organization", app.installURL)
          SettingsLink("Manage on GitHub", app.revokeURL)
        }
      }
      if let failure {
        Text(failure).textStyle(.xs).foregroundStyle(Theme.destructive)
          .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
          .background(Theme.destructive.opacity(0.05))
          .overlay(alignment: .top) { Theme.destructive.opacity(0.2).frame(height: Theme.borderWidth) }
      }
    }
    .clipShape(rounded(Theme.Radius.xl))
    .background { rounded(Theme.Radius.xl).fill(Theme.card) }
    .overlay { rounded(Theme.Radius.xl).strokeBorder(failure == nil ? Theme.border : Theme.destructive.opacity(0.4), lineWidth: Theme.borderWidth) }
  }

  private func band(@ViewBuilder content: () -> some View) -> some View {
    HStack(spacing: Zoom.px(12)) { content() }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
      .background(Theme.muted.opacity(0.4)).overlay(alignment: .top) { Theme.border.frame(height: Theme.borderWidth) }
  }

  private func mark(_ signedIn: Bool) -> some View {
    Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
      .frame(width: Zoom.px(40), height: Zoom.px(40))
      .overlay(alignment: .bottomTrailing) {
        if signedIn {
          Icon(.check, size: 10, strokeWidth: 3).foregroundStyle(.white)
            .frame(width: Zoom.px(16), height: Zoom.px(16)).background(Theme.success, in: Circle())
            .background { Circle().fill(Theme.card).padding(-Zoom.px(2)) }
            .offset(x: Zoom.px(4), y: Zoom.px(4))
        }
      }
      .accessibilityHidden(true)
  }

  @ViewBuilder private func subtitle(_ signedIn: Bool, waiting: Bool, token: JSON?) -> some View {
    // A token read from a secret provider overrides the sign-in like a saved one.
    let overridden = token.map { $0.string != "" } ?? false
    if waiting {
      Text("Approve the app on GitHub to finish signing in.")
    } else if !signedIn {
      Text("A far higher GitHub API rate limit than a personal token or gh login.")
    } else if overridden {
      Text("Signed in, but the token saved below is used while it can be read.")
    } else if let account {
      HStack(spacing: Zoom.px(4)) {
        Text("Signed in as")
        RedactedText(account, noun: "account")
      }
    } else {
      Text("Signed in")
    }
  }

  @ViewBuilder private func action(_ signedIn: Bool, waiting: Bool) -> some View {
    let allowed = SessionAccess.shared.allows("settings:write", on: model)
    if signedIn {
      WebButton("Sign out", variant: .outline, size: .xs) { Task { await signOut() } }.disabled(!allowed)
    } else if waiting {
      WebButton("Cancel", variant: .ghost, size: .xs) {
        state = .idle
        Task { _ = try? await model.setupCall("sourceControl.signInCancel", input) }
      }
    } else {
      let starting = if case .starting = state { true } else { false }
      let failed = if case .failed = state { true } else { false }
      WebButton(failed ? "Try again" : "Sign in with GitHub", size: .xs, loading: starting) { Task { await signIn() } }
        .disabled(!allowed || starting)
    }
  }

  private func code(_ prompt: JSON) -> some View {
    let code = prompt["userCode"]?.string ?? ""
    let expires = prompt["expiresAt"]?.number.map { ClientSettings.formatTime(Date(timeIntervalSince1970: $0 / 1000)) } ?? ""
    return HStack(spacing: Zoom.px(24)) {
      HStack(spacing: Zoom.px(8)) {
        HStack(spacing: Zoom.px(4)) {
          ForEach(Array(code.enumerated()), id: \.offset) { _, character in
            if character == "-" {
              Text("–").foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(2))
            } else {
              Text(String(character)).foregroundStyle(Theme.foreground).frame(width: Zoom.px(32), height: Zoom.px(40))
                .box(Theme.background, border: Theme.border, radius: Theme.Radius.md, shadow: .xs)
            }
          }
        }
        .textStyle(.lg, .medium, mono: true)
        .accessibilityElement(children: .ignore).accessibilityLabel(code)
        WebButton(icon: copied ? .check : .copy, label: copied ? "Copied" : "Copy code", variant: .ghost, size: .iconXs, iconSize: 14) { copy(code) }
      }
      VStack(alignment: .trailing, spacing: Zoom.px(8)) {
        WebButton("Copy code & open GitHub", trailingIcon: .externalLink, size: .sm) {
          copy(code)
          openExternal(prompt["verificationUri"]?.string ?? "")
        }
        HStack(spacing: Zoom.px(6)) {
          Circle().fill(Theme.warning).frame(width: Zoom.px(6), height: Zoom.px(6)).accessibilityHidden(true)
          Text("Waiting for approval · code expires at \(expires)").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(16))
    .background(Theme.muted.opacity(0.4)).overlay(alignment: .top) { Theme.border.frame(height: Theme.borderWidth) }
  }

  private func copy(_ code: String) {
    copyToPasteboard(code)
    copied = true
    Task {
      try? await Task.sleep(for: .milliseconds(1500))
      copied = false
    }
  }

  private func signIn() async {
    state = .starting
    do {
      let prompt = try await model.setupCall("sourceControl.signInStart", input)
      state = .waiting(prompt)
      do {
        _ = try await model.setupCall("sourceControl.signInWait", input)
        // A newer attempt, a cancel or a sign-out owns the state by now.
        if isWaiting(prompt) { state = .idle }
        changed()
      } catch {
        if isWaiting(prompt) { state = .failed(setupErrorMessage(error, fallback: "The sign-in failed.")) }
      }
    } catch {
      state = .failed(setupErrorMessage(error, fallback: "The sign-in could not start."))
    }
  }

  private func isWaiting(_ prompt: JSON) -> Bool { if case .waiting(prompt) = state { true } else { false } }

  private func signOut() async {
    state = .idle
    let signIns = model.serverSettings["sourceControlHosts"]?[definition.kind]?["signIns"]
    if await model.saveSettings(
      SettingsPatch.sourceControlCredential(definition.kind, "signIns", current: signIns, host: app.host, value: ""),
      failure: "Could not sign out of \(app.name)")
    { changed() }
  }
}

// MARK: - Token

/// `SourceControlTokenSettings`.
private struct TokenForm: View {
  let model: AppModel
  let definition: SourceControlDefinition
  let credentials: SourceControlDefinition.Credentials
  let changed: () -> Void
  @State private var host: String
  @State private var draft: JSON?
  @State private var saving = false

  init(model: AppModel, definition: SourceControlDefinition, credentials: SourceControlDefinition.Credentials, changed: @escaping () -> Void) {
    (self.model, self.definition, self.credentials, self.changed) = (model, definition, credentials, changed)
    _host = State(initialValue: definition.publicHost ?? "")
  }

  private var tokens: JSON? { model.serverSettings["sourceControlHosts"]?[definition.kind]?["tokens"] }

  var body: some View {
    let target = SettingsPatch.trimmed(host).lowercased()
    let stored = tokens?[target].flatMap { $0.string == "" ? nil : $0 }
    let hosts = (tokens?.object ?? [:]).filter { $0.value.string != "" }.keys.sorted()
    let linkHost = target.isEmpty ? definition.publicHost ?? "" : target
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text(
        inlineCode:
          "A token saved here is used before `\(credentials.tokenEnvVar)` and the `\(credentials.cliName)` login, so \(definition.label) works without the \(credentials.cliLabel). Give it \(credentials.tokenAccess).",
        style: .xs
      )
      .link("Create a token", credentials.newTokenURL(host: linkHost))
      .textStyle(.xs.leading(times: 1.625)).foregroundStyle(Theme.mutedForeground).frame(maxWidth: Zoom.px(672), alignment: .leading)
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        WebFormField(title: "Host") {
          WebInput(definition.publicHost ?? "", text: $host, size: .sm).onSubmit { Task { await save(target) } }
        }
        .frame(width: Zoom.px(192))
        WebFormField(title: "Token") {
          TokenField(model: model, title: "\(definition.label) token", stored: stored, draft: $draft) { Task { await save(target) } }
            .id("\(target) \(stored?.string ?? stored?["reference"]?.string ?? "")")
        }
      }
      HStack(spacing: Zoom.px(12)) {
        Text(
          hosts.isEmpty
            ? "No token saved; the server uses \(credentials.tokenEnvVar) or the \(credentials.cliName) login." : "Saved for \(hosts.joined(separator: ", "))."
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(8)) {
          if stored != nil { WebButton("Remove", variant: .outline, size: .xs) { Task { await save(target, "") } } }
          WebButton("Save", size: .xs) { Task { await save(target) } }.disabled(target.isEmpty || draft == nil)
        }
      }
    }
    .onChange(of: target) { draft = nil }
    .disabled(saving || !SessionAccess.shared.allows("settings:write", on: model))
  }

  private func save(_ target: String, _ value: JSON? = nil) async {
    guard !target.isEmpty, let value = value ?? draft else { return }
    saving = true
    if await model.saveSettings(
      SettingsPatch.sourceControlCredential(definition.kind, "tokens", current: tokens, host: target, value: value),
      failure: "Could not save \(definition.label) token")
    {
      draft = nil
      changed()
    }
    saving = false
  }
}

/// A token typed in or read from a secret provider, kept as a draft until the form is saved.
private struct TokenField: View {
  let model: AppModel
  let title: String
  let stored: JSON?
  @Binding var draft: JSON?
  let submit: () -> Void
  @State private var text = ""
  @State private var provider: String?

  var body: some View {
    let sources = SecretSource.available(model)
    let reference = stored?["reference"] == nil ? nil : stored
    HStack(spacing: Zoom.px(6)) {
      if !sources.isEmpty || provider != nil {
        WebMenu(align: .start) {
          WebMenuItem("Value", icon: .type) { choose(nil) }
          for source in sources { WebMenuItem(source.label) { choose(source.id) }.image { BrandIcon(.onePassword, size: 14) } }
        } label: {
          if provider == nil { Icon(.type, size: 14) } else { BrandIcon(.onePassword, size: 14) }
        }
        .buttonStyle(WebSelectTriggerStyle(size: .sm, minWidth: 0)).fixedSize()
        .accessibilityLabel("\(title) source")
      }
      if provider == nil {
        WebInput(stored != nil && reference == nil ? "Saved, type to replace" : "Not set", text: $text, size: .sm, secure: true)
          .accessibilityLabel(title)
      } else {
        WebInput(SecretSource.placeholder, text: $text, size: .sm, mono: true, invalid: !text.isEmpty && !valid)
          .accessibilityLabel("\(title) reference")
      }
    }
    .onSubmit(submit)
    .onAppear {
      provider = reference?["provider"]?.string
      text = reference?["reference"]?.string ?? ""
    }
    .onChange(of: text) { update() }
  }

  private var valid: Bool { SettingsPatch.isOnePasswordReference(SettingsPatch.trimmed(text)) }

  private func choose(_ next: String?) {
    guard next != provider else { return }
    if next == nil || provider == nil { text = "" }
    provider = next
    update()
  }

  private func update() {
    let value = SettingsPatch.trimmed(text)
    if let provider {
      draft = valid ? ["provider": .string(provider), "reference": .string(value)] : nil
    } else {
      draft = value.isEmpty ? nil : .string(value)
    }
    if draft == stored { draft = nil }
  }
}

// MARK: - Accounts

/// Which login of a host is used. Hidden logins read as "Account 1" to assistive tech.
private struct HostAccountSelect: View {
  let label: String
  let value: String?
  let accounts: [String]
  /// The first entry, which follows whatever the next rule picks: "Default (login)".
  var fallback: (title: String, account: String?)?
  let revealed: Bool
  var width: CGFloat = 224
  let choose: (String?) -> Void

  var body: some View {
    WebMenu(align: .end) {
      if let fallback {
        WebMenuItem(title(fallback), selected: value == nil) { choose(nil) }
      }
      for (index, account) in accounts.enumerated() {
        WebMenuItem(revealed ? account : "Account \(index + 1)", selected: value == account) { choose(account) }
      }
    } label: {
      if let value { RedactedLabel(value: value, revealed: revealed) } else if let fallback {
        HStack(spacing: 0) {
          Text(fallback.account == nil ? fallback.title : "\(fallback.title) (")
          if let account = fallback.account {
            RedactedLabel(value: account, revealed: revealed)
            Text(")")
          }
        }
        .lineLimit(1)
      }
    }
    .buttonStyle(WebSelectTriggerStyle(size: .sm, fill: true, minWidth: 0))
    .frame(width: Zoom.px(width))
    .accessibilityLabel(label)
  }

  private func title(_ fallback: (title: String, account: String?)) -> String {
    fallback.account.map { revealed ? "\(fallback.title) (\($0))" : fallback.title } ?? fallback.title
  }
}

/// `SourceControlAccountSettings`.
private struct HostAccountsForm: View {
  let model: AppModel
  let definition: SourceControlDefinition
  let credentials: SourceControlDefinition.Credentials
  let accounts: [JSON]
  let changed: () -> Void
  @State private var saving = false
  @State private var revealed = false

  private var hosts: JSON? { model.serverSettings["sourceControlHosts"]?[definition.kind]?["hosts"] }

  var body: some View {
    let groups = HostAccounts.groups(accounts, saved: hosts)
    if groups.isEmpty {
      Text(inlineCode: "Sign in with `\(credentials.loginCommand)` on the server host, then rescan to choose accounts here.", style: .xs)
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    } else {
      let repositories = credentials.accountRules ? (model.snapshot?["projects"]?.array ?? []).compactMap { HostAccounts.Repository($0, kind: definition.kind) } : []
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        HStack(spacing: Zoom.px(12)) {
          Text(inlineCode: "Choose which `\(credentials.cliName)` login each \(definition.label) host uses, or turn a host off.", style: .xs)
            .textStyle(.xs.leading(times: 1.625)).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
          RevealAccountsButton(label: definition.label, revealed: $revealed)
        }
        ForEach(groups) { host($0, repositories) }
      }
      .disabled(saving || !SessionAccess.shared.allows("settings:write", on: model))
    }
  }

  private func host(_ group: HostAccounts, _ repositories: [HostAccounts.Repository]) -> some View {
    let choice = hosts?[group.host]
    let enabled = choice?["enabled"]?.bool ?? true
    let pin = choice?["account"]?.string
    let stale = pin.map { !group.selectable.contains($0) } ?? false
    let overrides = group.overrides(choice, repositories: repositories)
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text(group.host).textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
          if group.selectable.count == 1 {
            HStack(spacing: Zoom.px(4)) {
              Text("Signed in as")
              login(group.selectable[0])
            }
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        WebSwitch(
          isOn: Binding(get: { enabled }, set: { save(SettingsPatch.sourceControlAccount(definition.kind, current: hosts, host: group.host, enabled: $0)) }),
          label: "Use \(definition.label) on \(group.host)")
      }
      if group.selectable.count > 1 {
        HStack(spacing: Zoom.px(12)) {
          Text(credentials.accountRules ? "Default account" : "Account").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .frame(maxWidth: .infinity, alignment: .leading)
          HostAccountSelect(
            label: "\(definition.label) account for \(group.host)", value: stale ? nil : pin, accounts: group.selectable,
            fallback: ("Active \(credentials.cliName) account", group.activeAccount), revealed: revealed, width: 256
          ) { save(SettingsPatch.sourceControlAccount(definition.kind, current: hosts, host: group.host, account: .some($0))) }
          .disabled(!enabled)
        }
      }
      if stale {
        HStack(spacing: Zoom.px(12)) {
          note("The chosen login is no longer signed in, so the active \(credentials.cliName) login is used.", Theme.warning)
          WebButton("Use active login", variant: .outline, size: .xs) {
            save(SettingsPatch.sourceControlAccount(definition.kind, current: hosts, host: group.host, account: .some(nil)))
          }
        }
      }
      ForEach(group.broken) { entry in
        HStack(spacing: Zoom.px(4)) {
          login(entry.account)
          Text("can't be used: \(entry.error ?? "\(credentials.cliName) reports this login as invalid.")")
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7))
      }
      if credentials.accountRules, group.selectable.count > 1 || !overrides.isEmpty {
        self.overrides(group, overrides, choice, repositories).disabled(!enabled)
      }
      if let variable = group.environmentVariable {
        note("\(variable) is set on the server, so it overrides the account chosen here until it is unset.", Theme.warning)
      }
    }
  }

  @ViewBuilder private func overrides(
    _ group: HostAccounts, _ overrides: [HostAccounts.Override], _ choice: JSON?, _ repositories: [HostAccounts.Repository]
  ) -> some View {
    let owners = group.candidates(choice, repositories: repositories, isOwner: true)
    let names = group.candidates(choice, repositories: repositories, isOwner: false)
    let rule = { (name: String, isOwner: Bool, account: String?) in
      save(SettingsPatch.sourceControlAccount(definition.kind, current: hosts, host: group.host, override: (name, isOwner, account)))
    }
    HStack(spacing: Zoom.px(12)) {
      note("Overrides", Theme.mutedForeground)
      WebMenu(align: .end) {
        WebMenuSection("Repository owners") {
          for owner in owners {
            WebMenuItem(owner, icon: .users) { if let account = group.newOverride(owner, isOwner: true, choice: choice) { rule(owner, true, account) } }
          }
        }
        WebMenuSection("Repositories") {
          for name in names {
            WebMenuItem(name, icon: .bookMarked) { if let account = group.newOverride(name, isOwner: false, choice: choice) { rule(name, false, account) } }
          }
        }
      } label: {
        WebButtonLabel(title: "Add override", icon: .plus, variant: .outline, size: .xs)
      }
      .buttonStyle(.web(.outline, size: .xs))
      .disabled(group.selectable.count < 2 || owners.isEmpty && names.isEmpty)
    }
    if overrides.isEmpty {
      note("Every repository uses the default account. Add an override to use another login for one owner or repository.", Theme.mutedForeground)
    } else {
      VStack(spacing: 0) {
        ForEach(overrides) { override in
          if override.id != overrides.first?.id { SettingsHairline() }
          row(override, group) { rule(override.name, override.isOwner, $0) }
        }
      }
      .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth) }
    }
  }

  private func row(_ override: HostAccounts.Override, _ group: HostAccounts, change: @escaping (String?) -> Void) -> some View {
    HStack(spacing: Zoom.px(12)) {
      Icon(override.isOwner ? .users : .bookMarked, size: 14).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(override.name).textStyle(.xs).foregroundStyle(Theme.foreground).lineLimit(1)
        if !group.selectable.contains(override.account) {
          Text("This login is no longer signed in, so \(override.name) uses the default account.").textStyle(.xs2).foregroundStyle(Theme.warning)
        } else if override.isOwner {
          Text("All of this owner's repositories").textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HostAccountSelect(
        label: "\(definition.label) account for \(override.name) on \(group.host)", value: override.account, accounts: group.selectable, revealed: revealed,
        choose: change)
      WebButton(icon: .x, label: "Remove override for \(override.name)", variant: .ghostMuted, size: .iconXs) { change(nil) }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
  }

  private func login(_ account: String) -> some View {
    Button { revealed.toggle() } label: { RedactedLabel(value: account, revealed: revealed) }.buttonStyle(.webBare).webPointer()
  }

  private func note(_ text: String, _ color: Color) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func save(_ patch: JSON) {
    saving = true
    Task {
      if await model.saveSettings(patch, failure: "Could not save \(definition.label) account settings") { changed() }
      saving = false
    }
  }
}

private struct RevealAccountsButton: View {
  let label: String
  @Binding var revealed: Bool

  var body: some View {
    WebButton(icon: revealed ? .eyeOff : .eye, label: "\(revealed ? "Hide" : "Reveal") \(label) accounts", variant: .ghostMuted, size: .iconXs) {
      revealed.toggle()
    }
  }
}

/// `ProjectSourceControlAccountRow`: a project's own login.
struct RepositoryAccountRow: View {
  let model: AppModel
  let repository: HostAccounts.Repository
  let discovery: JSON
  let environment: String?
  @State private var revealed = false
  @State private var saving = false

  private let definition = SourceControlDefinition.find("github")!

  var body: some View {
    let hosts = model.serverSettings["sourceControlHosts"]?[definition.kind]?["hosts"]
    let auth = discovery["sourceControlProviders"]?.array?.first { $0["kind"]?.string == definition.kind }?["auth"]
    let group = HostAccounts.groups(auth?["accounts"]?.array ?? [], saved: nil).first { $0.host == repository.host } ?? HostAccounts(host: repository.host)
    let choice = hosts?[repository.host]
    let rule = choice?["repositories"]?[repository.name.lowercased()]?.string
    // A saved override stays, so it can still be cleared.
    let shown = !discovery.isNull && (group.selectable.count > 1 || rule != nil)
    if shown {
      let stale = rule.map { !group.selectable.contains($0) } ?? false
      let allowed = SessionAccess.shared.allows("settings:write", on: model)
      SettingsRow(
        environment.map { "\(definition.label) account · \($0)" } ?? "\(definition.label) account",
        description: group.environmentVariable.map { "\($0) is set on the server, so it overrides this choice until it is unset." }
          ?? (stale
            ? "The chosen login is no longer signed in, so the default account is used."
            : "The login pull requests in \(repository.name) are read and written as. Default follows the \(repository.owner) owner in Source control settings.")
      ) {
        HStack(spacing: Zoom.px(4)) {
          RevealAccountsButton(label: definition.label, revealed: $revealed)
          if stale { WebButton("Clear override", variant: .outline, size: .xs) { save(nil, hosts) }.disabled(saving) }
          HostAccountSelect(
            label: "\(definition.label) account for \(repository.name)", value: stale ? nil : rule, accounts: group.selectable,
            fallback: ("Default", group.account(for: repository.owner, choice: choice)), revealed: revealed
          ) { save($0, hosts) }
          .disabled(saving || choice?["enabled"]?.bool == false)
        }
        .settingsLock(allowed ? nil : "This connection lacks permission to change settings on \(environment ?? "the selected environment").")
      }
    }
  }

  private func save(_ account: String?, _ hosts: JSON?) {
    saving = true
    Task {
      await model.saveSettings(
        SettingsPatch.sourceControlAccount(definition.kind, current: hosts, host: repository.host, override: (repository.name, false, account)),
        failure: "Could not save repository account")
      saving = false
    }
  }
}
