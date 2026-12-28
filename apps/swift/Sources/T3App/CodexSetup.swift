import SwiftUI
import T3Core

/// `CHATGPT_USAGE_URL` (packages/shared/src/usageLimits.ts).
let chatGptUsageURL = "https://chatgpt.com/#settings/Usage"

/// The ChatGPT account of a managed Codex instance (CodexSetupSection.tsx `ManagedCodexSetup`). T3 Code installs
/// Codex, then signs in with `methodId: "chatgpt"`.
///
/// `callbackMode` follows the web client without a desktop bridge: a server on this Mac runs its own loopback
/// callback (`server`), so the browser returns to it; a remote server cannot receive that redirect, so the flow uses
/// `client` and the user pastes the final localhost URL back here.
struct CodexManagedSetup: View {
  let model: AppModel
  let row: ProviderInstanceRow
  let feed: ProviderSetupFeed
  var readOnly = false
  var autoStart = false
  /// Goes back to the user's own CLI; nil where the page offers no choice.
  var useExisting: (() -> Void)?
  var onSignInCancelled: (() -> Void)?
  @State private var runner = SetupRunner()
  @State private var awaitingProvider = false
  @State private var continueWithSignIn: String?
  @State private var openRequested = false
  @State private var openedFlow: String?
  @State private var requestedMethodId = "chatgpt"
  @State private var callbackDraft = (flowId: "", value: "")
  @State private var callbackHelpOpen = false
  @State private var accountPickerOpen = false
  @State private var autoStartHandled = false
  @Environment(\.settingsScope) private var scope

  private static let failure = "Codex setup failed. Try again."

  private var instanceId: String { row.id }
  private var provider: JSON? { row.live }
  private var enabled: Bool { row.enabled }
  private var name: String { provider?["displayName"]?.string ?? row.name }
  private var auth: JSON? { feed.auth }
  private var install: JSON? { feed.install }
  private var phase: String? { feed.phase }
  private var methods: [JSON] { auth?["methods"]?.array ?? [] }
  private var url: String? {
    auth?["interaction"]?["type"]?.string == "browser" ? auth?["interaction"]?["url"]?.string : auth?["authorizationUrl"]?.string
  }
  private var remote: Bool { !model.serverIsLocal }
  private var queryFailed: Bool { feed.authFailed || feed.installFailed }
  private var installed: Bool { install?["installedVersion"]?.string != nil }
  private var authenticated: Bool { provider?["auth"]?["status"]?.string == "authenticated" }
  private var updateAvailable: Bool {
    installed && install?["source"]?.string != "local" && install?["version"]?.string != nil && install?["version"] != install?["installedVersion"]
  }
  private var finishingSignIn: Bool { awaitingProvider && !authenticated && phase == "succeeded" }
  private var waitingForAuthState: Bool { awaitingProvider && !authenticated && (auth == nil || phase == "idle") }
  private var authInProgress: Bool { finishingSignIn || waitingForAuthState || feed.signingIn }
  private var installActive: Bool { ["downloading", "extracting", "verifying"].contains(install?["phase"]?.string ?? "") }
  private var startingAutomatically: Bool { autoStart && !autoStartHandled }
  private var authActive: Bool { startingAutomatically || authInProgress || (runner.action == "signIn" && !installActive) }
  private var unavailable: Bool { readOnly || !enabled || runner.pending || queryFailed }
  private var busy: Bool { runner.pending || authInProgress || installActive }
  private var hasSavedAccount: Bool { methods.contains { $0["id"]?.string?.hasPrefix("chatgpt-profile:") == true } }
  private var signInPage: String? { authActive && !finishingSignIn && phase == "waiting" ? url : nil }

