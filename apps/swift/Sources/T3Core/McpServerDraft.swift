import Foundation

/// One argument in a command's list; its ID stays while the text or the order changes (argumentRows.ts).
public struct CommandArgument: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public var value: String
  public init(_ value: String = "") { self.value = value }

  private static func lines(_ text: String) -> [String] { text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) }

  /// Lines pasted into an argument become one each, without blank ones. `focus` is the last of them.
  public static func edit(_ rows: [Self], _ id: UUID, _ text: String) -> (rows: [Self], focus: UUID?) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return (rows, nil) }
    var next = rows
    let lines = lines(text)
    guard lines.count > 1, Self.lines(rows[index].value).count == 1 else {
      next[index].value = text
      return (next, nil)
    }
    let written = lines.filter { !$0.allSatisfy(\.isWhitespace) }
    let pasted = (written.isEmpty ? [""] : written).map { Self($0) }
    next.replaceSubrange(index...index, with: pasted)
    return (next, pasted.last?.id)
  }
}

/// An MCP server being added or edited (client-runtime mcpServerForm.ts).
public struct McpServerDraft: Sendable {
  public typealias Argument = CommandArgument

  /// An environment variable or header.
  public struct Variable: Identifiable, Sendable {
    public let id = UUID()
    public var name = ""
    public var value = ""
    public var sensitive = true
    /// The name the environment saved its secret value under; the value isn't sent to clients.
    public var savedAs: String?
    public init() {}

    public var keepsSavedValue: Bool { savedAs != nil && value.isEmpty }
  }

  public struct Problem: Equatable, Sendable {
    /// `name`, `command`, `url`, `clientId`, `issuer`, `tokenEndpoint` or a variable's id.
    public let field: String
    public let message: String
  }

  public var name: String
  public var http = false
  public var command = ""
  public var arguments: [Argument] = []
  private var savedArguments: [String]?
  public var eager = false
  public var openedEager: Bool?
  public var url = ""
  public var variables: [Variable] = []
  /// The user's own client, for servers that don't register one themselves.
  public var manualClient = false
  public var clientId = ""
  public var clientSecret = ""
  public private(set) var clientSecretSaved = false
  public var issuer = ""
  public var tokenEndpoint = ""

  public init(name: String = "", transport: JSON? = nil) {
    self.name = name
    guard let transport else { return }
    http = transport["type"]?.string == "http"
    command = transport["command"]?.string ?? ""
    url = transport["url"]?.string ?? ""
    if !http {
      let saved = (transport["args"]?.array ?? []).compactMap(\.string)
      savedArguments = saved
      arguments = saved.map { Argument($0) }
    }
    variables = (transport[http ? "headers" : "env"]?.array ?? []).map { entry in
      var variable = Variable()
      variable.name = entry["name"]?.string ?? ""
      variable.value = entry["value"]?.string ?? ""
      variable.sensitive = entry["sensitive"]?.bool ?? false
      variable.savedAs = entry["valueRedacted"]?.bool == true ? variable.name : nil
      return variable
    }
    if let oauth = transport["oauth"] {
      manualClient = true
      clientId = oauth["clientId"]?.string ?? ""
      clientSecretSaved = oauth["clientSecret"]?["valueRedacted"]?.bool == true
      clientSecret = clientSecretSaved ? "" : oauth["clientSecret"]?["value"]?.string ?? ""
      issuer = oauth["issuer"]?.string ?? ""
      tokenEndpoint = oauth["tokenEndpoint"]?.string ?? ""
    }
  }

  private static let reserved: Set<String> = ["t3-code", "t3-code-direct"]

  static func isName(_ name: String) -> Bool {
    name.count <= 48 && !reserved.contains(name) && name.wholeMatch(of: /[a-z][a-z0-9_-]*/) != nil
  }

  /// `suggestMcpServerName`: a name T3 accepts for one an agent named `name`.
  public static func suggestedName(_ name: String, taken: Set<String>) -> String {
    let base = nameBase(name)
    let free = { (candidate: String) in !taken.contains(candidate) && !reserved.contains(candidate) }
    if free(base) { return base }
    var suffix = 2
    while true {
      let candidate = numbered(base, suffix)
      if free(candidate) { return candidate }
      suffix += 1
    }
  }

  private static func nameBase(_ name: String) -> String {
    let base = name.lowercased().replacing(/[^a-z0-9_-]+/, with: "-").replacing(/^[^a-z]+/, with: "").replacing(/-+$/, with: "")
    return base.isEmpty ? "server" : String(base.prefix(48))
  }

  /// Whether `suggestedName` can pick `candidate` for a server an agent named `name`.
  static func isSuggested(_ candidate: String, for name: String) -> Bool {
    if reserved.contains(candidate) { return false }
    let base = nameBase(name)
    if candidate == base { return true }
    guard let suffix = candidate.firstMatch(of: /-(\d+)$/).flatMap({ Int($0.1) }), suffix >= 2 else { return false }
    return candidate == numbered(base, suffix)
  }

