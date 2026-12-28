import SwiftUI
import T3Core

/// What one environment is and what it lets others do: the section of Sharing & access named after it.
struct EnvironmentAccessSection: View {
  let state: AppState
  let model: AppModel
  let access: AccessModel
  @State private var renaming = false

  private var canWrite: Bool { SessionAccess.shared.allows("access:write", on: model) }

  var body: some View {
    SettingsSection(state.label(model)) {
      WebMenu(align: .end) {
        EnvironmentMenuItems.pin(model)
        EnvironmentMenuItems.icon(model)
        WebMenuItem("Rename…", icon: .pencil) { renaming = true }
      } label: {
        WebButtonLabel(icon: .ellipsis, variant: .ghostMuted, size: .iconXs)
      }
      .buttonStyle(.web(.ghostMuted, size: .iconXs))
      .accessibilityLabel("More actions for this machine")
    } content: {
      if let policy = model.config["managedPolicy"], !policy.isNull { ManagedByOrganization(policy: policy) }
      if model.serverIsLocal {
        SettingsRow(
          "Version", description: [model.config["environment"]?["serverVersion"]?.string, model.server.httpBase.absoluteString].compactMap { $0 }.joined(separator: " · "))
        if state.localBackend.runs(model) {
          NetworkAccessRow(backend: state.localBackend, model: model)
          TailscaleRow(backend: state.localBackend, model: model)
        } else {
          fixedNetwork
        }
      }
      ConnectRows(model: model, access: access)
      if model.serverIsLocal, let row = mcpURL { row }
      if model.capabilities["previewTunnelSetting"]?.bool == true {
        SettingsRow(
          "Preview tunnel",
          description:
            "Lets other devices open this machine's local servers: browser tabs loaded on the device, Open on this device, and port forwarding. Off: browser tabs stream from this machine."
        ) {
          WebSwitch(isOn: saved("enablePreviewTunnel", model.allowsPreviewTunnel), label: "Allow the preview tunnel")
            .disabled(!canWrite).settingsLock(model.previewTunnelDenial)
        }
      }
      PermissionsDisclosure(model: model)
    }
    .titleIcon(MachineIcon(kind: model.machineKind, size: 16).foregroundStyle(Theme.foreground))
    .webDialog(isPresented: $renaming, width: 448) { RenameEnvironmentDialog(model: model) }
    .task(id: "\(model.phase == .live) \(SessionAccess.shared.holds("relay:read", on: model))") { await access.loadConnect(model) }
  }

  private func saved(_ key: String, _ value: Bool) -> Binding<Bool> {
    Binding(get: { value }, set: { on in Task { await model.saveSettings(SettingsPatch.set(key, .bool(on)), failure: "The settings could not be saved.") } })
  }

  /// `renderDisabledNetworkAccessRow`: a server this app did not start.
  private var fixedNetwork: some View {
    let policy = model.config["auth"]?["policy"]?.string
    let description = switch policy {
    case "remote-reachable": "Remote access is already configured. Change network exposure where the server starts."
    case "loopback-browser": "Only this machine can connect. Restart with a non-loopback host for remote pairing."
    default: "Network exposure information is unavailable."
    }
    return SettingsRow("Network access", description: description) {
      if policy == "remote-reachable" || policy == "loopback-browser" {
        WebSwitch(isOn: .constant(policy == "remote-reachable"), label: "Enable network access")
          .settingsLock("Network exposure changes restart the backend and must be controlled where the server process is launched.")
      }
    }
  }

  /// `LocalEnvironmentMcpUrlRow`. Agents elsewhere need https, so a plain network address is not offered.
  private var mcpURL: SettingsRow<EmptyView, WebButton>? {
    let tunnel = access.tunnelActive(model) ? access.connect[model.key]?["tunnelHostname"]?.string.flatMap { URL(string: "https://\($0)") } : nil
    let base = tunnel ?? model.server.httpBase
    let url = base.appending(path: "mcp").absoluteString
    let loopback = PairingShare.isLoopback(base.host() ?? "")
    guard loopback || base.scheme == "https" else { return nil }
    let reach = tunnel == nil ? nil : access.connect[model.key]?["reachability"]?["status"]?.string
    let hosted = "Give this URL to a hosted agent, such as ChatGPT:"
    let lead = switch reach {
    case "reachable": "Tunnel connected. \(hosted)"
    case "unreachable": "T3 Connect is unreachable right now, so a hosted agent can use this URL after the tunnel recovers:"
    default:
      tunnel != nil
        ? hosted : loopback ? "Give this URL to an agent running on this machine:" : "Give this URL to an agent that can reach this environment:"
    }
    return SettingsRow("MCP URL", description: "\(lead) \(url)") {
      WebButton("Copy", variant: .outline, size: .sm) {
        EnvironmentMenuItems.copyMcpUrl(url)
      }
    }
  }
}

