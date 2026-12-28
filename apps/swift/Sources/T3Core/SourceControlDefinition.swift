import Foundation

/// sourceControlClients.ts: a host for repositories and change requests, and how it signs in.
public struct SourceControlDefinition: Sendable, Identifiable {
  public struct AppSignIn: Sendable {
    public let name: String
    public let host: String
    public let installURL: String
    public let revokeURL: String
  }

  public struct Credentials: Sendable {
    public let cliName: String
    public let cliLabel: String
    public let loginCommand: String
    public let tokenEnvVar: String
    public let tokenAccess: String
    let newTokenURL: String
    /// Repositories and owners can use an account other than the host's.
    public let accountRules: Bool
    public let appSignIn: AppSignIn?

    public func newTokenURL(host: String) -> String { newTokenURL.replacingOccurrences(of: "HOST", with: host) }
  }

  public let kind: String
  public let label: String
  public let publicHost: String?
  public let hasSettings: Bool
  public let fields: [ProviderDefinition.Field]
  public let credentials: Credentials?
  public let mark: String
  public var id: String { kind }

  public static func find(_ kind: String) -> SourceControlDefinition? { all.first { $0.kind == kind } }
}
