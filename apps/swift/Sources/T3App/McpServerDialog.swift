import SwiftUI
import T3Core

/// McpServerDialog.tsx: adds, edits or imports an MCP server.
struct McpServerDialog: View {
  enum Mode {
    case add
    case edit(name: String, config: JSON, projectId: String?)
    case importing(JSON, name: String)
  }

  let model: AppModel
  let mode: Mode
  /// After a server is added: its name, and whether it is at an address.
  let added: (String, Bool) -> Void
  @Environment(\.webDismiss) private var dismiss
  @State private var draft: McpServerDraft
  @State private var attempted = false
  @State private var saving = false
  @State private var failure: String?
  /// Another client can remove the server while this is open. Once gone it stays gone, so a replacement with the same
  /// name is never overwritten.
  @State private var removed = false

  init(model: AppModel, mode: Mode, added: @escaping (String, Bool) -> Void) {
    (self.model, self.mode, self.added) = (model, mode, added)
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
  private var names: Set<String> {
    Set((projectId.map { McpServerList.projectServers(model.serverSettings, $0) } ?? model.serverSettings["mcpServers"]?.object ?? [:]).keys)
  }
  private var taken: Set<String> { names.subtracting([editedName].compactMap { $0 }) }
  /// Without the gateway every server starts with the session.
  private var canSetStartup: Bool {
    model.config["managedPolicy"]?["limits"]?["mcpGateway"]?.bool != false && model.managedReason("eagerMcpServers") == nil
  }

  private var copy: (title: String, description: String) {
    switch mode {
    case .add: ("Add an MCP server", "Every agent in this environment gets it.")
    case .edit(let name, _, let projectId):
      ("Edit \(name)", projectId == nil ? "Every agent in this environment gets it." : "Only agents working in this project get it.")
    case .importing(_, let name): ("Add \(name) to T3 Code", "Every agent gets it from T3 Code. The agent's own config stays as it is.")
    }
  }

  var body: some View {
    let problem = attempted ? draft.problem(taken: taken) : nil
    WebDialog(copy.title, description: copy.description, footerStyle: .bare) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        field("Name", "name", problem) { WebInput("", text: $draft.name, invalid: $0).disabled(editedName != nil) }
        if case .add = mode {
          WebToggleGroup(selection: $draft.http, options: [.init(false, "Command"), .init(true, "URL")])
            .accessibilityLabel("How T3 Code reaches it")
        }
        if draft.http {
          field("URL", "url", problem) { WebInput("https://", text: $draft.url, invalid: $0) }
        } else {
          field("Command", "command", problem) { WebInput("npx", text: $draft.command, invalid: $0) }
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            header("Arguments", add: "Add argument") { draft.arguments.append(.init()) }
            if !draft.arguments.isEmpty { ArgumentRows(rows: draft.arguments, live: true) { draft.arguments = $0 } }
            hint(ArgumentRows.description)
          }
        }
        variables(problem)
        if draft.http { client(problem) } else { startup }
        if case .importing(let server, _) = mode, let dropped = server["dropped"]?.array?.compactMap(\.string), !dropped.isEmpty {
          hint("T3 Code doesn't keep these settings: \(dropped.joined(separator: ", ")).")
        }
        if removed { alert("This MCP server no longer exists.") }
        if let failure { alert(failure) }
      }
      .onSubmit { Task { await submit() } }
    } footer: {
      WebDialogClose("Cancel")
      WebDialogAction(editedName == nil ? "Add server" : "Save") { Task { await submit() } }.disabled(saving || removed)
    }
    .onChange(of: names, initial: true) { if let editedName, !names.contains(editedName) { removed = true } }
  }

  private func field(_ title: String, _ key: String, _ problem: McpServerDraft.Problem?, @ViewBuilder input: (Bool) -> some View) -> some View {
    let message = problem?.field == key ? problem?.message : nil
    return WebFormField(title: title, problem: message) { input(message != nil).accessibilityLabel(title) }
  }

  private func header(_ title: String, add: String, action: @escaping () -> Void) -> some View {
    HStack(spacing: Zoom.px(8)) {
      WebLabel(title)
      Spacer(minLength: 0)
      WebButton(add, icon: .plus, variant: .outline, size: .sm, action: action)
    }
  }

  private func hint(_ text: String) -> some View {
    Text(inlineCode: text, style: .xs).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
  }

  private func alert(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.destructive).fixedSize(horizontal: false, vertical: true)
  }

  private var startup: some View {
    HStack(alignment: .top, spacing: Zoom.px(24)) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text("Start with every session").textStyle(.sm, .medium)
        hint("Agents otherwise start it when they first use one of its tools. Turn this on for a server that watches files or opens a port.")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebSwitch(isOn: $draft.eager, label: "Start with every session").disabled(saving || !canSetStartup)
    }
  }

  private func variables(_ problem: McpServerDraft.Problem?) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      header(draft.http ? "Headers" : "Environment variables", add: draft.http ? "Add header" : "Add variable") { draft.variables.append(.init()) }
      ForEach($draft.variables) { $variable in
        let id = variable.id
        let found = problem?.field == id.uuidString ? problem?.message : nil
        let badValue = found == "Enter a value, or remove it."
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(8)) {
            WebInput(draft.http ? "Authorization" : "API_KEY", text: $variable.name, size: .sm, invalid: found != nil && !badValue)
              .frame(width: Zoom.px(176)).accessibilityLabel(draft.http ? "Header name" : "Variable name")
            WebInput(
              variable.keepsSavedValue ? "Saved. Type to replace it." : "Value", text: $variable.value, size: .sm, secure: variable.sensitive,
              invalid: badValue
            )
            .accessibilityLabel(draft.http ? "Value of header \(variable.name)" : "Value of \(variable.name)")
            // A saved secret becomes plain text only once its value is typed again.
            WebCheckbox("Secret", isOn: $variable.sensitive).disabled(variable.keepsSavedValue).fixedSize()
            WebButton(icon: .x, label: draft.http ? "Remove header" : "Remove variable", variant: .ghostDestructive, size: .iconSm) {
              draft.variables.removeAll { $0.id == id }
            }
          }
          FieldProblem(found)
        }
      }
      hint("Write `${NAME}` to read a value from the environment's variables instead of saving it here.")
    }
  }

  private func client(_ problem: McpServerDraft.Problem?) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        WebLabel("Client registration")
        Spacer(minLength: 0)
        WebToggleGroup(selection: $draft.manualClient, options: [.init(false, "Automatic"), .init(true, "Manual")])
          .accessibilityLabel("Client registration")
      }
      if draft.manualClient {
        hint("Use a client you registered with the server, for servers such as Google's that don't let T3 Code register one.")
        field("Client ID", "clientId", problem) { WebInput("", text: $draft.clientId, invalid: $0) }
        field("Client secret", "clientSecret", problem) { _ in
          WebInput(draft.clientSecretSaved ? "Saved. Type to replace it." : "Only if the client has one", text: $draft.clientSecret, secure: true)
        }
        field("Issuer, if not the server's own", "issuer", problem) { WebInput("https://", text: $draft.issuer, invalid: $0) }
        field("Token endpoint, if not on the issuer's address", "tokenEndpoint", problem) {
          WebInput("https://", text: $draft.tokenEndpoint, invalid: $0)
        }
      } else {
        hint("T3 Code registers a client itself when the server signs in with OAuth and allows it.")
      }
    }
  }

  /// `saveServerDraft`: a sign-in belongs to the server's address, so changing that signs out first.
  private func submit() async {
    attempted = true
    guard !saving, !removed, draft.problem(taken: taken) == nil else { return }
    (saving, failure) = (true, nil)
    defer { saving = false }
    let name = SettingsPatch.trimmed(draft.name)
    var enabled = true
    switch mode {
    case .add: break
    case .edit(_, let config, let projectId):
      enabled = config["enabled"]?.bool ?? true
      let previous = config["transport"]
      if previous?["type"]?.string == "http", draft.config()["transport"]?["url"] != previous?["url"] {
        do {
          _ = try await model.setupCall(
            "mcpGateway.signOut",
            projectId == nil ? McpGatewayPayload.server(name) : McpGatewayPayload.signOutBeforeRemoving(name, projectId: projectId))
        } catch {
          failure = setupErrorMessage(error, fallback: "Try again.")
          return
        }
        if removed { return }
      }
    case .importing(let server, _):
      // Off only when every agent that names it has it switched off.
      enabled = (server["sources"]?.array ?? []).contains { $0["disabled"]?.bool != true }
    }
    guard await model.updateSettings(draft.patch(enabled: enabled, projectId: projectId, canSetStartup: canSetStartup)) else {
      (failure, model.actionError) = (model.actionError, nil)
      return
    }
    dismiss()
    if editedName == nil { added(name, draft.http) }
    WebToasts.show(.success, editedName == nil ? "Added \(name)" : "Saved \(name)")
  }
}
