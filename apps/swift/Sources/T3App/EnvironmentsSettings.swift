import SwiftUI
import T3Core

/// Settings → Environments (`ConnectionsSettings`): the server on this Mac, the machines this app is paired with,
/// and which machines their agents can work on.
struct EnvironmentsSettingsView: View {
  let state: AppState
  @State private var adding = false
  private let connect = T3Connect.shared
  private let pins = EnvironmentPins.shared

  var body: some View {
    let saved = state.environments.filter { !state.localBackend.runs($0) }
    let pinned = saved.filter(pins.contains)
    let others = saved.filter { !pins.contains($0) }
    let offered = connect.rows.filter { !connect.isConnected($0.environment, state: state) }
    SettingsSection("This app") {
      LocalEnvironmentRow(backend: state.localBackend)
      LocalServerAdvanced(backend: state.localBackend)
    }
    SettingsSection("Environments") {
      WebButton("Add environment", icon: .plus, variant: .ghostMuted, size: .xs) { adding = true }
        .webTooltip("Pair another environment to this client.", describes: false)
    } content: {
      if !pinned.isEmpty { heading("Pinned") }
      ForEach(pinned, id: \.key) { SavedEnvironmentRow(state: state, model: $0).id($0.key) }
      if !pinned.isEmpty, !others.isEmpty { heading("Other environments") }
      ForEach(others, id: \.key) { SavedEnvironmentRow(state: state, model: $0).id($0.key) }
      if connect.phase == .signedIn {
        if let failure = connect.listError {
          SettingsRow("Could not load T3 Connect environments") { Text(failure) } control: {
            WebButton("Try again", variant: .outline, size: .xs) { Task { await connect.refresh() } }
          }
        } else if connect.loading, connect.rows.isEmpty {
          loadingRow
        }
        ForEach(offered) { ConnectEnvironmentRow(state: state, row: $0) }
      }
      if saved.isEmpty, offered.isEmpty, connect.listError == nil, !connect.loading {
        WebEmpty(
          "No saved remote environments", icon: Lucide("chevrons-left-right-ellipsis"),
          description: "Click “Add environment” to pair another environment, or connect one from T3 Connect."
        )
        .frame(maxWidth: .infinity, minHeight: Zoom.px(208))
      }
    }
    .webDialog(isPresented: $adding, width: 768) { AddEnvironmentDialog(state: state) }
    .task(id: state.environments.map { "\($0.key) \($0.phase == .live)" }) {
      for model in state.environments where model.phase == .live { await SessionAccess.shared.load(model) }
    }
    .task(id: connect.phase == .signedIn) { await connect.refresh() }
    let hosts = state.environments.filter {
      $0.phase == .live && $0.capabilities["peerLinks"]?.bool == true && SessionAccess.shared.allows("access:read", on: $0)
    }
    ForEach(hosts, id: \.key) { host in
      LinkedEnvironmentsSection(state: state, model: host, label: hosts.count > 1 ? state.label(host) : nil, first: host === hosts.first).id(host.key)
    }
  }

  private func heading(_ title: String) -> some View {
    Text(title).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(6))
      .frame(maxWidth: .infinity, alignment: .leading).background(Theme.muted.opacity(0.2)).accessibilityAddTraits(.isHeader)
  }

  private var loadingRow: some View {
    HStack {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebSkeleton(.pill).frame(width: Zoom.px(128), height: Zoom.px(16))
        WebSkeleton(.pill).frame(width: Zoom.px(80), height: Zoom.px(12))
      }
      Spacer(minLength: 0)
      WebSkeleton().frame(width: Zoom.px(64), height: Zoom.px(28))
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }
}

// MARK: - This app (LocalEnvironmentSetting.tsx)

private struct LocalEnvironmentRow: View {
  let backend: LocalBackend
  @AppStorage(LocalBackend.Key.enabled) private var enabled = true
  @State private var asking = false

  var body: some View {
    SettingsRow(
      "Local environment",
      description: enabled
        ? "Run agents on this computer. Turn off to use T3 Code only with remote environments." : "Turned off. Agents only run in remote environments."
    ) {
      WebSwitch(isOn: Binding(get: { enabled }, set: { _ in asking = true }), label: "Local environment")
    }
    .webAlert(
      enabled ? "Turn off local environment?" : "Turn on local environment?", isPresented: $asking,
      // The app itself keeps running here, unlike the desktop app.
      message: enabled
        ? "T3 Code will stop the server on this computer. Any agents and terminals running here will stop, and other devices will no longer be able to connect to this computer. Your projects, history, and remote environments are unaffected."
        : "T3 Code will start running a server on this computer again."
    ) {
      WebDialogAction(enabled ? "Turn off" : "Turn on", variant: enabled ? .destructive : .default) {
        asking = false
        enabled.toggle()
        if enabled { backend.start() } else { backend.stop() }
      }
    }
  }
}

/// Where this app's server keeps its data and what it runs, which only this app lets you change.
private struct LocalServerAdvanced: View {
  let backend: LocalBackend

  var body: some View {
    SettingsAdvanced("Status", "T3 home", "Node.js", "Server entry", "Log") { LocalServerRows(backend: backend) }
  }
}

// MARK: - A paired machine (SavedBackendListRow)

private struct SavedEnvironmentRow: View {
  let state: AppState
  let model: AppModel
  @State private var showsPermissions = false
  @State private var renaming = false
  @State private var hovering = false

