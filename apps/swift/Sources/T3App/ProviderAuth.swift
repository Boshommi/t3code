import AppKit
import SwiftUI
import T3Core
import T3Net

extension AppModel {
  /// A provider setup RPC (`provider.auth.*`, `provider.install.*`, ACP registry).
  /// Errors stay with the caller, which shows them next to the control.
  func setupCall(_ method: String, _ payload: JSON) async throws -> JSON {
    guard let connection = viewConnection else { throw RpcError.closed("Not connected") }
    return try await connection.call(method, payload: payload)
  }
}

/// The readable part of an RPC failure: a ProviderSetupError's `detail`, or any `message`.
func setupErrorMessage(_ error: Error, fallback: String) -> String {
  func find(_ value: JSON) -> String? {
    if let detail = value["detail"]?.string, !detail.isEmpty { return detail }
    if let message = value["message"]?.string, !message.isEmpty { return message }
    for child in value.object?.values.map({ $0 }) ?? value.array ?? [] {
      if let found = find(child) { return found }
    }
    return nil
  }
  if case .failure(let cause) = error as? RpcError, let message = find(cause) { return message }
  if case .http(_, let body) = error as? RpcError, let json = try? JSON.parse(Data(body.utf8)), let message = find(json) {
    return message
  }
  return fallback
}

func openExternal(_ url: String) {
  if let url = URL(string: url) { NSWorkspace.shared.open(url) }
}

func copyToPasteboard(_ text: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(text, forType: .string)
}

/// Auth and install state for one instance, pushed by `provider.auth.subscribe`
/// and `provider.install.subscribe`. Views follow them only while visible.
@MainActor @Observable
final class ProviderSetupFeed {
  var auth: JSON?
  var authFailed = false
  var install: JSON?
  var installFailed = false
  /// Goes up when a failed read should start over.
  private(set) var attempt = 0

  var phase: String? { auth?["phase"]?.string }
  var signingIn: Bool { ["starting", "waiting", "verifying"].contains(phase ?? "") }

  func retry() { attempt += 1 }

  func followAuth(_ model: AppModel, instanceId: String) async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await values in connection.stream("provider.auth.subscribe", payload: ProviderSetupPayload.instance(instanceId)) {
        if let last = values.last { auth = last }
        authFailed = false
      }
    } catch {
      if !Task.isCancelled { authFailed = true }
    }
  }

  func followInstall(_ model: AppModel, instanceId: String) async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await values in connection.stream("provider.install.subscribe", payload: ProviderSetupPayload.instance(instanceId)) {
        if let last = values.last { install = last }
        installFailed = false
      }
    } catch {
      if !Task.isCancelled { installFailed = true }
    }
  }
}

extension View {
  func followsSetup(_ feed: ProviderSetupFeed, _ model: AppModel, _ instanceId: String, auth: Bool = true, install: Bool = true) -> some View {
    let id = "\(model.key) \(instanceId) \(feed.attempt)"
    return task(id: id) { if auth { await feed.followAuth(model, instanceId: instanceId) } }
      .task(id: id) { if install { await feed.followInstall(model, instanceId: instanceId) } }
  }
}

/// One in-flight setup command at a time, with its error (the web's `run`).
@MainActor @Observable
final class SetupRunner {
  /// Names the command under way, for the button that shows it.
  private(set) var action: String?
  var error: String?
  var pending: Bool { action != nil }

  @discardableResult
  func run(_ fallback: String, action: String = "", _ work: () async throws -> Void) async -> Bool {
    guard !pending else { return false }
    self.action = action
    error = nil
    defer { self.action = nil }
    do {
      try await work()
      return true
    } catch {
      self.error = setupErrorMessage(error, fallback: fallback)
      return false
    }
  }
}

/// What a sign-in needs to know about a provider and its flow (providerSignIn.ts).
struct ProviderAccount {
  let provider: JSON
  let auth: JSON?

