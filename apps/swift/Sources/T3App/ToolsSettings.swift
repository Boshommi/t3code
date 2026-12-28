import AppKit
import SwiftUI
import T3Core
import T3Net

/// Settings → Tools (ToolsSettingsPanel.tsx): the MCP servers every agent on
/// the environment gets, the servers one project adds, the ones agents load
/// from their own configs, and skills.
struct ToolsSettingsView: View {
  let model: AppModel
  /// The project scope; empty shows the environment's.
  let projectIds: [String]
  @State private var editing: McpServerSheet.Mode?
  @State private var reload = 0

  private var canManage: Bool { SessionAccess.shared.allows("providers:manage", on: model) }
  private var canWrite: Bool { canManage && SessionAccess.shared.allows("settings:write", on: model) }

  var body: some View {
    if model.serverSettings["mcpServers"] == nil {
      SettingsSection("MCP servers") {
        SettingsRow("Update required", description: "Update T3 Code on \(model.label) to manage its MCP servers.")
      }
    } else {
      failures
      ForEach(projectIds, id: \.self) { projectId in
        let own = Self.projectServers(model, projectId)
        if !own.isEmpty {
          McpServersSection(
            model: model, title: "This project's servers", note: "Only agents working in this project get these.",
            projectId: projectId, configs: own, canEdit: canWrite && model.capabilities["projectMcpServerEdits"]?.bool == true,
            reload: reload, edit: { editing = $0 }, header: { EmptyView() })
        }
      }
      McpServersSection(
        model: model, title: "MCP servers",
        note: projectIds.isEmpty ? nil : "These servers apply to the whole environment. Select All projects to change them.",
        projectId: nil, configs: model.serverSettings["mcpServers"]?.object ?? [:], canEdit: canWrite && projectIds.isEmpty,
        reload: reload, edit: { editing = $0 }
      ) {
        if canManage {
          SettingsGhostButton(icon: "plus", action: { editing = .add }) { Text("Add server") }
            .disabled(!canWrite || !projectIds.isEmpty)
        }
      }
      if canManage {
        AgentMcpServersSection(model: model, canEdit: canWrite && projectIds.isEmpty, reload: reload) { editing = $0 }
      }
      SkillsSection(model: model, canEdit: canWrite && projectIds.isEmpty, projectId: projectIds.first)
      SettingsErrorRow(model: model)
    }
    Color.clear.frame(height: 0)
      .onAppear { if Debug.settingsSheet("mcp-server") { editing = .add } }
      .sheet(item: $editing) { mode in
        McpServerSheet(model: model, mode: mode) {
          editing = nil
          reload += 1
        }
      }
  }

  /// Servers an agent couldn't start (`mcpServerFailures`).
  @ViewBuilder private var failures: some View {
    let off = Set((model.serverSettings["disabledAgentMcpServers"]?.array ?? []).compactMap(\.string))
    let failures = (model.config["providers"]?.array ?? []).filter { $0["enabled"]?.bool == true }.flatMap { provider in
      (provider["mcpStartupFailures"]?.array ?? []).filter { failure in
        !off.contains(failure["name"]?.string ?? "")
          && (projectIds.isEmpty || failure["projectId"]?.string.map(projectIds.contains) ?? true)
      }
      .map { (provider["displayName"]?.string ?? provider["driver"]?.string ?? "an agent", $0) }
    }
    if canManage, !failures.isEmpty {
      SettingsSection("Needs attention") {
        ForEach(failures.indices, id: \.self) { index in
          let (provider, failure) = failures[index]
          let name = failure["name"]?.string ?? ""
          let signIn = failure["signIn"].flatMap { $0.isNull ? nil : $0 }
          SettingsRow(name, description: signIn != nil ? "\(provider) needs a sign-in" : "Failed to start in \(provider)") {
            if let threadId = signIn?["threadId"]?.string { Button("Open thread") { model.open(threadId: threadId) }.controlSize(.small) }
            if failure["definedBy"]?.string == "agent", failure["canDisable"]?.bool == true {
              Button("Turn off") {
                Task { await model.updateSettings(SettingsPatch.set("setAgentMcpServerOff", ["name": .string(name), "off": true])) }
              }
              .controlSize(.small)
              .disabled(!canWrite)
            }
          }
        }
      }
    }
  }