private struct ManagedByOrganization: View {
  let policy: JSON

  var body: some View {
    HStack(alignment: .top, spacing: Zoom.px(8)) {
      Icon(Lucide("building"), size: 14).padding(.top, Zoom.px(2))
      let text = Text("This environment is managed by \(policy["organization"]?.string ?? "your organization").")
      if let url = policy["supportUrl"]?.string { text.link("Get help", url) } else { text }
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
  }
}

// MARK: - The server this app runs

extension LocalBackend {
  func runs(_ model: AppModel) -> Bool { phase != .off && server?.httpBase.absoluteString == model.key }
}

private struct NetworkAccessRow: View {
  let backend: LocalBackend
  let model: AppModel
  @State private var pending: Bool?

  var body: some View {
    let on = backend.exposure.host != "127.0.0.1"
    let address = (model.config["directEndpoints"]?.array ?? []).first { $0["kind"]?.string == "lan" }?["httpBaseUrl"]?.string
    let ready = backend.phase == .ready
    SettingsRow(
      "Network access",
      description: !ready
        ? "Loading…"
        : on
          ? address.map { "Reachable at \($0)" } ?? "Exposed on all interfaces."
          : "Only this machine can connect, plus your own devices when T3 Connect is on."
    ) {
      WebSwitch(isOn: Binding(get: { on }, set: { pending = $0 }), label: "Enable network access").disabled(!ready)
    }
    .webAlert(
      pending == true ? "Enable network access?" : "Disable network access?", isPresented: $pending.present(),
      message: pending == true
        ? "Let your other devices connect to T3 Code over the network. Pair devices to give them access. T3 Code will restart."
        : "Devices connected over your local network will disconnect. Existing tunnels, such as T3 Connect or Tailscale HTTPS, keep working. T3 Code will restart."
    ) {
      WebDialogAction(pending == true ? "Restart and enable" : "Restart and disable") {
        guard let next = pending else { return }
        pending = nil
        backend.apply(["serverExposureMode": next ? "network-accessible" : "local-only"], failure: "Could not update network access")
      }
    }
  }
}

private struct TailscaleRow: View {
  let backend: LocalBackend
  let model: AppModel
  @State private var enabling = false
  @State private var disabling = false

  var body: some View {
    let on = backend.exposure.tailscale
    let url = (model.config["directEndpoints"]?.array ?? [])
      .first { $0["kind"]?.string == "tailnet" && $0["httpBaseUrl"]?.string?.hasPrefix("https:") == true }?["httpBaseUrl"]?.string
    SettingsRow(
      "Tailscale HTTPS", description: on ? url ?? "Not connected" : "Use Tailscale Serve to expose this backend through a MagicDNS HTTPS URL."
    ) {
      WebSwitch(isOn: Binding(get: { on }, set: { if $0 { enabling = true } else { disabling = true } }), label: "Enable Tailscale HTTPS")
        .disabled(backend.phase != .ready)
    }
    .webDialog(isPresented: $enabling, width: 448) { TailscaleDialog(backend: backend, url: url) }
    .webAlert("Disable Tailscale HTTPS?", isPresented: $disabling, message: "T3 Code will restart the local backend without Tailscale Serve.") {
      WebDialogAction("Restart and disable", variant: .destructive) {
        disabling = false
        backend.apply(["tailscaleServeEnabled": false], failure: "Could not disable Tailscale HTTPS")
      }
    }
  }
}

private struct TailscaleDialog: View {
  let backend: LocalBackend
  let url: String?
  @State private var port = ""
  @Environment(\.webDismiss) private var dismiss

  private var valid: Int? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1...65_535).contains($0) ? $0 : nil } }

  var body: some View {
    WebDialog(
      "Set up Tailscale HTTPS?",
      description: "T3 Code will restart the local backend with Tailscale Serve enabled and ask Tailscale to proxy HTTPS traffic to this backend."
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        Text("HTTPS port").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        WebInput(text: $port, invalid: valid == nil).accessibilityLabel("HTTPS port")
        FieldProblem(valid == nil ? "Enter a port from 1 to 65535." : nil)
      }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("HTTPS endpoint").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
        Text(url ?? "Pending MagicDNS endpoint").textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1).webTooltip(url, describes: false)
      }
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.muted.opacity(0.2), in: rounded(Theme.Radius.md))
      .overlay(rounded(Theme.Radius.md).strokeBorder(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth))
    } footer: {
      WebDialogClose()
      WebDialogAction("Enable") {
        guard let valid else { return }
        dismiss()
        backend.apply(["tailscaleServeEnabled": true, "tailscaleServePort": valid], failure: "Could not set up Tailscale HTTPS")
      }
      .disabled(valid == nil)
    }
    .onAppear { port = String(backend.exposure.tailscalePort) }
  }
}

