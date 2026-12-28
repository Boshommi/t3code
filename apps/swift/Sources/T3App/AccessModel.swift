import SwiftUI
import T3Core
import T3Net

/// Who can reach each environment, followed while Sharing & access is open.
@MainActor @Observable final class AccessModel {
  private var lists: [String: AccessLists] = [:]
  private var failures: [String: String] = [:]
  /// Raised to read again after a failure.
  private(set) var attempts: [String: Int] = [:]
  /// `/api/connect/link-state`
  private(set) var connect: [String: JSON] = [:]
  private(set) var connectFailures: [String: String] = [:]
  private(set) var checkingConnect: Set<String> = []
  /// Codes of the links created here, by link; the server never sends one again.
  private(set) var credentials: [String: String] = [:]
  private(set) var newestLink: String?

  /// This device's own key. Without a T3 Connect connection it signs nothing, so no listed key can be its own.
  func deviceKey(_ state: AppState) -> String? {
    state.environments.contains { $0.lease != nil } ? DPoPKey.stored.thumbprint : ""
  }

  func environments(_ models: [AppModel], _ state: AppState) -> [AccessEnvironment] {
    models.map { model in
      let online = model.phase == .live
      let access = SessionAccess.shared
      let list = online ? lists[model.key] : nil
      let failure = online && list == nil ? failures[model.key] : nil
      let canWrite = access.allows("access:write", on: model)
      return AccessEnvironment(
        id: model.key, label: state.label(model), machine: model.machineKind, online: online,
        read: !online ? .pending : !access.allows("access:read", on: model) ? .denied : list != nil ? .ready : failure != nil ? .failed : .pending,
        failure: failure, canWrite: canWrite, canCreateLink: canWrite && model.remoteClientsDenial == nil, lists: list,
        approvalRequired: model.serverSettings["requireConnectDeviceApproval"]?.bool)
    }
  }

  func retry(_ key: String) {
    failures[key] = nil
    attempts[key, default: 0] += 1
  }

  func watch(_ model: AppModel) async {
    let key = model.key
    guard model.phase == .live, SessionAccess.shared.allows("access:read", on: model), let connection = model.viewConnection else { return }
    lists[key] = nil
    do {
      for try await events in connection.stream("subscribeAuthAccess", payload: [:]) {
        let next = events.reduce(lists[key]) { AccessLists.apply($1, to: $0) }
        if next != lists[key] { lists[key] = next }
        failures[key] = nil
      }
    } catch {
      guard !Task.isCancelled else { return }
      lists[key] = nil
      failures[key] = setupErrorMessage(error, fallback: "The environment request failed.")
    }
  }

  func loadConnect(_ model: AppModel) async {
    guard model.phase == .live, SessionAccess.shared.holds("relay:read", on: model), let connection = model.viewConnection else { return }
    checkingConnect.insert(model.key)
    defer { checkingConnect.remove(model.key) }
    do {
      connect[model.key] = try await connection.get("/api/connect/link-state")
      connectFailures[model.key] = nil
    } catch {
      if !Task.isCancelled { connectFailures[model.key] = setupErrorMessage(error, fallback: "The environment request failed.") }
    }
  }

  /// `isManagedTunnelActive`
  func tunnelActive(_ model: AppModel) -> Bool {
    guard let state = connect[model.key], state["linkRevoked"]?.bool != true else { return false }
    return (state["managedTunnelActive"] ?? state["linked"])?.bool ?? false
  }

  func holdsWebhooks(_ model: AppModel) -> Bool? { tunnelActive(model) ? connect[model.key]?["holdWebhooksWhileOffline"]?.bool : nil }

  /// Nil when it is saved, else why not. The server takes both preferences together, so the other is read first.
  func setHoldsWebhooks(_ on: Bool, _ model: AppModel) async -> String? {
    guard let connection = model.viewConnection else { return "The connection dropped before this finished." }
    do {
      let publish = try await connection.get("/api/connect/link-state")["publishAgentActivity"]?.bool ?? false
      connect[model.key] = try await connection.post("/api/connect/preferences", body: AccessPayload.connectPreferences(publish: publish, holdWebhooks: on))
      return nil
    } catch { return setupErrorMessage(error, fallback: "The environment request failed.") }
  }

