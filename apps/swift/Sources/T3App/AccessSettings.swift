import SwiftUI
import T3Core

/// Settings → Sharing & access (`AccessSettings`): every client and link, then what one environment lets others do.
struct AccessSettingsView: View {
  let state: AppState
  @State private var access = AccessModel()
  @State private var creating: AppModel?
  private let settings = SettingsModel.shared

  private var picked: AppModel? { settings.machine.flatMap(state.environment) }

  var body: some View {
    let several = state.environments.count > 1
    let one = settings.machine == nil ? (several ? nil : state.environments.first) : picked
    let models = one.map { [$0] } ?? state.environments
    if several { AccessScopeSentence(state: state) }
    if settings.machine != nil, picked == nil {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        Text("This environment is no longer available.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        WebButton("All environments", variant: .outline, size: .sm) { settings.machine = nil }
      }
      .padding(.horizontal, Zoom.px(16))
    } else {
      AccessClientsSection(state: state, access: access, models: models, one: one) { creating = $0 }
        .webDialog(item: $creating, width: 448) { model in
          CreatePairingLinkDialog(model: model) { result in
            creating = nil
            access.created(result)
          }
        }
        .task(id: models.map(\.key)) {
          for model in models { await SessionAccess.shared.load(model) }
        }
        .onAppear { if Debug.settingsSheet("pairing-link") { creating = one ?? models.first } }
      if let one {
        ConnectDevicesSection(model: one, access: access, environment: access.environments([one], state).first)
        if one.phase == .live, one.capabilities["guestShareList"]?.bool == true { SharedThreadsSection(model: one).id(one.key) }
        EnvironmentAccessSection(state: state, model: one, access: access).id(one.key)
      } else {
        AccessSwitchesSection(state: state, access: access, models: models)
      }
    }
  }
}

/// "Showing access for [environment]" (`AccessScopeSentence`).
private struct AccessScopeSentence: View {
  let state: AppState

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Text("Showing access for").textStyle(.sm).fixedSize()
      SettingsEnvironmentMenu(state: state, environments: state.environments, picked: SettingsModel.shared.machine.flatMap(state.environment), all: true)
    }
    .foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
  }
}

// MARK: - Clients (AccessClientsSettings.tsx)

private struct AccessClientsSection: View {
  let state: AppState
  let access: AccessModel
  let models: [AppModel]
  let one: AppModel?
  let create: (AppModel) -> Void
  @State private var open: String?
  @State private var revoking: RevokeStep?