// MARK: - T3 Connect (CloudLinkRow)

private struct ConnectRows: View {
  let model: AppModel
  let access: AccessModel
  @State private var saving = false

  var body: some View {
    let holds = SessionAccess.shared.holds("relay:read", on: model)
    if let state = access.connect[model.key], holds {
      let on = access.tunnelActive(model)
      let reach = state["reachability"]
      let status = reach?["status"]?.string
      SettingsRow("T3 Connect", description: description(on, revoked: state["linkRevoked"]?.bool == true, status)) {
        if on, status == "unreachable", let reach {
          ConnectProblem(reachability: reach)
        } else if on, status == "reachable" {
          let connections = reach?["readyConnections"]?.int.map { "\($0) connection\($0 == 1 ? "" : "s")" }
          Text(["Tunnel connected", connections, reach?["protocol"]?.string?.uppercased()].compactMap { $0 }.joined(separator: " · "))
        }
      } control: {}
      if on {
        if let hold = access.holdsWebhooks(model) {
          SettingsRow(
            "Hold webhooks while offline",
            description:
              "Keep webhook requests for up to 24 hours while this environment is offline, then deliver them. Off: T3 Connect only forwards requests and stores nothing."
          ) {
            WebSwitch(isOn: Binding(get: { hold }, set: setHold), label: "Hold webhooks while offline")
              .disabled(saving || !SessionAccess.shared.holds("relay:write", on: model)).settingsLock(model.connectDenial)
          }
        }
        if let approval = model.serverSettings["requireConnectDeviceApproval"]?.bool {
          SettingsRow(
            "Require approval for new devices",
            description: "Devices that sign in to your T3 Connect account wait until someone already connected here approves them."
          ) {
            WebSwitch(
              isOn: Binding(
                get: { approval },
                set: { on in
                  Task {
                    await model.saveSettings(
                      SettingsPatch.set("requireConnectDeviceApproval", .bool(on)), failure: "The settings could not be saved.")
                  }
                }), label: "Require approval for new devices"
            )
            .disabled(!SessionAccess.shared.allows("access:write", on: model))
            .settingsLock(model.connectDenial ?? model.managedReason("requireConnectDeviceApproval"))
          }
        }
      }
    } else if holds, let failure = access.connectFailures[model.key] {
      let checking = access.checkingConnect.contains(model.key)
      SettingsRow("Couldn't check T3 Connect") { Text(failure).foregroundStyle(Theme.destructive) } control: {
        WebButton(checking ? "Checking…" : "Try again", variant: .outline, size: .xs) { Task { await access.loadConnect(model) } }.disabled(checking)
      }
    } else if !holds, SessionAccess.shared.holds("relay:write", on: model) {
      SettingsRow("T3 Connect", description: "To edit these settings, pair this connection with both View relay and Manage relay permissions.")
    }
  }

  private func description(_ on: Bool, revoked: Bool, _ status: String?) -> String {
    if revoked { return "This environment was removed from T3 Connect. Run `t3 connect link` on the host to link it again." }
    if !on { return "Run `t3 connect link` on the host, then restart T3 Code there." }
    return switch status {
    case "reachable": "This environment is available to your other devices through T3 Connect."
    case "unreachable": "T3 Connect is on, but other devices cannot reach this environment."
    default: "T3 Connect is on. Reachability has not been checked yet."
    }
  }

  private func setHold(_ on: Bool) {
    saving = true
    Task {
      if let failure = await access.setHoldsWebhooks(on, model) {
        WebToasts.show(.error, "The settings could not be saved.", description: failure)
      } else {
        WebToasts.show(
          .success, on ? "Webhooks held while offline" : "Webhooks no longer held",
          description: on
            ? "T3 Connect keeps webhook requests for up to 24 hours while this environment is offline."
            : "Requests to an offline environment now fail. Anything already held is still delivered.")
      }
      saving = false
    }
  }
}

// MARK: - Permissions (SessionPermissions.tsx)

private struct PermissionsDisclosure: View {
  let model: AppModel
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { open.toggle() } label: {
        HStack(spacing: Zoom.px(8)) {
          Text("Permissions").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Icon(.chevronRight, size: 12).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(open ? 90 : 0))
          Spacer(minLength: 0)
        }
        .frame(minHeight: Zoom.px(44)).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).webPointer().accessibilityValue(open ? "Expanded" : "Collapsed")
      if open { SessionPermissions(model: model, note: "These permissions apply to this client’s current connection.") }
    }
    .padding(.horizontal, Zoom.px(16))
  }
}

struct SessionPermissions: View {
  let model: AppModel
  let note: String