  var driver: String { provider["driver"]?.string ?? "" }
  var name: String { provider["displayName"]?.string ?? ProviderDriver.label(driver) ?? driver }
  private var program: String { driver == "acpRegistry" ? name : ProviderDriver.label(driver) ?? driver }
  var status: String? { provider["auth"]?["status"]?.string }
  var phase: String? { auth?["phase"]?.string }
  var active: Bool { ["starting", "waiting", "verifying"].contains(phase ?? "") }
  var signedIn: Bool { status == "authenticated" || (status == "unknown" && phase == "succeeded") }
  var canAuthenticate: Bool { provider["setup"]?["canAuthenticate"]?.bool != false }
  var canStart: Bool { provider["enabled"]?.bool == true && provider["installed"]?.bool == true }
  var usesCredentials: Bool {
    driver == "antigravity" && ["gemini-api-key", "agent-platform"].contains(provider["auth"]?["type"]?.string ?? "")
  }
  var discovering: Bool { driver == "acpRegistry" && !active && !signedIn && auth?["methods"]?.array == nil }
  /// T3 Code has no way to sign it in, so that takes the provider's own tools.
  var outsideApp: Bool {
    !active && !signedIn && (!canAuthenticate || (driver == "acpRegistry" && auth?["methods"]?.array?.isEmpty == true))
  }

  /// `isProviderSnapshotHealthy`: a warning still offers the models of sub-providers without a problem of their own.
  var healthy: Bool {
    guard provider["status"]?.string == "warning" else { return provider["status"]?.string == "ready" }
    let usable = Set((provider["subProviders"]?.array ?? []).filter { $0["unavailableReason"]?.string == nil }.compactMap { $0["name"]?.string })
    return (provider["models"]?.array ?? []).contains { $0["subProvider"]?.string.map(usable.contains) == true }
  }

  /// Not for an agent that works and that T3 Code can't sign in, such as a local one without accounts.
  var hasContent: Bool {
    (!outsideApp && !discovering) || (provider["enabled"]?.bool == true && (status == "unauthenticated" || !healthy))
  }

  /// `signInChoices`: with saved ChatGPT accounts, one of them or a different one; without, only ChatGPT.
  var methods: [JSON] {
    let methods = auth?["methods"]?.array ?? []
    let ids = methods.compactMap { $0["id"]?.string }
    guard ids.contains("chatgpt") else { return methods }
    let saved = ids.contains { $0.hasPrefix("chatgpt-profile:") }
    return methods.filter { ($0["id"]?.string ?? "") != (saved ? "chatgpt" : "chatgpt-change-account") }
  }

  /// `providerSignOutBlocked`.
  var signOutBlocked: String? {
    driver == "githubCopilot" && status == "authenticated" && provider["auth"]?["canLogout"]?.bool == false && canAuthenticate
      ? "Copilot is using your GitHub CLI login, so you can't sign out here. Use Switch account to give Copilot its own login." : nil
  }

  /// `providerAccountStatus`; `place` names the environment where the page could mean several.
  func summary(discovering: Bool = false, checking: Bool = false, place: String?) -> String {
    if signedIn { return "Signed in." }
    if provider["enabled"]?.bool != true { return "Turn on \(name) to sign in." }
    if checking || ProviderStatus.checkPending(provider) { return "Checking \(name)…" }
    if discovering { return "Checking how to sign in…" }
    if outsideApp {
      return status == "unauthenticated" ? "Sign in to \(name) outside T3 Code." : "If \(name) needs an account, sign in outside T3 Code."
    }
    if provider["installed"]?.bool != true { return "Install \(program) to sign in." }
    if status == "unknown" { return "T3 Code can't tell whether you're signed in." }
    if usesCredentials { return "Not connected." }
    return place.map { "Sign in to use it on \($0)." } ?? "Sign in to use it here."
  }
}

/// ProviderAuthenticationSection.tsx: the account row of a provider's page.
struct ProviderAuthSection: View {
  let model: AppModel
  let instanceId: String
  let provider: JSON
  let feed: ProviderSetupFeed
  /// Offers a key in place of an account.
  var signInKey: (key: ProviderDefinition.SignInKey, use: () -> Void)?
  @State private var runner = SetupRunner()
  @State private var values: [String: String] = [:]
  @State private var draftId = ""
  @State private var terminalInput = ""
  @Environment(\.settingsScope) private var scope

  private static let failure = "Provider sign-in failed. Try again."

