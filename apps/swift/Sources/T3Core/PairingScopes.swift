/// What a pairing link can grant (shared/authScopeOptions.ts, client-runtime environmentAccess.ts).
public enum PairingScopes {
  public struct Option: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let detail: String
    public var warning: String?
  }

  public static let options: [Option] = [
    Option(id: "orchestration:read", title: "View environment", detail: "Read threads, status, checkpoints, and configuration."),
    Option(id: "orchestration:operate", title: "Operate tasks", detail: "Start, update, and stop tasks."),
    Option(id: "settings:write", title: "Change environment settings", detail: "Edit environment preferences and keybindings."),
    Option(id: "providers:manage", title: "Manage providers", detail: "Configure, install, sign in to, and update providers and usage sources."),
    Option(id: "environment:maintain", title: "Maintain environment", detail: "Update the server and control environment processes."),
    Option(id: "preview:operate", title: "Control previews", detail: "Open browser previews and host browser automation."),
    Option(id: "diagnostics:read", title: "View diagnostics and usage", detail: "Read process diagnostics, resource history, and usage totals."),
    Option(id: "terminal:read", title: "View terminals", detail: "Read existing terminal output and status."),
    Option(
      id: "terminal:operate", title: "Use terminals", detail: "Create terminals and send input to running shells.",
      warning: "Terminal commands can read or change files within the server account’s permissions."),
    Option(id: "source-control:write", title: "Change source control", detail: "Commit, push, manage branches and repositories, and change pull requests."),
    Option(id: "filesystem:read", title: "Read files", detail: "Browse host files, search workspaces, and inspect local changes."),
    Option(id: "filesystem:write", title: "Write files", detail: "Edit workspace files and save plans to disk."),
    Option(id: "access:read", title: "View access", detail: "Inspect pairing links and authorized clients."),
    Option(
      id: "access:write", title: "Manage access", detail: "Issue and revoke credentials for other clients.",
      warning: "This client can create or revoke access for other devices."),
    Option(id: "relay:read", title: "View relay", detail: "Inspect managed relay connectivity."),
    Option(id: "relay:write", title: "Manage relay", detail: "Update relay preferences or unlink T3 Connect."),
    Option(
      id: "relay:configure", title: "Configure relay (admin)", detail: "Set up or replace T3 Connect, including its trusted pairing credential issuer.",
      warning: "This client can change who can issue pairing credentials."),
  ]

  /// `AuthStandardClientScopes`: everything but relay configuration.
  public static let standard = Set(options.map(\.id)).subtracting(["relay:configure"])
  public static let readOnly: Set<String> = ["orchestration:read", "filesystem:read", "diagnostics:read", "terminal:read"]

  /// Using terminals includes viewing them, both ways.
  public static func toggled(_ scopes: Set<String>, _ scope: String, _ on: Bool) -> Set<String> {
    var next = scopes
    if on {
      next.insert(scope)
      if scope == "terminal:operate" { next.insert("terminal:read") }
    } else {
      next.remove(scope)
      if scope == "terminal:read" { next.remove("terminal:operate") }
    }
    return next
  }
}

/// Inputs for Settings → Connections, Storage and Telemetry.
public enum AccessPayload {
  /// POST /api/auth/pairing-token
  public static func pairing(label: String, scopes: Set<String>) -> JSON {
    let label = SettingsPatch.trimmed(label)
    return JSON.object(["scopes": .array(PairingScopes.options.map(\.id).filter(scopes.contains).map(JSON.string))])
      .setting("label", label.isEmpty ? nil : .string(label))
  }

  /// POST /api/auth/connect-devices/revoke: every session of a device, and its approval.
  public static func revokeDevice(_ proofKey: String) -> JSON { ["proofKeyThumbprint": .string(proofKey)] }

  /// POST /api/auth/clients/revoke
  public static func revokeSession(_ id: String) -> JSON { ["sessionId": .string(id)] }

