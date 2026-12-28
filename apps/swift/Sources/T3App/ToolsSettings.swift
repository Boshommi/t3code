import AppKit
import SwiftUI
import T3Core
import T3Net

/// Settings → Tools (ToolsSettingsPanel.tsx): the MCP servers every agent on the environment gets, the ones a project
/// adds, the sign-ins T3 Code holds for them, and the servers agents load from their own configs.
struct ToolsSettingsView: View {
  let model: AppModel
  /// The project scope; empty shows the environment's.
  let projectIds: [String]
  @State private var editing: McpServerDialog.Mode?
  /// A server just added at an address signs in as soon as its row offers it.
  @State private var signInNext: String?

  private var settings: JSON { model.serverSettings }
  private var canManage: Bool { SessionAccess.shared.allows("providers:manage", on: model) }
  private var canWrite: Bool { SessionAccess.shared.allows("settings:write", on: model) }
  private var writeReason: String? {
    canManage && !canWrite ? "This connection lacks permission to change settings on the selected environment." : nil
  }
  private var editReason: String? {
    writeReason ?? (canManage && !projectIds.isEmpty ? "These servers apply to the whole environment. Select All projects to change them." : nil)
  }

  var body: some View {
    let canEdit = canManage && canWrite && projectIds.isEmpty
    let addLock = model.managedReason("mcpServers")
    Group {
      if canManage { McpFailuresSection(model: model, projectIds: projectIds, canWrite: canWrite, editReason: editReason) }
      ForEach(projectIds, id: \.self) { id in
        let own = McpServerList.projectServers(settings, id)
        if !own.isEmpty {
          let root = model.project(id)?["workspaceRoot"]?.string
          McpServersSection(
            model: model, title: "This project's servers",
            description: "Only agents working in this project get these." + (projectIds.count > 1 ? root.map { "\n\($0)" } ?? "" : ""),
            project: .init(id: id, root: root), configs: own, canManage: canManage, canEdit: canManage && canWrite, reason: writeReason,
            signInNext: $signInNext, edit: model.capabilities["projectMcpServerEdits"]?.bool == true ? { editing = $0 } : nil
          ) { EmptyView() }
        }
      }
      McpServersSection(
        model: model, title: "MCP servers", configs: settings["mcpServers"]?.object ?? [:], canManage: canManage, canEdit: canEdit,
        reason: editReason, signInNext: $signInNext, edit: { editing = $0 }
      ) {
        if canManage {
          WebButton("Add server", icon: .plus, variant: .outline, size: .sm) { editing = .add }
            .disabled(!canEdit).toolsLock(addLock ?? editReason)
        }
      }
      if canManage {
        AgentServersSection(model: model, canEdit: canEdit, addLock: addLock ?? editReason, switchLock: model.managedReason("disabledAgentMcpServers") ?? editReason) {
          editing = $0
        }
      }
      ToolApprovalsSection(model: model, projectIds: projectIds, canWrite: canWrite)
    }
    .onAppear { if Debug.settingsSheet("mcp-server") { editing = .add } }
    .webDialog(item: $editing, width: 576) { mode in
      McpServerDialog(model: model, mode: mode) { name, http in if http { signInNext = name } }
    }
  }
}

extension View {
  /// `EditControl`: a control that says why it is off.
  @ViewBuilder fileprivate func toolsLock(_ reason: String?) -> some View {
    if let reason { allowsHitTesting(false).contentShape(Rectangle()).webTooltip(reason) } else { self }
  }
}

/// "Needs attention": servers an agent couldn't start in a thread.
private struct McpFailuresSection: View {
  let model: AppModel
  let projectIds: [String]
  let canWrite: Bool
  let editReason: String?
  @State private var signingIn: McpSignInFlow?

  private struct Failure: Identifiable {
    let id: String
    let provider: String
    let data: JSON
    var name: String { data["name"]?.string ?? "" }
    var projectId: String? { data["projectId"]?.string }
  }

  private var failures: [Failure] {
    (model.config["providers"]?.array ?? []).filter { $0["enabled"]?.bool == true }.flatMap { provider in
      let instance = provider["instanceId"]?.string ?? ""
      return (provider["mcpStartupFailures"]?.array ?? []).compactMap { failure -> Failure? in
        guard let name = failure["name"]?.string, !McpServerList.isOff(model.serverSettings, name) else { return nil }
        let project = failure["projectId"]?.string
        guard projectIds.isEmpty || project.map(projectIds.contains) ?? true else { return nil }
        return Failure(
          id: "\(instance)|\(name)|\(failure["definedBy"]?.string ?? "")|\(project ?? "")",
          provider: provider["displayName"]?.string ?? provider["driver"]?.string ?? "", data: failure)
      }
    }
  }

