import Foundation

/// Inputs for provider sign-in, install and ACP Registry RPCs. `t3-parity
/// provider-payloads` prints `catalog` so `harness/check-commands.ts` decodes
/// each against its contract schema.
public enum ProviderSetupPayload {
  public static func authStart(instanceId: String, methodId: String? = nil, callbackMode: String? = nil) -> JSON {
    var input: [String: JSON] = ["instanceId": .string(instanceId)]
    if let methodId { input["methodId"] = .string(methodId) }
    if let callbackMode { input["callbackMode"] = .string(callbackMode) }
    return .object(input)
  }

  public static func authRespond(instanceId: String, flowId: String, interactionId: String, response: JSON) -> JSON {
    [
      "instanceId": .string(instanceId), "flowId": .string(flowId), "interactionId": .string(interactionId),
      "response": response,
    ]
  }

  public static func authComplete(instanceId: String, flowId: String, callbackUrl: String) -> JSON {
    ["instanceId": .string(instanceId), "flowId": .string(flowId), "callbackUrl": .string(callbackUrl)]
  }

  public static func authCancel(instanceId: String, flowId: String) -> JSON {
    ["instanceId": .string(instanceId), "flowId": .string(flowId)]
  }

  public static func authRemoveMethod(instanceId: String, methodId: String) -> JSON {
    ["instanceId": .string(instanceId), "methodId": .string(methodId)]
  }

  /// `sourceControl.signIn*`.
  public static func sourceControlSignIn(kind: String, host: String) -> JSON { ["provider": .string(kind), "host": .string(host)] }

  public static func instance(_ instanceId: String) -> JSON { ["instanceId": .string(instanceId)] }

  public static func installCancel(instanceId: String, operationId: String) -> JSON {
    ["instanceId": .string(instanceId), "operationId": .string(operationId)]
  }

  /// A provider instance's banked reset, or a hub account's, which names its credit.
  public static func consumeResetCredit(instanceId: String?, sourceId: String?, accountId: String?, creditId: String?) -> JSON? {
    if let instanceId { return JSON.object(["instanceId": .string(instanceId)]).setting("creditId", creditId.map(JSON.string)) }
    guard let sourceId, let accountId, let creditId else { return nil }
    return ["sourceId": .string(sourceId), "accountId": .string(accountId), "creditId": .string(creditId)]
  }

  /// An empty query lists the whole registry, as AcpRegistrySearchStep.tsx does.
  public static func searchAcpRegistry(_ query: String, maxAgents: Int) -> JSON {
    query.isEmpty
      ? ["query": "", "limit": .number(Double(maxAgents))] : ["query": .string(String(query.prefix(120)))]
  }

  public static func prepareAcpRegistryAgent(_ agentId: String) -> JSON { ["agentId": .string(agentId)] }

  public static var catalog: [(method: String, payload: JSON)] {
    [
      ("provider.auth.subscribe", instance("codex")),
      ("server.discoverSourceControl", [:]),
      ("sourceControl.signInStart", sourceControlSignIn(kind: "github", host: "github.com")),
      ("sourceControl.signInWait", sourceControlSignIn(kind: "github", host: "github.com")),
      ("sourceControl.signInCancel", sourceControlSignIn(kind: "github", host: "github.com")),
      ("provider.auth.start", authStart(instanceId: "claudeAgent")),
      ("provider.auth.start", authStart(instanceId: "codex", methodId: "chatgpt", callbackMode: "server")),
      ("provider.auth.start", authStart(instanceId: "codex", methodId: "chatgpt", callbackMode: "client")),
      (
        "provider.auth.respond",
        authRespond(instanceId: "acp", flowId: "flow-1", interactionId: "i-1", response: ["type": "terminal", "data": "y\n"])
      ),
      (
        "provider.auth.complete",
        authComplete(instanceId: "codex", flowId: "flow-1", callbackUrl: "http://localhost:1455/auth/callback?code=x")
      ),
      ("provider.auth.cancel", authCancel(instanceId: "codex", flowId: "flow-1")),
      ("provider.auth.logout", instance("codex")),
      ("provider.auth.removeMethod", authRemoveMethod(instanceId: "codex", methodId: "chatgpt-profile:1")),
      ("provider.install.subscribe", instance("codex")),
      ("provider.install.start", instance("codex")),
      ("provider.install.cancel", installCancel(instanceId: "codex", operationId: "op-1")),
      ("provider.consumeResetCredit", consumeResetCredit(instanceId: "codex", sourceId: nil, accountId: nil, creditId: nil) ?? .null),
      ("provider.consumeResetCredit", consumeResetCredit(instanceId: nil, sourceId: "hub", accountId: "a.json", creditId: "c1") ?? .null),
      ("provider.install.remove", instance("antigravity")),
      ("server.checkSecretSource", ["source": ["provider": "work", "reference": "op://Private/OpenAI/key"]]),
      ("server.searchAcpRegistry", searchAcpRegistry("", maxAgents: 512)),
      ("server.searchAcpRegistry", searchAcpRegistry("gemini", maxAgents: 512)),
      ("server.prepareAcpRegistryAgent", prepareAcpRegistryAgent("gemini")),
    ] + McpGatewayPayload.catalog + AccessPayload.catalog + DeviceSources.catalog
  }
}