  private var transport: String {
    if model.lease != nil { return "T3 Connect" }
    if let target = SshEnvironments.shared.target(for: model.server.httpBase) { return "SSH \(target.hostSpec)" }
    return model.server.httpBase.absoluteString
  }

  private var status: (text: String, failed: Bool) {
    if let tunnel = SshEnvironments.shared.status(for: model.server.httpBase) { return (tunnel, model.phase != .live) }
    return switch model.phase {
    case .live: ("Connected", false)
    case .connecting: ("Connecting", false)
    case .needsPairing: ("Connection failed: pair this environment again", true)
    case .failed(let reason): ("Connection failed: \(reason)", true)
    }
  }

  private var mcpURL: String? {
    let base = model.server.httpBase
    return base.scheme == "https" || PairingShare.isLoopback(base.host() ?? "") ? base.appending(path: "mcp").absoluteString : nil
  }

  var body: some View {
    let (status, pinned) = (status, EnvironmentPins.shared.contains(model))
    let label = state.label(model)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(12)) {
        MachineIcon(kind: model.machineKind, size: 16).foregroundStyle(Theme.mutedForeground)
        VStack(alignment: .leading, spacing: 0) {
          Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          HStack(spacing: Zoom.px(4)) {
            Text("\(transport) · \(status.text)").foregroundStyle(status.failed ? Theme.destructive : Theme.mutedForeground).lineLimit(1)
              .webTooltip(status.text)
            Text("·")
            Button { showsPermissions.toggle() } label: {
              HStack(spacing: Zoom.px(2)) {
                Text("Permissions")
                Icon(.chevronRight, size: 12).rotationEffect(.degrees(showsPermissions ? 90 : 0))
              }
              .fixedSize()
            }
            .buttonStyle(.webInline(.muted)).accessibilityValue(showsPermissions ? "Expanded" : "Collapsed")
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(4)) {
          PinButton(label: label, pinned: pinned, rowHovering: hovering) { EnvironmentPins.shared.toggle(model) }
          WebMenu(align: .end) {
            EnvironmentMenuItems.pin(model)
            EnvironmentMenuItems.icon(model)
            WebMenuItem("Rename…", icon: .pencil) { renaming = true }
            if let mcpURL { WebMenuItem("Copy MCP URL", icon: .copy) { EnvironmentMenuItems.copyMcpUrl(mcpURL) } }
            WebMenuDivider()
            WebMenuItem("Remove from this device…", icon: .trash2, role: .destructive) { Task { await remove(label) } }
          } label: {
            WebButtonLabel(icon: .ellipsis, variant: .ghostMuted, size: .iconXs)
          }
          .buttonStyle(.web(.ghostMuted, size: .iconXs))
          .accessibilityLabel("More actions for \(label)")
        }
      }
      if showsPermissions {
        SettingsHairline().padding(.top, Zoom.px(8)).padding(.leading, Zoom.px(28))
        SessionPermissions(model: model, note: "These permissions apply to your active route. Other routes may have different permissions.")
          .padding(.leading, Zoom.px(28))
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
    .onHover { hovering = $0 }
    .settingsTarget(label)
    .webDialog(isPresented: $renaming, width: 448) { RenameEnvironmentDialog(model: model) }
  }

  private func remove(_ label: String) async {
    let sure = await WebConfirm.ask(
      "Remove \(label) from this device?\nThis forgets its pairing, credentials, and cached threads here.", variant: .destructive, confirm: "Remove")
    if sure { state.remove(model) }
  }
}

private struct PinButton: View {
  let label: String
  let pinned: Bool
  let rowHovering: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: toggle) {
      Icon(pinned && hovering ? .pinOff : .pin, size: 14)
        .foregroundStyle(pinned || hovering ? Theme.foreground : Theme.mutedForeground.opacity(rowHovering ? 1 : 0.55))
    }
    .buttonStyle(.web(.ghostMuted, size: .iconXs))
    .onHover { hovering = $0 }
    .webTooltip(pinned ? "Unpin" : "Pin", describes: false)
    .accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(label)").accessibilityAddTraits(pinned ? .isSelected : [])
  }
}

/// A machine on the T3 Connect account that is not added yet.
private struct ConnectEnvironmentRow: View {
  let state: AppState
  let row: T3Connect.Row
  private let connect = T3Connect.shared

  init(state: AppState, row: T3Connect.Row) { (self.state, self.row) = (state, row) }

  var body: some View {
    let adding = connect.connecting.contains(row.id)
    HStack(spacing: Zoom.px(12)) {
      MachineIcon(kind: "server", size: 16).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(row.environment.label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        HStack(spacing: Zoom.px(6)) {
          Circle().fill(row.availability.color).frame(width: Zoom.px(6), height: Zoom.px(6)).accessibilityHidden(true)
          Text("T3 Connect · Not added · \(row.availability.text)").textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebButton(adding ? "Adding…" : "Add", variant: .outline, size: .xs) { Task { await add() } }.disabled(adding)
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
  }

  private func add() async {
    await connect.connect(row.environment, state: state)
    if connect.isConnected(row.environment, state: state) {
      WebToasts.show(.success, "Environment added", description: "Connecting to \(row.environment.label) through T3 Connect.")
    } else {
      WebToasts.show(.error, "Could not connect environment", description: connect.error ?? "Could not connect the T3 Connect environment.")
      connect.error = nil
    }
  }
}