  var body: some View {
    let failures = failures
    if !failures.isEmpty {
      SettingsSection("Needs attention") { ForEach(failures) { row($0) } }
        .webDialog(item: $signingIn) { McpSignInDialog(flow: $0) }
    }
  }

  private func row(_ failure: Failure) -> some View {
    let signIn = failure.data["signIn"].flatMap { $0.object == nil ? nil : $0 }
    let projects = model.projectList
    let project = failure.projectId.map { id in projects.first { $0.id == id } }
    let label = project.map { found in
      let title = found?["title"]?.string
      // A project with several checkouts here is named by folder.
      return projects.filter { $0["title"]?.string == title }.count > 1 ? found?["workspaceRoot"]?.string ?? "" : title ?? failure.projectId ?? ""
    }
    let fromProject = failure.data["definedBy"]?.string == "project"
    let source = source(failure)
    let lock = model.managedReason(settingPath(failure))
    return HStack(spacing: Zoom.px(32)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(8)) {
          Circle().fill(Theme.warning).frame(width: Zoom.px(8), height: Zoom.px(8))
          Text(failure.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          if let label { Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
        }
        HStack(spacing: Zoom.px(8)) {
          if let signIn {
            Text("\(failure.provider) needs a sign-in")
            if let thread = signIn["threadId"]?.string {
              Button("Open thread") {
                SettingsModel.shared.close()
                model.open(threadId: thread)
              }
              .buttonStyle(.webInline())
            }
          } else {
            Text("Failed to start in \(failure.provider)")
          }
        }
        .textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Zoom.px(12)) {
        if let signIn, let thread = signIn["threadId"]?.string, let provider = signIn["providerThreadId"]?.string {
          WebButton("Sign in", variant: .outline, size: .sm) {
            signingIn = .thread(model.viewConnection, threadId: thread, providerThreadId: provider, server: failure.name)
          }
        }
        if let source {
          let reason = lock ?? (fromProject && canWrite ? nil : editReason)
          WebButton("Remove", icon: .trash2, variant: .outline, size: .sm) {
            Task { await removeMcpServer(model, failure.name, source, root: fromProject ? project??["workspaceRoot"]?.string ?? failure.projectId : nil) }
          }
          .disabled(reason != nil || !canWrite).toolsLock(reason)
          .accessibilityLabel("Remove \(failure.name) from T3 Code")
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  /// `mcpFailureSource`: nil when settings can't stop it from loading.
  private func source(_ failure: Failure) -> McpServerSource? {
    let settings = model.serverSettings
    switch failure.data["definedBy"]?.string {
    case "settings":
      return settings["mcpServers"]?[failure.name].map { .saved(http: $0["transport"]?["type"]?.string == "http", projectId: nil) }
    case "project":
      guard let id = failure.projectId, let own = McpServerList.projectServers(settings, id)[failure.name] else { return nil }
      return .saved(http: own["transport"]?["type"]?.string == "http", projectId: id)
    case "agent": return failure.data["canDisable"]?.bool == true && !McpServerList.isOurs(settings, failure.name) ? .agent : nil
    default: return nil
    }
  }

  private func settingPath(_ failure: Failure) -> String {
    switch failure.data["definedBy"]?.string {
    case "settings": "mcpServers.\(failure.name)"
    case "project": "projectSettingsOverrides.\(failure.projectId ?? "").mcpServers.\(failure.name)"
    default: "disabledAgentMcpServers"
    }
  }
}

/// Where Remove takes a server from: an agent's own config stays, so there it is turned off.
private enum McpServerSource { case agent, saved(http: Bool, projectId: String?) }

/// Asks, signs out of a server at an address, then removes it; a failed sign-out keeps the server.
@MainActor private func removeMcpServer(_ model: AppModel, _ name: String, _ source: McpServerSource, root: String?) async {
  let copy = switch source {
  case .agent:
    "Agents in T3 Code will stop loading this server. The original config stays in place. You can turn it back on under Found in your agents."
  case .saved(true, _): "T3 Code signs out unless another configuration uses this sign-in."
  case .saved(false, _): "Agents stop getting it from T3 Code."
  }
  guard await WebConfirm.ask("Remove \(name)?\n\(root.map { "\($0)\n" } ?? "")\(copy)", variant: .destructive, confirm: "Remove") else { return }
  let failed = "Couldn't remove \(name)"
  let patch: JSON
  switch source {
  case .agent: patch = SettingsPatch.agentMcpServer(name, off: true, settings: model.serverSettings, listed: false)
  case .saved(let http, let projectId):
    if http {
      let left = await model.settingsCall(
        "mcpGateway.signOut", McpGatewayPayload.signOutBeforeRemoving(name, projectId: projectId), failure: failed, fallback: "Try again.")
      if left == nil { return }
    }
    patch = SettingsPatch.removeMcpServer(name, projectId: projectId)
  }
  if await model.saveSettings(patch, failure: failed) { WebToasts.show(.success, "Removed \(name)") }
}

private struct McpServersSection<Header: View>: View {
  struct Project {
    let id: String
    let root: String?
  }

  let model: AppModel
  let title: String
  var description: String?
  var project: Project?
  let configs: [String: JSON]
  let canManage: Bool
  let canEdit: Bool
  /// Why the servers cannot change here.
  let reason: String?
  @Binding var signInNext: String?
  /// Nil where servers can't be edited.
  let edit: ((McpServerDialog.Mode) -> Void)?
  @ViewBuilder let header: Header
  @State private var gateway: JSON?
  @State private var error: String?
  @State private var loading = false
  @State private var signingOut: String?
  @State private var signingIn: McpSignInFlow?

  var body: some View {
    let servers = gateway?["servers"]?.array ?? []
    // An older server ignores the project and lists the environment's servers, which are below anyway.
    if project == nil || gateway == nil || (gateway?["projectId"]?.string == project?.id && !servers.isEmpty) {
      SettingsSection(title, description: description, header: { header }) {
        if let gateway, let off = McpServerList.gatewayOff(gateway) { notice(off) }
        if let reason { notice(reason) }
        if gateway == nil {
          if let error {
            SettingsRow("Couldn't check your MCP servers", description: error) {
              WebButton("Try again", variant: .outline, size: .sm) { Task { await load() } }
            }
          } else {
            ToolsLoadingRow(title: "Checking your MCP servers…")
          }
        } else if servers.isEmpty {
          SettingsRow(
            "No MCP servers",
            description: canManage ? "Add one here, or from the servers your agents use below." : "No MCP servers configured on this environment.")
        } else {
          table(servers)
        }
      }
      .task(id: TaskKey(model: model.key, configs: configs)) { await load() }
      .onChange(of: gateway) { signInIfAsked() }
      .webDialog(item: $signingIn) { McpSignInDialog(flow: $0) }
    }
  }

  private struct TaskKey: Equatable {
    let model: String
    let configs: [String: JSON]
  }

  private func notice(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func table(_ servers: [JSON]) -> some View {
    let (groups, headed) = McpServerList.groups(servers)
    return ToolsTable(source: false) {
      ToolsHeader(titles: ["Server", "Address or command"])
      ForEach(groups, id: \.group) { group, servers in
        if headed {
          Text(group.title).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(10)).padding(.bottom, Zoom.px(4))
            .overlay(alignment: .top) { if group != groups.first?.group { SettingsHairline() } }
            .accessibilityAddTraits(.isHeader).toolsCell(.full)
        }
        ForEach(Array(servers.enumerated()), id: \.element["name"]?.string) { index, server in
          row(server, divided: index > 0 || (!headed && group != groups.first?.group))
        }
      }
    }
  }

  @ViewBuilder private func row(_ server: JSON, divided: Bool) -> some View {
    let name = server["name"]?.string ?? ""
    let config = configs[name]
    let note = McpServerList.note(server, config: config, inProject: project != nil)
    let lock = model.managedReason("mcpServers.\(name)")
    ToolsRowBackground(divided: divided).toolsCell(.row)
    HStack(spacing: Zoom.px(8)) {
      ToolsServerTitle(
        name: name, icon: server["icon"]?.string, command: config?["transport"]?["type"]?.string == "stdio",
        dimmed: server["unavailable"]?.string == "turned-off")
      if let lock { Icon(.building, size: 14).foregroundStyle(Theme.mutedForeground).webTooltip(lock) }
    }
    .toolsCell(.title)
    ToolsAddress(text: server["summary"]?.string ?? "").toolsCell(note == nil ? .wideAddress : .address)
    if let note {
      ToolsMark(text: note.label, tone: note.tone).webTooltip(note.detail).toolsCell(.note)
    }
    if canManage { actions(server, name, config, note, lock).toolsCell(.actions) }
  }

  private func actions(_ server: JSON, _ name: String, _ config: JSON?, _ note: McpServerList.Note?, _ lock: String?) -> some View {
    HStack(spacing: Zoom.px(6)) {
      if server["signIn"]?.string == "signed-in" {
        WebButton(signingOut == name ? "Signing out…" : "Sign out", variant: .outline, size: .sm) { Task { await signOut(name) } }
          .disabled(signingOut == name).accessibilityLabel("Sign out of \(name)")
      } else if McpServerList.group(server) == .needsSignIn {
        let offers = McpServerList.offersSignIn(server)
        WebButton("Sign in", variant: offers ? .default : .outline, size: .sm) { signIn(name) }
          .disabled(!offers).accessibilityLabel("Sign in to \(name)")
      } else if note?.unreachable == true {
        WebButton(loading ? "Checking…" : "Check again", variant: .outline, size: .sm) { Task { await load() } }
          .disabled(loading).accessibilityLabel("Check \(name) again")
      }
      if let config {
        HStack(spacing: Zoom.px(6)) {
          if let edit {
            if config["enabled"]?.bool == false {
              WebButton("Turn on", variant: .outline, size: .sm) {
                Task { await model.saveSettings(SettingsPatch.mcpServerEnabled(name, config: config, projectId: project?.id, true)) }
              }
              .accessibilityLabel("Turn \(name) back on for agents in T3 Code")
            }
            WebButton(icon: .pencil, label: "Edit \(name)", variant: .ghost, size: .iconSm) {
              edit(.edit(name: name, config: config, projectId: project?.id))
            }
          }
          WebButton(icon: .trash2, label: "Remove \(name) from T3 Code", variant: .ghost, size: .iconSm) {
            let http = config["transport"]?["type"]?.string == "http"
            Task { await removeMcpServer(model, name, .saved(http: http, projectId: project?.id), root: project?.root) }
          }
        }
        .disabled(!canEdit || lock != nil).toolsLock(lock ?? reason)
      } else {
        Color.clear.frame(width: Zoom.px(28), height: Zoom.px(28))
      }
    }
  }

  private func load() async {
    loading = true
    defer { loading = false }
    do {
      gateway = try await model.setupCall("mcpGateway.servers", McpGatewayPayload.servers(projectId: project?.id))
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Try again.") }
    }
  }

  private func signIn(_ name: String) {
    signingIn = .gateway(model, server: name, projectId: project?.id) { Task { await load() } }
  }

  private func signInIfAsked() {
    guard project == nil, let name = signInNext, let server = gateway?["servers"]?.array?.first(where: { $0["name"]?.string == name }) else { return }
    signInNext = nil
    if canManage, McpServerList.offersSignIn(server) { signIn(name) }
  }

  private func signOut(_ name: String) async {
    signingOut = name
    let left = await model.settingsCall(
      "mcpGateway.signOut", McpGatewayPayload.server(name, projectId: project?.id), failure: "Couldn't sign out of \(name)", fallback: "Try again.")
    signingOut = nil
    if left != nil { WebToasts.show(.success, "Signed out of \(name)") }
    await load()
  }
}

/// "Found in your agents".
private struct AgentServersSection: View {
  let model: AppModel
  let canEdit: Bool
  let addLock: String?
  let switchLock: String?
  let edit: (McpServerDialog.Mode) -> Void
  @State private var servers: [JSON]?
  @State private var error: String?
  @State private var agent = ""

  private struct Agent: Hashable {
    let driver: String
    let name: String
  }

  /// Once each, in the order they first appear.
  private var agents: [Agent] {
    (servers ?? []).flatMap { $0["sources"]?.array ?? [] }.reduce(into: []) { list, source in
      guard let driver = source["driver"]?.string, !list.contains(where: { $0.driver == driver }) else { return }
      list.append(Agent(driver: driver, name: source["agent"]?.string ?? driver))
    }
  }

  var body: some View {
    let settings = model.serverSettings
    let configs = settings["mcpServers"]?.object ?? [:]
    let agents = agents
    let filter = agents.contains { $0.driver == agent } ? agent : ""
    let shown = McpServerList.agentServers(
      (servers ?? []).filter { filter.isEmpty || ($0["sources"]?.array ?? []).contains { $0["driver"]?.string == filter } }, configs: configs)
    let found = Set((servers ?? []).compactMap { $0["name"]?.string })
    // One turned off may come from a file T3 Code doesn't read, such as a plugin's.
    let unlisted = filter.isEmpty
      ? (settings["disabledAgentMcpServers"]?.array ?? []).compactMap(\.string).filter { McpServerList.isOff(settings, $0) && !found.contains($0) } : []
    SettingsSection(
      "Found in your agents",
      description: "Servers from your agents' own configs. Adding one copies it to T3 Code without changing their files."
    ) {
      if agents.count > 1, !(shown.isEmpty && unlisted.isEmpty) { filterMenu(agents, filter) }
    } content: {
      if servers == nil {
        if let error {
          SettingsRow("Couldn't read your agents' configs", description: error) {
            WebButton("Try again", variant: .outline, size: .sm) { Task { await load() } }
          }
        } else {
          ToolsLoadingRow(title: "Reading your agents' configs…")
        }
      } else if shown.isEmpty, unlisted.isEmpty {
        SettingsRow(
          "No MCP servers found",
          description: "None of Claude, Codex, Grok Build, GitHub Copilot, Kiro, Antigravity or fx names one in its config.")
      } else {
        ToolsTable(source: true) {
          ToolsHeader(titles: ["Server", "Address or command", "From"])
          ForEach(Array(shown.enumerated()), id: \.offset) { index, server in row(server, configs: configs, divided: index > 0) }
          ForEach(unlisted, id: \.self) { name in
            ToolsRowBackground(divided: !shown.isEmpty || name != unlisted.first, hovers: false).toolsCell(.row)
            ToolsServerTitle(name: name, icon: nil, command: false, dimmed: true).toolsCell(.title)
            turnOn(name).toolsCell(.actions)
          }
        }
      }
    }
    .task(id: "\(model.key)|\(configs.keys.sorted())") { await load() }
  }

  private func filterMenu(_ agents: [Agent], _ filter: String) -> some View {
    WebMenu {
      WebMenuItem("All agents", selected: filter.isEmpty) { agent = "" }
      for entry in agents {
        WebMenuItem(entry.name, selected: filter == entry.driver) { agent = entry.driver }.image { ProviderMarkView(driver: entry.driver) }
      }
    } label: {
      HStack(spacing: Zoom.px(8)) {
        if !filter.isEmpty { ProviderMarkView(driver: filter).frame(width: Zoom.px(14), height: Zoom.px(14)) }
        Text(agents.first { $0.driver == filter }?.name ?? "All agents")
      }
    }
    .buttonStyle(WebSelectTriggerStyle(size: .sm, minWidth: 160)).accessibilityLabel("Show servers from")
  }

  @ViewBuilder private func row(_ server: JSON, configs: [String: JSON], divided: Bool) -> some View {
    let name = server["name"]?.string ?? ""
    let transport = server["transport"].flatMap { $0.object == nil ? nil : $0 }
    let added = McpServerList.isAdded(server, to: configs)
    let off = McpServerList.isOff(model.serverSettings, name)
    let quiet = added || off || transport == nil
    ToolsRowBackground(divided: divided).toolsCell(.row)
    ToolsServerTitle(name: name, icon: server["icon"]?.string, command: transport?["type"]?.string == "stdio", dimmed: quiet).toolsCell(.title)
    Group {
      if let transport { ToolsAddress(text: McpServerList.summary(transport)) }
      else if server["unsupported"]?.string == "sse" { Text("SSE transport").textStyle(.xs.leading(20)).foregroundStyle(Theme.mutedForeground) }
      else { Color.clear.frame(height: 0) }
    }
    .toolsCell(.address)
    HStack(spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(4)) {
        ForEach(drivers(server), id: \.self) { ProviderMarkView(driver: $0).frame(width: Zoom.px(14), height: Zoom.px(14)) }
      }
      .opacity(quiet ? 0.6 : 1).accessibilityHidden(true)
      Text(McpServerList.sources(server)).textStyle(.xs.leading(20)).lineLimit(1)
    }
    .foregroundStyle(Theme.mutedForeground).webTooltip(McpServerList.sources(server, full: true)).toolsCell(.source)
    Group {
      if off { turnOn(name) }
      else if added {
        HStack(spacing: Zoom.px(4)) {
          Icon(.check, size: 14)
          Text("Added").textStyle(.xs.leading(20))
        }
        .foregroundStyle(Theme.mutedForeground).webTooltip("Already in T3 Code.")
      } else if transport == nil {
        ToolsMark(text: "Unsupported", tone: .warning).webTooltip("Uses SSE, which T3 Code doesn't support.")
      } else {
        WebButton("Add", variant: .outline, size: .sm) {
          edit(.importing(server, name: McpServerDraft.suggestedName(name, taken: Set(configs.keys))))
        }
        .disabled(!canEdit).toolsLock(addLock).accessibilityLabel("Add \(name) to T3 Code")
      }
    }
    .toolsCell(.actions)
  }

  private func drivers(_ server: JSON) -> [String] {
    (server["sources"]?.array ?? []).compactMap { $0["driver"]?.string }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  private func turnOn(_ name: String) -> some View {
    WebButton("Turn on", variant: .outline, size: .sm) {
      let listed = model.capabilities["agentMcpServerUpdates"]?.bool != true
      Task { await model.saveSettings(SettingsPatch.agentMcpServer(name, off: false, settings: model.serverSettings, listed: listed)) }
    }
    .disabled(!canEdit || switchLock != nil).toolsLock(switchLock).accessibilityLabel("Turn \(name) back on for agents in T3 Code")
  }

  private func load() async {
    do {
      servers = try await model.setupCall("tools.agentMcpServers", [:])["servers"]?.array ?? []
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Try again.") }
    }
  }
}

/// "T3 Code tools": the tools Codex may use without asking.
private struct ToolApprovalsSection: View {
  let model: AppModel
  let projectIds: [String]
  let canWrite: Bool

  var body: some View {
    let approvals = (model.serverSettings["codexMcpToolApprovals"]?.array ?? []).filter {
      projectIds.isEmpty || projectIds.contains($0["projectId"]?.string ?? "")
    }
    if !approvals.isEmpty {
      SettingsFold(title: "T3 Code tools", summary: "\(approvals.count) always allowed") {
        ForEach(Array(approvals.enumerated()), id: \.offset) { _, approval in
          let tool = approval["tool"]?.string ?? ""
          SettingsRow(tool, description: detail(approval)) {
            WebButton("Revoke", variant: .outline, size: .sm) { revoke([approval]) }
              .disabled(!canWrite).accessibilityLabel("Revoke approval for \(tool) · \(detail(approval))")
          }
        }
        HStack {
          Spacer()
          WebButton("Reset all", variant: .ghost, size: .sm) { revoke(approvals) }.disabled(!canWrite)
        }
        .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
      }
    }
  }

  private func detail(_ approval: JSON) -> String {
    let id = approval["projectId"]?.string ?? ""
    let instance = approval["instanceId"]?.string ?? ""
    let projects = model.projectList
    let project = projects.first { $0.id == id }
    let several = projects.filter { $0["title"]?.string == project?["title"]?.string }.count > 1
    let provider = model.serverSettings["providerInstances"]?[instance]?["displayName"]?.string ?? (instance == "codex" ? "Codex" : instance)
    return "\((several ? project?["workspaceRoot"] : project?["title"])?.string ?? id) · \(provider)"
  }

  private func revoke(_ approvals: [JSON]) {
    Task { await model.saveSettings(SettingsPatch.set("revokeCodexMcpToolApprovals", .array(approvals))) }
  }
}

// MARK: - The tables

private struct ToolsLoadingRow: View {
  let title: String

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      WebSpinner(size: 14, color: Theme.mutedForeground)
      Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ToolsRowBackground: View {
  let divided: Bool
  var hovers = true
  @State private var hovering = false

  var body: some View {
    Color.clear.contentShape(Rectangle())
      .background { if hovering, hovers { Theme.muted.opacity(0.25) } }
      .overlay(alignment: .top) { if divided { SettingsHairline() } }
      .onHover { hovering = $0 }
  }
}

/// A server's name with its icon: the one it advertises or its site's, else what kind it is.
private struct ToolsServerTitle: View {
  let name: String
  let icon: String?
  let command: Bool
  var dimmed = false

  private var image: NSImage? {
    guard let icon, icon.hasPrefix("data:image/"), let comma = icon.firstIndex(of: ","), icon[..<comma].hasSuffix(";base64") else { return nil }
    return Data(base64Encoded: String(icon[icon.index(after: comma)...])).flatMap(NSImage.init(data:))
  }

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Group {
        if let image { Image(nsImage: image).resizable().scaledToFit().clipShape(rounded(Theme.Radius.sm)) }
        else { Icon(command ? .terminal : .globe).foregroundStyle(Theme.mutedForeground) }
      }
      .frame(width: Zoom.px(16), height: Zoom.px(16)).opacity(dimmed ? 0.55 : 1).accessibilityHidden(true)
      Text(name).textStyle(.sm, .medium).foregroundStyle(dimmed ? Theme.mutedForeground : Theme.foreground).lineLimit(1)
        .webTooltip(name, align: .start, describes: false)
    }
  }
}

private struct ToolsAddress: View {
  let text: String

  var body: some View {
    Text(text).textStyle(.xs.leading(20), mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      .webTooltip(text, align: .start, variant: .code, describes: false)
  }
}

private struct ToolsMark: View {
  let text: String
  let tone: McpServerList.Tone

  var body: some View {
    let color = switch tone {
    case .ready: Theme.mutedForeground.opacity(0.45)
    case .muted: Theme.mutedForeground.opacity(0.3)
    case .warning: Theme.warning
    case .error: Theme.destructive
    }
    HStack(spacing: Zoom.px(6)) {
      Circle().fill(color).frame(width: Zoom.px(8), height: Zoom.px(8))
      Text(text).textStyle(.xs.leading(20)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
    }
  }
}

/// The column names, which a narrow table leaves out.
private struct ToolsHeader: View {
  let titles: [String]

  var body: some View {
    let columns: [ToolsCell] = [.title, .address, .source]
    Color.clear.overlay(alignment: .bottom) { SettingsHairline() }.accessibilityHidden(true).toolsCell(.header(.row))
    ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
      Text(title).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.75)).accessibilityHidden(true)
        .toolsCell(.header(columns[index]))
    }
  }
}

private indirect enum ToolsCell: LayoutValueKey, Equatable, Sendable {
  /// Starts a row and lies behind it.
  case row
  case title, address, wideAddress, note, source, actions
  case full
  case header(ToolsCell)
  static let defaultValue = ToolsCell.full
}

extension View {
  fileprivate func toolsCell(_ cell: ToolsCell) -> some View { layoutValue(key: ToolsCell.self, value: cell) }
}

/// Columns of 208, the rest, the note or source, and the actions; from 672 pixels of room on. Narrower, a row stacks
/// the address and source under the name.
private struct ToolsTable: Layout {
  /// The third column is "From", always 184 wide.
  let source: Bool

  private struct Line {
    var top: CGFloat = 0
    var height: CGFloat = 0
    var cells: [(ToolsCell, LayoutSubview)] = []
  }

  private struct Plan {
    var wide = true
    var third: CGFloat = 0
    var fourth: CGFloat = 0
    var lines: [Line] = []
  }

  private func plan(_ width: CGFloat, _ subviews: Subviews) -> Plan {
    var plan = Plan(wide: width >= Zoom.px(672))
    for view in subviews {
      let cell = view[ToolsCell.self]
      switch cell {
      case .row, .full:
        plan.lines.append(Line(cells: [(cell, view)]))
      case .header(let column):
        guard plan.wide else { continue }
        if column == .row { plan.lines.append(Line(cells: [(cell, view)])) } else { plan.lines[plan.lines.count - 1].cells.append((column, view)) }
      default:
        plan.lines[plan.lines.count - 1].cells.append((cell, view))
      }
      let ideal = { view.sizeThatFits(.unspecified).width }
      if cell == .note { plan.third = max(plan.third, ideal()) }
      if cell == .actions { plan.fourth = max(plan.fourth, ideal()) }
    }
    if source { plan.third = Zoom.px(184) }
    var top: CGFloat = 0
    for index in plan.lines.indices {
      let line = plan.lines[index]
      let height: CGFloat
      if line.cells[0].0 == .full {
        height = line.cells[0].1.sizeThatFits(.init(width: width, height: nil)).height
      } else {
        let heights = line.cells.dropFirst().map { ($0.0, $0.1.sizeThatFits(.init(width: self.width(of: $0.0, width, plan), height: nil)).height) }
        let tallest = heights.map(\.1).max() ?? 0
        if case .header = line.cells[0].0 {
          height = tallest + Zoom.px(16) + Theme.borderWidth
        } else if plan.wide {
          height = max(Zoom.px(42), tallest + Zoom.px(12))
        } else {
          let stack = [[.title, .note], [.address, .wideAddress], [.source]].compactMap { group in
            heights.filter { group.contains($0.0) }.map(\.1).max()
          }
          height = max(Zoom.px(42), max(stack.reduce(0, +) + Zoom.px(2) * CGFloat(max(0, stack.count - 1)), heights.first { $0.0 == .actions }?.1 ?? 0) + Zoom.px(16))
        }
      }
      (plan.lines[index].top, plan.lines[index].height) = (top, height)
      top += height
    }
    return plan
  }

  private func width(of cell: ToolsCell, _ width: CGFloat, _ plan: Plan) -> CGFloat? {
    let (inset, gap) = (Zoom.px(16), Zoom.px(16))
    guard plan.wide else {
      return cell == .actions || cell == .note ? nil : max(0, width - inset * 2 - (plan.fourth > 0 ? plan.fourth + Zoom.px(12) : 0))
    }
    let name = Zoom.px(208)
    let rest = width - inset * 2 - name - plan.third - plan.fourth - gap * 3
    switch cell {
    case .title: return name
    case .address: return max(0, rest)
    case .wideAddress: return max(0, rest + gap + plan.third)
    case .source, .note: return plan.third
    default: return nil
    }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.map { $0.isFinite ? $0 : Zoom.px(864) } ?? Zoom.px(864)
    let plan = plan(width, subviews)
    return CGSize(width: width, height: plan.lines.last.map { $0.top + $0.height } ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let plan = plan(bounds.width, subviews)
    let (left, right) = (bounds.minX + Zoom.px(16), bounds.maxX - Zoom.px(16))
    if !plan.wide {
      // A column header stays unplaced otherwise, which draws it in the middle.
      for view in subviews { if case .header = view[ToolsCell.self] { view.place(at: CGPoint(x: -10_000, y: -10_000), proposal: .zero) } }
    }
    for line in plan.lines {
      let top = bounds.minY + line.top
      let middle = top + line.height / 2
      line.cells[0].1.place(at: CGPoint(x: bounds.minX, y: top), proposal: .init(width: bounds.width, height: line.cells[0].0 == .full ? nil : line.height))
      guard line.cells[0].0 != .full else { continue }
      if plan.wide {
        let address = left + Zoom.px(208 + 16)
        let last = right - plan.fourth
        for (cell, view) in line.cells.dropFirst() {
          let size = ProposedViewSize(width: width(of: cell, bounds.width, plan), height: nil)
          switch cell {
          case .title: view.place(at: CGPoint(x: left, y: middle), anchor: .leading, proposal: size)
          case .address, .wideAddress: view.place(at: CGPoint(x: address, y: middle), anchor: .leading, proposal: size)
          case .source, .note: view.place(at: CGPoint(x: last - Zoom.px(16) - plan.third, y: middle), anchor: .leading, proposal: size)
          default: view.place(at: CGPoint(x: right, y: middle), anchor: .trailing, proposal: size)
          }
        }
      } else {
        let full = width(of: .title, bounds.width, plan) ?? 0
        let note = line.cells.first { $0.0 == .note }?.1
        let noteWidth = note.map { $0.sizeThatFits(.unspecified).width + Zoom.px(8) } ?? 0
        var stacked: [(LayoutSubview, CGSize)] = []
        for (cell, view) in line.cells.dropFirst() where cell != .note && cell != .actions {
          let room = cell == .title ? max(0, full - noteWidth) : full
          stacked.append((view, view.sizeThatFits(.init(width: room, height: nil))))
        }
        let total = stacked.map(\.1.height).reduce(0, +) + Zoom.px(2) * CGFloat(max(0, stacked.count - 1))
        var y = middle - total / 2
        for (index, (view, size)) in stacked.enumerated() {
          view.place(at: CGPoint(x: left, y: y), proposal: .init(size))
          if index == 0 { note?.place(at: CGPoint(x: left + size.width + Zoom.px(8), y: y + size.height / 2), anchor: .leading, proposal: .unspecified) }
          y += size.height + Zoom.px(2)
        }
        line.cells.first { $0.0 == .actions }?.1.place(at: CGPoint(x: right, y: middle), anchor: .trailing, proposal: .unspecified)
      }
    }
  }
}
