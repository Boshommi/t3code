import Foundation

/// The machines and services devices come from (packages/contracts/src/device.ts, web `*DeviceHostsSettings.logic.ts`).
public enum DeviceSources {
  /// `DeviceServiceState`: Expo and Simlock hosts travel apart from the others.
  public static func hosts(_ state: JSON) -> [JSON] {
    ["hosts", "easHosts", "simlockHosts"].flatMap { state[$0]?.array ?? [] }
  }

  /// `deviceHubReadiness`: only this machine sets `hostStatus`, so the other hosts count too.
  public static func readiness(_ state: JSON) -> (ready: Bool, busy: Bool) {
    let statuses = (state["hostStatuses"]?.object ?? [:]).values.compactMap { $0["status"]?.string } + [state["hostStatus"]?.string ?? "disabled"]
    let ready = statuses.contains("ready")
    return (ready, !ready && statuses.contains { $0 == "installing" || $0 == "starting" })
  }

  /// `incompleteListings`.
  public static func incomplete(_ status: JSON?) -> [String] {
    guard status?["status"]?.string == "ready" else { return [] }
    let reported = status?["incompletePlatforms"]?.array ?? []
    return ["ios", "android"].filter { platform in
      reported.contains(.string(platform)) || (platform == "android" && status?["androidDiscoveryIncomplete"]?.bool == true)
    }
  }

  // MARK: SSH hosts

  /// The fields that say where a host is, whatever its id and name.
  static func destination(_ host: JSON) -> [JSON] { ["target", "port", "identityFile"].map { host[$0] ?? .null } }

  public static func isSame(_ host: JSON, _ other: JSON) -> Bool { destination(host) == destination(other) }

  public struct Group: Sendable {
    public let host: JSON
    /// The host as each environment has it, by the environment's key.
    public fileprivate(set) var members: [(environment: String, host: JSON)]

    public init(host: JSON, members: [(environment: String, host: JSON)]) { (self.host, self.members) = (host, members) }
  }

  /// `groupDeviceHosts`: nil when the lists can't be told apart by what they reach.
  public static func group(_ lists: [(environment: String, hosts: [JSON])]) -> [Group]? {
    var groups: [Group] = []
    var identities: [String: [JSON]] = [:]
    for list in lists {
      var seen: Set<[JSON]> = []
      for host in list.hosts {
        let place = destination(host)
        let configuration = [host["label"] ?? .null] + place
        let index = groups.firstIndex { destination($0.host) == place }
        let id = host["id"]?.string ?? ""
        if seen.contains(place) || identities[id].map({ $0 != configuration }) == true || index.map({ groups[$0].host["label"] != host["label"] }) == true {
          return nil
        }
        seen.insert(place)
        identities[id] = configuration
        if let index {
          groups[index].members.append((list.environment, host))
        } else {
          groups.append(Group(host: host, members: [(list.environment, host)]))
        }
      }
    }
    return groups
  }

  /// `deviceHostRemoved`: no list has the host any more, so saving an edit would add it back.
  public static func isRemoved(_ original: JSON, from lists: [[JSON]]) -> Bool {
    !lists.isEmpty
      && !lists.joined().contains {
        $0["id"] == original["id"] || ($0["label"] == original["label"] && destination($0) == destination(original))
      }
  }

  public struct Problem: Error, Equatable { public let message: String }

  /// `updateDeviceHosts`. `edited` is the host as it was before the edit.
  public static func update(_ hosts: [JSON], _ host: JSON, remove: Bool = false, edited: JSON? = nil) throws(Problem) -> [JSON] {
    let original = edited ?? host
    func find(_ place: JSON) throws(Problem) -> JSON? {
      let matches = hosts.filter { destination($0) == destination(place) }
      if matches.count > 1 {
        throw Problem(message: "Multiple hosts match this SSH destination. Select the environment to edit its hosts.")
      }
      return matches.first
    }
    let byId = hosts.first { $0["id"] == original["id"] }
    let byPlace = byId == nil ? try find(original) : nil
    if edited != nil, let byPlace, byPlace["label"] != original["label"] { throw Problem(message: "This device host no longer exists.") }
    var existing = byId ?? byPlace
    if existing == nil, !remove { existing = try find(host) }
    if remove { return hosts.filter { existing == nil || $0["id"] != existing?["id"] } }
    guard let existing else { return hosts + [host] }
    return hosts.map { $0["id"] == existing["id"] ? host.setting("id", existing["id"]) : $0 }
  }