  var body: some View {
    let environments = access.environments(models, state)
    let deviceKey = access.deviceKey(state)
    let revocable = AccessClients.otherTargets(environments, deviceKey: deviceKey)
    let linkable = environments.filter { $0.online && $0.canCreateLink }
    // Times and expired links follow the clock, without waiting for the server.
    TimelineView(.everyMinute) { context in
      let rows = AccessClients.rows(environments, deviceKey: deviceKey, now: max(context.date, .now))
      let empty = rows.isEmpty ? AccessClients.emptyNote(environments) : nil
      let notes = AccessClients.notes(environments).filter { $0 != empty }
      VStack(alignment: .leading, spacing: Zoom.px(18)) {
        SettingsSection("Clients", description: "Every device and browser that can connect, and when each environment last saw it.") {
          if !revocable.isEmpty {
            WebButton("Sign out all other clients", variant: .destructiveOutline, size: .xs) { revoking = AccessRevoker(state: state).others(revocable) }
          }
          if let one {
            if one.phase == .live, SessionAccess.shared.allows("access:write", on: one) {
              WebButton("Create link", icon: .plus, size: .xs) { create(one) }
                .disabled(one.remoteClientsDenial != nil).webTooltip(one.remoteClientsDenial)
            }
          } else if !linkable.isEmpty {
            WebMenu(align: .end) {
              for environment in linkable {
                WebMenuItem(environment.label) { if let model = state.environment(environment.id) { pick(model) } }
                  .image { MachineIcon(kind: environment.machine, size: 14) }
              }
            } label: {
              WebButtonLabel(title: "Create link", icon: .plus, size: .xs)
            }
            .buttonStyle(.web(.default, size: .xs))
          }
        } content: {
          ForEach(environments.filter { $0.failure != nil }) { environment in
            SettingsRow(environment.label, description: "Couldn't check who has access") {
              Text(environment.failure ?? "").foregroundStyle(Theme.destructive)
            } control: {
              WebButton("Try again", variant: .outline, size: .xs) { access.retry(environment.id) }
            }
          }
          if !rows.isEmpty {
            ClientsTable(rows: rows, environments: AccessClients.columns(environments), open: show)
          } else if let empty {
            Text(empty).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        if !notes.isEmpty {
          VStack(alignment: .leading, spacing: Zoom.px(4)) { ForEach(notes, id: \.self) { Text($0) } }
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
        }
      }
      .onChange(of: rows.first { $0.link != nil && $0.link?.id == access.newestLink }?.id) { _, link in if let link { open = link } }
      .webDialog(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) {
        if let open {
          AccessRowDetails(state: state, access: access, environments: environments, rows: rows, deviceKey: deviceKey, id: open).id(open)
        }
      }
    }
    .revokeDialog($revoking)
    .task(id: models.map { "\($0.key) \($0.phase == .live) \(access.attempts[$0.key] ?? 0)" }) {
      await withTaskGroup { group in for model in models { group.addTask { await access.watch(model) } } }
    }
  }

  private func pick(_ model: AppModel) {
    SettingsModel.shared.machine = model.key
    create(model)
  }

  private func show(_ row: AccessRow) {
    // A device is approved on its environment's own page.
    if row.kind == .request { SettingsModel.shared.machine = row.places.first?.environment.id } else { open = row.id }
  }
}

private struct ClientsTable: View {
  let rows: [AccessRow]
  let environments: [AccessEnvironment]
  let open: (AccessRow) -> Void

  private var groups: [(title: String, rows: [AccessRow])] {
    [
      ("Devices", rows.filter { $0.kind != .sessions && $0.kind != .link }), ("Other clients", rows.filter { $0.kind == .sessions }),
      ("Pairing links", rows.filter { $0.kind == .link }),
    ].filter { !$0.rows.isEmpty }
  }

  var body: some View {
    let groups = groups
    // The names set the height and stay put while the environments scroll beside them.
    VStack(spacing: 0) {
      Text("Client").textStyle(.xs, .medium).foregroundStyle(Theme.foreground).padding(.horizontal, Zoom.px(16))
        .frame(maxWidth: .infinity, minHeight: Zoom.px(40), maxHeight: Zoom.px(40), alignment: .leading)
      ForEach(groups, id: \.title) { group in
        if groups.count > 1 { heading(group.title) }
        ForEach(group.rows) { row in
          WebSeparator(color: line)
          ClientTableRow(row: row, open: open) { ClientName(row: row) }
        }
      }
    }
    .frame(width: Zoom.px(288)).frame(maxWidth: .infinity, alignment: .leading)
    .overlay {
      GeometryReader { room in
        let width = max(Zoom.px(128), room.size.width / CGFloat(max(1, environments.count)))
        ScrollView(.horizontal) {
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
              ForEach(environments) { environment in
                HStack(spacing: Zoom.px(6)) {
                  MachineIcon(kind: environment.machine, size: 14).foregroundStyle(Theme.mutedForeground)
                  Text(environment.label).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
                }
                .padding(.horizontal, Zoom.px(8)).frame(width: width, height: Zoom.px(40), alignment: .leading)
                .webTooltip(environment.label, describes: false)
              }
            }
            ForEach(groups, id: \.title) { group in
              if groups.count > 1 { heading(nil) }
              ForEach(group.rows) { row in
                WebSeparator(color: line)
                ClientTableRow(row: row, open: open) {
                  HStack(spacing: 0) {
                    ForEach(environments) { environment in
                      ClientState(row: row, state: row.states[environment.id] ?? .none).padding(.horizontal, Zoom.px(8))
                        .frame(width: width, alignment: .leading)
                    }
                  }
                }
              }
            }
          }
        }
        .scrollIndicators(.automatic).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      }
      .padding(.leading, Zoom.px(288))
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Clients")
  }

  private var line: Color { Theme.border }

  private func heading(_ title: String?) -> some View {
    VStack(spacing: 0) {
      WebSeparator(color: line)
      Text(title ?? " ").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
        .frame(maxWidth: .infinity, minHeight: Zoom.px(28), alignment: .leading).background(Theme.muted.opacity(0.2))
        .accessibilityHidden(title == nil)
    }
  }
}

/// Half of a row; both halves light up under the pointer.
private struct ClientTableRow<Content: View>: View {
  let row: AccessRow
  let open: (AccessRow) -> Void
  @ViewBuilder let content: Content
  private let hover = ClientTableHover.shared

