import Foundation
import T3Core

/// T3 Connect client (packages/client-runtime/src/relay/managedRelay.ts and
/// authorization/service.ts). The relay never carries traffic: it hands out a
/// short-lived bootstrap credential for an environment's tunnel endpoint, and
/// the client exchanges that at the environment for a token bound to its key.
///
/// Every call needs a Clerk session JWT from the T3 Connect sign-in, minted
/// with the relay's JWT template (`getToken({ template })` in the TS clients).
public enum Relay {
  public struct Environment: Sendable {
    public let environmentId: String
    public let label: String
    public let server: ServerAddress
  }

  public static func environments(relay: URL, clerkToken: String) async throws -> [Environment] {
    var request = URLRequest(url: relay.appendingPathComponent("v1/environments"))
    request.setValue("Bearer \(clerkToken)", forHTTPHeaderField: "Authorization")
    return try await send(request)["environments"]?.array?.compactMap { record in
      guard let id = record["environmentId"]?.string, let base = record["endpoint"]?["httpBaseUrl"]?.string,
        let url = URL(string: base)
      else { return nil }
      return Environment(environmentId: id, label: record["label"]?.string ?? id, server: ServerAddress(httpBase: url))
    } ?? []
  }

  /// Clerk JWT → relay DPoP token → environment bootstrap credential →
  /// environment DPoP token, returned in `Auth.exchange(dpop:)` form.
  public static func connect(
    relay: URL, clerkToken: String, environmentId: String, key: DPoPKey = .stored
  ) async throws -> (ServerAddress, String) {
    let relayToken = try await relayAccessToken(relay: relay, clerkToken: clerkToken, key: key)
    let connectURL = relay.appendingPathComponent("v1/environments/\(environmentId)/connect")
    var request = URLRequest(url: connectURL)
    request.httpMethod = "POST"
    request.setValue("DPoP \(relayToken)", forHTTPHeaderField: "Authorization")
    request.setValue(key.proof(method: "POST", url: connectURL, accessToken: relayToken), forHTTPHeaderField: "DPoP")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = JSON.object(["clientProofKeyThumbprint": .string(key.thumbprint)]).data()
    let connected = try await send(request)
    guard let base = connected["endpoint"]?["httpBaseUrl"]?.string, let url = URL(string: base),
      let credential = connected["credential"]?.string
    else { throw RpcError.failure(connected) }
    let server = ServerAddress(httpBase: url)
    return (server, try await Auth.exchange(server: server, credential: credential, dpop: key))
  }

  static func relayAccessToken(relay: URL, clerkToken: String, key: DPoPKey) async throws -> String {
    var request = URLRequest(url: relay.appendingPathComponent("v1/client/dpop-token"))
    request.httpMethod = "POST"
    request.setValue(key.proof(method: "POST", url: request.url!), forHTTPHeaderField: "DPoP")
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var origin = URLComponents(url: relay, resolvingAgainstBaseURL: false)!
    origin.path = ""
    let fields = [
      ("grant_type", "urn:ietf:params:oauth:grant-type:token-exchange"),
      ("subject_token", clerkToken),
      ("subject_token_type", "urn:ietf:params:oauth:token-type:jwt"),
      ("requested_token_type", "urn:ietf:params:oauth:token-type:access_token"),
      // Must equal the relay issuer, which the TS clients send as the bare origin.
      ("resource", origin.string!),
      ("scope", "environment:connect"),
      ("client_id", "t3-web"),
    ]
    var body = URLComponents()
    body.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
    request.httpBody = Data(body.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B").utf8)
    guard let token = try await send(request)["access_token"]?.string else { throw RpcError.closed("relay issued no token") }
    return token
  }

  static func send(_ request: URLRequest) async throws -> JSON {
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw RpcError.http(status, String(decoding: data, as: UTF8.self)) }
    return try JSON.parse(data)
  }
}