  private var runtimeStatus: String {
    let megabytes = { (bytes: Double?) in String(format: "%.1f", (bytes ?? 0) / 1_000_000) }
    switch install?["phase"]?.string {
    case "downloading":
      let total = install?["totalBytes"]?.number.map { " of \(megabytes($0))" } ?? ""
      return "Downloading \(megabytes(install?["downloadedBytes"]?.number))\(total) MB."
    case "extracting": return "Installing Codex."
    case "verifying": return "Checking Codex."
    default: break
    }
    guard let version = install?["installedVersion"]?.string else { return install?["message"]?.string ?? "T3 Code downloads and manages Codex for you." }
    return "\(install?["source"]?.string == "local" ? "Using your installed Codex" : "Managed by T3 Code") · v\(version)."
  }

  var body: some View {
    Group {
      if provider?["setup"]?["canAuthenticate"]?.bool == true {
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow("ChatGPT account", status: { status }) { controls }
          callbackFallback
        }
        if authenticated {
          SettingsRow("ChatGPT usage", description: "Your limits and credits, on ChatGPT's site.") {
            WebButton("Manage usage", trailingIcon: .externalLink, variant: .outline, size: .sm) { openExternal(chatGptUsageURL) }
          }
        }
      } else {
        SettingsRow("ChatGPT account", status: { SignInStatus("Preparing sign-in…", busy: true) }) { EmptyView() }
      }
    }
    .toastsWhenFinished(running: feed.signingIn, succeeded: phase == "succeeded", "Signed in to \(name)")
    .toastsWhenFinished(running: installActive && authenticated, succeeded: install?["phase"]?.string == "succeeded", "Updated Codex")
    .onChange(of: phase) { _, now in
      // The server does not refresh the snapshot when a sign-in succeeds.
      if awaitingProvider, now == "succeeded" { Task { await model.providerCall("server.refreshProviders", ["instanceId": .string(instanceId)]) } }
      if now == "failed" || now == "cancelled" { awaitingProvider = false }
      openPageIfRequested()
    }
    .onChange(of: authenticated) { _, now in if now { awaitingProvider = false } }
    .onChange(of: url) { openPageIfRequested() }
    .onChange(of: installed) { continueAfterInstall() }
    .onChange(of: install?["phase"]?.string) { continueAfterInstall() }
    .onChange(of: feed.install == nil) { startAutomaticallyIfReady() }
    .onChange(of: provider?["setup"]?["canInstall"]?.bool) { startAutomaticallyIfReady() }
    .onAppear(perform: startAutomaticallyIfReady)
    .webDialog(isPresented: $accountPickerOpen) {
      ChatGptAccountPicker(
        methods: methods, signedIn: authenticated, disabled: unavailable || busy, error: runner.error, removing: runner.action == "removeMethod",
        remove: removeMethod
      ) { methodId in
        accountPickerOpen = false
        Task { await setup(methods.contains { $0["id"]?.string == methodId } ? methodId : "chatgpt-change-account") }
      }
    }
  }

  @ViewBuilder private var status: some View {
    let previous = methods.first { $0["id"]?.string == "chatgpt" }?["accountEmail"]?.string
    let problem = runner.error ?? (install?["phase"]?.string == "failed" ? install?["message"]?.string : nil)
      ?? (queryFailed ? "Could not read Codex setup status. Reconnect and try again." : nil)
      ?? (!authActive && phase == "failed" ? auth?["message"]?.string : nil)
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if authActive {
        let hint = phase == "waiting" ? methods.first { $0["id"]?.string == requestedMethodId }?["accountEmail"]?.string : nil
        SignInStatus(
          finishingSignIn ? "Finishing sign-in…" : hint.map { "Continue as \($0) on OpenAI." }
            ?? (signInPage != nil ? "Waiting for you to finish in your browser…" : auth?["message"]?.string ?? "Starting sign-in…"), busy: true)
      } else if installActive {
        SignInStatus(runtimeStatus, busy: true)
      } else if authenticated {
        if let email = provider?["auth"]?["email"]?.string.map(SettingsPatch.trimmed), !email.isEmpty {
          AccountEmailLine(lead: "Signed in as", email: email)
        } else {
          SignInStatus("Signed in with ChatGPT.", busy: false)
        }
      } else if !enabled {
        SignInStatus("Turn on \(name) to sign in.", busy: false)
      } else if let previous {
        AccountEmailLine(lead: "Previously signed in as", email: previous)
      } else {
        SignInStatus((scope?.state.environments.count ?? 1) > 1 ? "Sign in to use it on \(model.label)." : "Use your ChatGPT subscription.", busy: false)
      }
      if let percent = ProviderRuntime.percent(install) { DownloadProgress(label: "Codex download", fraction: percent) }
      if !authActive, !authenticated, enabled, !installed, install?["phase"]?.string == "idle" { Text(runtimeStatus) }
      if phase == "idle", let message = auth?["message"]?.string, message.hasPrefix("Signed out locally.") { Text(message) }
      FieldProblem(problem)
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var controls: some View {
    if queryFailed { WebButton("Retry", variant: .outline, size: .sm) { feed.retry() } }
    if authActive {
      if let page = signInPage {
        WebButton("Open sign-in page", trailingIcon: .externalLink, size: .sm) { openExternal(page) }
        CopySignInLinkButton(url: page)
      }
      if !finishingSignIn, let flowId = auth?["flowId"]?.string {
        WebButton("Cancel", variant: .ghost, size: .sm, loading: runner.action == "cancel") {
          (openRequested, awaitingProvider) = (false, false)
          Task {
            await runner.run(Self.failure, action: "cancel") {
              _ = try await model.setupCall("provider.auth.cancel", ProviderSetupPayload.authCancel(instanceId: instanceId, flowId: flowId))
            }
          }
          onSignInCancelled?()
        }
        .accessibilityLabel("Cancel sign-in").disabled(runner.pending || readOnly)
      }
    } else if installActive {
      if let operationId = install?["operationId"]?.string {
        WebButton("Cancel", variant: .ghost, size: .sm, loading: runner.action == "cancel") {
          continueWithSignIn = nil
          Task {
            await runner.run(Self.failure, action: "cancel") {
              _ = try await model.setupCall("provider.install.cancel", ProviderSetupPayload.installCancel(instanceId: instanceId, operationId: operationId))
            }
          }
        }
        .accessibilityLabel("Cancel installation").disabled(runner.pending || readOnly)
      }
    } else if !queryFailed {
      if authenticated {
        if updateAvailable, ProviderStatus.version(provider, enabled: enabled, dispatching: false).run == nil {
          WebButton("Update Codex", variant: .outline, size: .sm, loading: runner.action == "update") { Task { await startInstall("update") } }
            .disabled(unavailable || busy)
        }
        ProviderAccountMenu(
          switchLabel: enabled ? "Switch account" : nil, pending: runner.action == "signOut", disabled: readOnly || busy || queryFailed,
          onSwitch: { _ in chooseAccount() }, onSignOut: signOut)
      } else {
        ChatGptButton(title: hasSavedAccount ? "Reconnect account" : "Continue with ChatGPT", size: .sm, action: chooseAccount)
          .disabled(unavailable || busy || provider?["setup"]?[installed ? "canAuthenticate" : "canInstall"]?.bool != true)
        if let useExisting {
          WebButton("Use existing CLI", variant: .ghost, size: .sm, action: useExisting).disabled(readOnly || busy)
        }
      }
    }
  }

  @ViewBuilder private var callbackFallback: some View {
    if phase == "waiting", url != nil, let flowId = auth?["flowId"]?.string {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        if !remote {
          WebButton("Having trouble signing in?", trailingIcon: callbackHelpOpen ? .chevronDown : .chevronRight, variant: .ghostMuted, size: .xs) {
            callbackHelpOpen.toggle()
          }
        }
        if remote || callbackHelpOpen { callbackCompletion(flowId) }
      }
      .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(20))
    }
  }

  @ViewBuilder private func callbackCompletion(_ flowId: String) -> some View {
    let value = callbackDraft.flowId == flowId ? callbackDraft.value : ""
    let trimmed = SettingsPatch.trimmed(value)
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("If sign-in doesn't return to T3 Code, paste the URL from the final localhost page.")
        .textStyle(.xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground)
      HStack(spacing: Zoom.px(8)) {
        WebInput(
          "Paste the URL from the sign-in tab", text: Binding(get: { value }, set: { callbackDraft = (flowId, String($0.prefix(16_384))) }),
          size: .sm, secure: true
        )
        .accessibilityLabel("ChatGPT sign-in redirect URL")
        WebButton("Connect", variant: .outline, size: .sm, loading: runner.action == "callback") {
          Task {
            let connected = await runner.run(Self.failure, action: "callback") {
              _ = try await model.setupCall(
                "provider.auth.complete", ProviderSetupPayload.authComplete(instanceId: instanceId, flowId: flowId, callbackUrl: trimmed))
            }
            if connected { callbackDraft = (flowId, "") }
          }
        }
        .disabled(trimmed.isEmpty)
      }
      .disabled(runner.pending || readOnly)
    }
  }

  // MARK: Actions

  private func chooseAccount() {
    if hasSavedAccount { accountPickerOpen = true } else { Task { await setup(authenticated ? "chatgpt-change-account" : "chatgpt") } }
  }

  private func signOut() {
    Task {
      guard await WebConfirm.ask("Sign out of \(name)? This stops running threads that share this sign-in. Thread history is kept.") else { return }
      let done = await runner.run(Self.failure, action: "signOut") {
        _ = try await model.setupCall("provider.auth.logout", ProviderSetupPayload.instance(instanceId))
      }
      if done { WebToasts.show(.success, "Signed out of \(name)") }
    }
  }

  private func removeMethod(_ methodId: String) {
    guard let connection = methods.first(where: { $0["id"]?.string == methodId })?["name"]?.string else { return }
    Task {
      guard await WebConfirm.ask("Remove the connection to \(connection)? You can sign in with that account again.", variant: .destructive) else { return }
      await runner.run(Self.failure, action: "removeMethod") {
        _ = try await model.setupCall("provider.auth.removeMethod", ProviderSetupPayload.authRemoveMethod(instanceId: instanceId, methodId: methodId))
      }
    }
  }

  private func signIn(_ methodId: String = "chatgpt") async {
    guard !runner.pending else { return }
    (openRequested, requestedMethodId) = (true, methodId)
    let started = await runner.run(Self.failure, action: "signIn") {
      _ = try await model.setupCall(
        "provider.auth.start",
        ProviderSetupPayload.authStart(instanceId: instanceId, methodId: methodId, callbackMode: remote ? "client" : "server"))
    }
    if started { awaitingProvider = true } else { openRequested = false }
  }

  private func setup(_ methodId: String = "chatgpt") async {
    guard !unavailable, !busy else { return }
    if installed && !updateAvailable { return await signIn(methodId) }
    continueWithSignIn = methodId
    if await !startInstall("signIn") { continueWithSignIn = nil }
  }

  @discardableResult private func startInstall(_ action: String) async -> Bool {
    await runner.run(Self.failure, action: action) {
      _ = try await model.setupCall("provider.install.start", ProviderSetupPayload.instance(instanceId))
    }
  }

  private func continueAfterInstall() {
    guard let methodId = continueWithSignIn, !runner.pending, !installActive else { return }
    let phase = install?["phase"]?.string
    if phase == "failed" || phase == "cancelled" {
      continueWithSignIn = nil
    } else if installed {
      continueWithSignIn = nil
      Task { await signIn(methodId) }
    }
  }

  /// A remote server's page cannot return here, so the user opens it from the button.
  private func openPageIfRequested() {
    guard openRequested, phase == "waiting", let flowId = auth?["flowId"]?.string, let url, openedFlow != flowId else { return }
    (openedFlow, openRequested) = (flowId, false)
    if !remote { openExternal(url) }
  }

  private func startAutomaticallyIfReady() {
    guard autoStart, !autoStartHandled, !unavailable, !busy, feed.install != nil, provider?["setup"]?["canInstall"]?.bool == true else { return }
    autoStartHandled = true
    Task { await setup() }
  }
}