  init(row: AccessRow, open: @escaping (AccessRow) -> Void, @ViewBuilder content: () -> Content) {
    (self.row, self.open, self.content) = (row, open, content())
  }

  var body: some View {
    Button { open(row) } label: {
      content
        .frame(maxWidth: .infinity, minHeight: Zoom.px(row.detail == nil ? 39 : 52), maxHeight: Zoom.px(row.detail == nil ? 39 : 52), alignment: .leading)
        .background(hover.row == row.id ? Theme.muted.opacity(0.5) : .clear).contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer()
    .onHover { hover.row = $0 ? row.id : hover.row == row.id ? nil : hover.row }
  }
}

@MainActor @Observable private final class ClientTableHover {
  static let shared = ClientTableHover()
  var row: String?
}

private struct ClientName: View {
  let row: AccessRow

  private var icon: Lucide {
    if row.kind == .link { return .link }
    return switch row.deviceType {
    case "desktop": .monitor
    case "mobile": .smartphone
    case "tablet": Lucide("tablet")
    case "bot": .bot
    default: .globe
    }
  }

  var body: some View {
    HStack(spacing: Zoom.px(10)) {
      Group { if let machine = row.machine { MachineIcon(kind: machine, size: 16) } else { Icon(icon, size: 16) } }
        .foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(row.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        if let detail = row.detail {
          Text(detail).textStyle(.xs).foregroundStyle(row.kind == .request ? Theme.warningForeground : Theme.mutedForeground).lineLimit(1)
        }
      }
    }
    .padding(.horizontal, Zoom.px(16))
  }
}

private struct ClientState: View {
  let row: AccessRow
  let state: AccessState

  var body: some View {
    switch state {
    case .none:
      Text("–").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.6)).accessibilityLabel(state.label)
    case .now:
      HStack(spacing: Zoom.px(6)) {
        Circle().fill(Theme.success).frame(width: Zoom.px(6), height: Zoom.px(6)).accessibilityHidden(true)
        Text(state.label).textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
      }
    default:
      Text(state.label).textStyle(.xs).foregroundStyle(state == .waiting ? Theme.warningForeground : Theme.mutedForeground).lineLimit(1)
    }
  }
}

// MARK: - One client

/// What each environment says about a client (`ClientDetails`), or a pairing link to share.
private struct AccessRowDetails: View {
  let state: AppState
  let access: AccessModel
  let environments: [AccessEnvironment]
  let rows: [AccessRow]
  let deviceKey: String?
  let id: String
  @State private var seen: AccessRow?
  @State private var step: RevokeStep?
  /// The revoke takes away the last place, so the dialog closes with it.
  @State private var last = false
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let listed = rows.first { $0.id == id }
    let row = AccessClients.withUnanswered(listed, seen: seen, environments)
    Group {
      if let row {
        if row.kind == .link { PairingLinkDialog(state: state, access: access, row: row) } else { details(row) }
      } else {
        WebDialog(
          seen?.name ?? "Client",
          description: id.hasPrefix("link:")
            ? "This pairing link has been used, revoked, or has expired." : "This client isn't listed by any connected environment.",
          panel: { EmptyView() })
      }
    }
    .onChange(of: row, initial: true) { _, row in if let row { seen = row } }
    .revokeDialog($step) { if last { dismiss() } }
  }

  private func details(_ row: AccessRow) -> some View {
    let revocation = AccessClients.revocation(row, environments, deviceKey: deviceKey)
    let several = revocation.map { $0.targets.count > 1 } ?? false
    let description = row.kind == .sessions && row.places.count > 1 ? "Separate sessions with the same name" : "What each environment says about this client"
    return Group {
      if several, let revocation {
        WebDialog(row.name, description: description) { places(row, revocation) } footer: {
          WebButton("Revoke on \(revocation.targets.count) environments", variant: .destructiveOutline) {
            ask(AccessRevoker(state: state).device(revocation, row), last: revocation.targets.count == row.places.count)
          }
        }
      } else {
        WebDialog(row.name, description: description) { places(row, revocation) }
      }
    }
  }

  @ViewBuilder private func places(_ row: AccessRow, _ revocation: AccessClients.DeviceRevocation?) -> some View {
    SettingsCard {
      ForEach(row.places) { place in
        PlaceRow(place: place, kind: row.kind, revoke: revoke(place, row, revocation))
      }
    }
    if let note = AccessClients.pageNote(row, revocation) {
      Text(note).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
    }
  }

  private func revoke(_ place: AccessPlace, _ row: AccessRow, _ revocation: AccessClients.DeviceRevocation?) -> (() -> Void)? {
    let revoker = AccessRevoker(state: state)
    if row.kind == .sessions || row.kind == .device && revocation == nil {
      guard place.environment.canWrite, !place.isUnanswered, !place.sessions.isEmpty else { return nil }
      return { ask(revoker.session(place, deviceKey: deviceKey), last: row.places.count == 1) }
    }
    guard let revocation, revocation.targets.contains(where: { $0.id == place.environment.id }) else { return nil }
    return { ask(revoker.device(revocation.only(place.environment), row), last: row.places.count == 1) }
  }

  private func ask(_ step: RevokeStep, last: Bool) { (self.last, self.step) = (last, step) }
}

