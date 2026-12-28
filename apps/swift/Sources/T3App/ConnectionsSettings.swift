import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import T3Core
import T3Net

private func date(_ value: JSON?) -> Date? {
  value?.string.flatMap(Sidebar.parse).map { Date(timeIntervalSince1970: $0 / 1000) }
}

/// Settings → Connections: this environment's name and rules, the machines it
/// links to, and who has access (`subscribeAuthAccess`).
struct ConnectionsSettingsView: View {
  let state: AppState
  let model: AppModel

  private func allows(_ scope: String) -> Bool { SessionAccess.shared.allows(scope, on: model) }

  var body: some View {
    environment
    if allows("access:read") {
      AccessSections(model: model, canWrite: allows("access:write")).id(model.key)
    } else {
      SettingsSection("Sharing & access") { SettingsRow("Your session does not have permission to view access.") }
    }
    if model.capabilities["peerLinks"]?.bool == true, allows("access:read") {
      LinkedEnvironmentsSection(state: state, model: model, canLink: allows("access:write")).id(model.key)
    }
    if model.capabilities["guestShareList"]?.bool == true { SharedThreadsSection(model: model).id(model.key) }
    SettingsErrorRow(model: model)
  }

  private var environment: some View {
    SettingsSection("This environment") {
      let canRename = model.capabilities["environmentName"]?.bool == true
      SettingsRow(
        "Name",
        description: !canRename
          ? "Update T3 Code on this environment to rename it."
          : allows("settings:write")
            ? "Every device shows this name. Leave empty to use the machine's name." : "Your session on this environment cannot change its settings."
      ) {
        SettingsTextField(value: model.label, placeholder: "Machine name") { name in
          await model.updateSettings(SettingsPatch.set("environmentName", .string(String(SettingsPatch.trimmed(name).prefix(64)))))
        }
        .disabled(!canRename || !allows("settings:write"))
      }
      if model.hasSetting("requireConnectDeviceApproval") {
        SettingsToggleRow(
          "Require approval for new devices",
          description: "Devices that sign in to your T3 Connect account wait until someone already connected here approves them.",
          isOn: model.settingToggle("requireConnectDeviceApproval"))
        .disabled(!allows("access:write"))
      }
      if model.capabilities["previewTunnelSetting"]?.bool == true {
        SettingsToggleRow(
          "Preview tunnel",
          description:
            "Lets other devices open this machine's local servers: browser tabs loaded on the device, Open on this device, and port forwarding. Off: browser tabs stream from this machine.",
          isOn: model.settingToggle("enablePreviewTunnel"))
        .disabled(!allows("access:write"))
      }
    }
  }
}

/// Waiting devices, clients and pairing links.
private struct AccessSections: View {
  let model: AppModel
  let canWrite: Bool
  @State private var links: [JSON] = []
  @State private var clients: [JSON] = []
  /// Links made here by id; the server never sends a credential again.
  @State private var created: [String: String] = [:]
  @State private var shown: String?
  @State private var creating = false
  @State private var revoking: Revocation?
  @State private var busy: String?
  @State private var error: String?

  private enum Revocation: Identifiable {
    case client(JSON), others
    var id: String { if case .client(let client) = self { client["sessionId"]?.string ?? "" } else { "others" } }
  }