  private var account: ProviderAccount { ProviderAccount(provider: provider, auth: feed.auth) }
  private var auth: JSON? { feed.auth }
  private var interaction: JSON? { auth?["interaction"].flatMap { $0.isNull ? nil : $0 } }
  private var kind: String? { interaction?["type"]?.string }
  private var discovering: Bool { !feed.authFailed && account.discovering }
  private var url: String? {
    kind == "browser" || kind == "deviceCode" ? interaction?["url"]?.string : auth?["authorizationUrl"]?.string
  }
  private var disabled: Bool { runner.pending || feed.authFailed || discovering }
  private var currentDraft: String { "\(auth?["flowId"]?.string ?? ""):\(interaction?["id"]?.string ?? "")" }
  private var acceptsCallback: Bool { url != nil && (interaction == nil || (kind == "browser" && interaction?["acceptsCallback"]?.bool == true)) }
  /// Named only where the page could mean another environment.
  private var place: String? { (scope?.state.environments.count ?? 1) > 1 ? model.label : nil }
  private var waitsForBrowser: Bool {
    account.active && account.phase == "waiting" && (auth?["authorizationUrl"]?.string != nil || kind == "browser" || kind == "deviceCode")
  }
  private var keyMethod: JSON? { account.methods.count == 2 ? account.methods.first { $0["id"]?.string == "apiKey" } : nil }

  private var description: String {
    let account = account
    let credentials = account.usesCredentials
    guard account.active else {
      if account.canStart, account.status == "unauthenticated", place == nil || account.outsideApp {
        if keyMethod != nil { return "Sign in, or use an API key." }
        if let signInKey { return signInKey.key.choice }
      }
      return account.summary(discovering: discovering, checking: feed.install?["phase"]?.string == "succeeded" && provider["installed"]?.bool != true, place: place)
    }
    if account.phase == "starting" { return auth?["message"]?.string ?? (credentials ? "Connecting…" : "Starting sign-in…") }
    if waitsForBrowser { return "Waiting for you to finish in your browser…" }
    if interaction == nil, let message = auth?["message"]?.string { return message }
    if account.phase == "verifying" { return credentials ? "Checking credentials and loading models…" : "Checking your account…" }
    return switch kind {
    case "terminal": "Complete sign-in in the terminal below."
    case "credentials": "Enter your credentials below."
    default: "Choose how to save your sign-in below."
    }
  }

