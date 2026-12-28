import Foundation

// Who can reach each environment (client-runtime `accessMatrix.ts`, `environmentAccess.ts`).

/// One session of `subscribeAuthAccess`.
public struct AccessSession: Sendable, Equatable {
  public let id: String
  public let subject: String
  public let scopes: [String]
  let method: String
  public let client: JSON
  public let issuedAt: String
  /// Milliseconds.
  let lastConnectedAt: Double?
  let connected: Bool
  let current: Bool
  let proofKey: String?

  init(_ json: JSON) {
    id = json["sessionId"]?.string ?? ""
    subject = json["subject"]?.string ?? ""
    scopes = (json["permissions"] ?? json["scopes"])?.array?.compactMap(\.string) ?? []
    method = json["method"]?.string ?? ""
    client = json["client"] ?? .null
    issuedAt = json["issuedAt"]?.string ?? ""
    lastConnectedAt = json["lastConnectedAt"]?.string.flatMap(Sidebar.parse)
    connected = json["connected"]?.bool ?? false
    current = json["current"]?.bool ?? false
    proofKey = json["proofKeyThumbprint"]?.string
  }

  /// `clientSessionName`
  public var name: String {
    if let label = client["label"]?.string { return label }
    let parts = [client["os"]?.string, client["browser"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? subject : parts.joined(separator: " · ")
  }

  var isLive: Bool { current || connected }
  /// Sessions T3 Connect minted for a device signed in to the linked account.
  public var isConnect: Bool { subject == "cloud-connect" }
  /// `lastConnectedMs`
  var lastConnected: Double { isLive ? .infinity : lastConnectedAt ?? -.infinity }
  var canOperate: Bool { scopes.contains("terminal:operate") || scopes.contains("orchestration:operate") }

  /// The machine a session says it is, for one signed in with the machine-to-machine flow. Only for display.
  var linkedMachine: String? {
    let prefix = "T3 Code · "
    guard subject == "mcp-client", let label = client["label"]?.string, label.hasPrefix(prefix) else { return nil }
    let name = SettingsPatch.trimmed(String(label.dropFirst(prefix.count)))
    return name.isEmpty ? nil : name
  }
}

/// A pairing link, or a T3 Connect device waiting for approval.
public struct AccessLink: Sendable, Equatable {
  public let id: String
  public let label: String?
  public let scopes: [String]
  public let createdAt: String
  public let expiresAt: String
  /// `connectDeviceRequest`
  public let request: JSON?

  init(_ json: JSON) {
    id = json["id"]?.string ?? ""
    label = json["label"]?.string
    scopes = (json["permissions"] ?? json["scopes"])?.array?.compactMap(\.string) ?? []
    createdAt = json["createdAt"]?.string ?? ""
    expiresAt = json["expiresAt"]?.string ?? ""
    request = json["connectDeviceRequest"].flatMap { $0.isNull ? nil : $0 }
  }

  /// Milliseconds.
  public var expires: Double { Sidebar.parse(expiresAt) ?? .infinity }
}

/// An environment's access snapshot, and the changes to it.
public struct AccessLists: Sendable, Equatable {
  private var snapshot: JSON

  public init(_ snapshot: JSON) { self.snapshot = snapshot }

  /// `applyAuthAccessStreamEvent`: what `current` becomes with one event.
  public static func apply(_ event: JSON, to current: AccessLists?) -> AccessLists? {
    let payload = event["payload"] ?? .null
    var next = current?.snapshot ?? .null
    func change(_ list: String, _ key: String, _ insert: Bool) {
      var values = next[list]?.array ?? []
      let at = values.firstIndex { $0[key] == payload[key] }
      if !insert { if let at { values.remove(at: at) } } else if let at { values[at] = payload } else { values.append(payload) }
      next = next.setting(list, .array(values))
    }
    switch event["type"]?.string {
    case "snapshot": return AccessLists(payload)
    case "pairingLinkUpserted": change("pairingLinks", "id", true)
    case "pairingLinkRemoved": change("pairingLinks", "id", false)
    case "clientUpserted": change("clientSessions", "sessionId", true)
    case "clientRemoved": change("clientSessions", "sessionId", false)
    default: break
    }
    return current == nil ? nil : AccessLists(next)
  }

  private var allLinks: [AccessLink] { (snapshot["pairingLinks"]?.array ?? []).map(AccessLink.init).sorted { $0.createdAt > $1.createdAt } }
  public var links: [AccessLink] { allLinks.filter { $0.request == nil } }
  public var requests: [AccessLink] { allLinks.filter { $0.request != nil } }
  public var sessions: [AccessSession] { (snapshot["clientSessions"]?.array ?? []).map(AccessSession.init) }
  /// Approved T3 Connect devices; nil on older servers, which cannot hold devices for approval.
  public var devices: [JSON]? { snapshot["connectDevices"]?.array }
}

/// Who can reach one environment, as far as this app knows.
public struct AccessEnvironment: Sendable, Equatable, Identifiable {
  /// `denied`: this client may not see who has access. `pending` also while offline.
  public enum Read: Sendable, Equatable { case ready, pending, failed, denied }

  public let id: String
  public let label: String
  public let machine: String
  public let online: Bool
  public let read: Read
  public var failure: String?
  public let canWrite: Bool
  public let canCreateLink: Bool
  public let lists: AccessLists?
  /// The host's setting, nil on older servers.
  public let approvalRequired: Bool?

  public init(
    id: String, label: String, machine: String, online: Bool, read: Read, failure: String? = nil, canWrite: Bool, canCreateLink: Bool,
    lists: AccessLists?, approvalRequired: Bool?
  ) {
    (self.id, self.label, self.machine, self.online, self.read, self.failure) = (id, label, machine, online, read, failure)
    (self.canWrite, self.canCreateLink, self.lists, self.approvalRequired) = (canWrite, canCreateLink, lists, approvalRequired)
  }
}

/// What one environment reports about a client: its sessions, or a standing approval.
public struct AccessPlace: Sendable, Equatable, Identifiable {
  public var environment: AccessEnvironment
  /// The one connected last comes first.
  public let sessions: [AccessSession]
  /// The T3 Connect approval, which lets a device in even while it has no session.
  public let approved: JSON?
  public var id: String { sessions.first?.id ?? environment.id }

  var isLive: Bool { sessions.contains(where: \.isLive) }
  /// Only remembered, because its environment stopped answering.
  public var isUnanswered: Bool { environment.read != .ready }
  var lastConnected: Double { sessions.first?.lastConnected ?? -.infinity }
  var name: String { sessions.first?.name ?? AccessClients.deviceName(approved?["client"]) }

  /// `accessPlaceState`
  func state(_ now: Date) -> AccessState {
    if isLive { return .now }
    guard let last = sessions.first?.lastConnectedAt else { return .text("Can connect") }
    return .text(AccessClients.ago(last, now))
  }

  public func label(_ now: Date) -> String { isUnanswered ? "Unknown" : state(now).label }

  /// `accessPlaceDetails`: name, address, and when it paired.
  public func details(_ kind: AccessRow.Kind, date: (String) -> String) -> String {
    // The sessions on a look-alikes page share their name, which is its title.
    [
      kind == .sessions ? nil : name, sessions.first?.client["ipAddress"]?.string,
      kind == .sessions ? sessions.first.map { "Paired \(date($0.issuedAt))" } : nil,
      sessions.count > 1 ? AccessClients.count(sessions.count, "session") : nil,
    ].compactMap { $0 }.joined(separator: " · ")
  }

  public var scopes: [String] { sessions.flatMap(\.scopes).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
}

public enum AccessState: Sendable, Equatable {
  case now, none, waiting
  case text(String)
  case unknown(failed: Bool)

  public var label: String {
    switch self {
    case .now: "Now"
    case .none: "No access"
    case .waiting: "Wants access"
    case .text(let text): text
    case .unknown(let failed): failed ? "Couldn't check" : "Checking…"
    }
  }
}

public struct AccessRow: Sendable, Equatable, Identifiable {
  /// `own`: this device. `device`: one device key. `sessions`: sessions without a key that look alike, which may be
  /// different devices. `request`: waits for approval. `link`: a pairing link nobody has used yet.
  public enum Kind: Int, Sendable { case request, own, device, sessions, link }

  public let id: String
  public let kind: Kind
  public let name: String
  public var detail: String?
  public let deviceType: String
  /// The icon of a row that is another machine linked to these.
  public var machine: String?
  public let proofKey: String?
  public var places: [AccessPlace]
  public var link: AccessLink?
  /// By `AccessEnvironment.id`.
  public let states: [String: AccessState]
}

public enum AccessClients {
  // MARK: Rows

  /// The environments that get a column: reachable, and willing to say who has access.
  public static func columns(_ environments: [AccessEnvironment]) -> [AccessEnvironment] {
    environments.filter { $0.online && $0.read != .denied }
  }

  private struct Group {
    let id: String
    let kind: AccessRow.Kind
    let proofKey: String?
    var places: [AccessPlace] = []
  }

  /// Every client once: what waits for approval, this device, the others by name, then the open pairing links.
  /// `deviceKey` is this device's own; nil while unknown.
  public static func rows(_ environments: [AccessEnvironment], deviceKey: String?, now: Date) -> [AccessRow] {
    let columns = columns(environments)
    let nowMs = now.timeIntervalSince1970 * 1000
    var groups: [Group] = []
    var rows: [AccessRow] = []
    func states(_ has: (AccessEnvironment) -> AccessState?) -> [String: AccessState] {
      Dictionary(
        columns.map { ($0.id, $0.read == .ready ? has($0) ?? .none : .unknown(failed: $0.read == .failed)) }, uniquingKeysWith: { first, _ in first })
    }
    for environment in columns {
      for client in clients(environment, deviceKey: deviceKey) {
        if let at = groups.firstIndex(where: { $0.id == client.id }) { groups[at].places += client.places } else { groups.append(client) }
      }
      for link in environment.lists?.requests ?? [] where link.expires > nowMs {
        let client = link.request?["client"]
        rows.append(
          AccessRow(
            id: "request:\(environment.id):\(link.id)", kind: .request, name: deviceName(client), detail: "Wants access",
            deviceType: client?["deviceType"]?.string ?? "unknown", proofKey: nil,
            places: [AccessPlace(environment: environment, sessions: [], approved: nil)], link: link,
            states: states { $0.id == environment.id ? .waiting : nil }))
      }
      for link in environment.lists?.links ?? [] where link.expires > nowMs {
        rows.append(
          AccessRow(
            id: "link:\(environment.id):\(link.id)", kind: .link, name: link.label ?? "Pairing link", detail: "Pairing link open",
            deviceType: "unknown", proofKey: nil, places: [AccessPlace(environment: environment, sessions: [], approved: nil)], link: link,
            states: states { $0.id == environment.id ? .text(timeLeft(link.expires - nowMs)) : nil }))
      }
    }
    rows += groups.map { group in
      let best = latest(group.places)
      let linked = group.kind == .sessions ? group.places[0].sessions[0].linkedMachine : nil
      let limited = group.places.contains { !$0.sessions.isEmpty } && !group.places.contains { $0.sessions.contains(where: \.canOperate) }
      let marks = [
        linked != nil ? "Linked machine" : group.kind == .sessions && group.places.count > 1 ? count(group.places.count, "session") : nil,
        limited ? "Limited" : nil,
      ].compactMap { $0 }
      return AccessRow(
        id: group.id, kind: group.kind, name: linked ?? reportedName(group.places),
        detail: group.kind == .own ? "This device" : marks.isEmpty ? nil : marks.joined(separator: " · "),
        deviceType: (best.sessions.first?.client ?? best.approved?["client"])?["deviceType"]?.string ?? "unknown",
        machine: linked.map { name in environments.first { $0.label == name }?.machine ?? "server" }, proofKey: group.proofKey, places: group.places,
        states: states { environment in
          let here = group.places.filter { $0.environment.id == environment.id }
          return here.isEmpty ? nil : latest(here).state(now)
        })
    }
    return rows.sorted {
      if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
      let order = $0.name.localizedCompare($1.name)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }

  /// Sessions are one client only when they share a device key.
  private static func clients(_ environment: AccessEnvironment, deviceKey: String?) -> [Group] {
    guard let lists = environment.lists else { return [] }
    var own: [AccessSession] = []
    var keys: [String] = []
    var byKey: [String: [AccessSession]] = [:]
    var groups: [Group] = []
    for session in lists.sessions {
      if session.current || session.proofKey != nil && session.proofKey == deviceKey {
        own.append(session)
      } else if let key = session.proofKey {
        if byKey[key] == nil { keys.append(key) }
        byKey[key, default: []].append(session)
      } else {
        groups.append(
          Group(
            id: "sessions:\(lookAlike(session))", kind: .sessions, proofKey: nil,
            places: [AccessPlace(environment: environment, sessions: [session], approved: nil)]))
      }
    }
    let approvals = Dictionary(
      (lists.devices ?? []).compactMap { device in device["proofKeyThumbprint"]?.string.map { ($0, device) } }, uniquingKeysWith: { _, last in last })
    keys += (lists.devices ?? []).compactMap { $0["proofKeyThumbprint"]?.string }.filter { byKey[$0] == nil }
    func recent(_ sessions: [AccessSession]) -> [AccessSession] { sessions.sorted { $0.lastConnected > $1.lastConnected } }
    let approval = deviceKey.flatMap { approvals[$0] }
    if !own.isEmpty || approval != nil {
      groups.append(
        Group(
          id: "self", kind: .own, proofKey: deviceKey, places: [AccessPlace(environment: environment, sessions: recent(own), approved: approval)]))
    }
    for key in keys where key != deviceKey {
      groups.append(
        Group(
          id: "device:\(key)", kind: .device, proofKey: key,
          places: [AccessPlace(environment: environment, sessions: recent(byKey[key] ?? []), approved: approvals[key])]))
    }
    return groups
  }

  private static func lookAlike(_ session: AccessSession) -> String {
    [
      session.linkedMachine == nil ? "" : "linked", session.name, session.client["deviceType"]?.string ?? "", session.client["os"]?.string ?? "",
      session.client["browser"]?.string ?? "",
    ].joined(separator: "\u{0}")
  }

  private static func latest(_ places: [AccessPlace]) -> AccessPlace {
    places.dropFirst().reduce(places[0]) { $1.lastConnected > $0.lastConnected ? $1 : $0 }
  }

  /// The name most environments report, and among equals the one from the latest connection.
  private static func reportedName(_ places: [AccessPlace]) -> String {
    var names: [(name: String, count: Int, last: Double)] = []
    for place in places {
      if let at = names.firstIndex(where: { $0.name == place.name }) {
        names[at] = (place.name, names[at].count + 1, max(names[at].last, place.lastConnected))
      } else {
        names.append((place.name, 1, place.lastConnected))
      }
    }
    return names.dropFirst().reduce(names[0]) { $1.count > $0.count || $1.count == $0.count && $1.last > $0.last ? $1 : $0 }.name
  }

  static func deviceName(_ client: JSON?) -> String {
    client?["label"]?.string ?? client?["os"]?.string ?? client?["browser"]?.string ?? "Unknown device"
  }

  /// `describeConnectDeviceClient`
  public static func describe(_ client: JSON?) -> String {
    let parts = ["label", "os", "browser", "ipAddress"].compactMap { client?[$0]?.string }.filter { !$0.isEmpty }
    let unique = parts.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    return unique.isEmpty ? "Unknown device" : unique.joined(separator: " · ")
  }

  // MARK: Words

  static func count(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

  public static func scopeCount(_ scopes: [String]) -> String { count(scopes.count, "scope") }

  /// `formatRelativeTimeLabel`
  static func ago(_ ms: Double, _ now: Date) -> String {
    let minutes = Int(max(0, now.timeIntervalSince1970 * 1000 - ms) / 60_000)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes)m ago" }
    return minutes < 1440 ? "\(minutes / 60)h ago" : "\(minutes / 1440)d ago"
  }

  /// `openLinkLeft`: whole minutes, hours or days.
  public static func timeLeft(_ ms: Double) -> String {
    let minutes = Int(min(ms, 1e13) / 60_000)
    if minutes < 1 { return "<1m left" }
    if minutes < 60 { return "\(minutes)m left" }
    return minutes < 48 * 60 ? "\(minutes / 60)h left" : "\(minutes / 1440)d left"
  }

  /// `formatExpiresInLabel`
  public static func expiresIn(_ expires: Double, now: Date) -> String {
    let left = expires - now.timeIntervalSince1970 * 1000
    if left <= 0 { return "Expired" }
    let seconds = Int(min(left, 1e13) / 1000)
    if seconds < 5 { return "Expires in a moment" }
    let units = [(seconds / 86_400, "d"), (seconds % 86_400 / 3600, "h"), (seconds % 3600 / 60, "m"), (seconds % 60, "s")]
    return "Expires in " + units.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
  }

  private static func labels(_ environments: [AccessEnvironment]) -> String { environments.map(\.label).joined(separator: ", ") }

  /// What an empty list says; nil when a failed read has a row of its own.
  public static func emptyNote(_ environments: [AccessEnvironment]) -> String? {
    let columns = columns(environments)
    if columns.contains(where: { $0.read == .pending }) { return "Checking…" }
    if !environments.contains(where: \.online) { return "No connected environments." }
    return hiddenNote(environments) ?? (columns.allSatisfy { $0.read == .ready } ? "No authorized clients." : nil)
  }

  static func hiddenNote(_ environments: [AccessEnvironment]) -> String? {
    let hidden = environments.filter { $0.online && $0.read == .denied }
    return hidden.isEmpty ? nil : "Can't see clients on \(labels(hidden))."
  }

  /// The lines under the list: what it leaves out, and why.
  public static func notes(_ environments: [AccessEnvironment]) -> [String] {
    let offline = environments.filter { !$0.online }
    let denied = environments.filter { $0.online && $0.canWrite && !$0.canCreateLink }
    return [
      offline.isEmpty ? nil : "Not shown while offline: \(labels(offline))", hiddenNote(environments),
      denied.isEmpty ? nil : "Pairing links are off by policy on \(labels(denied)).",
    ].compactMap { $0 }
  }

  /// A client's row for its open page: an environment that has stopped answering since keeps its place there.
  public static func withUnanswered(_ row: AccessRow?, seen: AccessRow?, _ environments: [AccessEnvironment]) -> AccessRow? {
    let unanswered = (seen?.places ?? []).compactMap { place -> AccessPlace? in
      guard let environment = environments.first(where: { $0.id == place.environment.id }), [.pending, .failed].contains(environment.read) else {
        return nil
      }
      var place = place
      place.environment = environment
      return place
    }
    guard var base = row ?? seen, row != nil || !unanswered.isEmpty else { return nil }
    base.places = (row?.places ?? []) + unanswered
    return base
  }

  /// `clientPageNote`
  public static func pageNote(_ row: AccessRow, _ revocation: DeviceRevocation?) -> String? {
    var lines: [String] = []
    let unanswered = row.places.filter(\.isUnanswered).map(\.environment).reduce(into: [AccessEnvironment]()) { list, next in
      if !list.contains(where: { $0.id == next.id }) { list.append(next) }
    }
    if !unanswered.isEmpty { lines.append("May still have access to \(labels(unanswered)).") }
    let locked = revocation?.locked
      ?? (row.kind == .sessions ? row.places.filter { !$0.isUnanswered && !$0.environment.canWrite }.map(\.environment) : [])
    if row.kind == .device, revocation == nil {
      lines.append("This may be the device you're using.")
    } else if row.kind == .own {
      lines.append("You can't revoke the device you're using.")
    } else if row.kind == .sessions, row.machine == nil, row.places.count > 1 {
      lines.append("They look the same, but may be different devices.")
    } else if !locked.isEmpty {
      lines.append("You can't revoke clients on \(labels(locked)).")
    }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }

  // MARK: Revoking

  /// Where a device can be revoked from here.
  public struct DeviceRevocation: Sendable, Equatable {
    public let proofKey: String
    public let name: String
    /// The only environments a confirmed revoke writes to.
    public var targets: [AccessEnvironment]
    /// It has access there, and this client may not take it away.
    var locked: [AccessEnvironment]
    /// Whether it has access there can't be known now.
    var unknown: [AccessEnvironment]

    public func only(_ environment: AccessEnvironment) -> Self {
      var copy = self
      (copy.targets, copy.locked, copy.unknown) = ([environment], [], [])
      return copy
    }
  }

  /// Nil for anything but another device's row, also while this device's own key is unknown: it could be this device.
  public static func revocation(_ row: AccessRow, _ environments: [AccessEnvironment], deviceKey: String?) -> DeviceRevocation? {
    guard row.kind == .device, let key = row.proofKey, let deviceKey, key != deviceKey else { return nil }
    let holders = row.places.filter { !$0.isUnanswered }.map(\.environment)
    return DeviceRevocation(
      proofKey: key, name: row.name, targets: holders.filter(\.canWrite), locked: holders.filter { !$0.canWrite },
      unknown: environments.filter { $0.read != .ready })
  }

  public struct Copy: Sendable, Equatable {
    public let title: String
    public let message: String
    public let confirm: String
  }

  public static func copy(_ revocation: DeviceRevocation, _ row: AccessRow) -> Copy {
    let (name, targets) = (revocation.name, revocation.targets)
    let lookAlike = targets.contains { target in
      target.lists?.sessions.contains { !$0.current && $0.proofKey == nil && $0.name == name } ?? false
    }
    let kept = revocation.unknown + revocation.locked
    let returns = targets.filter { $0.approvalRequired != true }
    return Copy(
      title: targets.count == 1 ? "Revoke \(name) on \(targets[0].label)?" : "Revoke \(name) on \(targets.count) environments?",
      message: [
        "This signs this client out of \(labels(targets)).", lookAlike ? "If the other \(name) is the same device, revoke that one too." : nil,
        kept.isEmpty ? nil : "It may keep its access to \(labels(kept)).",
        signsBackIn(row) && !returns.isEmpty ? "On \(labels(returns)) it can sign back in through T3 Connect, because approval is off." : nil,
      ].compactMap { $0 }.joined(separator: "\n\n"),
      confirm: targets.count == 1 ? "Revoke" : "Revoke on \(targets.count)")
  }

  public static func signsBackIn(_ row: AccessRow) -> Bool { row.places.contains { $0.approved != nil || $0.sessions.contains(where: \.isConnect) } }

  /// `sessionRevocationCopy`
  public static func copy(_ place: AccessPlace, deviceKey: String?, date: (String) -> String) -> Copy {
    let session = place.sessions[0]
    let address = session.client["ipAddress"]?.string.map { " at \($0)" } ?? ""
    return Copy(
      title: "Revoke this session on \(place.environment.label)?",
      message: "\(session.name)\(address), paired \(date(session.issuedAt)).\n\n"
        + consequence(session, deviceKey: deviceKey, approvalRequired: place.environment.approvalRequired),
      confirm: "Revoke")
  }

  /// `revokeClientConsequence`
  static func consequence(_ session: AccessSession, deviceKey: String?, approvalRequired: Bool?) -> String {
    if let key = session.proofKey, key == deviceKey { return "The session you're using now stays." }
    let scope = session.proofKey != nil && deviceKey != nil
      ? "Its other sessions here end too. " : session.method == "dpop-access-token" ? "Its other sessions here can end too. " : ""
    return scope
      + (!session.isConnect
        ? "It needs a new pairing link to connect again."
        : approvalRequired == true
          ? "It needs approval to connect again." : "It can sign back in through T3 Connect, because approval is off.")
  }

  /// Where "sign out all other clients" has something to revoke and this client may do it.
  public static func otherTargets(_ environments: [AccessEnvironment], deviceKey: String?) -> [AccessEnvironment] {
    environments.filter { environment in
      guard environment.online, environment.canWrite, environment.read != .pending else { return false }
      guard let lists = environment.lists else { return true }
      if lists.sessions.contains(where: { !$0.current }) || !lists.links.isEmpty { return true }
      // The server spares only the device whose key signed the asking session.
      let kept = lists.sessions.contains { $0.method == "dpop-access-token" } ? deviceKey : nil
      return lists.devices?.contains { $0["proofKeyThumbprint"]?.string != kept } ?? false
    }
  }

  /// `revokesConnectDevices`
  public static func revokesConnect(_ lists: AccessLists?) -> Bool {
    guard let lists else { return true }
    return !(lists.devices ?? []).isEmpty || lists.sessions.contains { !$0.current && $0.isConnect }
  }

  public static func otherCopy(_ environments: [AccessEnvironment]) -> Copy {
    let machines = environments.flatMap { $0.lists?.sessions.compactMap(\.linkedMachine) ?? [] }
      .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    let returns = environments.filter { $0.approvalRequired != true && revokesConnect($0.lists) }
    return Copy(
      title: environments.count == 1
        ? "Sign out all other clients on \(environments[0].label)?" : "Sign out all other clients on \(environments.count) environments?",
      message: [
        "This signs every other client out of \(labels(environments)) and ends unused pairing links.",
        machines.isEmpty ? nil : "Links from other machines stop working: \(machines.joined(separator: ", ")).",
        returns.isEmpty ? nil : "On \(labels(returns)) they can sign back in through T3 Connect, because approval is off.",
      ].compactMap { $0 }.joined(separator: "\n\n"),
      confirm: "Sign out all other clients")
  }

  /// `revokedOtherClientsMessage`
  public static func revokedOthers(_ count: Int) -> String {
    count == 0 ? "Revoked access for all other devices" : count == 1 ? "Revoked 1 other client" : "Revoked \(count) clients"
  }

  // MARK: Permissions

  /// `grantedPermissionsLabel`: what a set of scopes amounts to, in a word.
  public static func permissions(_ scopes: Set<String>) -> String {
    let known = Set(PairingScopes.options.map(\.id))
    let granted = scopes.intersection(known)
    if granted == known { return "Full" }
    return granted == PairingScopes.standard ? "Standard" : granted == PairingScopes.readOnly ? "Read only" : "Custom"
  }
}