  /// POST /api/connect/preferences: both, as the server takes them together.
  public static func connectPreferences(publish: Bool, holdWebhooks: Bool) -> JSON {
    ["publishAgentActivity": .bool(publish), "holdWebhooksWhileOffline": .bool(holdWebhooks)]
  }

  /// A code that links another environment to the one it is asked of.
  public static func linkPairing(access: String) -> JSON { ["access": .string(access), "purpose": "peer-link"] }

  /// `expected` names the environment the user picked; a typed address names none.
  public static func link(urls: [String], code: String, access: String, expected: (id: String, label: String)?) -> JSON {
    var input: [String: JSON] = [
      "url": .string(SettingsPatch.trimmed(urls.first ?? "")), "pairingCode": .string(SettingsPatch.trimmed(code)), "access": .string(access),
    ]
    if urls.count > 1 { input["alternateUrls"] = .array(urls.dropFirst().map(JSON.string)) }
    if let expected {
      input["expectedEnvironmentId"] = .string(expected.id)
      input["expectedLabel"] = .string(expected.label)
    }
    return .object(input)
  }

  public static func unlink(_ environmentId: String) -> JSON { ["environmentId": .string(environmentId)] }

  public static func stopSharing(threadId: String, shareId: String, commandId: String) -> JSON {
    [
      "type": "thread.guest-share.close", "commandId": .string(commandId), "threadId": .string(threadId), "shareId": .string(shareId),
    ]
  }

  public static func telemetryTier(_ tier: String) -> JSON { ["tier": .string(tier)] }

  public static var catalog: [(method: String, payload: JSON)] {
    [
      ("/api/auth/pairing-token", pairing(label: " iPad ", scopes: PairingScopes.standard)),
      ("/api/auth/pairing-token", pairing(label: "", scopes: Set(PairingScopes.options.map(\.id)))),
      ("/api/auth/pairing-token", linkPairing(access: "approval-required")),
      ("/api/auth/connect-devices/revoke", revokeDevice("thumbprint")), ("/api/auth/clients/revoke", revokeSession("session-1")),
      ("/api/connect/preferences", connectPreferences(publish: false, holdWebhooks: true)),
      ("peerLinks.list", [:]), ("peerLinks.unlink", unlink("env-1")),
      ("peerLinks.link", link(urls: ["http://10.0.0.2:3773"], code: "ABCD", access: "read-only", expected: nil)),
      ("peerLinks.link", link(urls: ["https://a", "http://b"], code: "ABCD", access: "full-access", expected: ("env-1", "Studio"))),
      ("guestShare.list", [:]),
      ("orchestration.dispatchCommand", stopSharing(threadId: "t1", shareId: "s1", commandId: "c1")),
      ("server.setTelemetryTier", telemetryTier("off")), ("server.reclaimDatabaseSpace", [:]), ("server.runStorageCleanup", [:]),
    ]
  }
}

/// peerLinks.ts `peerLinkHealth` and `peerLinkStatusText`.
public enum PeerLinkHealth: Equatable, Sendable {
  case reachable(expiresInDays: Int?)
  case unreachable(String?)
  case failing(String)
  case expired

  public init(_ link: JSON, nowMs: Double) {
    let expires = link["expiresAt"]?.string.flatMap(Sidebar.parse) ?? .infinity
    let error = link["lastError"]?.string
    if link["status"]?.string == "expired" || expires <= nowMs {
      self = .expired
    } else if link["status"]?.string == "unreachable" {
      self = .unreachable(error)
    } else if let error {
      self = .failing(error)
    } else {
      let days = ((expires - nowMs) / 86_400_000).rounded(.up)
      self = .reachable(expiresInDays: days <= Self.expiryWarningDays ? Int(days) : nil)
    }
  }

  static let expiryWarningDays: Double = 5

  public var text: String {
    switch self {
    case .expired: "Expired. Link it again with a new pairing code."
    case .unreachable(let detail): detail ?? "Not answering right now."
    case .failing(let detail): detail
    case .reachable(let days?): "Expires in \(days) \(days == 1 ? "day" : "days"). Link it again to renew."
    case .reachable(nil): "Reachable"
    }
  }
}
