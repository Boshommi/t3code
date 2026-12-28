import SwiftUI
import T3Core
import T3Net

/// AddEnvironmentDialog.tsx: pair another server by link or code, or start one over SSH.
struct AddEnvironmentDialog: View {
  let state: AppState
  @State private var overSSH = false
  @State private var host = ""
  @State private var code = ""
  @State private var sshHost = ""
  @State private var username = ""
  @State private var port = ""
  @State private var version = ""
  @State private var adding = false
  @State private var error: String?
  @State private var attempt: Task<Void, Never>?
  @Environment(\.webDismiss) private var dismiss
  private let knownHosts = SshEnvironments.discoverHosts()

  init(state: AppState) { self.state = state }

  /// The release the host runs: the version of a server on this Mac, else any connected one.
  private var defaultVersion: String {
    let models = state.environments.filter(\.serverIsLocal) + state.environments
    return models.lazy.compactMap { $0.config["environment"]?["serverVersion"]?.string }.first ?? ""
  }

  var body: some View {
    WebDialog("Add Environment", description: "Pair another environment to this client.") {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        HStack(spacing: Zoom.px(12)) {
          ModeCard(
            title: "Remote link", description: "Enter a backend host and pairing code.", icon: .chevronsLeftRightEllipsis, isOn: !overSSH
          ) { choose(false) }
          ModeCard(
            title: "SSH", description: "Use local SSH config, agent, and tunnels for the backend.", icon: .terminal, isOn: overSSH
          ) { choose(true) }
        }
        .fixedSize(horizontal: false, vertical: true)
        if overSSH { ssh } else { remote }
      }
      .disabled(adding)
    }
    .onDisappear { attempt?.cancel() }
  }

  private var remote: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        HStack(spacing: Zoom.px(12)) {
          field("Host") { WebInput("backend.example.com", text: $host) }
          field("Pairing code") { WebInput("PAIRCODE", text: $code) }.frame(width: Zoom.px(160))
        }
        .onSubmit(add)
        Text("Paste a full pairing URL here to fill both fields automatically.").textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
      }
      if let error { Text(error).textStyle(.xs).foregroundStyle(Theme.destructive).textSelection(.enabled) }
      submit
    }
    .onChange(of: host) { _, text in
      guard let (server, credential) = Auth.parsePairingURL(text.contains("://") ? text : "https://\(text)") else { return }
      (host, code) = (server.httpBase.absoluteString, credential)
    }
  }

  private var ssh: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      field("SSH host or alias") {
        WebInput("Search hosts or type devbox", text: $sshHost) {
          if !knownHosts.isEmpty {
            WebMenu(align: .end) {
              let typed = sshHost.trimmingCharacters(in: .whitespaces)
              let found = knownHosts.filter { typed.isEmpty || $0.localizedStandardContains(typed) }
              for alias in found.isEmpty ? knownHosts : found { WebMenuItem(alias) { sshHost = alias } }
            } label: {
              Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground)
            }
            .buttonStyle(.webBare).accessibilityLabel("Known hosts")
          }
        }
      }
      HStack(spacing: Zoom.px(12)) {
        field("Username") { WebInput("root", text: $username) }
        field("Port") { WebInput("22", text: $port) }.frame(width: Zoom.px(112))
        // With a server connected, the host runs its release.
        if defaultVersion.isEmpty { field("T3 version") { WebInput("0.0.0", text: $version) }.frame(width: Zoom.px(112)) }
      }
      if let error { WebCallout(nil, description: error, variant: .error) }
      submit
    }
    .onSubmit(add)
  }

  private var submit: some View {
    WebButton(adding ? "Adding…" : "Add environment", icon: .plus, variant: .outline, fill: true, action: add)
  }

  private func field(_ label: String, @ViewBuilder _ input: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      Text(label).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).accessibilityHidden(true)
      input().accessibilityLabel(label)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func choose(_ ssh: Bool) {
    if ssh != overSSH { error = nil }
    overSSH = ssh
  }

  private func add() {
    guard !adding else { return }
    error = nil
    attempt = Task {
      adding = true
      defer { adding = false }
      if overSSH { await addSSH() } else { await addRemote() }
    }
  }

  private func addRemote() async {
    let host = host.trimmingCharacters(in: .whitespaces)
    let code = code.trimmingCharacters(in: .whitespaces)
    if host.isEmpty { return failed("Enter a backend host.") }
    if code.isEmpty { return failed("Enter a pairing code.") }
    var link = URLComponents(string: host.contains("://") ? host : "https://\(host)")
    if let scheme = link?.scheme, scheme.hasPrefix("ws") { link?.scheme = scheme == "ws" ? "http" : "https" }
    link?.path = "/pair"
    link?.queryItems = nil
    var token = URLComponents()
    token.queryItems = [URLQueryItem(name: "token", value: code)]
    link?.percentEncodedFragment = token.percentEncodedQuery
    guard let link = link?.string else { return failed("Backend URL is invalid.") }
    await state.pair(link)
    if let message = state.pairingError { return failed(message) }
    dismiss()
    WebToasts.show(.success, "Backend added", description: "The environment is saved and will reconnect on app startup.")
  }

  private func failed(_ message: String) {
    error = message
    WebToasts.show(.error, "Could not add backend", description: message, stacked: true)
  }

  private func addSSH() async {
    let alias = sshHost.trimmingCharacters(in: .whitespaces)
    guard !alias.isEmpty else { return error = "SSH host or alias is required." }
    let typed = version.trimmingCharacters(in: .whitespaces)
    let release = typed.isEmpty ? defaultVersion : typed
    guard !release.isEmpty else { return error = "Enter the T3 version to run on the host." }
    do {
      let link = try await SshEnvironments.shared.connect(
        alias: alias, username: username.isEmpty ? nil : username, port: Int(port.trimmingCharacters(in: .whitespaces)), version: release)
      guard !Task.isCancelled else { return }
      await state.pair(link)
      if let message = state.pairingError { return error = message }
      dismiss()
      WebToasts.show(.success, "Environment connected", description: "\(alias) is ready over an SSH-managed tunnel.")
    } catch {
      self.error = "\(error)"
    }
  }
}

