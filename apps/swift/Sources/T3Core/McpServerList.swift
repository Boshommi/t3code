import Foundation

// client-runtime toolsSettings.ts

/// How Settings → Tools groups and describes the MCP servers `mcpGateway.servers` reports.
public enum McpServerList {
  public enum Group: Int, CaseIterable, Sendable {
    case signedIn, needsSignIn, other

    public var title: String {
      switch self {
      case .signedIn: "Signed in"
      case .needsSignIn: "Needs sign-in"
      case .other: "Other servers"
      }
    }
  }

  public enum Tone: Sendable { case ready, muted, warning, error }

  public struct Note: Equatable, Sendable {
    public let label: String
    public let detail: String
    public let tone: Tone
    public var unreachable = false
  }

  /// The gateway being off is stated once for the section, so rows still group by their sign-in.
  public static func group(_ server: JSON) -> Group {
    if server["signIn"]?.string == "signed-in" { return .signedIn }
    let unavailable = server["unavailable"]?.string
    return server["signIn"]?.string == "signed-out" && (unavailable == nil || unavailable == "labs-off") ? .needsSignIn : .other
  }

  public static func offersSignIn(_ server: JSON) -> Bool {
    server["signIn"]?.string == "signed-out" && server["unavailable"]?.string == nil
  }

  /// What the group's heading does not already say.
  public static func note(_ server: JSON, config: JSON?, inProject: Bool) -> Note? {
    let unavailable = server["unavailable"]?.string
    if server["signIn"]?.string == "signed-in" {
      switch unavailable {
      case "turned-off": return Note(label: "Turned off", detail: "Turned off in settings. T3 Code still holds its sign-in.", tone: .warning)
      case "runs-locally": return Note(label: "Local", detail: "Runs on this machine. T3 Code still holds its sign-in.", tone: .warning)
      case "insecure-address":
        return Note(
          label: "Plain HTTP",
          detail: "Plain HTTP to another machine; T3 Code won't send it a sign-in. T3 Code still holds its sign-in.", tone: .warning)
      default: return nil
      }
    }
    if group(server) == .needsSignIn { return nil }
    switch unavailable {
    case "turned-off": return Note(label: "Turned off", detail: "Turned off in settings.", tone: .muted)
    case "runs-locally": return Note(label: "Local", detail: "Runs on this machine.", tone: .ready)
    case "insecure-address":
      return Note(label: "Plain HTTP", detail: "Plain HTTP to another machine; T3 Code won't send it a sign-in.", tone: .warning)
    default: break
    }
    let everyone = inProject ? "Every agent in this project gets it." : "Every agent gets it."
    switch server["signIn"]?.string {
    case "unreachable":
      return server["unreachableReason"]?.string == "untrusted-certificate"
        ? Note(
          label: "Untrusted certificate",
          detail: "T3 Code couldn't verify the MCP server's TLS certificate when checking for sign-in. If you use a private CA, set NODE_EXTRA_CA_CERTS to its PEM file and restart the T3 Code server.",
          tone: .error, unreachable: true)
        : Note(label: "Unreachable", detail: "Couldn't reach it to check for a sign-in.", tone: .error, unreachable: true)
    case "no-sign-in":
      return config?["transport"]?["headers"]?.array?.isEmpty == false
        ? Note(label: "Uses headers", detail: "Uses the headers set here. \(everyone)", tone: .ready)
        : Note(label: "No sign-in", detail: "Needs no sign-in. \(everyone)", tone: .ready)
    default: return nil
    }
  }

  private static func rank(_ server: JSON) -> Int {
    let unavailable = server["unavailable"]?.string
    if server["signIn"]?.string == "signed-in" { return unavailable == nil || unavailable == "labs-off" ? 0 : 1 }
    switch unavailable {
    case "turned-off": return 3
    case "insecure-address": return 2
    case "runs-locally": return 1
    default: return server["signIn"]?.string == "unreachable" ? 0 : 1
    }
  }

  private static func byName(_ a: JSON, _ b: JSON) -> Bool {
    (a["name"]?.string ?? "").localizedStandardCompare(b["name"]?.string ?? "") == .orderedAscending
  }

  /// The servers by group. Headings are left out when all of them are "other".
  public static func groups(_ servers: [JSON]) -> (groups: [(group: Group, servers: [JSON])], headed: Bool) {
    let groups = Group.allCases.compactMap { group -> (group: Group, servers: [JSON])? in
      let list = servers.filter { self.group($0) == group }.sorted { rank($0) == rank($1) ? byName($0, $1) : rank($0) < rank($1) }
      return list.isEmpty ? nil : (group, list)
    }
    return (groups, groups.count > 1 || groups.first.map { $0.group != .other } ?? false)
  }

