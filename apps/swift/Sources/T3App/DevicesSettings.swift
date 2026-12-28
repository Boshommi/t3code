import SwiftUI
import T3Core

/// Settings → Devices (`DeviceIntegrationSettings`).
struct DevicesSettingsView: View {
  let scope: SettingsScope
  /// Each environment's `DeviceServiceState`, by `AppModel.key`.
  @State private var states: [String: JSON] = [:]

  var body: some View {
    let models = scope.models
    let state = states[scope.model.key]
    SettingsSection("Devices") {
      DeviceSwitchRow(scope: scope, state: state, agent: false)
      DeviceSwitchRow(scope: scope, state: state, agent: true)
      if let state { DeviceLocalStatus(model: scope.model, state: state) }
    }
    .task(id: models.map { "\($0.key) \($0.phase == .live)" }) {
      states = states.filter { key, _ in models.contains { $0.key == key } }
      await withTaskGroup { group in for model in models { group.addTask { await watch(model) } } }
    }
    DeviceSourcesSection(scope: scope, states: states)
  }

  private func watch(_ model: AppModel) async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await values in connection.stream("subscribeDeviceState", payload: [:]) { if let last = values.last { states[model.key] = last } }
    } catch {
      // Without the right to read them, the page stays in its unloaded state, as the web's does.
    }
  }
}

/// "Use devices" and "Agents can use devices".
private struct DeviceSwitchRow: View {
  let scope: SettingsScope
  let state: JSON?
  let agent: Bool
  @State private var pending = false

  private var key: String { agent ? "enableAgentDeviceAccess" : "enableDeviceSupport" }

  var body: some View {
    let busy = state.map { DeviceSources.readiness($0).busy } ?? false
    let enabled = scope.models.contains { $0.serverSettings["enableDeviceSupport"]?.bool == true }
    let project = scope.project != nil
    let blocked = pending || (agent ? scope.models.isEmpty || !project && (state == nil || !enabled || busy) : state == nil || busy)
    SettingsRow(agent ? "Agents can use devices" : "Use devices") {
      HStack(spacing: 0) {
        Text(
          agent ? "New agent sessions can open and drive these devices. agent-device: " : "Open simulators and emulators in the Device panel. Hub: ")
        DeviceToolVersion(model: scope.model, state: state, agent: agent, busy: busy)
      }
      .textStyle(.xs.leading(18)).padding(.top, -Zoom.px(2))
    } control: {
      if pending {
        HStack(spacing: Zoom.px(8)) {
          WebSpinner(size: 12)
          let status = state?["hostStatus"]?.string
          Text(status == "installing" ? "Installing…" : status == "starting" ? "Starting…" : "Updating…").textStyle(.xs)
        }
        .foregroundStyle(Theme.mutedForeground)
      }
      WebSwitch(isOn: isOn, label: agent ? "Agent device access" : "Device hub", mixed: scope.isMixed(key)).disabled(blocked)
    }
    .setting(key)
  }

  private var isOn: Binding<Bool> {
    let value = scope.toggle(key)
    return Binding(get: { value.wrappedValue }) { on in
      if agent, scope.project != nil { return value.wrappedValue = on }
      Task { await configure(agent ? DeviceSources.configure(agentAccess: on) : DeviceSources.configure(enabled: on, agentAccess: on ? nil : false)) }
    }
  }

  private func configure(_ payload: JSON) async {
    pending = true
    var failed: [String] = []
    await withTaskGroup(of: String?.self) { group in
      for model in scope.models {
        group.addTask {
          do {
            _ = try await model.setupCall("device.configure", payload)
            return nil
          } catch { return await scope.state.label(model) }
        }
      }
      for await label in group { if let label { failed.append(label) } }
    }
    pending = false
    if !failed.isEmpty {
      WebToasts.show(
        .error, "Device settings not saved on all environments", description: "Could not update \(failed.sorted().joined(separator: ", ")).")
    }
  }
}

/// DeviceToolVersions.tsx: the version in use, with its details and updates behind it.
private struct DeviceToolVersion: View {
  let model: AppModel
  let state: JSON?
  let agent: Bool
  let busy: Bool
  @State private var open = false
  @State private var running: Action?
  @State private var failure: String?

  private enum Action { case update, check }