  private static func numbered(_ base: String, _ suffix: Int) -> String {
    "\(base.prefix(48 - "\(suffix)".count - 1))-\(suffix)"
  }

  private static func isWebURL(_ text: String) -> Bool {
    guard let url = URLComponents(string: text), let host = url.host, !host.isEmpty else { return false }
    return url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https"
  }

  /// Whether it is an http(s) URL once `${NAME}` references are filled in; a leading one can supply the scheme.
  private static func isServerURL(_ text: String) -> Bool {
    let reference = /\$\{(?:env:)?[A-Za-z_][A-Za-z0-9_]*(?::-[^}]*)?\}/
    if text.prefixMatch(of: reference) != nil { return true }
    let filled = text.replacing(reference) { match in text[..<match.range.lowerBound].hasSuffix(":") ? "0" : "x" }
    return isWebURL(filled)
  }

  /// The first thing stopping a save. `taken` holds the other servers' names.
  public func problem(taken: Set<String>) -> Problem? {
    let trimmed = { (text: String) in SettingsPatch.trimmed(text) }
    if !Self.isName(trimmed(name)) {
      return Problem(field: "name", message: "Use lowercase letters, digits, - and _, starting with a letter.")
    }
    if taken.contains(trimmed(name)) { return Problem(field: "name", message: "T3 Code already has a server with this name.") }
    if !http, trimmed(command).isEmpty { return Problem(field: "command", message: "Enter the command that starts the server.") }
    if http {
      if trimmed(url).isEmpty { return Problem(field: "url", message: "Enter the server's URL.") }
      if !Self.isServerURL(trimmed(url)) { return Problem(field: "url", message: "Enter an http:// or https:// URL.") }
      if manualClient {
        if trimmed(clientId).isEmpty { return Problem(field: "clientId", message: "Enter the client ID you registered.") }
        for (field, value) in [("issuer", trimmed(issuer)), ("tokenEndpoint", trimmed(tokenEndpoint))]
        where !value.isEmpty && !Self.isWebURL(value) {
          return Problem(field: field, message: "Enter an http:// or https:// URL.")
        }
      }
    }
    var seen: Set<String> = []
    for variable in variables {
      let field = variable.id.uuidString
      let name = trimmed(variable.name)
      if name.wholeMatch(of: /[^\s=:]+/) == nil { return Problem(field: field, message: "Give it a name without spaces.") }
      if !seen.insert(http ? name.lowercased() : name).inserted {
        return Problem(field: field, message: "This name is already used above.")
      }
      if variable.value.isEmpty, variable.sensitive, !variable.keepsSavedValue {
        return Problem(field: field, message: "Enter a value, or remove it.")
      }
    }
    return nil
  }

  /// The `McpServerConfig` to save.
  public func config(enabled: Bool = true) -> JSON {
    let server = SettingsPatch.trimmed(name)
    let entries: [JSON] = variables.map { variable in
      let name = SettingsPatch.trimmed(variable.name)
      guard variable.keepsSavedValue, let savedAs = variable.savedAs else {
        return ["name": .string(name), "value": .string(variable.value), "sensitive": .bool(variable.sensitive)]
      }
      let kept: JSON = ["name": .string(name), "value": "", "sensitive": true, "valueRedacted": true]
      // A renamed variable tells the server where its secret was saved, so the save moves it.
      return savedAs == name ? kept : kept.setting("storedAs", ["server": .string(server), "variable": .string(savedAs)])
    }
    guard http else {
      let values = arguments.map(\.value)
      // A row left blank isn't an argument, but a saved server can have an empty one.
      let args = values == savedArguments ? values : values.filter { !SettingsPatch.trimmed($0).isEmpty }
      return ["enabled": .bool(enabled), "transport": [
        "type": "stdio", "command": .string(SettingsPatch.trimmed(command)), "args": .array(args.map(JSON.string)), "env": .array(entries),
      ]]
    }
    var transport: [String: JSON] = ["type": "http", "url": .string(SettingsPatch.trimmed(url)), "headers": .array(entries)]
    if manualClient {
      var oauth: [String: JSON] = ["clientId": .string(SettingsPatch.trimmed(clientId))]
      if !SettingsPatch.trimmed(issuer).isEmpty { oauth["issuer"] = .string(SettingsPatch.trimmed(issuer)) }
      if !SettingsPatch.trimmed(tokenEndpoint).isEmpty { oauth["tokenEndpoint"] = .string(SettingsPatch.trimmed(tokenEndpoint)) }
      if !clientSecret.isEmpty {
        oauth["clientSecret"] = ["value": .string(clientSecret), "sensitive": true]
      } else if clientSecretSaved {
        oauth["clientSecret"] = ["value": "", "sensitive": true, "valueRedacted": true]
      }
      transport["oauth"] = .object(oauth)
    }
    return ["enabled": .bool(enabled), "transport": .object(transport)]
  }

  /// The settings patch that saves it, for the environment or one project.
  public func patch(enabled: Bool = true, projectId: String? = nil, canSetStartup: Bool = true) -> JSON {
    let name = SettingsPatch.trimmed(name)
    let setsStartup = canSetStartup && !http && eager != openedEager
    let config = config(enabled: enabled)
    if let projectId {
      return SettingsPatch.set("setProjectMcpServer", [
        "projectId": .string(projectId), "name": .string(name),
        "server": setsStartup ? config.setting("eager", .bool(eager)) : config,
      ])
    }
    var fields: [String: JSON] = ["mcpServers": [name: config]]
    if setsStartup { fields["setMcpServerEager"] = ["name": .string(name), "eager": .bool(eager)] }
    return SettingsPatch.set(fields)
  }
}