  /// What does not work while the gateway is off.
  public static func gatewayOff(_ gateway: JSON) -> String? {
    guard gateway["enabled"]?.bool == false else { return nil }
    let held = Set((gateway["servers"]?.array ?? []).filter { $0["unavailable"]?.string == "labs-off" }.compactMap { $0["signIn"]?.string })
    switch (held.contains("signed-in"), held.contains("signed-out")) {
    case (true, true): return "The MCP gateway is off, so you can't sign in here and agents don't use these sign-ins."
    case (false, true): return "The MCP gateway is off, so you can't sign in here."
    case (true, false): return "The MCP gateway is off, so agents don't use these sign-ins."
    case (false, false): return nil
    }
  }

  // MARK: Servers in the agents' own configs

  /// A project's own servers. An entry without a transport only switches the environment's.
  public static func projectServers(_ settings: JSON, _ projectId: String) -> [String: JSON] {
    (settings["projectSettingsOverrides"]?[projectId]?["mcpServers"]?.object ?? [:]).filter { $0.value["transport"]?.object != nil }
  }

  /// Whether T3 Code gives agents a server of this name (`isT3McpServer`).
  public static func isOurs(_ settings: JSON, _ name: String) -> Bool {
    settings["mcpServers"]?.object?[name] != nil
      || (settings["projectSettingsOverrides"]?.object ?? [:]).values.contains { $0["mcpServers"]?[name]?["transport"]?.object != nil }
  }

  /// Whether agents in T3 Code skip their own server `name`. One T3 Code gives them has its own switch.
  public static func isOff(_ settings: JSON, _ name: String) -> Bool {
    (settings["disabledAgentMcpServers"]?.array ?? []).contains(.string(name)) && !isOurs(settings, name)
  }

  /// Whether T3 Code has the server at the same address and with the same variables, under the name an import gives it.
  public static func isAdded(_ server: JSON, to configs: [String: JSON]) -> Bool {
    guard let found = server["transport"], found.object != nil, let name = server["name"]?.string else { return false }
    return configs.contains { key, config in
      guard McpServerDraft.isSuggested(key, for: name), let saved = config["transport"] else { return false }
      return sameAddress(found, saved) && sameVariables(found, saved)
    }
  }

  private static func sameAddress(_ a: JSON, _ b: JSON) -> Bool {
    guard a["type"] == b["type"] else { return false }
    return a["type"]?.string == "http" ? a["url"] == b["url"] : a["command"] == b["command"] && a["args"] == b["args"]
  }

  private static func sameVariables(_ found: JSON, _ saved: JSON) -> Bool {
    let http = found["type"]?.string == "http"
    let list = { (transport: JSON) in transport[http ? "headers" : "env"]?.array ?? [] }
    let key = { (variable: JSON) in http ? variable["name"]?.string?.lowercased() : variable["name"]?.string }
    var remaining = list(saved)
    let theirs = list(found)
    guard remaining.count == theirs.count else { return false }
    // Exact values pair first: a secret matches any value and could take their partner.
    let secret = { (variable: JSON) in variable["sensitive"]?.bool == true }
    return (theirs.filter { !secret($0) } + theirs.filter(secret)).allSatisfy { variable in
      guard let match = remaining.firstIndex(where: { key($0) == key(variable) && (secret(variable) || $0["value"] == variable["value"]) })
      else { return false }
      remaining.remove(at: match)
      return true
    }
  }

  /// Those that can be added first, then the ones already here, then the ones T3 Code cannot use.
  public static func agentServers(_ servers: [JSON], configs: [String: JSON]) -> [JSON] {
    let rank = { (server: JSON) in server["transport"]?.object == nil ? 2 : isAdded(server, to: configs) ? 1 : 0 }
    return servers.map { ($0, rank($0)) }.sorted { $0.1 == $1.1 ? byName($0.0, $1.0) : $0.1 < $1.1 }.map(\.0)
  }

  /// "Claude · repo, Codex", or a line each with the full folder and file.
  public static func sources(_ server: JSON, full: Bool = false) -> String {
    var labels: [String] = []
    for source in server["sources"]?.array ?? [] {
      let project = source["project"]?.string.map { " · \(full ? $0 : ($0 as NSString).lastPathComponent)" } ?? ""
      let label = (source["agent"]?.string ?? "") + project + (full ? " (\(source["file"]?.string ?? ""))" : "")
      if !labels.contains(label) { labels.append(label) }
    }
    return labels.joined(separator: full ? "\n" : ", ")
  }

  /// `mcpServerTransportSummary`.
  public static func summary(_ transport: JSON) -> String {
    transport["url"]?.string
      ?? ([transport["command"]?.string ?? ""] + (transport["args"]?.array ?? []).compactMap(\.string)).joined(separator: " ")
  }
}