  var body: some View {
    let account = account
    let problem = runner.error ?? (feed.authFailed ? "Could not read sign-in status. Reconnect and try again." : nil)
      ?? (account.phase == "failed" ? auth?["message"]?.string : nil)
    Group {
      if account.hasContent || runner.error != nil {
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow("Account", status: {
            let email = provider["auth"]?["email"]?.string.map(SettingsPatch.trimmed) ?? ""
            if account.signedIn, !account.active, !email.isEmpty {
              AccountEmailLine(lead: "Signed in as", email: email)
            } else {
              SignInStatus(description, busy: account.active && (account.phase != "waiting" || waitsForBrowser))
            }
            if let problem { FieldProblem(problem) }
          }) { controls }
          details
        }
      }
    }
    .toastsWhenFinished(running: account.active, succeeded: account.phase == "succeeded", "Signed in to \(account.name)")
  }

  @ViewBuilder private var controls: some View {
    let account = account
    if feed.authFailed {
      WebButton("Retry", variant: .outline, size: .sm) { feed.retry() }
    } else if account.active {
      activeControls
    } else if account.outsideApp {
      if let docs = provider["setup"]?["documentationUrl"]?.string {
        WebButton("Open docs", trailingIcon: .externalLink, variant: .outline, size: .sm) { openExternal(docs) }
      }
    } else if account.signedIn {
      accountMenu
    } else if account.canAuthenticate {
      if let method = keyMethod {
        WebButton("Use API key", variant: .outline, size: .sm) { start(method["id"]?.string) }.disabled(disabled || !account.canStart)
      } else if let signInKey {
        WebButton(signInKey.key.action, variant: .outline, size: .sm, action: signInKey.use)
      }
      StartSignInButton(
        label: account.phase == "failed" ? (account.usesCredentials ? "Retry connection" : "Retry sign-in") : account.usesCredentials ? "Connect" : "Sign in",
        methods: account.methods.filter { $0 != keyMethod },
        primary: account.canStart && (account.status == "unauthenticated" || !account.healthy), pending: runner.action == "start", start: start
      )
      .disabled(disabled || !account.canStart || auth == nil)
    }
  }

  private var accountMenu: some View {
    let account = account
    let canSignOut = provider["auth"]?["canLogout"]?.bool ?? provider["setup"]?["canAuthenticate"]?.bool ?? false
    return ProviderAccountMenu(
      switchLabel: account.canAuthenticate && account.canStart ? (account.usesCredentials ? "Reconnect" : "Switch account") : nil,
      methods: account.methods, signInKey: signInKey, pending: ["start", "signOut"].contains(runner.action ?? ""),
      disabled: disabled || auth == nil, signOutBlocked: account.signOutBlocked, onSwitch: { start($0) }, onSignOut: canSignOut ? { signOut() } : nil)
  }

  @ViewBuilder private var activeControls: some View {
    if let url {
      WebButton("Open sign-in page", trailingIcon: .externalLink, size: .sm, loading: runner.action == "open") { Task { await openBrowser(url) } }
        .disabled(disabled)
      CopySignInLinkButton(url: url) {
        // The link only works once consent is recorded.
        if kind == "browser", interaction?["requiresConsent"]?.bool == true { Task { await send(["type": "browser", "action": "accept"]) } }
      }
      .disabled(disabled)
    }
    if let flowId = auth?["flowId"]?.string {
      WebButton("Cancel", variant: .ghost, size: .sm, loading: runner.action == "cancel") {
        run("cancel") { try await model.setupCall("provider.auth.cancel", ProviderSetupPayload.authCancel(instanceId: instanceId, flowId: flowId)) }
      }
      .accessibilityLabel("Cancel sign-in").disabled(disabled)
    }
  }

  @ViewBuilder private var details: some View {
    let fieldValues = draftId == currentDraft ? values : [:]
    if ["deviceCode", "terminal", "credentials", "plaintextStorage"].contains(kind ?? "") || acceptsCallback {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        if kind == "deviceCode", let code = interaction?["userCode"]?.string {
          HStack(spacing: Zoom.px(4)) {
            Text("Enter code")
            Text(code).textStyle(.sm, mono: true).foregroundStyle(Theme.foreground).textSelection(.enabled)
            Text("in your browser.")
          }
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
        if kind == "terminal" { terminal }
        if kind == "credentials" {
          ForEach(interaction?["fields"]?.array ?? [], id: \.["name"]?.string) { field in
            let name = field["name"]?.string ?? ""
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              Text(field["label"]?.string ?? name).textStyle(.sm)
              draftField(name, secret: field["secret"]?.bool == true, values: fieldValues)
            }
          }
          WebButton("Connect", size: .sm, loading: runner.action == "respond") {
            Task { if await send(["type": "credentials", "values": .object(fieldValues.mapValues(JSON.string))]) { values = [:] } }
          }
          .disabled(disabled)
        }
        if kind == "plaintextStorage" {
          Text("\(account.name) found no system keychain on \(model.label). It can save your sign-in in a file there without encryption. Anyone who can read your files could use it.")
            .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          HStack(spacing: Zoom.px(8)) {
            WebButton("Save without encryption", variant: .outline, size: .sm) { Task { await send(["type": "plaintextStorage", "allow": true]) } }
            WebButton("Don't save", variant: .ghost, size: .sm) { Task { await send(["type": "plaintextStorage", "allow": false]) } }
          }
          .disabled(disabled)
        }
        if acceptsCallback, let flowId = auth?["flowId"]?.string {
          let claude = account.driver == "claudeAgent"
          Text(claude ? "Paste the code" : "If the final localhost page does not load, paste its full URL here.").textStyle(.sm)
          draftField("callback", secret: claude, values: fieldValues)
          let callback = SettingsPatch.trimmed(fieldValues["callback"] ?? "")
          WebButton("Continue", variant: .outline, size: .sm, loading: runner.action == "callback") {
            Task {
              let sent = await runner.run(Self.failure, action: "callback") {
                _ = try await model.setupCall(
                  "provider.auth.complete", ProviderSetupPayload.authComplete(instanceId: instanceId, flowId: flowId, callbackUrl: callback))
              }
              if sent { values = [:] }
            }
          }
          .disabled(disabled || callback.isEmpty)
        }
      }
      .foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(20))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// Not a terminal emulator: the latest output, and a line sent with Return.
  @ViewBuilder private var terminal: some View {
    let output = interaction?["output"]?.string ?? ""
    WebScrollArea {
      Text(output.isEmpty ? " " : output).textStyle(.xs, mono: true).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(8))
    }
    .defaultScrollAnchor(.bottom)
    .frame(height: Zoom.px(160))
    .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
    WebInput("Type a response and press Return", text: $terminalInput, size: .sm, mono: true)
      .disabled(disabled)
      .onSubmit {
        let line = terminalInput + "\r"
        terminalInput = ""
        Task { await sendTerminal(line) }
      }
  }

  private func draftField(_ name: String, secret: Bool, values fieldValues: [String: String]) -> some View {
    WebInput(
      "",
      text: Binding(
        get: { fieldValues[name] ?? "" },
        set: { value in
          if draftId != currentDraft { values = [:] }
          draftId = currentDraft
          values[name] = String(value.prefix(16_384))
        }), size: .sm, secure: secret
    )
    .disabled(disabled)
  }

  private func run(_ action: String, _ work: @escaping () async throws -> JSON) {
    Task { await runner.run(Self.failure, action: action) { _ = try await work() } }
  }

  private func start(_ methodId: String?) {
    run("start") { try await model.setupCall("provider.auth.start", ProviderSetupPayload.authStart(instanceId: instanceId, methodId: methodId)) }
  }

  private func signOut() {
    let name = account.name
    var question = "Sign out of \(name) on \(model.label)? This stops running threads that share this sign-in. Thread history is kept."
    if account.driver == "githubCopilot" {
      question += " This also signs out Copilot in the terminal and every other GitHub Copilot provider that uses this login on \(model.label)."
    }
    Task {
      guard await WebConfirm.ask(question) else { return }
      let done = await runner.run(Self.failure, action: "signOut") {
        _ = try await model.setupCall("provider.auth.logout", ProviderSetupPayload.instance(instanceId))
      }
      if done { WebToasts.show(.success, "Signed out of \(name)") }
    }
  }

  @discardableResult private func send(_ response: JSON, action: String = "respond") async -> Bool {
    guard let flowId = auth?["flowId"]?.string, let interactionId = interaction?["id"]?.string else { return false }
    return await runner.run(Self.failure, action: action) {
      _ = try await model.setupCall(
        "provider.auth.respond",
        ProviderSetupPayload.authRespond(instanceId: instanceId, flowId: flowId, interactionId: interactionId, response: response))
    }
  }

  /// Terminal input goes in 4 KB chunks, in order.
  private func sendTerminal(_ text: String) async {
    guard let flowId = auth?["flowId"]?.string, let interactionId = interaction?["id"]?.string else { return }
    var rest = Substring(text)
    repeat {
      let chunk = rest.prefix(4_096)
      rest = rest.dropFirst(chunk.count)
      do {
        _ = try await model.setupCall(
          "provider.auth.respond",
          ProviderSetupPayload.authRespond(
            instanceId: instanceId, flowId: flowId, interactionId: interactionId, response: ["type": "terminal", "data": .string(String(chunk))]))
      } catch {
        runner.error = "The provider sign-in terminal is no longer available."
        return
      }
    } while !rest.isEmpty
  }

  private func openBrowser(_ url: String) async {
    guard ["http", "https"].contains(URL(string: url)?.scheme ?? "") else {
      runner.error = "This sign-in link is not a web address, so it was not opened."
      return
    }
    if kind == "browser", interaction?["requiresConsent"]?.bool == true {
      guard await send(["type": "browser", "action": "accept"], action: "open") else { return }
    }
    openExternal(url)
  }
}

