import SwiftUI
import T3Core

/// The program an instance runs and what T3 Code can do about it (providerInstall.ts `providerRuntimeState`,
/// ProviderSetupSection.tsx `useProviderRuntime`).
struct ProviderRuntime {
  let row: ProviderInstanceRow
  let install: JSON?
  var name: String { ProviderDriver.label(row.driver) ?? row.driver }

  private var provider: JSON { row.live ?? .null }
  private var phase: String? { install?["phase"]?.string }
  private var installedVersion: String? { install?["installedVersion"]?.string }
  private var isUpdate: Bool {
    guard let installedVersion, let version = install?["version"]?.string else { return false }
    return version != installedVersion
  }
  /// The instance names its own program, which T3 Code leaves alone. Only Antigravity's section says so.
  var customBinary: Bool { row.driver == "antigravity" && row.config("binaryPath") != nil }
  var installed: Bool { provider["installed"]?.bool == true || (!customBinary && installedVersion != nil) }
  var active: Bool { ["downloading", "extracting", "verifying"].contains(phase ?? "") }
  var failed: Bool { phase == "failed" }
  var checking: Bool { !installed && ProviderStatus.checkPending(provider) }
  var canRemove: Bool { install?["canRemove"]?.bool == true && !active }
  var message: String? { active ? nil : install?["message"]?.string }

  var status: String {
    if let progress = Self.progress(install, name) { return progress }
    if install == nil || checking { return "Checking \(name)." }
    if installed { return isUpdate ? "Update available" : "Installed." }
    if customBinary {
      return row.enabled ? "The configured \(name) binary is unavailable." : "The configured \(name) binary has not been checked."
    }
    if let total = install?["totalBytes"]?.number, total > 0 { return "\(Int((total / 1_000_000).rounded(.up))) MB download." }
    return "Not installed."
  }

  static func progress(_ install: JSON?, _ name: String) -> String? {
    let megabytes = { (bytes: Double?) in String(format: "%.1f", (bytes ?? 0) / 1_000_000) }
    switch install?["phase"]?.string {
    case "downloading":
      let total = install?["totalBytes"]?.number.map { " of \(megabytes($0)) MB" } ?? ""
      return "Downloading \(megabytes(install?["downloadedBytes"]?.number)) MB\(total)."
    case "extracting": return "Extracting \(name)."
    case "verifying": return "Checking \(name)."
    default: return nil
    }
  }

  static func percent(_ install: JSON?) -> Double? {
    guard install?["phase"]?.string == "downloading", let total = install?["totalBytes"]?.number, total > 0 else { return nil }
    return min(1, (install?["downloadedBytes"]?.number ?? 0) / total)
  }

  /// What a press installs; nil when there is nothing to install.
  var offer: String? {
    let canReplace = installedVersion != nil && row.driver != "claudeAgent" && row.driver != "codex"
    guard install != nil, row.enabled || installed, !active, !checking, provider["setup"]?["canInstall"]?.bool == true, !customBinary,
      row.driver == "antigravity" || !installed || canReplace
    else { return nil }
    if installedVersion != nil {
      // The page's header already offers an update it can run.
      if isUpdate { return ProviderStatus.version(row.live, enabled: row.enabled, dispatching: false).run == nil ? "Update \(name)" : nil }
      return "Reinstall \(name)"
    }
    if phase == "failed" || phase == "cancelled" { return "Retry installation" }
    return installed ? "Install managed runtime" : "Install \(name)"
  }

  /// Replacing a program that works is no next step, so it waits in the provider's menu.
  var offerIsOptional: Bool { offer != nil && installed && !isUpdate && !failed }

  var note: String? {
    if active || !row.enabled || installed { return nil }
    if customBinary { return "Check the command below." }
    if provider["setup"]?["canInstall"]?.bool != true { return "T3 Code can't install it here. Install it yourself or set its command below." }
    let vendors = ["antigravity": "Google", "claudeAgent": "Anthropic", "codex": "OpenAI"]
    guard offer != nil, let vendor = vendors[row.driver], provider["runtimePaths"] == nil, !canRemove else { return nil }
    return "Runs \(vendor)'s installer, which may also change your shell profile."
  }
}

/// `ProviderInstallationRow`: shown only while the program is missing, on its way, outdated or broken.
struct ProviderInstallSection: View {
  let model: AppModel
  let row: ProviderInstanceRow
  let feed: ProviderSetupFeed
  @State private var runner = SetupRunner()

  var body: some View {
    let runtime = ProviderRuntime(row: row, install: feed.install)
    let offer = runtime.offerIsOptional ? nil : runtime.offer
    let problem = runner.error ?? (feed.installFailed ? "Could not read the installation. Reconnect and try again." : nil)
      ?? (runtime.failed ? runtime.message : nil)
    let checkPending = row.live.map(ProviderStatus.checkPending) ?? false
    if !(runtime.installed || !row.enabled || checkPending) || runtime.active || offer != nil || problem != nil {
      SettingsRow("Installation", status: {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          SignInStatus(runtime.status, busy: runtime.active)
          if let percent = ProviderRuntime.percent(feed.install) { DownloadProgress(label: "\(runtime.name) download", fraction: percent) }
          if let note = runtime.note { Text(note) }
          if !runtime.failed, let message = runtime.message, message != runtime.status, message != runtime.note { Text(message) }
          if let problem { Text(problem).foregroundStyle(Theme.destructive) }
        }
        .fixedSize(horizontal: false, vertical: true)
      }) {
        if feed.installFailed {
          WebButton("Retry", variant: .outline, size: .sm) { feed.retry() }
        } else if runtime.active, let operation = feed.install?["operationId"]?.string {
          WebButton("Cancel", variant: .ghost, size: .sm, loading: runner.action == "cancel") {
            run("cancel") { try await model.setupCall("provider.install.cancel", ProviderSetupPayload.installCancel(instanceId: row.id, operationId: operation)) }
          }
          .accessibilityLabel("Cancel installation").disabled(runner.pending)
        } else if let offer {
          WebButton(offer, variant: runtime.installed ? .outline : .default, size: .sm, loading: runner.action == "install") {
            run("install") { try await model.setupCall("provider.install.start", ProviderSetupPayload.instance(row.id)) }
          }
          .disabled(runner.pending || feed.signingIn)
        }
      }
    }
  }

  private func run(_ action: String, _ work: @escaping () async throws -> JSON) {
    Task { await runner.run("Provider setup failed. Try again.", action: action) { _ = try await work() } }
  }
}

/// What a sign-in or download is doing, with a spinner while it waits.
struct SignInStatus: View {
  let text: String
  let busy: Bool

  init(_ text: String, busy: Bool) { (self.text, self.busy) = (text, busy) }

  var body: some View {
    HStack(alignment: .top, spacing: Zoom.px(6)) {
      if busy { WebSpinner(size: 12).padding(.top, Zoom.px(3)) }
      Text(text).textStyle(.xs.leading(18)).monospacedDigit()
    }
  }
}

struct DownloadProgress: View {
  let label: String
  let fraction: Double

  var body: some View {
    Capsule().fill(Theme.muted)
      .overlay(alignment: .leading) {
        GeometryReader { Capsule().fill(Theme.primary).frame(width: $0.size.width * fraction) }
      }
      .frame(maxWidth: Zoom.px(320)).frame(height: Zoom.px(4))
      .accessibilityLabel(label).accessibilityValue("\(Int(fraction * 100))%")
  }
}
