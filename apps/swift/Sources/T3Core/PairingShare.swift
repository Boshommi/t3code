import Foundation

/// One pairing URL for each address an environment can be reached at (`pairingShareOptions`,
/// `connectedPairingEndpoints`).
public struct PairingShare: Sendable, Equatable, Identifiable {
  public let id: String
  public let label: String
  public let detail: String
  /// Carries the credential.
  public let url: String

  static let hostedApp = "https://app.t3.codes"

  enum Kind { case loopback, lan, tailnet, vpn, everywhere }

  /// The address in use comes first, since it answers right now; then what the server reports, then its T3 Connect
  /// address. Addresses that would name the other device itself are left out, so the list can be empty.
  public static func options(base: URL, viaConnect: Bool, direct: JSON?, tunnelHostname: String?, credential: String) -> [PairingShare] {
    let reported = (direct?.array ?? []).compactMap { entry in
      entry["httpBaseUrl"]?.string.flatMap(URL.init).map { (url: $0, relay: false, tailnet: entry["kind"]?.string == "tailnet") }
    }
    let tunnel = tunnelHostname.flatMap { URL(string: "https://\($0)") }.map { [(url: $0, relay: true, tailnet: false)] } ?? []
    let tailnet = Set(reported.filter(\.tailnet).map { origin($0.url) })
    var seen: Set<String> = []
    return ([(url: base, relay: viaConnect, tailnet: false)] + reported + tunnel).compactMap { candidate in
      let (url, origin) = (candidate.url, origin(candidate.url))
      guard namesThisMachineElsewhere(url), seen.insert(origin).inserted else { return nil }
      let kind = candidate.relay ? .everywhere : kind(url.host() ?? "", tailnet: tailnet.contains(origin))
      let hosted = url.scheme == "https"
      return PairingShare(
        id: origin, label: candidate.relay ? "T3 Connect" : label(kind, url),
        detail: hosted ? "Opens the hosted app, no install needed" : detail(kind),
        url: hosted ? "\(hostedApp)/pair?host=\(escape(url.absoluteString))#token=\(escape(credential))" : "\(origin)/pair#token=\(escape(credential))")
    }
  }

  static func origin(_ url: URL) -> String { "\(url.scheme ?? "http")://\(url.host(percentEncoded: true).map { $0.contains(":") ? "[\($0)]" : $0 } ?? "")\(url.port.map { ":\($0)" } ?? "")" }

  /// `URLSearchParams` encoding.
  private static func escape(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "*-._"))) ?? text
  }

  private static func detail(_ kind: Kind) -> String {
    switch kind {
    case .lan: "Devices on the same network"
    case .tailnet, .vpn: "Devices on your private network"
    case .everywhere: "Reachable from anywhere"
    case .loopback: "Clients on this machine"
    }
  }

  private static func label(_ kind: Kind, _ url: URL) -> String {
    switch kind {
    case .loopback: "This device"
    case .lan: "LAN"
    case .tailnet: url.scheme == "https" ? "Tailscale HTTPS" : "Tailscale"
    case .vpn: "VPN"
    case .everywhere: url.host() ?? "Remote link"
    }
  }

  /// Whether `url` names the same machine on another device, rather than that device itself.
  static func namesThisMachineElsewhere(_ url: URL) -> Bool {
    guard ["http", "https"].contains(url.scheme), let host = url.host()?.lowercased(), !host.isEmpty else { return false }
    return !isLoopback(host) && host != "0.0.0.0" && host != "::"
  }

  public static func isLoopback(_ host: String) -> Bool {
    let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || ipv4(host)?.first == 127
  }

  private static func ipv4(_ host: String) -> [Int]? {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    guard parts.count == 4, parts.allSatisfy({ $0.map((0...255).contains) ?? false }) else { return nil }
    return parts.compactMap { $0 }
  }

  /// `directAddressKind`
  static func kind(_ host: String, tailnet: Bool = false) -> Kind {
    let host = host.lowercased()
    if isLoopback(host) { return .loopback }
    if tailnet || host.hasSuffix(".ts.net") || host.hasPrefix("fd7a:115c:a1e0") { return .tailnet }
    if let parts = ipv4(host) {
      if parts[0] == 100, (64...127).contains(parts[1]) { return .vpn }
      let isPrivate = parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1])
        || parts[0] == 169 && parts[1] == 254
      return isPrivate ? .lan : .everywhere
    }
    if host.contains(":") { return ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains(where: host.hasPrefix) ? .lan : .everywhere }
    return !host.contains(".") || [".lan", ".local", ".home.arpa"].contains(where: host.hasSuffix) ? .lan : .everywhere
  }
}
