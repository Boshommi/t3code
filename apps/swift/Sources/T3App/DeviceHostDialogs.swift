import SwiftUI
import T3Core

/// deviceHostConnectionChecks.ts: whether an environment reaches an SSH device host.
enum DeviceHostCheck {
  case pending, local, connected([JSON]), failed(String)

  /// Asks every environment at once; `report` gets each answer as it comes.
  @MainActor static func run(
    _ host: JSON, on models: [AppModel], label: (AppModel) -> String, report: @escaping @MainActor (String, DeviceHostCheck) -> Void
  ) async -> [(label: String, check: DeviceHostCheck)] {
    let checks = models.map { model in
      report(model.key, .pending)
      return (
        label(model),
        Task { @MainActor in
          let check = await ask(host, model)
          report(model.key, check)
          return check
        }
      )
    }
    var results: [(label: String, check: DeviceHostCheck)] = []
    for (label, task) in checks { results.append((label, await task.value)) }
    return results
  }

  @MainActor private static func ask(_ host: JSON, _ model: AppModel) async -> DeviceHostCheck {
    guard model.phase == .live else { return .failed("Environment disconnected") }
    guard SessionAccess.shared.allows("settings:write", on: model) else { return .failed("This connection cannot test device hosts.") }
    do {
      let summary = try await model.setupCall("device.testHost", host)
      return summary.hostKind == "local" ? .local : .connected(summary["platforms"]?.array ?? [])
    } catch { return .failed(setupErrorMessage(error, fallback: "Could not connect.")) }
  }
}

/// DeviceHostEditor.tsx.
struct SshHostDialog: View {
  let models: [AppModel]
  let label: (AppModel) -> String
  let host: JSON
  let isNew: Bool
  /// Someone else removed the host; saving would add it back.
  let removed: Bool
  let busy: Bool
  let save: (JSON) -> Void
  @State private var name: String
  @State private var target: String
  @State private var identityFile: String
  @State private var port: String
  @State private var options: Bool
  /// The answers for the connection they were asked about.
  @State private var checks: (connection: JSON, results: [String: DeviceHostCheck])?
  @State private var expanded: Bool?

  init(
    models: [AppModel], label: @escaping (AppModel) -> String, host: JSON, isNew: Bool, removed: Bool, busy: Bool, save: @escaping (JSON) -> Void
  ) {
    (self.models, self.label, self.host, self.isNew, self.removed, self.busy, self.save) = (models, label, host, isNew, removed, busy, save)
    _name = State(initialValue: host["label"]?.string ?? "")
    _target = State(initialValue: host["target"]?.string ?? "")
    _identityFile = State(initialValue: host["identityFile"]?.string ?? "")
    _port = State(initialValue: host["port"]?.int.map(String.init) ?? "")
    _options = State(initialValue: host["port"]?.int != nil || host["identityFile"]?.string != nil)
  }