  /// The dialog for a new link opens once the environment lists it.
  func created(_ result: JSON) {
    guard let id = result.id, let credential = result["credential"]?.string else { return }
    credentials[id] = credential
    newestLink = id
  }

  func opened(_ link: String) { if newestLink == link { newestLink = nil } }
}

extension AppModel {
  private var organization: String { config["managedPolicy"]?["organization"]?.string ?? "your organization" }

  /// `managedCapabilityDenial(…, "remoteClients")`
  var remoteClientsDenial: String? {
    guard let clients = config["managedPolicy"]?["limits"]?["clients"]?.array, !clients.contains("remote") else { return nil }
    return "Managed by \(organization)."
  }

  /// `previewTunnel`: the capability, or the setting itself.
  var previewTunnelDenial: String? {
    config["managedPolicy"]?["limits"]?["previewTunnel"]?.bool == false ? "Managed by \(organization)." : managedReason("enablePreviewTunnel")
  }

  /// `connect`
  var connectDenial: String? { config["managedPolicy"]?["limits"]?["connect"]?.bool == false ? "Managed by \(organization)." : nil }

  /// `allowsPreviewTunnel`
  var allowsPreviewTunnel: Bool {
    config["managedPolicy"]?["limits"]?["previewTunnel"]?.bool != false && serverSettings["enablePreviewTunnel"]?.bool ?? true
  }
}

func accessDate(_ iso: String) -> String {
  Sidebar.parse(iso).map { ClientSettings.formatDateTime(Date(timeIntervalSince1970: $0 / 1000)) } ?? iso
}

// MARK: - Revoking (AccessRevokeDialog.tsx)

/// What a revoke asks before it runs. It stays open to try again what failed.
@MainActor struct RevokeStep {
  let title: String
  let message: String
  let confirm: String
  var failed = false
  /// Offers to require approval there first, for a client that could sign straight back in.
  var approval: AppModel?
  /// Nil when it worked.
  let run: () async -> RevokeStep?

  init(_ copy: AccessClients.Copy, approval: AppModel? = nil, run: @escaping () async -> RevokeStep?) {
    (title, message, confirm, self.approval, self.run) = (copy.title, copy.message, copy.confirm, approval, run)
  }

  init(failed title: String, _ message: String, run: @escaping () async -> RevokeStep?) {
    (self.title, self.message, confirm, failed, self.run) = (title, message, "Try again", true, run)
  }
}

/// The writes behind the revoke dialogs.
@MainActor struct AccessRevoker {
  let state: AppState

  /// `offerApproval`
  func approval(_ environments: [AccessEnvironment], signsBackIn: Bool) -> AppModel? {
    guard signsBackIn, environments.count == 1, environments[0].approvalRequired == false, environments[0].canWrite else { return nil }
    return state.environment(environments[0].id)
  }

  func device(_ revocation: AccessClients.DeviceRevocation, _ row: AccessRow) -> RevokeStep {
    RevokeStep(
      AccessClients.copy(revocation, row), approval: approval(revocation.targets, signsBackIn: AccessClients.signsBackIn(row))
    ) { await revoke(revocation, on: revocation.targets) }
  }

  private func revoke(_ revocation: AccessClients.DeviceRevocation, on targets: [AccessEnvironment]) async -> RevokeStep? {
    let (saved, failed, _) = await write(targets, "/api/auth/connect-devices/revoke", AccessPayload.revokeDevice(revocation.proofKey))
    return failure("\(revocation.name) may still have access", saved, failed) { await revoke(revocation, on: $0) }
  }

  func session(_ place: AccessPlace, deviceKey: String?) -> RevokeStep {
    RevokeStep(
      AccessClients.copy(place, deviceKey: deviceKey, date: accessDate),
      approval: approval([place.environment], signsBackIn: place.sessions[0].isConnect)
    ) { await revoke(place) }
  }

  private func revoke(_ place: AccessPlace) async -> RevokeStep? {
    let (_, failed, _) = await write([place.environment], "/api/auth/clients/revoke", AccessPayload.revokeSession(place.sessions[0].id))
    return failed.first.map { failure in RevokeStep(failed: "Could not revoke client access", failure.reason) { await revoke(place) } }
  }