  var body: some View {
    let waiting = links.filter { $0["connectDeviceRequest"] != nil }
    if !waiting.isEmpty {
      SettingsSection("T3 Connect devices") { ForEach(waiting, id: \.id) { request in waitingRow(request) } }
    }
    SettingsSection("Clients") {
      if canWrite, clients.count(where: { $0["current"]?.bool != true }) > 1 {
        SettingsGhostButton(title: "Sign out all other clients") { revoking = .others }
      }
    } content: {
      if clients.isEmpty { SettingsRow("No clients") }
      ForEach(clients.sorted(by: Self.order), id: \.["sessionId"]?.string) { client in clientRow(client) }
    }
    .task { await watch() }
    .alert(
      revokeTitle, isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking
    ) { target in
      Button("Cancel", role: .cancel) {}
      Button("Revoke", role: .destructive) { Task { await revoke(target) } }
    } message: { target in
      if case .others = target { Text("Every other device and browser has to pair again.") } else { Text("It has to pair again to connect.") }
    }
    // Expired links leave the list without waiting for the server.
    TimelineView(.everyMinute) { context in
      SettingsSection("Pairing links") {
        if canWrite { SettingsGhostButton(icon: "plus", action: { creating = true }) { Text("Create link") } }
      } content: {
        let open = links.filter { $0["connectDeviceRequest"] == nil && (date($0["expiresAt"]) ?? .distantFuture) > context.date }
        if open.isEmpty { SettingsRow("No open links", description: "Create a one-time link to pair another device with \(model.label).") }
        ForEach(open, id: \.id) { link in linkRow(link, now: context.date) }
        if let error { Text(error).foregroundStyle(Theme.error).font(Theme.Text.xs).padding(.horizontal, 16).padding(.vertical, 8) }
      }
    }
    .onAppear { if Debug.settingsSheet("pairing-link") { creating = true } }
    .sheet(isPresented: $creating) {
      CreatePairingLinkSheet(model: model) { result in
        creating = false
        guard let id = result?.id, let credential = result?["credential"]?.string else { return }
        created[id] = credential
        shown = id
      }
    }
  }

  private var revokeTitle: String {
    if case .client(let client) = revoking { "Revoke \(Self.name(client))?" } else { "Sign out all other clients?" }
  }

  // MARK: Rows

  private func waitingRow(_ request: JSON) -> some View {
    let connect = request["connectDeviceRequest"] ?? .null
    let id = request.id ?? ""
    return SettingsRow(
      "Waiting for approval · \(connect["verificationCode"]?.string ?? "")",
      description: "\(Self.describe(connect["client"])). Approve only if the device in front of you shows this code."
    ) {
      Button("Deny", role: .destructive) { post(id, "/api/auth/pairing-links/revoke", ["id": .string(id)], "Could not deny the device") }
        .controlSize(.small).disabled(!canWrite || busy == id)
      Button("Approve") {
        post(id, "/api/auth/connect-devices/approve", ["pairingLinkId": .string(id)], "Could not approve the device")
      }
      .controlSize(.small).disabled(!canWrite || busy == id)
    }
  }