  var body: some View {
    let tool = state.map(DeviceSources.hosts)?.first { $0.hostKind == "local" }?["tools"]?[agent ? "agent" : "hub"]
    let installed = (tool?["installedVersions"]?.array ?? []).compactMap(\.string)
    let required = tool?["requiredVersion"]?.string ?? ""
    let version = tool?["runningVersion"]?.string
      ?? (installed.contains(required) ? required : installed.max { $0.compare($1, options: .numeric) == .orderedAscending })
    let name = agent ? "Agent device" : "Device hub"
    Button { open.toggle() } label: {
      Text(version.map { "v\($0)" } ?? (tool == nil ? "Version unknown" : "Not installed")).textStyle(.xs.leading(18), .medium)
    }
    .buttonStyle(.webInline(.muted))
    .accessibilityLabel("\(name): \(version.map { "version \($0)" } ?? (tool == nil ? "version unknown" : "not installed")). Show details")
    .webPopover(isPresented: $open, align: .end, width: 320) {
      VStack(alignment: .leading, spacing: 0) {
        WebPopoverTitle(name)
        if let tool {
          Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Zoom.px(24), verticalSpacing: Zoom.px(4)) {
            line("Running", tool["runningVersion"]?.string ?? "Not running")
            line("Required", required)
            line("Installed", installed.isEmpty ? "None" : installed.joined(separator: ", "))
          }
          .padding(.top, Zoom.px(16))
        } else {
          Text("Versions have not been checked.").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(12))
        }
        WebSeparator(color: Theme.border.opacity(0.5)).padding(.top, Zoom.px(16))
        Text("Tools update automatically on this host when needed.").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(12))
        actions(outdated: tool != nil && !installed.contains(required)).padding(.top, Zoom.px(12))
      }
    }
  }

  private func line(_ title: String, _ value: String) -> some View {
    GridRow {
      Text(title).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      Text(value).textStyle(.xs, mono: true).multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  private func actions(outdated: Bool) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        if state?["supportsToolUpdate"]?.bool == true, outdated {
          WebButton(running == .update ? "Updating…" : "Update", size: .sm) { run(.update) }.disabled(running != nil || busy)
        }
        if state?["supportsToolInspection"]?.bool == true {
          WebButton(running == .check ? "Checking…" : "Check versions", variant: .outline, size: .sm) { run(.check) }.disabled(running != nil || busy)
        }
      }
      FieldProblem(failure)
    }
  }

  private func run(_ action: Action) {
    (running, failure) = (action, nil)
    Task {
      do {
        _ = try await model.setupCall("device.list", action == .check ? DeviceSources.list(inspect: true) : DeviceSources.list(update: agent ? "agent" : "hub"))
      } catch {
        if action == .update { failure = setupErrorMessage(error, fallback: "Could not update the tool.") }
      }
      running = nil
    }
  }
}

/// `DeviceHostUpdates` for the environment's own machine.
private struct DeviceLocalStatus: View {
  let model: AppModel
  let state: JSON
  @State private var retrying = false

  var body: some View {
    let host = DeviceSources.hosts(state).first { $0.hostKind == "local" }
    let status = host.flatMap { state["hostStatuses"]?[$0.hostId] }
    let phase = status?["status"]?.string ?? ""
    if let host, state["hostStatus"]?.string != "disabled", ["installing", "starting", "failed"].contains(phase) {
      let failed = phase == "failed"
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: 0) {
          Text(host["label"]?.string ?? "This machine").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
          Text(
            status?["detail"]?.string
              ?? (failed ? "Device support could not start." : phase == "installing" ? "Installing device tools…" : "Starting device tools…"))
          if failed {
            Text("Check the host connection and network access, then retry. Your device settings are saved.").padding(.top, Zoom.px(4))
          }
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
        if failed, state["supportsHostRetry"]?.bool == true {
          WebButton(retrying ? "Retrying…" : "Retry", variant: .outline, size: .compact) {
            retrying = true
            Task {
              await model.settingsCall(
                "device.list", DeviceSources.list(retry: host.hostId), failure: "Could not start device support", fallback: "Try again.")
              retrying = false
            }
          }
          .disabled(retrying)
        }
      }
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
      .overlay { rounded(Theme.Radius.md).strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth) }
    }
  }
}