  /// An entry without a transport only switches the environment's server.
  static func projectServers(_ model: AppModel, _ projectId: String) -> [String: JSON] {
    (model.serverSettings["projectSettingsOverrides"]?[projectId]?["mcpServers"]?.object ?? [:]).filter { $0.value["transport"] != nil }
  }
}

/// A data URL icon, or a symbol for a command or an address.
private struct McpServerIcon: View {
  let icon: String?
  let command: Bool

  var body: some View {
    if let icon, let comma = icon.firstIndex(of: ","), icon.hasPrefix("data:image/"), icon[..<comma].hasSuffix(";base64"),
      let data = Data(base64Encoded: String(icon[icon.index(after: comma)...])), let image = NSImage(data: data)
    {
      Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16)
    } else {
      Image(systemName: command ? "terminal" : "globe").foregroundStyle(Theme.mutedForeground).frame(width: 16, height: 16)
    }
  }
}

private struct McpServersSection<Header: View>: View {
  let model: AppModel
  let title: String
  let note: String?
  let projectId: String?
  let configs: [String: JSON]
  let canEdit: Bool
  let reload: Int
  let edit: (McpServerSheet.Mode) -> Void
  @ViewBuilder let header: Header
  /// `mcpGateway.servers`: each server's sign-in and icon.
  @State private var gateway: JSON?
  @State private var failed = false
  @State private var signingIn: String?
  @State private var removing: String?
  @State private var error: String?

  private var canManage: Bool { SessionAccess.shared.allows("providers:manage", on: model) }