  private func clientRow(_ client: JSON) -> some View {
    let connected = client["connected"]?.bool == true
    let current = client["current"]?.bool == true
    let scopes = (client["scopes"]?.array ?? []).compactMap(\.string)
    let seen = connected ? "Connected" : date(client["lastConnectedAt"]).map { "Last seen \($0.formatted(.relative(presentation: .named)))" } ?? "Never connected"
    return HStack(spacing: 10) {
      Circle().fill(connected ? Theme.success : Theme.mutedForeground.opacity(0.5)).frame(width: 7, height: 7).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(Self.name(client)).font(Theme.Text.sm.weight(.medium))
          if current { Text("This app").font(Theme.Text.xxs).foregroundStyle(Theme.mutedForeground) }
        }
        Text([Self.describe(client["client"], withLabel: false), seen].filter { !$0.isEmpty }.joined(separator: " · "))
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
        if !scopes.isEmpty {
          Text("\(scopes.count) \(scopes.count == 1 ? "scope" : "scopes")").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
            .help(scopes.joined(separator: "\n"))
        }
      }
      Spacer()
      if !current, canWrite {
        Button("Revoke", role: .destructive) { revoking = .client(client) }.controlSize(.small).disabled(busy == client["sessionId"]?.string)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  @ViewBuilder private func linkRow(_ link: JSON, now: Date) -> some View {
    let id = link.id ?? ""
    let url = created[id].map(pairingURL)
    let minutes = date(link["expiresAt"]).map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
    let expires = minutes.map { $0 >= 120 ? "Expires in \($0 / 60) hours" : "Expires in \($0) min" }
    let scopes = link["scopes"]?.array?.count ?? 0
    SettingsRow(
      link["label"]?.string ?? "Pairing link",
      description: [expires, scopes > 0 ? "\(scopes) \(scopes == 1 ? "scope" : "scopes")" : nil, url == nil ? "Create a new link to share from this client." : nil]
        .compactMap { $0 }.joined(separator: " · ")
    ) {
      if let url {
        Button("Copy link") { copyToPasteboard(url) }.controlSize(.small)
        Button(shown == id ? "Hide" : "Share") { shown = shown == id ? nil : id }.controlSize(.small)
      }
      if canWrite {
        Button("Revoke", role: .destructive) { post(id, "/api/auth/pairing-links/revoke", ["id": .string(id)], "Could not revoke pairing link") }
          .controlSize(.small).disabled(busy == id)
      }
    }
    if shown == id, let url, let code = created[id] {
      HStack(alignment: .top, spacing: 16) {
        if model.server.isLoopback {
          Text("This address only works on this Mac. On another device, use the machine's network or Tailscale address with the code.")
            .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        } else if let qr = Self.qr(url) {
          Image(nsImage: qr).interpolation(.none).resizable().frame(width: 144, height: 144).padding(8).background(.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Pairing link. Scan to open on another device")
        }
        VStack(alignment: .leading, spacing: 8) {
          Text(url).font(Theme.Text.mono).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
          Button("Copy code only") { copyToPasteboard(code) }.controlSize(.small)
        }
      }
      .padding(16)
    }
  }

  private func pairingURL(_ credential: String) -> String {
    var base = model.server.httpBase.absoluteString
    if base.hasSuffix("/") { base.removeLast() }
    return "\(base)/pair#token=\(credential)"
  }

  // MARK: Words

  private static func order(_ a: JSON, _ b: JSON) -> Bool {
    let rank = { (client: JSON) in client["current"]?.bool == true ? 0 : client["connected"]?.bool == true ? 1 : 2 }
    if rank(a) != rank(b) { return rank(a) < rank(b) }
    return (a["lastConnectedAt"]?.string ?? "") > (b["lastConnectedAt"]?.string ?? "")
  }

  /// `clientSessionName`
  private static func name(_ client: JSON) -> String {
    let meta = client["client"]
    let parts = [meta?["os"]?.string, meta?["browser"]?.string].compactMap { $0 }
    return meta?["label"]?.string ?? (parts.isEmpty ? client["subject"]?.string ?? "Client" : parts.joined(separator: " · "))
  }

  /// `describeConnectDeviceClient`
  private static func describe(_ client: JSON?, withLabel: Bool = true) -> String {
    var bits: [String] = []
    for key in (withLabel ? ["label"] : []) + ["os", "browser", "ipAddress"] {
      if let bit = client?[key]?.string, !bit.isEmpty, !bits.contains(bit) { bits.append(bit) }
    }
    return bits.isEmpty && withLabel ? "Unknown device" : bits.joined(separator: " · ")
  }

  // MARK: Calls

  /// state/auth.ts `applyAuthAccessStreamEvent`.
  private func watch() async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await events in connection.stream("subscribeAuthAccess", payload: [:]) {
        for event in events {
          let payload = event["payload"] ?? .null
          switch event["type"]?.string {
          case "snapshot":
            links = payload["pairingLinks"]?.array ?? []
            clients = payload["clientSessions"]?.array ?? []
          case "pairingLinkUpserted": links = links.filter { $0.id != payload.id } + [payload]
          case "pairingLinkRemoved": links.removeAll { $0.id == payload.id }
          case "clientUpserted": clients = clients.filter { $0["sessionId"] != payload["sessionId"] } + [payload]
          case "clientRemoved": clients.removeAll { $0["sessionId"] == payload["sessionId"] }
          default: break
          }
        }
      }
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Couldn't check who has access.") }
    }
  }

  private func revoke(_ target: Revocation) async {
    switch target {
    case .client(let client):
      post(target.id, "/api/auth/clients/revoke", ["sessionId": client["sessionId"] ?? .null], "Could not revoke the client")
    case .others: post(target.id, "/api/auth/clients/revoke-others", .null, "Could not sign out the other clients")
    }
  }

  private func post(_ id: String, _ path: String, _ body: JSON, _ failure: String) {
    guard let connection = model.viewConnection else { return }
    busy = id
    Task {
      do {
        _ = try await connection.post(path, body: body)
        error = nil
      } catch {
        self.error = "\(failure). \(setupErrorMessage(error, fallback: "Try again."))"
      }
      busy = nil
    }
  }