  /// `parseDeviceHostDraft`: nil until the host can be saved.
  public static func ssh(id: String, label: String, target: String, identityFile: String, port: String) -> JSON? {
    let (label, target, file, port) = (
      SettingsPatch.trimmed(label), SettingsPatch.trimmed(target), SettingsPatch.trimmed(identityFile), SettingsPatch.trimmed(port)
    )
    let number = Int(port)
    guard !target.isEmpty, !target.hasPrefix("-"), !target.contains(where: \.isWhitespace) else { return nil }
    guard port.isEmpty || number.map({ (1...65535).contains($0) }) == true else { return nil }
    var host: [String: JSON] = ["kind": "ssh", "id": .string(id), "label": .string(label.isEmpty ? target : label), "target": .string(target)]
    if !file.isEmpty { host["identityFile"] = .string(file) }
    if let number { host["port"] = .number(Double(number)) }
    return .object(host)
  }

  // MARK: Expo and Simlock hosts

  public static func newExpo(id: String) -> JSON {
    [
      "kind": "eas", "id": .string(id), "label": "Expo Simulators", "accessToken": "", "maxSessionMinutes": 30, "idleMinutes": 10,
      "maxConcurrentSessions": 2,
    ]
  }

  public static func newSimlock(id: String) -> JSON {
    ["kind": "simlock", "id": .string(id), "label": "Simlock", "gatewayUrl": "", "agentToken": "", "maxLeases": 2, "maxLeaseMinutes": 60]
  }

  /// `updateEasDeviceHosts` and `updateSimlockDeviceHosts`: replaces the host with its id, or adds it.
  /// `keeping` names a secret each list keeps its own value of: a saved one arrives redacted.
  public static func upsert(_ hosts: [JSON], _ host: JSON, keeping secret: String? = nil) -> [JSON] {
    let existing = hosts.first { $0["id"] == host["id"] }
    let next = secret.map { host.setting($0, existing?[$0] ?? "") } ?? host
    return existing == nil ? hosts + [next] : hosts.map { $0["id"] == host["id"] ? next : $0 }
  }

  public static func remove(_ hosts: [JSON], _ host: JSON) -> [JSON] { hosts.filter { $0["id"] != host["id"] } }

  private static func within(_ host: JSON, _ field: String, _ range: ClosedRange<Int>) -> Bool { host[field]?.int.map(range.contains) == true }

  /// Why an Expo host cannot be saved.
  public static func expoProblem(_ host: JSON) -> String? {
    let (session, idle) = (host["maxSessionMinutes"]?.int ?? 0, host["idleMinutes"]?.int ?? 0)
    if within(host, "maxSessionMinutes", 1...115), within(host, "idleMinutes", 1...60), within(host, "maxConcurrentSessions", 1...20),
      host["label"]?.string?.isEmpty == false, idle < session
    { return nil }
    return session > 0 && idle >= session
      ? "Idle minutes must be smaller than session minutes." : "Give the host a label and limits within the ranges shown."
  }

  /// `simlockDeviceHostProblem`.
  public static func simlockProblem(_ host: JSON) -> String? {
    if host["label"]?.string?.isEmpty != false { return "Give the host a label." }
    if host["gatewayUrl"]?.string?.range(of: #"^https?://[^\s/]+/?$"#, options: .regularExpression) == nil {
      return "Enter the gateway's origin, such as https://gateway.example.ts.net:4700."
    }
    return within(host, "maxLeases", 1...20) && within(host, "maxLeaseMinutes", 5...240) ? nil : "Keep the limits within the ranges shown."
  }