/// "Continue with ChatGPT" with the OpenAI mark (ChatGptConnectionButton.tsx).
struct ChatGptButton: View {
  var title = "Continue with ChatGPT"
  var size = WebButtonSize.default
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(size == .sm ? 6 : 8)) {
        BrandIcon(.openAI, size: 16)
        Text(title)
      }
    }
    .buttonStyle(.web(.default, size: size))
  }
}

/// ChatGptAccountPicker.tsx: a saved profile or a different account.
private struct ChatGptAccountPicker: View {
  let methods: [JSON]
  let signedIn: Bool
  let disabled: Bool
  let error: String?
  let removing: Bool
  let remove: (String) -> Void
  let select: (String) -> Void
  @State private var selection: String?

  var body: some View {
    let profiles = methods.filter { $0["id"]?.string?.hasPrefix("chatgpt-profile:") == true }
    let other = "chatgpt-change-account"
    let selected = profiles.first { $0["id"]?.string == selection }?["id"]?.string
      ?? (selection == other ? other : profiles.first?["id"]?.string ?? other)
    WebDialog(signedIn ? "Switch ChatGPT account" : "Reconnect ChatGPT", description: "On OpenAI, sign in with the account you choose here.") {
      VStack(spacing: Zoom.px(12)) {
        ForEach(profiles.map { ($0["id"]?.string ?? "", $0["name"]?.string ?? "") } + [(other, "Use a different account")], id: \.0) { id, name in
          WebRadioCard(name, selected: id == selected) { selection = id }
        }
        FieldProblem(error)
      }
      .disabled(disabled)
    } footer: {
      if profiles.contains(where: { $0["id"]?.string == selected && $0["canRemove"]?.bool == true }) {
        WebButton("Remove connection", variant: .ghost, loading: removing) { remove(selected) }.disabled(disabled)
      }
      ChatGptButton { select(selected) }.disabled(disabled)
    }
  }
}

