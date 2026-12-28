import SwiftUI
import T3Core

/// The program a provider runs, shown only while it is missing, on its way,
/// outdated or broken (ProviderSetupSection.tsx `ProviderInstallationRow`,
/// providerInstall.ts `providerRuntimeState`).
struct ProviderInstallSection: View {
  let model: AppModel
  let instanceId: String
  let provider: JSON
  let enabled: Bool
  /// The instance names its own program, which T3 Code leaves alone.
  let customBinary: Bool
  @State private var feed = ProviderSetupFeed()
  @State private var runner = SetupRunner()
  @State private var confirmingRemoval = false

  private var name: String { ProviderDriver.label(provider["driver"]?.string ?? "") ?? "the provider" }
  private var install: JSON? { feed.install }
  private var phase: String? { install?["phase"]?.string }
  private var active: Bool { ["downloading", "extracting", "verifying"].contains(phase ?? "") }
  private var version: String? { install?["version"]?.string }
  private var installedVersion: String? { install?["installedVersion"]?.string }
  private var installed: Bool { provider["installed"]?.bool == true || (!customBinary && installedVersion != nil) }
  private var checking: Bool { !installed && ProviderStatus.checkPending(provider) }
  private var isUpdate: Bool { installedVersion != nil && version != nil && version != installedVersion }

  private var status: String {
    let megabytes = { (bytes: Double?) in String(format: "%.1f", (bytes ?? 0) / 1_000_000) }
    switch phase {
    case "downloading":
      let total = install?["totalBytes"]?.number.map { " of \(megabytes($0)) MB" } ?? ""
      return "Downloading \(megabytes(install?["downloadedBytes"]?.number)) MB\(total)."
    case "extracting": return "Extracting \(name)."
    case "verifying": return "Checking \(name)."
    default: break
    }
    if install == nil || checking { return "Checking \(name)." }
    if installed { return isUpdate ? "Update available" : "Installed." }
    if customBinary {
      return enabled ? "The configured \(name) binary is unavailable." : "The configured \(name) binary has not been checked."
    }
    if let total = install?["totalBytes"]?.number, total > 0 { return "\(Int((total / 1_000_000).rounded(.up))) MB download." }
    return "Not installed."
  }

  /// What the button does; nil when there is nothing to install.
  private var offer: String? {
    let driver = provider["driver"]?.string
    let canReplace = installedVersion != nil && driver != "claudeAgent" && driver != "codex"
    guard install != nil, enabled || installed, !active, !checking, provider["setup"]?["canInstall"]?.bool == true, !customBinary,
      driver == "antigravity" || !installed || canReplace
    else { return nil }
    if installedVersion != nil {
      // The version advisory already offers this update.
      return isUpdate ? (ProviderStatus.updateCandidate(provider) ? nil : "Update \(name)") : "Reinstall \(name)"
    }
    if phase == "failed" || phase == "cancelled" { return "Retry installation" }
    return installed ? "Install managed runtime" : "Install \(name)"
  }

  private var vendorNote: String? {
    let vendors = ["antigravity": "Google", "claudeAgent": "Anthropic", "codex": "OpenAI"]
    guard let vendor = vendors[provider["driver"]?.string ?? ""], provider["installed"]?.bool != true, provider["runtimePaths"] == nil,
      install?["canRemove"]?.bool != true
    else { return nil }
    return "Runs \(vendor)'s installer, which may also change your shell profile."
  }

  private var note: String? {
    if active || !enabled || installed { return nil }
    if customBinary { return "Check the command below." }
    if provider["setup"]?["canInstall"]?.bool != true { return "T3 Code can't install it here. Install it yourself or set its command below." }
    return offer == nil ? nil : vendorNote
  }

  var body: some View {
    let canRemove = install?["canRemove"]?.bool == true && !active
    let problem = runner.error ?? (feed.installFailed ? "Could not read the installation. Reconnect and try again." : nil)
      ?? (phase == "failed" ? install?["message"]?.string : nil)
    Group {
      // Settled and working: nothing to say beyond what can be undone.
      if active || problem != nil || offer != nil || canRemove || (!installed && enabled && !checking) {
        SettingsRow("Installation", description: status, status: {
          if let percent { ProgressView(value: percent).frame(maxWidth: 320).controlSize(.small) }
          if let note { Text(note).fixedSize(horizontal: false, vertical: true) }
          if let problem { Text(problem).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
        }) {
          if active, let operation = install?["operationId"]?.string {
            Button("Cancel") {
              run { try await model.setupCall("provider.install.cancel", ProviderSetupPayload.installCancel(instanceId: instanceId, operationId: operation)) }
            }
            .buttonStyle(.borderless)
            .disabled(runner.pending)
          }
          if let offer {
            Button(offer) { run { try await model.setupCall("provider.install.start", ProviderSetupPayload.instance(instanceId)) } }
              .disabled(runner.pending || feed.installFailed)
          }
          if canRemove {
            Button("Remove downloaded runtime") { confirmingRemoval = true }.buttonStyle(.borderless).disabled(runner.pending)
          }
        }
      }
    }
    .task(id: instanceId) { await feed.followInstall(model, instanceId: instanceId) }
    .alert("Remove the downloaded \(name) runtime from \(model.label)?", isPresented: $confirmingRemoval) {
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) {
        run { try await model.setupCall("provider.install.remove", ProviderSetupPayload.instance(instanceId)) }
      }
    } message: {
      Text("Sign-in and thread history are kept.")
    }
  }

  private var percent: Double? {
    guard phase == "downloading", let total = install?["totalBytes"]?.number, total > 0 else { return nil }
    return min(1, (install?["downloadedBytes"]?.number ?? 0) / total)
  }

  private func run(_ work: @escaping () async throws -> JSON) {
    Task { await runner.run("Provider setup failed. Try again.") { _ = try await work() } }
  }
}

/// The key used in place of signing in (ProviderEnvironmentSection.tsx
/// `ProviderSignInKeyRow`): an environment variable with a row of its own.
struct ProviderSignInKeyRow: View {
  let model: AppModel
  let key: ProviderDefinition.SignInKey
  let environment: [JSON]
  let onChange: ([JSON]) async -> Void
  let onClose: () -> Void

  var body: some View {
    let variable = environment.first { $0["name"]?.string == key.name }
    SettingsRow(key.label, description: key.description, stacked: true) {
      SecretSourceField(
        model: model, title: key.label, placeholder: key.placeholder, configured: variable != nil && variable?["secret"] == nil,
        secret: variable?["secret"], clearable: variable != nil,
        commit: { value in
          let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
          let next = trimmed.isEmpty ? nil : ProviderEnvironment.variable(key.name, value: trimmed, sensitive: true)
          await onChange(ProviderEnvironment.setting(environment, key.name, to: next))
          if next == nil { onClose() }
        },
        commitSecret: { secret in
          await onChange(ProviderEnvironment.setting(environment, key.name, to: ProviderEnvironment.variable(key.name, secret: secret)))
        })
      if variable == nil { Button("Cancel", action: onClose).buttonStyle(.borderless) }
    }
  }
}