  var body: some View {
    let servers = gateway?["servers"]?.array ?? []
    SettingsSection(title) {
      header
      if !configs.isEmpty { SettingsIconButton(icon: "arrow.clockwise", label: "Check again") { Task { await load() } } }
    } content: {
      if let note { Text(note).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 16).padding(.vertical, 10) }
      if configs.isEmpty {
        SettingsRow("No MCP servers", description: canEdit ? "Add one here, or from the servers your agents use below." : nil)
      }
      ForEach(configs.keys.sorted(), id: \.self) { name in
        row(name, config: configs[name] ?? .null, status: servers.first { $0["name"]?.string == name })
      }
      if failed, !configs.isEmpty { SettingsRow("Couldn't check your MCP servers", description: "Their sign-ins are unknown. Check again.") }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).padding(.horizontal, 16).padding(.vertical, 8) }
    }
    .task(id: "\(model.key)|\(reload)|\(configs.count)") { await load() }
    .sheet(isPresented: Binding(get: { signingIn != nil }, set: { if !$0 { signingIn = nil } })) {
      if let name = signingIn {
        McpSignInSheet(model: model, name: name, projectId: projectId) {
          signingIn = nil
          Task { await load() }
        }
      }
    }
    .alert("Remove \(removing ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) {
      name in
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) { Task { await remove(name) } }
    } message: { name in
      Text(
        configs[name]?["transport"]?["type"]?.string == "http"
          ? "T3 Code signs out unless another configuration uses this sign-in." : "Agents stop getting it from T3 Code.")
    }
  }

  private func row(_ name: String, config: JSON, status: JSON?) -> some View {
    let transport = config["transport"] ?? .null
    let command = transport["type"]?.string == "stdio"
    let summary = status?["summary"]?.string ?? Self.summary(transport)
    let enabled = config["enabled"]?.bool ?? true
    return HStack(spacing: 10) {
      McpServerIcon(icon: status?["icon"]?.string, command: command)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Text(name).font(Theme.Text.sm.weight(.medium)).foregroundStyle(enabled ? Theme.foreground : Theme.mutedForeground)
          if let label = Self.status(status, transport: transport, enabled: enabled, gatewayOn: gateway?["enabled"]?.bool ?? true) {
            Text(label.text).font(Theme.Text.xxs).foregroundStyle(label.problem ? Theme.warning : Theme.mutedForeground).help(label.detail)
          }
        }
        Text(summary).font(Theme.Text.mono).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle).help(summary)
      }
      Spacer(minLength: 8)
      if canManage, status?["signIn"]?.string == "signed-out", status?["unavailable"] == nil {
        Button("Sign in") { signingIn = name }.controlSize(.small)
      }
      if canManage, status?["signIn"]?.string == "signed-in" {
        Button("Sign out") { Task { await signOut(name) } }.buttonStyle(.borderless).controlSize(.small)
      }
      SettingsSwitch(isOn: Binding(
        get: { enabled },
        set: { on in Task { await model.updateSettings(SettingsPatch.mcpServerEnabled(name, config: config, projectId: projectId, on)) } }))
      .disabled(!canEdit)
      .accessibilityLabel("Enable \(name)")
      if canEdit {
        SettingsIconButton(icon: "pencil", label: "Edit \(name)") { edit(.edit(name: name, config: config, projectId: projectId)) }
        SettingsIconButton(icon: "trash", label: "Remove \(name) from T3 Code", destructive: true) { removing = name }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  static func summary(_ transport: JSON) -> String {
    transport["url"]?.string
      ?? ([transport["command"]?.string ?? ""] + (transport["args"]?.array ?? []).compactMap(\.string)).joined(separator: " ")
  }

  /// `mcpServerNote` with `mcpServerNoteCopy`, plus the plain states the web shows as group headings.
  private static func status(_ server: JSON?, transport: JSON, enabled: Bool, gatewayOn: Bool) -> (text: String, detail: String, problem: Bool)? {
    guard let server else { return enabled ? nil : ("Turned off", "Turned off in settings.", false) }
    let signedIn = server["signIn"]?.string == "signed-in"
    let held = signedIn ? " T3 Code still holds its sign-in." : ""
    switch server["unavailable"]?.string {
    case "turned-off": return ("Turned off", "Turned off in settings.\(held)", signedIn)
    case "runs-locally": return ("Local", "Runs on this machine.\(held)", signedIn)
    case "insecure-address": return ("Plain HTTP", "Plain HTTP to another machine; T3 Code won't send it a sign-in.\(held)", true)
    case "labs-off": return ("Gateway off", "The MCP gateway is off, so you can't sign in here and agents don't use these sign-ins.", true)
    default: break
    }
    switch server["signIn"]?.string {
    case "signed-in": return ("Signed in", "T3 Code holds the sign-in and every agent uses it.", false)
    case "signed-out": return ("Needs sign-in", "Sign in once here for every agent.", true)
    case "unreachable":
      return server["unreachableReason"]?.string == "untrusted-certificate"
        ? (
          "Untrusted certificate",
          "T3 Code couldn't verify the MCP server's TLS certificate when checking for sign-in. If you use a private CA, set NODE_EXTRA_CA_CERTS to its PEM file and restart the T3 Code server.",
          true
        ) : ("Unreachable", "Couldn't reach it to check for a sign-in.", true)
    default:
      return (transport["headers"]?.array ?? []).isEmpty
        ? ("No sign-in", "Needs no sign-in.", false) : ("Uses headers", "Uses the headers set here.", false)
    }
  }

  private func load() async {
    guard canManage, !configs.isEmpty else { return }
    do {
      let result = try await model.setupCall("mcpGateway.servers", McpGatewayPayload.servers(projectId: projectId))
      // An older server ignores the project and lists the environment's.
      guard result["projectId"]?.string == projectId else { return }
      gateway = result
      failed = false
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }

  private func signOut(_ name: String) async {
    do {
      _ = try await model.setupCall("mcpGateway.signOut", McpGatewayPayload.server(name, projectId: projectId))
      error = nil
    } catch {
      self.error = "Couldn't sign out of \(name). \(setupErrorMessage(error, fallback: "Try again."))"
    }
    await load()
  }

  /// A failed sign-out keeps the server, so its sign-in is never stranded.
  private func remove(_ name: String) async {
    do {
      if configs[name]?["transport"]?["type"]?.string == "http" {
        _ = try await model.setupCall("mcpGateway.signOut", McpGatewayPayload.signOutBeforeRemoving(name, projectId: projectId))
      }
      error = nil
    } catch {
      self.error = "Couldn't remove \(name). \(setupErrorMessage(error, fallback: "Try again."))"
      return
    }
    await model.updateSettings(SettingsPatch.removeMcpServer(name, projectId: projectId))
  }
}

/// Opens the server's sign-in page, then takes the address the browser ended on.
private struct McpSignInSheet: View {
  let model: AppModel
  let name: String
  let projectId: String?
  let done: () -> Void
  @State private var runner = SetupRunner()
  @State private var url: String?
  @State private var callback = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Sign in to \(name)").font(.headline)
      Text("Approve T3 Code in your browser. If the page you end on doesn't load, paste its address here.")
        .font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Open sign-in page") { if let url { openExternal(url) } }.disabled(url == nil)
        if let url { SettingsIconButton(icon: "doc.on.doc", label: "Copy sign-in link") { copyToPasteboard(url) } }
      }
      SecureField("", text: $callback, prompt: Text("Paste the address from the sign-in tab")).textFieldStyle(.roundedBorder)
        .accessibilityLabel("Sign-in redirect address")
      if let error = runner.error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
      HStack {
        Spacer()
        Button("Close", action: done).keyboardShortcut(.cancelAction)
        Button("Finish sign-in") {
          Task {
            let finished = await runner.run("Couldn't finish the sign-in. Try again.") {
              _ = try await model.setupCall(
                "mcpGateway.signIn.complete",
                McpGatewayPayload.complete(name, projectId: projectId, callbackUrl: callback.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            if finished { done() }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(runner.pending || callback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    .frame(width: 460)
    .task {
      await runner.run("Couldn't start the sign-in. Try again.") {
        let result = try await model.setupCall("mcpGateway.signIn.start", McpGatewayPayload.server(name, projectId: projectId))
        guard let link = result["authorizationUrl"]?.string, link.hasPrefix("https://") || link.hasPrefix("http://") else { return }
        url = link
        openExternal(link)
      }
    }
  }
}

/// "Found in your agents": servers agents load from their own configs, ready to add.
private struct AgentMcpServersSection: View {
  let model: AppModel
  let canEdit: Bool
  let reload: Int
  let edit: (McpServerSheet.Mode) -> Void
  @State private var servers: [JSON]?
  @State private var failed = false
  @State private var agent = ""

  var body: some View {
    let sources = (servers ?? []).flatMap { $0["sources"]?.array ?? [] }
    let agents = Dictionary(sources.compactMap { s in s["driver"]?.string.map { ($0, s["agent"]?.string ?? $0) } }, uniquingKeysWith: { a, _ in a })
    let off = Set((model.serverSettings["disabledAgentMcpServers"]?.array ?? []).compactMap(\.string))
    let taken = Set((model.serverSettings["mcpServers"]?.object ?? [:]).keys)
    let shown = (servers ?? []).filter { server in
      agents[agent] == nil || (server["sources"]?.array ?? []).contains { $0["driver"]?.string == agent }
    }
    SettingsSection("Found in your agents") {
      if agents.count > 1 {
        Picker("Show servers from", selection: $agent) {
          Text("All agents").tag("")
          ForEach(agents.sorted { $0.value < $1.value }, id: \.key) { Text($0.value).tag($0.key) }
        }
        .settingsPicker()
      }
    } content: {
      if failed {
        SettingsRow("Couldn't read your agents' configs") { Button("Try again") { Task { await load() } }.controlSize(.small) }
      } else if servers == nil {
        SettingsRow("Reading your agents' configs…")
      } else if shown.isEmpty {
        SettingsRow("No MCP servers found", description: "Servers your agents load from their own configs show up here.")
      }
      ForEach(shown, id: \.["name"]?.string) { server in row(server, off: off, taken: taken) }
      // Turned off here, but from a file T3 Code doesn't read, such as a plugin's.
      ForEach(off.subtracting((servers ?? []).compactMap { $0["name"]?.string }).sorted(), id: \.self) { name in
        SettingsRow(name, description: "Turned off for agents in T3 Code.") { Button("Turn on") { turn(name, off: false) }.controlSize(.small).disabled(!canEdit) }
      }
    }
    .task(id: "\(model.key)|\(reload)") { await load() }
  }

  private func row(_ server: JSON, off: Set<String>, taken: Set<String>) -> some View {
    let name = server["name"]?.string ?? ""
    let transport = server["transport"]
    let sources = server["sources"]?.array ?? []
    let from = sources.map { source in
      (source["agent"]?.string ?? "") + (source["project"]?.string.map { " · \(($0 as NSString).lastPathComponent)" } ?? "")
    }
    let files = sources.map { "\($0["agent"]?.string ?? "") · \($0["project"]?.string ?? "") (\($0["file"]?.string ?? ""))" }
    let added = transport.map { found in
      (model.serverSettings["mcpServers"]?.object ?? [:]).values.contains { saved in
        ["type", "url", "command", "args"].allSatisfy { saved["transport"]?[$0] == found[$0] }
      }
    } ?? false
    return HStack(spacing: 10) {
      McpServerIcon(icon: server["icon"]?.string, command: transport?["type"]?.string == "stdio")
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Text(name).font(Theme.Text.sm.weight(.medium))
          Text(Array(Set(from)).sorted().joined(separator: ", ")).font(Theme.Text.xxs).foregroundStyle(Theme.mutedForeground)
            .help(files.joined(separator: "\n"))
        }
        Text(transport.map(McpServersSection<EmptyView>.summary) ?? "Uses SSE, which T3 Code doesn't support.").font(Theme.Text.mono)
          .foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 8)
      if off.contains(name) {
        Button("Turn on") { turn(name, off: false) }.controlSize(.small).disabled(!canEdit)
      } else if added {
        Text("Added").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      } else if transport != nil {
        Button("Add") { edit(.importing(server, name: McpServerDraft.suggestedName(name, taken: taken))) }.controlSize(.small).disabled(!canEdit)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private func turn(_ name: String, off: Bool) {
    Task { await model.updateSettings(SettingsPatch.set("setAgentMcpServerOff", ["name": .string(name), "off": .bool(off)])) }
  }

  private func load() async {
    do {
      servers = try await model.setupCall("tools.agentMcpServers", [:])["servers"]?.array ?? []
      failed = false
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }
}

/// Skills agents can load, with the environment's switches (`disabledSkills`).
private struct SkillsSection: View {
  let model: AppModel
  let canEdit: Bool
  let projectId: String?
  @State private var skills: [JSON] = []
  @State private var query = ""

  var body: some View {
    let disabled = (model.serverSettings["disabledSkills"]?.array ?? []).compactMap(\.string)
    let off = Set(disabled.map { $0.lowercased() })
    let listed = Set(skills.compactMap { $0["name"]?.string?.lowercased() })
    let shown = skills.filter { query.isEmpty || "\($0["name"]?.string ?? "") \($0["description"]?.string ?? "")".localizedStandardContains(query) }
    SettingsSection("Skills") {
      if skills.count > 8 {
        TextField("", text: $query, prompt: Text("Search skills")).textFieldStyle(.roundedBorder).frame(width: 180).accessibilityLabel("Search skills")
      }
    } content: {
      if skills.isEmpty { SettingsRow("No skills found", description: "Skills your agents can load show up here.") }
      ForEach(shown, id: \.["name"]?.string) { skill in
        let name = skill["name"]?.string ?? ""
        let agents = (skill["providers"]?.array ?? []).compactMap(\.string).map { id in
          model.config["providers"]?.array?.first { $0["instanceId"]?.string == id }?["displayName"]?.string ?? ProviderDriver.label(id) ?? id
        }
        SettingsRow(name, description: skill["description"]?.string.map { String($0.prefix(220)) }, status: {
          Text(agents.joined(separator: ", "))
        }) {
          SettingsSwitch(isOn: Binding(
            get: { !off.contains(name.lowercased()) },
            set: { on in Task { await model.updateSettings(SettingsPatch.skill(name, disabled: disabled, off: !on)) } }))
          .disabled(!canEdit)
          .accessibilityLabel(name)
        }
      }
      ForEach(disabled.filter { !listed.contains($0.lowercased()) }, id: \.self) { name in
        SettingsRow(name, description: "Turned off. No agent offers it right now.") {
          Button("Turn on") { Task { await model.updateSettings(SettingsPatch.skill(name, disabled: disabled, off: false)) } }
            .controlSize(.small).disabled(!canEdit)
        }
      }
    }
    .task(id: "\(model.key)|\(projectId ?? "")") {
      let payload: JSON = projectId.map { ["projectId": .string($0)] } ?? [:]
      if let list = try? await model.setupCall("tools.list", payload) {
        skills = (list["skills"]?.array ?? []).sorted { ($0["name"]?.string ?? "") < ($1["name"]?.string ?? "") }
      }
    }
  }
}

/// Add, edit or import an MCP server (McpServerDialog.tsx).
struct McpServerSheet: View {
  enum Mode: Identifiable {
    case add
    case edit(name: String, config: JSON, projectId: String?)
    case importing(JSON, name: String)
    var id: String {
      switch self {
      case .add: "add"
      case .edit(let name, _, let projectId): "edit \(projectId ?? "") \(name)"
      case .importing(_, let name): "import \(name)"
      }
    }
  }

  let model: AppModel
  let mode: Mode
  let done: () -> Void
  @State private var draft: McpServerDraft
  @State private var attempted = false
  @State private var saving = false
  @State private var error: String?

  init(model: AppModel, mode: Mode, done: @escaping () -> Void) {
    self.model = model
    self.mode = mode
    self.done = done
    var draft = McpServerDraft()
    switch mode {
    case .add: break
    case .edit(let name, let config, let projectId):
      draft = McpServerDraft(name: name, transport: config["transport"])
      let listed = (model.serverSettings["eagerMcpServers"]?.array ?? []).contains(.string(name))
      draft.eager = projectId == nil ? listed : config["eager"]?.bool ?? listed
      draft.openedEager = draft.eager
    case .importing(let server, let name): draft = McpServerDraft(name: name, transport: server["transport"])
    }
    _draft = State(initialValue: draft)
  }

  private var editedName: String? { if case .edit(let name, _, _) = mode { name } else { nil } }
  private var projectId: String? { if case .edit(_, _, let projectId) = mode { projectId } else { nil } }
  private var taken: Set<String> {
    let siblings = projectId.map { ToolsSettingsView.projectServers(model, $0) } ?? model.serverSettings["mcpServers"]?.object ?? [:]
    return Set(siblings.keys).subtracting([editedName].compactMap { $0 })
  }

  var body: some View {
    let problem = attempted ? draft.problem(taken: taken) : nil
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text(editedName.map { "Edit \($0)" } ?? "Add an MCP server").font(.headline)
        Text(projectId == nil ? "Every agent in this environment gets it." : "Only agents working in this project get it.")
          .font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          field("Name", "name", problem) {
            TextField("", text: $draft.name, prompt: Text("linear")).disabled(editedName != nil)
          }
          Picker("How T3 Code reaches it", selection: $draft.http) {
            Text("Command").tag(false)
            Text("URL").tag(true)
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
          if draft.http {
            field("URL", "url", problem) { TextField("", text: $draft.url, prompt: Text("https://mcp.example.com/mcp")).font(Theme.Text.mono) }
          } else {
            field("Command", "command", problem) { TextField("", text: $draft.command, prompt: Text("npx")).font(Theme.Text.mono) }
            arguments
          }
          variables(problem)
          if draft.http { client(problem) } else {
            Toggle(isOn: $draft.eager) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Start with every session").font(Theme.Text.sm)
                Text("Agents otherwise start it when they first use one of its tools. Turn this on for a server that watches files or opens a port.")
                  .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
          if case .importing(let server, _) = mode, let dropped = server["dropped"]?.array?.compactMap(\.string), !dropped.isEmpty {
            Text("T3 Code doesn't keep these settings: \(dropped.joined(separator: ", ")).").font(Theme.Text.xs).foregroundStyle(Theme.warning)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 8)
      }
      .frame(minHeight: 300, maxHeight: 520)
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
      HStack {
        Spacer()
        Button("Cancel", action: done).keyboardShortcut(.cancelAction)
        Button(editedName == nil ? "Add server" : "Save") { Task { await save() } }.keyboardShortcut(.defaultAction).disabled(saving)
      }
    }
    .padding(20)
    .frame(width: 560)
  }

  private func field(_ title: String, _ key: String, _ problem: McpServerDraft.Problem?, @ViewBuilder input: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(Theme.Text.sm.weight(.medium))
      input().textFieldStyle(.roundedBorder).accessibilityLabel(title)
      if let problem, problem.field == key { Text(problem.message).font(Theme.Text.xs).foregroundStyle(Theme.error) }
    }
  }

  private var arguments: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Arguments").font(Theme.Text.sm.weight(.medium))
        Spacer()
        Button("Add argument", systemImage: "plus") { draft.arguments.append(.init()) }.controlSize(.small)
      }
      ForEach($draft.arguments) { $argument in
        HStack(spacing: 6) {
          TextField("", text: $argument.value, prompt: Text("One argument")).textFieldStyle(.roundedBorder).font(Theme.Text.mono)
            .accessibilityLabel("Argument")
          let id = argument.id
          SettingsIconButton(icon: "xmark", label: "Remove argument", destructive: true) { draft.arguments.removeAll { $0.id == id } }
        }
      }
    }
  }

  private func variables(_ problem: McpServerDraft.Problem?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(draft.http ? "Headers" : "Environment variables").font(Theme.Text.sm.weight(.medium))
        Spacer()
        Button(draft.http ? "Add header" : "Add variable", systemImage: "plus") { draft.variables.append(.init()) }.controlSize(.small)
      }
      ForEach($draft.variables) { $variable in
        let id = variable.id
        HStack(spacing: 6) {
          TextField("", text: $variable.name, prompt: Text(draft.http ? "Header" : "NAME")).frame(width: 170)
            .accessibilityLabel(draft.http ? "Header name" : "Variable name")
          Group {
            let prompt = Text(variable.savedAs != nil ? "Saved. Type to replace it." : "Value")
            if variable.sensitive { SecureField("", text: $variable.value, prompt: prompt) } else { TextField("", text: $variable.value, prompt: prompt) }
          }
          .accessibilityLabel("Value of \(variable.name)")
          Toggle("Secret", isOn: $variable.sensitive).toggleStyle(.checkbox).font(Theme.Text.xs).disabled(variable.savedAs != nil)
          SettingsIconButton(icon: "xmark", label: draft.http ? "Remove header" : "Remove variable", destructive: true) {
            draft.variables.removeAll { $0.id == id }
          }
        }
        .textFieldStyle(.roundedBorder)
        .font(Theme.Text.mono)
        if let problem, problem.field == id.uuidString { Text(problem.message).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      }
      if !draft.variables.isEmpty {
        Text("Write ${NAME} to read a value from the environment's variables instead of saving it here.")
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
  }

  @ViewBuilder private func client(_ problem: McpServerDraft.Problem?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Client registration").font(Theme.Text.sm.weight(.medium))
        Spacer()
        Picker("Client registration", selection: $draft.manualClient) {
          Text("Automatic").tag(false)
          Text("Manual").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
      }
      if draft.manualClient {
        field("Client ID", "clientId", problem) { TextField("", text: $draft.clientId) }
        field("Client secret", "clientSecret", problem) {
          SecureField("", text: $draft.clientSecret, prompt: Text(draft.clientSecretSaved ? "Saved. Type to replace it." : "Only if the client has one"))
        }
        field("Issuer, if not the server's own", "issuer", problem) { TextField("", text: $draft.issuer) }
        field("Token endpoint, if not on the issuer's address", "tokenEndpoint", problem) { TextField("", text: $draft.tokenEndpoint) }
      }
    }
  }

  /// A sign-in belongs to the server's address, so changing that signs out first (`saveServerDraft`).
  private func save() async {
    attempted = true
    guard draft.problem(taken: taken) == nil else { return }
    saving = true
    defer { saving = false }
    var enabled = true
    switch mode {
    case .add: break
    case .edit(let name, let config, let projectId):
      enabled = config["enabled"]?.bool ?? true
      let previous = config["transport"]
      if previous?["type"]?.string == "http", draft.config()["transport"]?["url"] != previous?["url"] {
        do {
          _ = try await model.setupCall(
            "mcpGateway.signOut",
            projectId == nil ? McpGatewayPayload.server(name) : McpGatewayPayload.signOutBeforeRemoving(name, projectId: projectId))
        } catch {
          self.error = setupErrorMessage(error, fallback: "Couldn't sign out of the old address, so nothing was saved.")
          return
        }
      }
    case .importing(let server, _):
      // Off only when every agent that names it has it switched off.
      enabled = (server["sources"]?.array ?? []).contains { $0["disabled"]?.bool != true }
    }
    if await model.updateSettings(draft.patch(enabled: enabled, projectId: projectId)) { done() } else { error = model.actionError }
  }
}