extension View {
  /// `useFinishedToast`: says once that something this page saw running has worked.
  func toastsWhenFinished(running: Bool, succeeded: Bool, _ title: String) -> some View {
    onChange(of: running) { was, now in if was, !now, succeeded { WebToasts.show(.success, title) } }
  }
}

/// "Signed in as", then the address.
struct AccountEmailLine: View {
  let lead: String
  let email: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Zoom.px(4)) {
      Text(lead).textStyle(.xs.leading(18))
      RedactedEmail(value: email)
    }
  }
}

/// Blurred until clicked (RedactedSensitiveText.tsx).
struct RedactedEmail: View {
  let value: String
  @State private var revealed = false
  @State private var hovering = false

  var body: some View {
    Button { revealed.toggle() } label: {
      Text(revealed ? value : Self.placeholder(value)).textStyle(.xs2.leading(times: 1.5), mono: true).lineLimit(1)
        .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground).blur(radius: revealed ? 0 : Zoom.px(4))
    }
    .buttonStyle(.webBare).webPointer()
    .onHover { hovering = $0 }
    .webTooltip(revealed ? "Click to hide email" : "Click to reveal email")
    .accessibilityLabel(revealed ? value : "Hidden email")
  }

  /// Never the address itself: a blur can be undone.
  private static func placeholder(_ value: String) -> String { String(value.map { $0.isLetter || $0.isNumber ? "x" : $0 }) }
}

