import Foundation
import T3Core

/// What this Mac's session may do on each environment, from
/// `/api/auth/session`. Unknown permissions allow everything: the server stays
/// authoritative, and older ones report none.
@MainActor @Observable
final class SessionAccess {
  static let shared = SessionAccess()
  private var scopes: [String: Set<String>] = [:]

  func load(_ model: AppModel) async {
    guard let connection = model.viewConnection, let session = try? await connection.get("/api/auth/session"),
      let list = session["permissions"]?.array
    else { return }
    scopes[model.key] = Set(list.compactMap(\.string))
  }

  /// Everything the server listed; nil until it has answered.
  func granted(on model: AppModel) -> Set<String>? { scopes[model.key] }

  /// Only what the server listed.
  func holds(_ scope: String, on model: AppModel) -> Bool { scopes[model.key]?.contains(scope) ?? false }

  func allows(_ scope: String, on model: AppModel) -> Bool { scopes[model.key]?.contains(scope) ?? true }
}