/// A bordered choice with a radio in front; one with a description also fills once picked.
struct WebRadioCard: View {
  let title: String
  let description: String?
  let selected: Bool
  let action: () -> Void

  init(_ title: String, description: String? = nil, selected: Bool, action: @escaping () -> Void) {
    (self.title, self.description, self.selected, self.action) = (title, description, selected, action)
  }

  var body: some View {
    let filled = description != nil
    let radius = filled ? Theme.Radius.xl : Theme.Radius.lg
    Button(action: action) {
      HStack(alignment: filled ? .top : .center, spacing: Zoom.px(12)) {
        WebRadioMark(isOn: selected).padding(.top, filled ? Zoom.px(2) : 0)
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          if let description {
            Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(Zoom.px(12) + Theme.borderWidth).frame(maxWidth: .infinity, maxHeight: filled ? .infinity : nil, alignment: .topLeading)
      .box(
        filled ? selected ? Theme.primary.opacity(0.08) : Theme.card.opacity(0.4) : .clear,
        border: filled ? selected ? Theme.primary : Theme.border.opacity(0.6) : Theme.border, radius: radius)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer().accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// `CodexManagedRuntimeFields`: the paths T3 Code picked, to be read and copied.
struct CodexManagedRuntimeFields: View {
  let provider: JSON?
  let feed: ProviderSetupFeed

  var body: some View {
    let paths = provider?["runtimePaths"]
    path(
      "Command", "The copy of Codex that T3 Code installed.", feed.install?["executablePath"]?.string,
      feed.installFailed ? "Could not read runtime path" : "Not installed")
    path("Config folder", "Where Codex keeps its settings and sessions.", paths?["homePath"]?.string, "Unavailable")
    if let shadow = paths?["shadowHomePath"]?.string {
      path("Account folder", "Holds this account's sign-in. Everything else is shared with the config folder.", shadow, "")
    }
  }

  private func path(_ title: String, _ description: String, _ path: String?, _ missing: String) -> some View {
    SettingsRow(title, description: description) {
      Text(path ?? missing).textStyle(.xs, mono: path != nil).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
        .frame(maxWidth: Zoom.px(320), alignment: .trailing)
    }
  }
}