  var body: some View {
    let granted = model.phase == .live ? SessionAccess.shared.granted(on: model) : nil
    if let granted {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        Text(note).foregroundStyle(Theme.mutedForeground)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(24)), count: 2), spacing: Zoom.px(8)) {
          ForEach(PairingScopes.options) { option in
            HStack(alignment: .top, spacing: Zoom.px(12)) {
              Text(option.title).foregroundStyle(Theme.foreground)
              Spacer(minLength: 0)
              Text(granted.contains(option.id) ? "Allowed" : "Not granted").foregroundStyle(Theme.mutedForeground).fixedSize()
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      .textStyle(.xs).padding(.vertical, Zoom.px(12))
    } else {
      Text(model.phase == .live ? "Checking permissions…" : "Connect to this environment to view this session’s permissions.")
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(12))
    }
  }
}

// MARK: - An environment's own menu

/// The environments pinned on this Mac.
@MainActor @Observable final class EnvironmentPins {
  static let shared = EnvironmentPins()
  private static let key = "environments.pinned"
  private(set) var pinned = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])

  func contains(_ model: AppModel) -> Bool { pinned.contains(model.key) }

  func toggle(_ model: AppModel) {
    pinned.formSymmetricDifference([model.key])
    UserDefaults.standard.set(pinned.sorted(), forKey: Self.key)
  }
}

@MainActor enum EnvironmentMenuItems {
  static func pin(_ model: AppModel) -> WebMenuItem {
    let pinned = EnvironmentPins.shared.contains(model)
    return WebMenuItem(pinned ? "Unpin" : "Pin", icon: pinned ? .pinOff : .pin) { EnvironmentPins.shared.toggle(model) }
  }

  private static let kinds = [
    ("server", "Server"), ("cloud", "Cloud VM"), ("linux", "Linux/WSL"), ("desktop", "Desktop"), ("laptop", "Laptop"), ("mac-mini", "Mini PC"),
    ("mac-studio", "Workstation"),
  ]

  static func copyMcpUrl(_ url: String) {
    copyToPasteboard(url)
    WebToasts.show(.success, "MCP URL copied", description: "Add it to an agent, e.g. claude mcp add --transport http t3 \(url)")
  }

  /// `EnvironmentIconMenu`
  static func icon(_ model: AppModel) -> WebMenuSub {
    let platform = model.config["environment"]?["platform"]?["machine"]?.string
    let detected = platform ?? "server"
    let current = model.serverSettings["environmentIcon"]?.string ?? model.config["environment"]?["machine"]?.string ?? detected
    let lock =
      model.phase != .live
      ? "Connect to this environment to change its icon."
      : SessionAccess.shared.allows("settings:write", on: model) ? nil : "Your session on this environment cannot change its settings."
    return WebMenuSub("Icon") {
      if let lock {
        WebMenuItem(lock, disabled: true) {}
        WebMenuDivider()
      }
      for (kind, title) in kinds {
        WebMenuItem(
          title, detail: kind == detected ? (platform == nil ? "default" : "detected") : nil, selected: kind == current, disabled: lock != nil
        ) {
          Task { await model.saveSettings(SettingsPatch.set("environmentIcon", kind == detected ? .null : .string(kind))) }
        }
        .image { MachineIcon(kind: kind, size: 14) }
      }
    }
    .image { MachineIcon(kind: current, size: 16) }
  }
}

/// Renames an environment on its server, so every device shows the new name.
struct RenameEnvironmentDialog: View {
  let model: AppModel
  /// Follows the live name until edited, so a rename from another device is not undone here.
  @State private var draft: String?
  @State private var saving = false
  @Environment(\.webDismiss) private var dismiss

  private var blocked: String? {
    if model.phase != .live { return "Connect to this environment to rename it." }
    if model.capabilities["environmentName"]?.bool != true { return "Update T3 Code on this environment to rename it." }
    return SessionAccess.shared.allows("settings:write", on: model) ? nil : "Your session on this environment cannot change its settings."
  }

  var body: some View {
    let name = SettingsPatch.trimmed(draft ?? model.label)
    let canSave = !saving && blocked == nil && name != model.label
    WebDialog("Rename environment") {
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        WebLabel("Name")
        WebInput(
          "Machine name", text: Binding(get: { draft ?? model.label }, set: { draft = $0 == model.label ? nil : String($0.prefix(64)) })
        )
        .webAutoFocus().disabled(saving || blocked != nil).onSubmit { if canSave { save(name) } }.accessibilityLabel("Name")
        if let blocked { Text(blocked).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
      }
    } footer: {
      WebDialogClose()
      WebDialogAction(saving ? "Saving…" : "Save") { save(name) }.disabled(!canSave)
    }
  }

  private func save(_ name: String) {
    saving = true
    Task {
      let saved = await model.saveSettings(SettingsPatch.set("environmentName", .string(name)))
      saving = false
      if saved { dismiss() }
    }
  }
}