  var body: some View {
    let draft = DeviceSources.ssh(id: host.hostId, label: name, target: target, identityFile: identityFile, port: port)
    let results = draft.flatMap { draft in checks.flatMap { DeviceSources.isSame($0.connection, draft) ? $0.results : nil } }
    let checking = results?.values.contains { if case .pending = $0 { true } else { false } } ?? false
    let canSave = draft != nil && !SettingsPatch.trimmed(name).isEmpty && !busy && !checking && !removed
    WebDialog(
      isNew ? "Add device host" : "Edit device host",
      description: (models.count == 1 ? "Connect from \(label(models[0]))." : "Connect from \(models.count) selected environments.")
        + " Hosts on the same machine are skipped.", showsClose: !busy
    ) {
      WebFormField(title: "Name") { WebInput("Mac mini", text: $name).webAutoFocus() }.disabled(busy)
      WebFormField(title: "SSH target") { WebInput("user@host or SSH alias", text: $target) }.disabled(busy)
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        DeviceDisclosure(title: "SSH options", isOpen: $options)
        if options {
          HStack(alignment: .top, spacing: Zoom.px(12)) {
            WebFormField(title: "Identity file") { WebInput("SSH config default", text: $identityFile) }
            WebFormField(title: "Port") { WebInput("Default", text: $port) }.frame(width: Zoom.px(112))
          }
          .disabled(busy)
          Text("Optional. Resolved separately on each environment.").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, -Zoom.px(4))
        }
      }
      checkBox(draft, results, checking)
      if removed { FieldProblem("This device host no longer exists.") }
    } footer: {
      WebDialogClose("Cancel", variant: .ghost).disabled(busy)
      WebDialogAction("Save host", loading: busy) { if canSave, let draft { save(draft) } }.disabled(!canSave)
    }
  }

  private func checkBox(_ draft: JSON?, _ results: [String: DeviceHostCheck]?, _ checking: Bool) -> some View {
    let failed = results?.values.count { if case .failed = $0 { true } else { false } } ?? 0
    let open = results != nil && (models.count == 1 || expanded ?? (failed > 0))
    let summary =
      checking
      ? "Checking environments…"
      : results == nil ? "Check access before saving" : failed > 0 ? "\(failed) of \(models.count) failed" : "Connection checks passed"
    return VStack(spacing: 0) {
      HStack(spacing: Zoom.px(12)) {
        if models.count == 1 {
          Text(summary).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        } else {
          Button { expanded = !open } label: {
            Text(summary).textStyle(.xs)
            if results != nil { Icon(.chevronDown, size: 12).rotationEffect(.degrees(open ? 180 : 0)) }
          }
          .buttonStyle(.webInline(.muted)).disabled(results == nil).accessibilityLabel("\(summary). Per-machine results")
        }
        Spacer(minLength: 0)
        WebButton("Test connection", variant: .outline, size: .sm, loading: checking) { if let draft { test(draft) } }
          .disabled(busy || checking || draft == nil)
      }
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
      if open, let results {
        WebSeparator(color: Theme.border.opacity(0.6))
        ForEach(models, id: \.key) { model in
          if let check = results[model.key] {
            if model.key != models.first?.key { WebSeparator(color: Theme.border.opacity(0.4)) }
            DeviceCheckRow(label: label(model), check: check)
          }
        }
      }
    }
    .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth) }
  }

  private func test(_ draft: JSON) {
    (checks, expanded) = ((draft, [:]), nil)
    Task {
      _ = await DeviceHostCheck.run(draft, on: models, label: label) { key, check in
        if let connection = checks?.connection, DeviceSources.isSame(connection, draft) { checks?.results[key] = check }
      }
    }
  }
}

/// `<details>`: a line that shows what is under it.
private struct DeviceDisclosure: View {
  let title: String
  @Binding var isOpen: Bool
  var style = TextStyle.sm

  var body: some View {
    Button { isOpen.toggle() } label: {
      HStack(spacing: Zoom.px(4)) {
        Icon(.chevronRight, size: 12).rotationEffect(.degrees(isOpen ? 90 : 0))
        Text(title).textStyle(style)
      }
      .foregroundStyle(Theme.mutedForeground).contentShape(Rectangle())
    }
    .buttonStyle(.webBare).accessibilityValue(isOpen ? "Expanded" : "Collapsed")
  }
}