  static func qr(_ text: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
    let rep = NSCIImageRep(ciImage: output)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}

extension ServerAddress {
  /// Other machines can't reach this address.
  var isLoopback: Bool {
    let host = httpBase.host ?? ""
    return host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "::1" || host == "[::1]"
  }
}

/// Label and permissions for a new one-time link (`CreatePairingLink`).
private struct CreatePairingLinkSheet: View {
  let model: AppModel
  /// The `AuthPairingCredentialResult`, or nil when cancelled.
  let done: (JSON?) -> Void
  @State private var label = ""
  @State private var scopes = PairingScopes.standard
  @State private var runner = SetupRunner()

  /// A link never grants more than this session holds.
  private var options: [PairingScopes.Option] {
    PairingScopes.options.filter {
      $0.id == "relay:configure" ? SessionAccess.shared.holds($0.id, on: model) : SessionAccess.shared.allows($0.id, on: model)
    }
  }

  var body: some View {
    let options = options
    let picked = scopes.intersection(options.map(\.id))
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Create pairing link").font(.headline)
        Text("Generate a one-time link that another device can use to pair with \(model.label) as an authorized client.")
          .font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      }
      TextField("Client label (optional)", text: $label, prompt: Text("e.g. Living room iPad")).textFieldStyle(.roundedBorder)
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Permissions").font(Theme.Text.sm.weight(.medium))
          Text("Limit what the paired client can do.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
        }
        Spacer()
        Button("Read only") { scopes = PairingScopes.readOnly }.controlSize(.small)
        Button("Standard") { scopes = PairingScopes.standard }.controlSize(.small)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(options) { option in
            Toggle(isOn: Binding(get: { picked.contains(option.id) }, set: { scopes = PairingScopes.toggled(scopes, option.id, $0) })) {
              VStack(alignment: .leading, spacing: 1) {
                Text(option.title).font(Theme.Text.sm)
                Text(option.detail).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
                if let warning = option.warning, picked.contains(option.id) { Text(warning).font(Theme.Text.xs).foregroundStyle(Theme.warning) }
              }
              .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
      }
      .frame(height: 300)
      .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
      if picked.isEmpty { Text("Select at least one permission.").font(Theme.Text.xs).foregroundStyle(Theme.error) }
      if let error = runner.error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      HStack {
        Spacer()
        Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
        Button(runner.pending ? "Creating…" : "Create link") {
          Task {
            var result: JSON?
            let created = await runner.run("Failed to create pairing URL.") {
              result = try await model.viewConnection?.post("/api/auth/pairing-token", body: AccessPayload.pairing(label: label, scopes: picked))
            }
            if created { done(result) }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(runner.pending || picked.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 480)
  }
}

/// LinkedEnvironmentsSettings.tsx: machines the agents here can work on.
private struct LinkedEnvironmentsSection: View {
  let state: AppState
  let model: AppModel
  let canLink: Bool
  @State private var links: [JSON]?
  @State private var linking = false
  @State private var forgetting: JSON?
  @State private var busy: String?
  @State private var error: String?
  @State private var notice: String?

  static let access: [(id: String, label: String)] =
    [("read-only", "Read only")] + ComposerSettings.runtimeModes.map { ($0.id, $0.label) }

  var body: some View {
    SettingsSection("Linked environments") {
      SettingsIconButton(icon: "arrow.clockwise", label: "Check again") { Task { await load() } }
      if canLink { SettingsGhostButton(icon: "plus", action: { linking = true }) { Text("Link") } }
    } content: {
      if let links {
        if links.isEmpty {
          SettingsRow(
            "No linked environments",
            description: "Link another machine running T3 Code, such as a VPS, so agents here can launch and drive threads there.")
        }
        ForEach(links, id: \.["environmentId"]?.string) { link in row(link) }
      } else if error == nil {
        SettingsRow("Loading linked environments…")
      }
      if let notice { Text(notice).font(Theme.Text.xs).foregroundStyle(Theme.warning).padding(.horizontal, 16).padding(.vertical, 8) }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).padding(.horizontal, 16).padding(.vertical, 8) }
    }
    .task { await load() }
    .onAppear { if Debug.settingsSheet("link-environment") { linking = true } }
    .sheet(isPresented: $linking) {
      LinkEnvironmentSheet(state: state, model: model, linked: Set((links ?? []).compactMap { $0["environmentId"]?.string })) {
        linking = false
        Task { await load() }
      }
    }
    .alert(
      "Forget \(forgetting?["label"]?.string ?? "")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
      presenting: forgetting
    ) { link in
      Button("Cancel", role: .cancel) {}
      Button("Forget", role: .destructive) { Task { await forget(link) } }
    } message: { link in
      let label = link["label"]?.string ?? "it"
      Text("Agents here stop working there, and their session on \(label) ends too if it answers.")
    }
  }

  private func row(_ link: JSON) -> some View {
    let health = PeerLinkHealth(link, nowMs: Date().timeIntervalSince1970 * 1000)
    let color: Color = switch health {
    case .reachable(nil): Theme.success
    case .reachable: Theme.warning
    case .expired, .failing: Theme.error
    case .unreachable: Theme.mutedForeground.opacity(0.4)
    }
    let level = link["access"]?.string ?? ""
    return HStack(spacing: 10) {
      Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(link["label"]?.string ?? "").font(Theme.Text.sm.weight(.medium))
        Text("\(Self.access.first { $0.id == level }?.label ?? level) · \(health.text)").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
          .fixedSize(horizontal: false, vertical: true)
        Text((link["urls"]?.array ?? []).compactMap(\.string).joined(separator: ", ")).font(Theme.Text.xs)
          .foregroundStyle(Theme.mutedForeground.opacity(0.8)).lineLimit(1).truncationMode(.middle)
      }
      Spacer()
      if canLink {
        let id = link["environmentId"]?.string
        Button(busy == id ? "Forgetting…" : "Forget", role: .destructive) { forgetting = link }.controlSize(.small).disabled(busy == id)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
  }

  private func load() async {
    do {
      links = try await model.setupCall("peerLinks.list", [:])["links"]?.array ?? []
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Could not load linked environments.") }
    }
  }

  private func forget(_ link: JSON) async {
    guard let id = link["environmentId"]?.string else { return }
    let label = link["label"]?.string ?? "It"
    busy = id
    defer { busy = nil }
    do {
      let result = try await model.setupCall("peerLinks.unlink", AccessPayload.unlink(id))
      notice = result["removed"]?.bool == true && result["endedThere"]?.bool != true
        ? "\(label) did not answer. Revoke “T3 Code · …” in \(label)'s Sharing & access to end the session there too." : nil
      await load()
    } catch {
      self.error = "Could not forget the link. \(setupErrorMessage(error, fallback: "Try again."))"
    }
  }
}

/// One link: a machine this app is connected to, whose code it asks for itself, or an address with a code.
private struct LinkEnvironmentSheet: View {
  let state: AppState
  let model: AppModel
  let linked: Set<String>
  let done: () -> Void
  @State private var target = ""
  @State private var address = ""
  @State private var code = ""
  @State private var access = "approval-required"
  @State private var runner = SetupRunner()

  private func id(_ environment: AppModel) -> String { environment.config["environment"]?["environmentId"]?.string ?? "" }

  private var machines: [AppModel] { state.environments.filter { $0 !== model && !id($0).isEmpty } }

  var body: some View {
    let machine = machines.first { $0.key == target }
    // The linking server calls this address itself, so this Mac's loopback only works between servers on this Mac.
    let needsAddress = machine.map { $0.server.isLoopback && !model.server.isLoopback } ?? true
    let mints = machine.map {
      $0.capabilities["peerLinkPairingCodes"]?.bool == true && SessionAccess.shared.allows("access:write", on: $0)
    } ?? false
    let ready = (!needsAddress || !SettingsPatch.trimmed(address).isEmpty) && (mints || !SettingsPatch.trimmed(code).isEmpty)
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Link \(model.label) to another environment").font(.headline)
        Text("Agents on \(model.label) can then work there, with the access you choose.").font(Theme.Text.sm)
          .foregroundStyle(Theme.mutedForeground)
      }
      Form {
        Picker("Environment", selection: $target) {
          ForEach(machines, id: \.key) { machine in
            Text(state.label(machine) + (linked.contains(id(machine)) ? " (linked)" : "")).tag(machine.key)
          }
          Text("Another address…").tag("")
        }
        if needsAddress { TextField("Address", text: $address, prompt: Text("https://studio.tailnet.ts.net")) }
        if !mints {
          SecureField("Pairing code", text: $code, prompt: Text("From `t3 pair` there"))
        }
        Picker("What agents may do", selection: $access) {
          ForEach(LinkedEnvironmentsSection.access, id: \.id) { Text($0.label).tag($0.id) }
        }
      }
      .formStyle(.columns)
      if access == "full-access" {
        Text("Agents here can run anything there without asking.").font(Theme.Text.xs).foregroundStyle(Theme.warning)
      }
      if let error = runner.error {
        Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      HStack {
        Spacer()
        Button("Cancel", action: done).keyboardShortcut(.cancelAction)
        Button(runner.pending ? "Linking…" : "Link") {
          Task { if await link(machine, needsAddress: needsAddress, mints: mints) { done() } }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(runner.pending || !ready)
      }
    }
    .padding(20)
    .frame(width: 480)
    .onAppear { target = machines.first { !linked.contains(id($0)) }?.key ?? "" }
    .onChange(of: target) { code = "" }
    .task(id: target) { if let machine { await SessionAccess.shared.load(machine) } }
  }

  private func link(_ machine: AppModel?, needsAddress: Bool, mints: Bool) async -> Bool {
    await runner.run("Could not link the environment.") {
      var pairing = code
      if mints, let machine, let connection = machine.viewConnection {
        let minted = try await connection.post("/api/auth/pairing-token", body: AccessPayload.linkPairing(access: access))
        pairing = minted["credential"]?.string ?? ""
      }
      let url = needsAddress ? address : machine?.server.httpBase.absoluteString ?? address
      _ = try await model.setupCall(
        "peerLinks.link",
        AccessPayload.link(urls: [url], code: pairing, access: access, expected: machine.map { (id($0), $0.label) }))
    }
  }
}

/// SharedThreadsSettings.tsx: threads with a working guest link.
private struct SharedThreadsSection: View {
  let model: AppModel
  @State private var shares: [JSON] = []
  @State private var stopping: String?
  @State private var error: String?

  var body: some View {
    Group {
      if !shares.isEmpty || error != nil {
        SettingsSection("Shared threads") {
          ForEach(shares, id: \.["shareId"]?.string) { share in
            let shareId = share["shareId"]?.string ?? ""
            let threadId = share["threadId"]?.string ?? ""
            SettingsRow(
              share["title"]?.string ?? "Thread",
              description: share["guestName"]?.string.map { "\($0) is a guest" } ?? "Guest link active"
            ) {
              Button("Open") { model.open(threadId: threadId) }.controlSize(.small)
              Button("Stop sharing") { Task { await stop(threadId, shareId) } }
                .controlSize(.small)
                .disabled(stopping == shareId || !SessionAccess.shared.allows("orchestration:operate", on: model))
            }
          }
          if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).padding(.horizontal, 16).padding(.vertical, 8) }
        }
      } else {
        Color.clear.frame(height: 0)
      }
    }
    .task { await load() }
  }

  private func load() async {
    do {
      shares = try await model.setupCall("guestShare.list", [:])["shares"]?.array ?? []
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Couldn't load shared threads.") }
    }
  }

  private func stop(_ threadId: String, _ shareId: String) async {
    stopping = shareId
    defer { stopping = nil }
    do {
      _ = try await model.setupCall(
        "orchestration.dispatchCommand",
        AccessPayload.stopSharing(threadId: threadId, shareId: shareId, commandId: UUID().uuidString.lowercased()))
      await load()
    } catch {
      self.error = "Could not stop sharing. \(setupErrorMessage(error, fallback: "Try again."))"
    }
  }
}