private struct ModeCard: View {
  let title: String
  let description: String
  let icon: Lucide
  let isOn: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        Icon(icon, size: 16).foregroundStyle(isOn ? Theme.primary : hovered ? Theme.foreground : Theme.mutedForeground)
          .frame(width: Zoom.px(32), height: Zoom.px(32))
          .background(isOn ? Theme.primary.opacity(0.1) : Theme.background, in: rounded(Theme.Radius.md))
          .outline(isOn ? Theme.primary.opacity(0.3) : Theme.border.opacity(0.7), radius: Theme.Radius.md)
          .padding(.top, Zoom.px(2))
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Text(description).textStyle(.xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground)
            .multilineTextAlignment(.leading)
        }
        Spacer(minLength: 0)
      }
      .padding(Zoom.px(16)).padding(Theme.borderWidth)
      .frame(maxWidth: .infinity, minHeight: Zoom.px(96), maxHeight: .infinity, alignment: .topLeading)
      .background(isOn ? Theme.primary.opacity(0.05) : hovered ? Theme.muted.opacity(0.4) : .clear, in: rounded(Theme.Radius.lg))
      .outline(isOn ? Theme.primary.opacity(0.5) : Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovered = $0 }
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

/// SshPasswordPromptDialog.tsx.
struct SshPasswordPrompt: View {
  let target: String
  let retrying: Bool
  let answer: (String?) -> Void
  @State private var password = ""

  /// Asks over the window in use; nil when cancelled.
  @MainActor static func ask(_ target: String, retrying: Bool) async -> String? {
    guard let window = WebOverlay.front else { return nil }
    var overlay: WebOverlay?
    let secret = await withCheckedContinuation { (waiting: CheckedContinuation<String?, Never>) in
      var waiting: CheckedContinuation<String?, Never>? = waiting
      let answer = { (value: String?) in
        waiting?.resume(returning: value)
        waiting = nil
      }
      let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      overlay = WebOverlay(
        role: .dialog, width: 448, in: window,
        content: AnyView(SshPasswordPrompt(target: target, retrying: retrying, answer: answer).environment(\.colorScheme, dark ? .dark : .light))
      ) { answer(nil) }
      if overlay == nil { answer(nil) }
    }
    overlay?.close()
    return secret
  }

  var body: some View {
    WebDialog(
      "SSH verification required",
      description:
        "Enter the password or verification code required by \(target). T3 Code passes your response to the local SSH process and keeps it in memory to reuse for this host. T3 Code does not write it to disk.",
      showsClose: false
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        WebInput(text: $password, secure: true).webAutoFocus().accessibilityLabel("Password or verification code")
          .onSubmit { answer(password) }
        if retrying {
          Text("That password did not work. Try again.").textStyle(.sm).foregroundStyle(Theme.destructive)
        } else {
          Text("SSH keys may replace a password, but your server can still require a verification code.")
            .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
      }
    } footer: {
      WebDialogClose()
      WebDialogAction("Continue") { answer(password) }
    }
  }
}