  /// `easSessionLimits`.
  public static func expoLimits(_ host: JSON) -> String {
    let sessions = host["maxConcurrentSessions"]?.int ?? 2
    return "Up to \(sessions) session\(sessions == 1 ? "" : "s") at once, each stopped after \(host["maxSessionMinutes"]?.int ?? 30) min or \(host["idleMinutes"]?.int ?? 10) idle min"
  }

  /// `simlockLeaseLimits`.
  public static func simlockLimits(_ host: JSON) -> String {
    let leases = host["maxLeases"]?.int ?? 2
    return "Up to \(leases) device\(leases == 1 ? "" : "s") at once, each released after \(host["maxLeaseMinutes"]?.int ?? 60) min"
  }

  // MARK: Calls

  public static func configure(enabled: Bool? = nil, agentAccess: Bool? = nil) -> JSON {
    JSON.object([:]).setting("enabled", enabled.map(JSON.bool)).setting("agentAccessEnabled", agentAccess.map(JSON.bool))
      .setting("onboardingCompleted", enabled == true ? true : nil)
  }

  public static func list(update tool: String? = nil, inspect: Bool = false, retry host: String? = nil) -> JSON {
    JSON.object([:]).setting("updateTool", tool.map(JSON.string)).setting("inspectOnly", inspect ? true : nil)
      .setting("retryHostId", host.map(JSON.string))
  }

  /// `token` is nil to ask about the one saved with `hostId`.
  public static func expoAccount(hostId: String?, token: JSON?) -> JSON {
    JSON.object([:]).setting("hostId", hostId.map(JSON.string)).setting("accessToken", token)
  }

  /// Without an address, the gateway the machine's own agent-device uses.
  public static func simlockIdentity(gatewayUrl: String? = nil, hostId: String? = nil, token: JSON? = nil) -> JSON {
    JSON.object([:]).setting("gatewayUrl", gatewayUrl.map(JSON.string)).setting("hostId", hostId.map(JSON.string)).setting("agentToken", token)
  }

  static let catalog: [(method: String, payload: JSON)] = [
    ("device.configure", configure(enabled: true)), ("device.configure", configure(enabled: false, agentAccess: false)),
    ("device.configure", configure(agentAccess: true)), ("device.list", list()), ("device.list", list(update: "hub")),
    ("device.list", list(inspect: true)), ("device.list", list(retry: "host-1")),
    ("device.testHost", ssh(id: "host-1", label: "", target: "me@mini", identityFile: " ~/.ssh/id ", port: "2222") ?? .null),
    ("device.easAccount", expoAccount(hostId: "host-1", token: nil)), ("device.easAccount", expoAccount(hostId: nil, token: "")),
    ("device.easAccount", expoAccount(hostId: "host-1", token: ["provider": "work", "reference": "op://Private/Expo/token"])),
    ("device.simlockIdentity", simlockIdentity()),
    ("device.simlockIdentity", simlockIdentity(gatewayUrl: "https://gateway.example.ts.net:4700", hostId: "host-1")),
    ("device.simlockIdentity", simlockIdentity(gatewayUrl: "http://10.0.0.2:4700", token: "token")),
  ]
}

extension JSON {
  public var hostId: String { self["id"]?.string ?? "" }
  /// `local`, `ssh`, `eas` or `simlock`.
  public var hostKind: String { self["kind"]?.string ?? "ssh" }
}

extension SettingsPatch {
  static var deviceCatalog: [JSON] {
    let host = DeviceSources.ssh(id: "host-1", label: "Mac mini", target: "me@mini", identityFile: "", port: "") ?? .null
    let moved = (try? DeviceSources.update([host], host.setting("target", "me@studio"), edited: host)) ?? []
    let expo = DeviceSources.newExpo(id: "host-2")
    let simlock = DeviceSources.newSimlock(id: "host-3").setting("gatewayUrl", "https://gateway.example.ts.net:4700")
    return [
      set("deviceHosts", .array(moved)), set("easDeviceHosts", .array(DeviceSources.upsert([], expo, keeping: "accessToken"))),
      set("simlockDeviceHosts", .array(DeviceSources.upsert([simlock], simlock.setting("maxLeases", 4)))),
      set("simlockDeviceHosts", .array(DeviceSources.remove([simlock], simlock))),
    ]
  }
}