extension SettingsPatch {
  public static func removeMcpServer(_ name: String, projectId: String?) -> JSON {
    projectId.map { set("removeProjectMcpServer", ["projectId": .string($0), "name": .string(name)]) }
      ?? set("mcpServers", [name: .null])
  }

  /// Switches a saved server without touching its transport or secrets.
  public static func mcpServerEnabled(_ name: String, config: JSON, projectId: String?, _ enabled: Bool) -> JSON {
    let next = config.setting("enabled", .bool(enabled))
    return projectId.map { set("setProjectMcpServer", ["projectId": .string($0), "name": .string(name), "server": next]) }
      ?? set("mcpServers", [name: next])
  }

  /// Servers from before `agentMcpServerUpdates` take the whole list.
  public static func agentMcpServer(_ name: String, off: Bool, settings: JSON, listed: Bool) -> JSON {
    if !listed { return set("setAgentMcpServerOff", ["name": .string(name), "off": .bool(off)]) }
    let rest = (settings["disabledAgentMcpServers"]?.array ?? []).filter { $0 != .string(name) }
    return set("disabledAgentMcpServers", .array(off ? rest + [.string(name)] : rest))
  }

  static var toolsCatalog: [JSON] {
    var command = McpServerDraft(name: "files", transport: [
      "type": "stdio", "command": "npx", "args": ["-y", "server-files", ""],
      "env": [["name": "TOKEN", "value": "", "sensitive": true, "valueRedacted": true]],
    ])
    command.eager = true
    command.variables[0].name = "FILES_TOKEN"
    var remote = McpServerDraft(name: " linear ")
    remote.http = true
    remote.url = "https://mcp.linear.app/mcp"
    remote.manualClient = true
    remote.clientId = "client"
    remote.clientSecret = "secret"
    return [
      command.patch(), command.patch(projectId: "p1"), remote.patch(),
      removeMcpServer("files", projectId: nil), removeMcpServer("files", projectId: "p1"),
      mcpServerEnabled("linear", config: remote.config(), projectId: nil, false),
      agentMcpServer("github", off: true, settings: [:], listed: false),
      agentMcpServer("github", off: false, settings: ["disabledAgentMcpServers": ["github", "files"]], listed: true),
    ]
  }
}

/// Inputs for the MCP gateway's sign-ins.
public enum McpGatewayPayload {
  public static func server(_ name: String, projectId: String? = nil) -> JSON {
    JSON.object(["server": .string(name)]).setting("projectId", projectId.map(JSON.string))
  }

  public static func complete(_ name: String, projectId: String?, callbackUrl: String) -> JSON {
    server(name, projectId: projectId).setting("callbackUrl", .string(callbackUrl))
  }

  /// Before a removal: keeps a grant another configuration still uses.
  public static func signOutBeforeRemoving(_ name: String, projectId: String?) -> JSON {
    server(name).setting("removingFrom", projectId.map(JSON.string) ?? .null)
  }

  public static func servers(projectId: String?) -> JSON { projectId.map { ["projectId": .string($0)] } ?? [:] }

  public static var catalog: [(method: String, payload: JSON)] {
    [
      ("mcpGateway.servers", servers(projectId: nil)), ("mcpGateway.servers", servers(projectId: "p1")),
      ("mcpGateway.signIn.start", server("linear")),
      ("mcpGateway.signIn.complete", complete("linear", projectId: "p1", callbackUrl: "http://localhost:1455/callback?code=x")),
      ("mcpGateway.signOut", server("linear")), ("mcpGateway.signOut", signOutBeforeRemoving("linear", projectId: nil)),
      ("tools.agentMcpServers", [:]),
    ]
  }
}