private struct DeviceCheckRow: View {
  let label: String
  let check: DeviceHostCheck
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(12)) {
        Text(label).textStyle(.xs, .medium).lineLimit(1)
        Spacer(minLength: 0)
        HStack(spacing: Zoom.px(6)) {
          switch check {
          case .pending:
            WebSpinner(size: 12)
            Text("Checking…")
          case .local:
            Icon(.monitor, size: 12)
            Text("Already available locally")
          case .connected:
            Icon(.check, size: 12)
            Text("Connected")
          case .failed:
            Icon(.x, size: 12)
            Text("Failed")
          }
        }
        .textStyle(.xs).foregroundStyle(isFailed ? Theme.destructive : Theme.mutedForeground).fixedSize()
      }
      switch check {
      case .connected(let platforms):
        HStack(spacing: Zoom.px(16)) {
          ForEach(platforms, id: \.self) { platform in
            let available = platform["available"]?.bool == true
            let name = platform["platform"]?.string == "ios" ? "iOS" : "Android"
            HStack(spacing: Zoom.px(4)) {
              Icon(available ? .check : .minus, size: 12)
              Text("\(name) \(available ? "available" : "unavailable")").textStyle(.xs)
            }
            .webTooltip(platform["reason"]?.string ?? "\(name) available")
          }
        }
        .foregroundStyle(Theme.mutedForeground)
      case .failed(let error):
        DeviceDisclosure(title: "Show error", isOpen: $open, style: .xs)
        if open {
          WebHugHeight(limit: Zoom.px(128)) {
            ScrollView {
              Text(error).textStyle(.xs).foregroundStyle(Theme.mutedForeground).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      default: EmptyView()
      }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
  }

  private var isFailed: Bool { if case .failed = check { true } else { false } }
}

/// EasDeviceHostEditor.tsx.
struct ExpoHostDialog: View {
  /// Checks the Expo account.
  let model: AppModel
  let host: JSON
  let isNew: Bool
  let removed: Bool
  let busy: Bool
  let save: (JSON) -> Void
  @State private var name: String
  @State private var token: SecretDraft
  @State private var appId: String
  @State private var limits: [String: String]
  @State private var account: Account = .checking
  /// An answer counts only for the credential it was asked about.
  @State private var asked = 0

  private enum Account { case idle, checking, signedIn(JSON), failed(String) }

  init(model: AppModel, host: JSON, isNew: Bool, removed: Bool, busy: Bool, save: @escaping (JSON) -> Void) {
    (self.model, self.host, self.isNew, self.removed, self.busy, self.save) = (model, host, isNew, removed, busy, save)
    _name = State(initialValue: host["label"]?.string ?? "")
    _token = State(initialValue: Self.saved(host) == nil ? .cleared : .saved)
    _appId = State(initialValue: host["appId"]?.string ?? "")
    _limits = State(initialValue: DeviceLimit.texts(host, ["maxConcurrentSessions", "maxSessionMinutes", "idleMinutes"]))
  }

  private static func saved(_ host: JSON) -> JSON? { host["accessToken"].flatMap { $0 == "" ? nil : $0 } }

  private var next: JSON {
    let secret: JSON =
      switch token {
      case .saved: Self.saved(host) ?? ""
      case .new(let value): value
      case .cleared, .invalid: ""
      }
    return DeviceLimit.apply(limits, to: host).setting("label", .string(SettingsPatch.trimmed(name))).setting("accessToken", secret)
      .setting("appId", appId.isEmpty ? nil : .string(appId))
  }

  var body: some View {
    let next = next
    let problem = token == .invalid ? "Enter a valid secret reference." : DeviceSources.expoProblem(next)
    let canSave = problem == nil && !busy && !removed
    let apps: [JSON] = if case .signedIn(let account) = account { account["apps"]?.array ?? [] } else { [] }
    WebDialog(
      isNew ? "Add Expo host" : "Edit Expo host",
      description:
        "The environment's server signs in to Expo and starts the sessions. Without a token here it uses EXPO_TOKEN, then its eas login.",
      showsClose: !busy
    ) {
      WebFormField(title: "Name") { WebInput(text: $name).webAutoFocus() }.disabled(busy)
      WebFormField(title: "Expo access token") {
        SecretSourceField(model: model, title: "Expo access token", placeholder: "Optional", saved: host["accessToken"], draft: $token)
      }
      .disabled(busy)
      accountBox
      WebFormField(
        title: "Expo project",
        note:
          "Sessions bill the project's Expo account. \"From the thread's project\" reads extra.eas.projectId from the project's app config."
      ) {
        WebSelect(
          "Expo project", selection: $appId,
          options: [WebOption("", "From the thread's project")] + (appId.isEmpty || apps.contains { $0.hostId == appId } ? [] : [WebOption(appId, appId)])
            + apps.map { WebOption($0.hostId, $0["fullName"]?.string ?? $0.hostId) }, size: .sm, fill: true)
      }
      .disabled(busy)
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        DeviceLimit(title: "Sessions at once", field: "maxConcurrentSessions", limits: $limits)
        DeviceLimit(title: "Session minutes", field: "maxSessionMinutes", limits: $limits)
        DeviceLimit(title: "Idle minutes", field: "idleMinutes", limits: $limits)
      }
      .disabled(busy)
      Text(
        "Expo Simulators needs a paid Expo account. A session runs for up to 115 minutes and stops early when it is idle for the idle minutes, so idle minutes must be less than session minutes."
          + (isNew ? "" : " Saving restarts this host and stops its running sessions.")
      )
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if let problem { FieldProblem(problem) }
      if removed { FieldProblem("This device host no longer exists.") }
    } footer: {
      WebDialogClose("Cancel", variant: .ghost).disabled(busy)
      WebDialogAction("Save host", loading: busy) { if canSave { save(next) } }.disabled(!canSave)
    }
    .onChange(of: token) { (asked, account) = (asked + 1, .idle) }
    // Checking on open names the saved project and shows a rejected credential before anything changes.
    .task { await check() }
  }

  private var accountBox: some View {
    let checking = if case .checking = account { true } else { false }
    let text =
      switch account {
      case .idle: "Check the Expo account before choosing a project."
      case .checking: "Checking the Expo account…"
      case .failed(let error): error
      case .signedIn(let account):
        "Signed in as \(account["signedInAs"]?.string ?? "") with "
          + (["settings": "the access token saved here.", "env": "EXPO_TOKEN on the server."][account["credentialSource"]?.string ?? ""]
            ?? "the server's eas login.")
      }
    return HStack(spacing: Zoom.px(12)) {
      Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
      WebButton("Check account", variant: .outline, size: .sm, loading: checking) { Task { await check() } }
        .disabled(busy || checking || token == .invalid)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
    .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth) }
  }

  private func check() async {
    asked += 1
    let run = asked
    account = .checking
    // A cleared token goes as empty, so the check doesn't fall back to the saved one.
    let value: JSON? =
      switch token {
      case .saved: nil
      case .new(let value): value
      case .cleared, .invalid: ""
      }
    let answer: Account
    do {
      answer = .signedIn(try await model.setupCall("device.easAccount", DeviceSources.expoAccount(hostId: token == .saved && !isNew ? host.hostId : nil, token: value)))
    } catch { answer = .failed(setupErrorMessage(error, fallback: "Could not check the Expo account.")) }
    if run == asked { account = answer }
  }
}

