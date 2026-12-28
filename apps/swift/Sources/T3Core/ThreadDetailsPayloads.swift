import Foundation

/// Commands and RPC inputs behind the thread details card, side chats and the
/// subagents panel. `t3-parity details-payloads` prints one of each for
/// `harness/check-commands.ts`.
extension ThreadCommands {
  /// commands.ts `forkSideChat`: a hidden fork that opens beside its parent.
  public static func startSideChat(sourceThreadId: String, targetThreadId: String) -> [String: JSON] {
    [
      "type": "thread.fork", "createdBy": "user", "creationSource": "web", "sourceThreadId": .string(sourceThreadId),
      "targetThreadId": .string(targetThreadId), "sourcePoint": ["type": "latest_stable"], "sideChat": true,
      "title": "Side chat",
    ]
  }

  public static func deleteThread(_ threadId: String, onlyIfUnused: Bool = false) -> [String: JSON] {
    command("thread.delete", threadId, onlyIfUnused ? ["onlyIfUnused": true] : [:])
  }

  public static func mergeBack(sourceThreadId: String, targetThreadId: String, runId: String) -> [String: JSON] {
    [
      "type": "thread.merge_back", "createdBy": "user", "creationSource": "web",
      "sourceThreadId": .string(sourceThreadId), "targetThreadId": .string(targetThreadId),
      "sourcePoint": ["type": "run", "runId": .string(runId)],
    ]
  }

  public static func stopSubagent(threadId: String, runId: String, subagentId: String) -> [String: JSON] {
    command("subagent.stop", threadId, ["runId": .string(runId), "subagentId": .string(subagentId)])
  }

  public static func detachSession(threadId: String, sessionId: String) -> [String: JSON] {
    command(
      "provider-session.detach", threadId,
      ["providerSessionId": .string(sessionId), "reason": "client-requested"])
  }

  public static func setToolOverrides(threadId: String, _ overrides: ToolOverrides) -> [String: JSON] {
    command("thread.tool-overrides.set", threadId, ["toolOverrides": overrides.json])
  }

  /// composerContext.ts `ThreadContextRecord`s, sent with the next message.
  public static func attaching(_ threads: [ThreadReference], to command: [String: JSON]) -> [String: JSON] {
    guard !threads.isEmpty else { return command }
    var command = command
    command["context"] = [
      "version": 1,
      "records": .array(threads.map {
        [
          "version": 1, "contextId": .string("thread-\($0.threadId)"), "label": .string(clip($0.title)), "kind": "thread",
          "environmentId": .string($0.environmentId), "threadId": .string($0.threadId), "title": .string(clip($0.title)),
        ]
      }),
    ]
    return command
  }

  private static func clip(_ title: String) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "Side chat" : String(trimmed.prefix(200)).trimmingCharacters(in: .whitespaces)
  }
}

public struct ThreadReference: Equatable, Sendable, Identifiable {
  public let environmentId: String
  public let threadId: String
  public let title: String
  public var id: String { "\(environmentId):\(threadId)" }

  public init(environmentId: String, threadId: String, title: String) {
    self.environmentId = environmentId
    self.threadId = threadId
    self.title = title
  }
}

/// agentTools.ts `ThreadToolOverrides`: this thread's own switches by name.
public struct ToolOverrides: Equatable, Sendable {
  public var mcpServers: [String: Bool]
  public var skills: [String: Bool]

  public init(_ json: JSON? = nil) {
    mcpServers = (json?["mcpServers"]?.object ?? [:]).compactMapValues(\.bool)
    skills = (json?["skills"]?.object ?? [:]).compactMapValues(\.bool)
  }

  public var isEmpty: Bool { mcpServers.isEmpty && skills.isEmpty }

  var json: JSON {
    ["mcpServers": .object(mcpServers.mapValues(JSON.bool)), "skills": .object(skills.mapValues(JSON.bool))]
  }
}

public enum ThreadDetailsPayloads {
  public static func forceStop(threadId: String, runId: String?) -> JSON {
    var input: [String: JSON] = ["threadId": .string(threadId)]
    if let runId { input["runId"] = .string(runId) }
    return .object(input)
  }

  public static func stopWorkflow(threadId: String, subagentId: String) -> JSON {
    ["threadId": .string(threadId), "subagentId": .string(subagentId)]
  }

  public static func stopLocalServer(pid: Int, port: Int) -> JSON {
    ["pid": .number(Double(pid)), "port": .number(Double(port))]
  }

  public static func thread(_ threadId: String) -> JSON { ["threadId": .string(threadId)] }

  public static func startHandoff(threadId: String, environmentId: String, projectId: String?) -> JSON {
    var input: [String: JSON] = ["threadId": .string(threadId), "environmentId": .string(environmentId)]
    if let projectId { input["projectId"] = .string(projectId) }
    return .object(input)
  }

  /// `threads.moveWorkspace` to another project's folder; nil means a new scratch folder.
  public static func moveWorkspace(threadId: String, projectId: String?) -> JSON {
    [
      "threadId": .string(threadId),
      "target": projectId.map { ["type": "project", "projectId": .string($0)] } ?? ["type": "scratch"],
    ]
  }

  public static let configSubscription: JSON = ["hostPressure": true]

  public static var catalog: [(method: String, payload: JSON)] {
    let t = "thread-1"
    var overrides = ToolOverrides()
    overrides.mcpServers["linear"] = false
    overrides.skills["prepare-pr"] = true
    let reference = ThreadReference(environmentId: "env-1", threadId: "side-1", title: "Side chat")
    let send = ThreadCommands.send(
      threadId: t, messageId: "m1", text: "hi", attachments: [], serverResolved: true, activeRunId: nil)
    let commands = [
      ThreadCommands.startSideChat(sourceThreadId: t, targetThreadId: "side-1"),
      ThreadCommands.deleteThread("side-1"), ThreadCommands.deleteThread("side-1", onlyIfUnused: true),
      ThreadCommands.mergeBack(sourceThreadId: "side-1", targetThreadId: t, runId: "run-1"),
      ThreadCommands.stopSubagent(threadId: t, runId: "run-1", subagentId: "node-1"),
      ThreadCommands.detachSession(threadId: t, sessionId: "session-1"),
      ThreadCommands.setToolOverrides(threadId: t, overrides), ThreadCommands.setToolOverrides(threadId: t, ToolOverrides()),
      ThreadCommands.attaching([reference], to: send),
    ]
    return commands.map { command in
      ("orchestration.dispatchCommand", JSON.object(command).setting("commandId", "command-1"))
    } + [
      ("orchestration.forceStopThread", forceStop(threadId: t, runId: "run-1")),
      ("orchestration.forceStopThread", forceStop(threadId: t, runId: nil)),
      ("orchestration.stopWorkflow", stopWorkflow(threadId: t, subagentId: "node-1")),
      ("subscribeDiscoveredLocalServers", [:]), ("preview.stopLocalServer", stopLocalServer(pid: 42, port: 5173)),
      ("server.getHostResources", [:]), ("subscribeServerConfig", configSubscription), ("tools.list", thread(t)),
      ("threadHandoff.options", thread(t)), ("threadHandoff.cancel", thread(t)),
      ("threadHandoff.start", startHandoff(threadId: t, environmentId: "env-2", projectId: "p1")),
      ("threadHandoff.start", startHandoff(threadId: t, environmentId: "env-2", projectId: nil)),
      ("threads.moveWorkspace", moveWorkspace(threadId: t, projectId: "p1")),
      ("threads.moveWorkspace", moveWorkspace(threadId: t, projectId: nil)),
    ]
  }
}