  func others(_ targets: [AccessEnvironment]) -> RevokeStep {
    RevokeStep(
      AccessClients.otherCopy(targets), approval: approval(targets, signsBackIn: targets.contains { AccessClients.revokesConnect($0.lists) })
    ) { await revokeOthers(targets) }
  }

  private func revokeOthers(_ targets: [AccessEnvironment]) async -> RevokeStep? {
    let (saved, failed, results) = await write(targets, "/api/auth/clients/revoke-others", .null)
    if failed.isEmpty {
      WebToasts.show(
        .success, AccessClients.revokedOthers(results.compactMap { $0["revokedCount"]?.int }.reduce(0, +)),
        description: "Other paired clients will need a new pairing link before reconnecting.")
    }
    return failure("Could not revoke other clients", saved, failed) { await revokeOthers($0) }
  }

  private typealias Failure = (environment: AccessEnvironment, reason: String)

  private func failure(
    _ title: String, _ saved: [AccessEnvironment], _ failed: [Failure], again: @escaping ([AccessEnvironment]) async -> RevokeStep?
  ) -> RevokeStep? {
    guard !failed.isEmpty else { return nil }
    let lines = failed.map(\.reason) + (saved.isEmpty ? [] : ["Revoked on: \(saved.map(\.label).joined(separator: ", "))"])
    return RevokeStep(failed: title, lines.joined(separator: "\n")) { await again(failed.map(\.environment)) }
  }

  /// One write for each environment, refused where this client has lost the connection or permission.
  private func write(_ targets: [AccessEnvironment], _ path: String, _ body: JSON) async -> ([AccessEnvironment], [Failure], [JSON]) {
    var (saved, failed, results) = ([AccessEnvironment](), [Failure](), [JSON]())
    for target in targets {
      guard let model = state.environment(target.id), model.phase == .live, let connection = model.viewConnection else {
        failed.append((target, "\(target.label) isn't connected."))
        continue
      }
      guard SessionAccess.shared.allows("access:write", on: model) else {
        failed.append((target, "You can't manage access to \(target.label)."))
        continue
      }
      do {
        results.append(try await connection.post(path, body: body))
        saved.append(target)
      } catch {
        failed.append((target, "\(target.label): \(setupErrorMessage(error, fallback: "The environment request failed."))"))
      }
    }
    return (saved, failed, results)
  }
}

extension View {
  func revokeDialog(_ step: Binding<RevokeStep?>, onDone: @escaping () -> Void = {}) -> some View {
    modifier(AccessRevokeDialog(step: step, onDone: onDone))
  }
}

private struct AccessRevokeDialog: ViewModifier {
  @Binding var step: RevokeStep?
  let onDone: () -> Void
  @State private var busy = false
  @State private var approval = true

  func body(content: Content) -> some View {
    content.webAlert(isPresented: $step.present(), closable: !busy) {
      if let step {
        if step.approval != nil {
          WebDialog(step.title, description: step.message) { offer } footer: { footer(step) }
        } else {
          WebDialog(step.title, description: step.message, footer: { footer(step) })
        }
      }
    }
    .onChange(of: step == nil) { approval = true }
  }

  private var offer: some View {
    HStack(alignment: .top, spacing: Zoom.px(12)) {
      WebCheckbox(isOn: $approval).padding(.top, Zoom.px(2)).disabled(busy).accessibilityLabel("Require approval for new devices")
      VStack(alignment: .leading, spacing: 0) {
        Text("Require approval for new devices").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text("The device has to be approved here before it can connect again.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { if !busy { approval.toggle() } }
  }

  @ViewBuilder private func footer(_ step: RevokeStep) -> some View {
    WebDialogClose(step.failed ? "Close" : "Cancel").disabled(busy)
    WebDialogAction(step.confirm, variant: .destructive, loading: busy) { Task { await confirm(step) } }.disabled(busy)
  }

  private func confirm(_ step: RevokeStep) async {
    busy = true
    defer { busy = false }
    if approval, let model = step.approval {
      let saved = await model.saveSettings(
        SettingsPatch.set("requireConnectDeviceApproval", true), failure: "The settings could not be saved.")
      if !saved { return }
    }
    self.step = await step.run()
    if self.step == nil { onDone() }
  }
}