/// SimlockDeviceHostEditor.tsx: the shared fields once, then one agent token for each environment.
struct SimlockHostDialog: View {
  let models: [AppModel]
  let label: (AppModel) -> String
  let host: JSON
  let isNew: Bool
  let busy: Bool
  let save: (JSON, [String: JSON]) -> Void
  @State private var name: String
  @State private var gateway: String
  @State private var typedGateway = false
  @State private var tokens: [String: SecretDraft]
  @State private var limits: [String: String]

  init(models: [AppModel], label: @escaping (AppModel) -> String, host: JSON, isNew: Bool, busy: Bool, save: @escaping (JSON, [String: JSON]) -> Void) {
    (self.models, self.label, self.host, self.isNew, self.busy, self.save) = (models, label, host, isNew, busy, save)
    _name = State(initialValue: host["label"]?.string ?? "")
    _gateway = State(initialValue: host["gatewayUrl"]?.string ?? "")
    _tokens = State(initialValue: Dictionary(uniqueKeysWithValues: models.map { ($0.key, Self.saved(host, $0) == "" ? .cleared : .saved) }))
    _limits = State(initialValue: DeviceLimit.texts(host, ["maxLeases", "maxLeaseMinutes"]))
  }

  private static func saved(_ host: JSON, _ model: AppModel) -> JSON {
    model.serverSettings["simlockDeviceHosts"]?.array?.first { $0.hostId == host.hostId }?["agentToken"] ?? ""
  }

  var body: some View {
    let next = DeviceLimit.apply(limits, to: host).setting("label", .string(SettingsPatch.trimmed(name)))
      .setting("gatewayUrl", .string(SettingsPatch.trimmed(gateway)))
    let shared = DeviceSources.simlockProblem(next)
    let problem = shared ?? (tokens.values.contains(.invalid) ? "Enter a valid secret reference." : nil)
    let canSave = problem == nil && !busy
    let several = models.count > 1
    WebDialog(
      isNew ? "Add Simlock host" : "Edit Simlock host",
      description: several
        ? "Each selected environment's server leases devices from your Simlock gateway with its own agent token, and releases them when they close."
        : "The environment's server leases devices from your Simlock gateway and releases them when they close.", showsClose: !busy
    ) {
      WebFormField(title: "Name") { WebInput(text: $name).webAutoFocus() }.disabled(busy)
      WebFormField(title: "Gateway URL") {
        WebInput(
          "https://gateway.example.ts.net:4700",
          text: Binding { gateway } set: {
            if $0 != gateway { typedGateway = true }
            gateway = $0
          })
      }
      .disabled(busy)
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        ForEach(models, id: \.key) { model in
          SimlockTokenField(
            model: model, title: several ? "Agent token · \(label(model))" : "Agent token", hostId: isNew ? nil : host.hostId,
            gateway: shared == nil ? next["gatewayUrl"]?.string : nil, saved: Self.saved(host, model),
            token: Binding { tokens[model.key] ?? .cleared } set: { tokens[model.key] = $0 })
        }
        Text(
          inlineCode: "Leases, drives, and streams devices. Create one \(several ? "per environment " : "")with `simlock --gateway token create --role agent`, or leave it blank to add it later. A blank token uses the machine's `AGENT_DEVICE_DAEMON_AUTH_TOKEN` when its `AGENT_DEVICE_DAEMON_BASE_URL` is this gateway.",
          style: .xs
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .disabled(busy)
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        DeviceLimit(title: "Devices at once", field: "maxLeases", limits: $limits)
        DeviceLimit(title: "Lease minutes", field: "maxLeaseMinutes", limits: $limits)
      }
      .disabled(busy)
      Text("A lease ends after the lease minutes even while in use.\(isNew ? "" : " Saving restarts this host, which releases its devices.")")
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if let problem, !gateway.isEmpty { FieldProblem(problem) }
    } footer: {
      WebDialogClose("Cancel", variant: .ghost).disabled(busy)
      WebDialogAction("Save host", loading: busy) { if canSave { save(next, values) } }.disabled(!canSave)
    }
    .task { await findGateway() }
  }