/// For a browser other than the one "Open sign-in page" would use.
struct CopySignInLinkButton: View {
  let url: String
  var onCopy: () -> Void = {}
  @State private var copied = false

  var body: some View {
    WebButton(icon: copied ? .check : .copy, label: copied ? "Copied" : "Copy sign-in link", variant: .ghostMuted, size: .iconSm) {
      copyToPasteboard(url)
      onCopy()
      copied = true
      Task {
        try? await Task.sleep(for: .seconds(2))
        copied = false
      }
    }
    .webTooltip(copied ? "Copied" : "Copy sign-in link", describes: false)
  }
}

@MainActor private func signInMethodItems(_ label: String, _ methods: [JSON], _ start: @escaping (String?) -> Void) -> [WebMenuEntry] {
  WebMenuSection(label) {
    for method in methods {
      WebMenuItem(method["name"]?.string ?? "", description: method["description"]?.string) { start(method["id"]?.string) }
    }
  }.entries
}

/// Starts a sign-in, asking how first when the provider offers several ways.
private struct StartSignInButton: View {
  let label: String
  let methods: [JSON]
  let primary: Bool
  let pending: Bool
  let start: (String?) -> Void

  var body: some View {
    let variant: WebButtonVariant = primary ? .default : .outline
    if methods.count <= 1 {
      WebButton(label, variant: variant, size: .sm, loading: pending) { start(nil) }
    } else {
      WebMenu(align: .end) { signInMethodItems("Sign in with", methods, start) } label: {
        Text(label)
        if pending { WebSpinner() } else { Icon(.chevronDown) }
      }
      .buttonStyle(.web(variant, size: .sm))
    }
  }
}

/// Switches or signs out of the account that is signed in.
struct ProviderAccountMenu: View {
  /// Nil where another account can't be chosen.
  let switchLabel: String?
  var methods: [JSON] = []
  var signInKey: (key: ProviderDefinition.SignInKey, use: () -> Void)?
  let pending: Bool
  let disabled: Bool
  /// Why a sign-out that is missing here is.
  var signOutBlocked: String?
  let onSwitch: (String?) -> Void
  let onSignOut: (() -> Void)?

  var body: some View {
    if switchLabel != nil || onSignOut != nil {
      if let switchLabel, onSignOut != nil || signOutBlocked != nil || methods.count > 1 || signInKey != nil {
        WebMenu(align: .end) {
          if methods.count > 1 { signInMethodItems(switchLabel, methods, onSwitch) } else { WebMenuItem(switchLabel) { onSwitch(nil) } }
          if let signInKey { WebMenuItem(signInKey.key.action) { signInKey.use() } }
          if let onSignOut {
            WebMenuDivider()
            WebMenuItem("Sign out", role: .destructive) { onSignOut() }
          } else if let signOutBlocked {
            WebMenuDivider()
            WebMenuItem("Sign out", description: signOutBlocked, role: .destructive, disabled: true) {}
          }
        } label: {
          Text("Manage")
          if pending { WebSpinner() } else { Icon(.chevronDown) }
        }
        .buttonStyle(.web(.outline, size: .sm)).disabled(disabled).accessibilityLabel("Manage account")
      } else {
        WebButton(switchLabel ?? "Sign out", variant: .outline, size: .sm, loading: pending) {
          if switchLabel == nil { onSignOut?() } else { onSwitch(nil) }
        }
        .disabled(disabled)
      }
    }
  }
}