private struct PlaceRow: View {
  let place: AccessPlace
  let kind: AccessRow.Kind
  let revoke: (() -> Void)?

  var body: some View {
    let details = place.details(kind, date: accessDate)
    HStack(spacing: Zoom.px(12)) {
      MachineIcon(kind: place.environment.machine, size: 16).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(place.environment.label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        HStack(spacing: 0) {
          Text(details).fixedSize(horizontal: false, vertical: true)
          if !place.scopes.isEmpty {
            Text(details.isEmpty ? "" : " · ")
            AccessScopeSummary(scopes: place.scopes)
          }
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(place.label(.now)).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize()
      if let revoke {
        WebButton("Revoke", variant: .destructiveOutline, size: .xs, action: revoke).accessibilityLabel("Revoke on \(place.environment.label)")
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }
}

/// "17 scopes", listed under the pointer.
struct AccessScopeSummary: View {
  let scopes: [String]

  var body: some View {
    Text(AccessClients.scopeCount(scopes)).underline(color: Theme.border).fixedSize()
      .webTooltip(align: .start) {
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text("Granted scopes").textStyle(.xs, .medium).padding(.bottom, Zoom.px(2))
          ForEach(scopes, id: \.self) { Text($0).textStyle(.xs, mono: true).opacity(0.85) }
        }
      }
  }
}

// MARK: - T3 Connect devices (ConnectDeviceApprovalSettings.tsx)

private struct ConnectDevicesSection: View {
  let model: AppModel
  let access: AccessModel
  let environment: AccessEnvironment?
  @State private var busy: String?

  var body: some View {
    let requests = environment?.lists?.requests ?? []
    if !requests.isEmpty, let environment {
      SettingsSection("T3 Connect devices") {
        ForEach(requests, id: \.id) { request in
          HStack(spacing: Zoom.px(12)) {
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              HStack(spacing: 0) {
                Text("Waiting for approval · ").textStyle(.sm, .medium)
                Text(request.request?["verificationCode"]?.string ?? "").textStyle(.sm, .medium, mono: true)
              }
              .foregroundStyle(Theme.foreground)
              Text("\(AccessClients.describe(request.request?["client"])). Approve only if the device in front of you shows this code.")
                .textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            WebButton("Deny", variant: .destructiveOutline, size: .xs) {
              post(request.id, "/api/auth/pairing-links/revoke", ["id": .string(request.id)], "Could not deny the device")
            }
            .disabled(!environment.canWrite || busy == request.id)
            WebButton(busy == request.id ? "Saving…" : "Approve", size: .xs) {
              post(request.id, "/api/auth/connect-devices/approve", ["pairingLinkId": .string(request.id)], "Could not approve the device")
            }
            .disabled(!environment.canWrite || busy == request.id)
          }
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        }
      }
    }
  }

  private func post(_ id: String, _ path: String, _ body: JSON, _ failure: String) {
    busy = id
    Task {
      await model.accessPost(path, body, failure: failure, fallback: "An error occurred.")
      busy = nil
    }
  }
}

extension AppModel {
  /// A write to the environment's access API that answers with a toast when it fails.
  @discardableResult func accessPost(_ path: String, _ body: JSON, failure title: String, fallback: String) async -> JSON? {
    do {
      guard let connection = viewConnection else { throw CancellationError() }
      return try await connection.post(path, body: body)
    } catch {
      WebToasts.show(.error, title, description: setupErrorMessage(error, fallback: fallback), stacked: true)
      return nil
    }
  }
}

// MARK: - Shared threads (SharedThreadsSettings.tsx)

private struct SharedThreadsSection: View {
  let model: AppModel
  @State private var shares: [JSON] = []
  @State private var stopping: String?
  @State private var error: String?

  var body: some View {
    // A task on nothing never runs.
    VStack(spacing: 0) {
      if error != nil || !shares.isEmpty {
        SettingsSection("Shared threads") {
          if let error {
            Text(error).textStyle(.sm, .medium).foregroundStyle(Theme.destructive).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
          } else {
            ForEach(shares, id: \.shareId) { share in row(share) }
          }
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.bottom, error == nil && shares.isEmpty ? -Zoom.px(32) : 0)
    .task { await load() }
  }

  private func row(_ share: JSON) -> some View {
    let thread = share["threadId"]?.string ?? ""
    return HStack(spacing: Zoom.px(32)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Button { model.open(threadId: thread); SettingsModel.shared.close() } label: {
          Text(share["title"]?.string ?? "").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        }
        .buttonStyle(.webInline())
        Text(share["guestName"]?.string.map { "\($0) is a guest" } ?? "Guest link active").textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebButton("Stop sharing", variant: .destructiveOutline, size: .xs, loading: stopping == share.shareId) { stop(thread, share.shareId) }
        .disabled(stopping != nil || !SessionAccess.shared.allows("orchestration:operate", on: model))
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private func load() async {
    do {
      shares = try await model.setupCall("guestShare.list", [:])["shares"]?.array ?? []
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "The environment request failed.") }
    }
  }

  private func stop(_ thread: String, _ share: String) {
    stopping = share
    Task {
      await model.settingsCall(
        "orchestration.dispatchCommand", AccessPayload.stopSharing(threadId: thread, shareId: share, commandId: UUID().uuidString.lowercased()),
        failure: "Could not stop sharing", fallback: "Try again.")
      await load()
      stopping = nil
    }
  }
}

extension JSON {
  fileprivate var shareId: String { self["shareId"]?.string ?? "" }
}

// MARK: - Settings on every environment (AccessSettingsSection.tsx)

private struct AccessSwitchesSection: View {
  let state: AppState
  let access: AccessModel
  let models: [AppModel]
  @State private var showsPermissions = false

  /// One environment's value for a switch, and why this client can't change it there.
  struct Target {
    let model: AppModel
    let on: Bool
    var blocked: String?
  }

  private var online: [AppModel] { models.filter { $0.phase == .live } }

  var body: some View {
    let online = online
    if !online.isEmpty {
      SettingsSection("Settings", description: "A change applies to every environment that is connected and allows it.") {
        AccessSwitch(
          title: "Require approval for new devices",
          description: "Devices that sign in to your T3 Connect account wait until someone already connected approves them.",
          targets: approval(online), state: state) { on, model in await setting("requireConnectDeviceApproval", on, model) }
        AccessSwitch(
          title: "Preview tunnel",
          description: "Lets other devices open an environment's local servers. Off: browser tabs stream from it instead.",
          targets: preview(online), state: state) { on, model in await setting("enablePreviewTunnel", on, model) }
        AccessSwitch(
          title: "Hold webhooks while offline",
          description: "Keeps webhook requests for up to 24 hours while an environment is offline, then delivers them.",
          targets: webhooks(online), state: state) { on, model in await access.setHoldsWebhooks(on, model) }
        ForEach(online.filter { problem($0) != nil }, id: \.key) { model in
          SettingsRow("Tunnel not working", description: state.label(model)) { ConnectProblem(reachability: problem(model) ?? .null) } control: {}
        }
        ForEach(online.filter { access.connectFailures[$0.key] != nil }, id: \.key) { model in
          SettingsRow("Couldn't check T3 Connect", description: state.label(model)) {
            Text(access.connectFailures[model.key] ?? "").foregroundStyle(Theme.destructive)
          } control: {
            let checking = access.checkingConnect.contains(model.key)
            WebButton(checking ? "Checking…" : "Try again", variant: .outline, size: .xs) { Task { await access.loadConnect(model) } }.disabled(checking)
          }
        }
        SettingsRow("Your permissions", description: summary(online)) {
          WebButton("Show", variant: .outline, size: .sm) { showsPermissions = true }
        }
      }
      .task(id: online.map { "\($0.key) \(SessionAccess.shared.holds("relay:read", on: $0))" }) {
        for model in online { await access.loadConnect(model) }
      }
      .webDialog(isPresented: $showsPermissions, width: 672) {
        WebDialog("Your permissions", description: "What this client may do on each environment.") { PermissionsTable(models: online, state: state) }
      }
    }
  }

  private func problem(_ model: AppModel) -> JSON? {
    guard access.tunnelActive(model), let found = access.connect[model.key]?["reachability"], found["status"]?.string == "unreachable" else { return nil }
    return found
  }

  private func summary(_ models: [AppModel]) -> String {
    let granted = models.compactMap { SessionAccess.shared.granted(on: $0) }
    guard let first = granted.first else { return "Checking…" }
    return granted.allSatisfy { $0 == first } ? AccessClients.permissions(first) : "Mixed"
  }

  private func denied(_ model: AppModel) -> String? { SessionAccess.shared.allows("access:write", on: model) ? nil : "You don't have permission" }

  private func approval(_ models: [AppModel]) -> [Target] {
    models.compactMap { model in
      guard access.tunnelActive(model), let on = model.serverSettings["requireConnectDeviceApproval"]?.bool else { return nil }
      return Target(model: model, on: on, blocked: model.connectDenial ?? model.managedReason("requireConnectDeviceApproval") ?? denied(model))
    }
  }

  private func preview(_ models: [AppModel]) -> [Target] {
    models.filter { $0.capabilities["previewTunnelSetting"]?.bool == true }.map { model in
      Target(model: model, on: model.allowsPreviewTunnel, blocked: model.previewTunnelDenial ?? denied(model))
    }
  }

  private func webhooks(_ models: [AppModel]) -> [Target] {
    models.compactMap { model in
      access.holdsWebhooks(model).map { on in
        Target(
          model: model, on: on,
          blocked: model.connectDenial ?? (SessionAccess.shared.holds("relay:write", on: model) ? nil : "You don't have permission"))
      }
    }
  }

  private func setting(_ key: String, _ on: Bool, _ model: AppModel) async -> String? {
    if await model.updateSettings(SettingsPatch.set(key, .bool(on))) { return nil }
    defer { model.actionError = nil }
    return model.actionError ?? "The environment request failed."
  }
}

/// One switch for several environments (`scopedSwitch`): off while they differ, so the first press turns it on everywhere.
private struct AccessSwitch: View {
  let title: String
  let description: String
  let targets: [AccessSwitchesSection.Target]
  let state: AppState
  /// Nil when it is saved, else why not.
  let save: (Bool, AppModel) async -> String?
  @State private var saving = false

  init(
    title: String, description: String, targets: [AccessSwitchesSection.Target], state: AppState, save: @escaping (Bool, AppModel) async -> String?
  ) {
    (self.title, self.description, self.targets, self.state, self.save) = (title, description, targets, state, save)
  }

  var body: some View {
    if !targets.isEmpty {
      let movable = targets.filter { $0.blocked == nil }
      let shown = movable.isEmpty ? targets : movable
      let mixed = Set(movable.map(\.on)).count > 1
      SettingsRow(title, description: description) {
        if let note = note(movable, mixed) { Text(note) }
      } control: {
        WebSwitch(isOn: Binding(get: { !mixed && shown.allSatisfy(\.on) }, set: { change($0, movable) }), label: title, mixed: mixed)
          .disabled(movable.isEmpty || saving)
      }
    }
  }

  private func note(_ movable: [AccessSwitchesSection.Target], _ mixed: Bool) -> String? {
    if mixed {
      let (on, off) = (movable.filter(\.on), movable.filter { !$0.on })
      if off.count == 1 { return "Mixed · off on \(state.label(off[0].model))" }
      return on.count == 1 ? "Mixed · on for \(state.label(on[0].model))" : "Mixed · on for \(on.count) of \(movable.count)"
    }
    let stuck = targets.filter { $0.blocked != nil }
    guard !stuck.isEmpty else { return nil }
    if movable.isEmpty, Set(stuck.compactMap(\.blocked)).count == 1, Set(targets.map(\.on)).count == 1 { return stuck[0].blocked }
    return stuck.map { "\(state.label($0.model)): \($0.blocked ?? "")" }.joined(separator: "\n")
  }

  private func change(_ on: Bool, _ targets: [AccessSwitchesSection.Target]) { write(on, targets.filter { $0.on != on }.map(\.model)) }

  /// `environmentWriteFailure`
  private func write(_ on: Bool, _ models: [AppModel]) {
    saving = true
    Task {
      var failed: [(model: AppModel, reason: String)] = []
      for model in models { if let reason = await save(on, model) { failed.append((model, reason)) } }
      saving = false
      guard !failed.isEmpty else { return }
      let saved = models.filter { model in !failed.contains { $0.model === model } }
      let alone = saved.isEmpty && failed.count == 1
      let again = failed.map(\.model)
      WebToasts.show(
        .error, alone ? "The settings could not be saved." : "Not saved on \(failed.count) environment\(failed.count == 1 ? "" : "s")",
        description: alone
          ? failed[0].reason
          : (failed.map { "\(state.label($0.model)): \($0.reason)" } + (saved.isEmpty ? [] : ["Saved on: \(saved.map(state.label).joined(separator: ", "))"]))
            .joined(separator: "\n"),
        actions: [.init("Try again") { write(on, again) }], stacked: true)
    }
  }
}

private struct PermissionsTable: View {
  let models: [AppModel]
  let state: AppState

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
      GridRow {
        cell(Text("Permission").textStyle(.xs, .medium), height: 40)
        ForEach(models, id: \.key) { cell(Text(state.label($0)).textStyle(.xs, .medium), height: 40) }
      }
      .foregroundStyle(Theme.foreground)
      ForEach(PairingScopes.options) { option in
        WebSeparator()
        GridRow {
          cell(Text(option.title).textStyle(.xs))
          ForEach(models, id: \.key) { model in
            let granted = SessionAccess.shared.granted(on: model)
            cell(Text(granted.map { $0.contains(option.id) ? "Allowed" : "Not granted" } ?? "Checking…").textStyle(.xs))
          }
        }
        .foregroundStyle(Theme.foreground)
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Your permissions")
  }

  private func cell(_ text: some View, height: CGFloat = 32) -> some View {
    text.lineLimit(1).padding(.horizontal, Zoom.px(8)).frame(maxWidth: .infinity, minHeight: Zoom.px(height), alignment: .leading)
  }
}

/// Why other devices can't get through a tunnel, how to fix it, and where to read more.
struct ConnectProblem: View {
  let reachability: JSON

  /// `connectReachabilityHelpUrl`
  private var help: String {
    let section = switch reachability["cause"]?.string {
    case "not_linked": "sign-in-account-or-link-problems"
    case "edge_unreachable": "port-7844-is-blocked-on-the-host"
    case "origin_unreachable", "unexpected_response": "the-tunnel-works-but-t3-code-does-not-answer"
    case "dns_failed", "timeout": "the-t3-connect-address-does-not-resolve-or-answer"
    default: "the-hosts-tunnel-is-offline"
    }
    return "https://github.com/pingdotgg/t3code/blob/main/docs/user/t3-connect-troubleshooting.md#\(section)"
  }

  var body: some View {
    let text = [reachability["reason"]?.string, reachability["hint"]?.string, reachability["fix"]?.string.map { "Fix: \($0)" }]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    var link = AttributedString("More info")
    link.link = URL(string: help)
    link.underlineStyle = .single
    link.foregroundColor = Theme.destructive
    return Text("\(text) \(Text(link))").foregroundStyle(Theme.destructive)
  }
}