  private var values: [String: JSON] {
    Dictionary(
      uniqueKeysWithValues: models.map { model in
        let value: JSON =
          switch tokens[model.key] {
          case .saved: Self.saved(host, model)
          case .new(.string(let text)): .string(SettingsPatch.trimmed(text))
          case .new(let reference): reference
          case .cleared, .invalid, nil: ""
          }
        return (model.key, value)
      })
  }

  /// A new host starts at the gateway an environment's agent-device already uses.
  private func findGateway() async {
    guard isNew else { return }
    for model in models {
      let found = try? await model.setupCall("device.simlockIdentity", DeviceSources.simlockIdentity())
      guard !typedGateway else { return }
      if let url = found?["gatewayUrl"]?.string, !url.isEmpty { return gateway = url }
    }
  }
}

private struct SimlockTokenField: View {
  let model: AppModel
  let title: String
  let hostId: String?
  /// Nil until the address can be asked.
  let gateway: String?
  let saved: JSON
  @Binding var token: SecretDraft
  @State private var status: (text: String, failed: Bool)?

  private struct Question: Equatable {
    let gateway: String?
    let token: SecretDraft
  }

  var body: some View {
    WebFormField(title: title) {
      SecretSourceField(model: model, title: "Agent token", saved: saved, draft: $token)
      if let status {
        Text(status.text).textStyle(.xs).foregroundStyle(status.failed && token != .cleared ? Theme.destructive : Theme.mutedForeground)
      }
    }
    .task(id: Question(gateway: gateway, token: token)) { await check() }
  }

  private func check() async {
    guard let gateway, token != .invalid else { return status = nil }
    // Not for every key pressed.
    try? await Task.sleep(for: .milliseconds(300))
    if Task.isCancelled { return }
    status = ("Checking…", false)
    let entered: JSON? = if case .new(let value) = token { value } else { nil }
    do {
      let identity = try await model.setupCall(
        "device.simlockIdentity", DeviceSources.simlockIdentity(gatewayUrl: gateway, hostId: token == .saved ? hostId : nil, token: entered))
      if Task.isCancelled { return }
      let name = identity["signedInAs"]?.string ?? ""
      status = (identity["tokenSource"]?.string == "env" ? "Using this machine's agent-device token (\(name))." : "Accepted as \(name).", false)
    } catch {
      if !Task.isCancelled { status = (setupErrorMessage(error, fallback: "Could not reach the gateway."), true) }
    }
  }
}

/// A number typed as text, so an empty field stays empty.
private struct DeviceLimit: View {
  let title: String
  let field: String
  @Binding var limits: [String: String]

  var body: some View {
    WebFormField(title: title) { WebInput(text: Binding { limits[field] ?? "" } set: { limits[field] = $0.filter(\.isNumber) }).accessibilityLabel(title) }
      .frame(maxWidth: .infinity)
  }

  static func texts(_ host: JSON, _ fields: [String]) -> [String: String] {
    Dictionary(uniqueKeysWithValues: fields.map { ($0, host[$0]?.int.map(String.init) ?? "") })
  }

  static func apply(_ limits: [String: String], to host: JSON) -> JSON {
    limits.reduce(host) { $0.setting($1.key, Int($1.value).map { .number(Double($0)) }) }
  }
}
