import Foundation

/// client-runtime state/threadSubagents.ts `deriveThreadSubagentsOverview`:
/// a thread's subagents as one indented list, live ones first.
public struct SubagentOverview: Equatable, Sendable {
  public enum StopTarget: Equatable, Sendable {
    case workflow(threadId: String, subagentId: String)
    /// `runId` is null for an agent no run owns; `child` is the app-owned thread to stop with it.
    case subagent(threadId: String, runId: String?, subagentId: String, child: String?)
    case thread(String)
  }

  /// One agent of a workflow run (`workflow.agents[]`).
  public struct Member: Equatable, Sendable, Identifiable {
    public let index: Int
    public let label: String
    public let status: String
    public let model: String?
    public let phase: String?
    public let phaseIndex: Int?
    public let childThreadId: String?
    public let result: String?
    /// A resumed run reused this answer.
    public let cached: Bool
    public let startedAt: Double?
    public let completedAt: Double?
    public var id: Int { index }
  }

  /// subagentRuntime.ts `deriveWorkflowGroups`: the members of one step of a workflow.
  public struct Phase: Equatable, Sendable, Identifiable {
    public let index: Int
    public let title: String
    public let members: [Member]
    public var id: Int { index }
    public var running: Bool { members.contains { active($0.status) || $0.status == "idle" } }
    public var settled: Int { members.count { !active($0.status) && $0.status != "idle" } }
    public var startedAt: Double? { running || completedAt != nil ? members.compactMap(\.startedAt).min() : nil }
    public var completedAt: Double? { running ? nil : members.compactMap(\.completedAt).max() }
  }

  public struct Row: Equatable, Sendable, Identifiable {
    public let key: String
    public var depth: Int
    public let subagentId: String?
    public let childThreadId: String?
    /// The linked environment the agent runs on, with its thread there.
    public let remote: (environmentId: String, threadId: String, label: String)?
    public let title: String
    public let model: String?
    public let instanceId: String?
    public let preview: String?
    public let status: String
    /// Idle but alive until woken, so it shows as waiting.
    public let parked: Bool
    /// `approval` or `input` while the child waits on the user.
    public let request: String?
    public let startedAt: Double?
    public let completedAt: Double?
    /// The last change the child made, for a row that has settled.
    public let updatedAt: Double?
    public let branch: String?
    public let childCount: Int
    public let members: [Member]
    public let phaseTitles: [Int: String]
    public let stop: StopTarget?
    var subtreeActive: Bool
    let sortTime: Double
    public var id: String { key }
    public var active: Bool { SubagentOverview.active(status) }
    public var live: Bool { subtreeActive }

    public var phases: [Phase] {
      Dictionary(grouping: members.filter { $0.phaseIndex != nil }, by: { $0.phaseIndex! })
        .map { index, members in
          Phase(
            index: index, title: phaseTitles[index] ?? members.last { $0.phase != nil }?.phase ?? "Phase \(index + 1)",
            members: members.sorted { $0.index < $1.index })
        }
        .sorted { $0.index < $1.index }
    }

    public static func == (left: Self, right: Self) -> Bool {
      left.key == right.key && left.depth == right.depth && left.childThreadId == right.childThreadId
        && left.title == right.title && left.model == right.model && left.preview == right.preview
        && left.status == right.status && left.parked == right.parked && left.request == right.request && left.startedAt == right.startedAt
        && left.completedAt == right.completedAt && left.members == right.members && left.stop == right.stop
        && left.updatedAt == right.updatedAt && left.branch == right.branch && left.childCount == right.childCount
        && left.phaseTitles == right.phaseTitles && left.subtreeActive == right.subtreeActive
        && left.remote?.label == right.remote?.label && left.instanceId == right.instanceId
    }
  }

  public var rows: [Row] = []
  public init() {}

  /// contracts `isOrchestrationV2WorkActive`.
  public static func active(_ status: String) -> Bool { ["pending", "running", "waiting"].contains(status) }

  /// `normalizeSubagentStatus`: an unknown value reads as idle.
  public static func normalize(_ status: String?) -> String {
    switch status {
    case "preparing", "starting", "queued": "pending"
    case "in_progress": "running"
    case "blocked": "waiting"
    case "error": "failed"
    case "rolled_back": "interrupted"
    case let status? where ["idle", "pending", "running", "waiting", "completed", "failed", "cancelled", "interrupted"].contains(status):
      status
    default: "idle"
    }
  }

  static func shellStatus(_ shell: JSON) -> String { normalize(shell["activityRunStatus"]?.string ?? shell["status"]?.string) }

  static func time(_ json: JSON?, _ key: String) -> Double? { json?[key]?.string.flatMap(Sidebar.parse) }

  /// `summarizeSubagentStatuses`: "2 working · 1 done", for the panel's footer.
  public var summary: String {
    var counts = (working: 0, done: 0, failed: 0, stopped: 0, idle: 0)
    for row in rows {
      switch row.status {
      case "pending", "running", "waiting": counts.working += 1
      case "completed": counts.done += 1
      case "failed": counts.failed += 1
      case "cancelled", "interrupted": counts.stopped += 1
      default: counts.idle += 1
      }
    }
    return [
      (counts.working, "working"), (counts.done, "done"), (counts.failed, "failed"),
      (counts.stopped, "stopped"), (counts.idle, "idle"),
    ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
  }

  /// `shells` are the environment's threads. With `shellsComplete` a settled
  /// child without a shell is archived or deleted and leaves the list.
  public static func derive(threadId: String, projection: JSON, shells: [JSON], shellsComplete: Bool) -> SubagentOverview {
    var builder = Builder(threadId: threadId, projection: projection, shells: shells, shellsComplete: shellsComplete)
    var overview = SubagentOverview()
    overview.rows = builder.build()
    return overview
  }

  /// formatSubagentDisplayTitle: drops "Subagent:" and turns `/root/some_name` into "Some Name".
  public static func displayTitle(_ raw: String?) -> String? {
    guard var title = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
    if title.lowercased().hasPrefix("subagent:") {
      title = title.dropFirst("subagent:".count).trimmingCharacters(in: .whitespaces)
    }
    if title.hasPrefix("/root/"), let name = title.dropFirst("/root/".count).split(separator: "/").last {
      title = name.split { $0 == "_" || $0.isWhitespace }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        .joined(separator: " ")
    }
    return title.isEmpty ? nil : title
  }

  private struct Node {
    var row: Row
    var children: [Node]

    static func before(_ left: Node, _ right: Node) -> Bool {
      if left.row.subtreeActive != right.row.subtreeActive { return left.row.subtreeActive }
      if left.row.sortTime != right.row.sortTime { return left.row.sortTime > right.row.sortTime }
      return left.row.key < right.row.key
    }

    var flat: [Row] { [row] + children.flatMap(\.flat) }
  }

  private struct Entry {
    let key: String
    let childThreadId: String?
    let agent: JSON?
    let launcherId: String?
  }

  private struct Builder {
    let threadId: String
    var shellsById: [String: JSON] = [:]
    var childrenByParent: [String: [JSON]] = [:]
    var entries: [Entry] = []
    var nested: [String: [Int]] = [:]
    var remote: [JSON] = []
    var visited: Set<String>

    init(threadId: String, projection: JSON, shells: [JSON], shellsComplete: Bool) {
      self.threadId = threadId
      visited = [threadId]
      for shell in shells {
        guard let id = shell.id, shellsById[id] == nil else { continue }
        shellsById[id] = shell
      }
      let rolledBack = Set(
        (projection["runs"]?.array ?? []).filter { $0["status"]?.string == "rolled_back" }.compactMap(\.id))
      var order: [String] = []
      var latest: [String: JSON] = [:]
      var remotes: [String: JSON] = [:]
      var threadless: [JSON] = []
      var hidden: Set<String> = []
      var kept: Set<String> = []
      for agent in projection["subagents"]?.array ?? [] {
        let members = (agent["workflow"]?["agents"]?.array ?? []).compactMap { $0["childThreadId"]?.string }
        let threads = [agent["childThreadId"]?.string].compactMap { $0 } + members
        if let run = agent["runId"]?.string, rolledBack.contains(run) {
          hidden.formUnion(threads)
          continue
        }
        kept.formUnion(threads)
        visited.formUnion(members)
        if let child = agent["childThreadId"]?.string {
          if latest[child] == nil { order.append(child) }
          if latest[child].map({ Self.supersedes(agent, $0) }) ?? true { latest[child] = agent }
        } else if let there = agent["remoteChild"], !there.isNull {
          let key = "\(there["environmentId"]?.string ?? ""):\(there["threadId"]?.string ?? "")"
          if remotes[key].map({ Self.preferredRemote(agent, $0) }) ?? true { remotes[key] = agent }
        } else {
          threadless.append(agent)
        }
      }
      hidden.subtract(kept)
      if shellsComplete {
        for (child, agent) in latest where shellsById[child] == nil && !active(normalize(agent["status"]?.string)) {
          hidden.insert(child)
        }
      }
      for shell in shells {
        guard let id = shell.id, !hidden.contains(id), let lineage = shell["lineage"],
          lineage["relationshipToParent"]?.string == "subagent", lineage["sideChat"]?.bool != true,
          let parent = lineage["parentThreadId"]?.string, parent != id
        else { continue }
        childrenByParent[parent, default: []].append(shell)
      }
      for child in order where !hidden.contains(child) && !visited.contains(child) {
        entries.append(Entry(key: "thread:\(child)", childThreadId: child, agent: latest[child], launcherId: latest[child]?.id))
      }
      for shell in childrenByParent[threadId] ?? [] {
        guard let id = shell.id, latest[id] == nil, !visited.contains(id) else { continue }
        let node = shell["forkedFrom"]?["type"]?.string == "node" ? shell["forkedFrom"]?["nodeId"]?.string : nil
        entries.append(Entry(key: "thread:\(id)", childThreadId: id, agent: nil, launcherId: node))
      }
      for agent in threadless {
        entries.append(Entry(key: "subagent:\(agent.id ?? "")", childThreadId: nil, agent: agent, launcherId: agent.id))
      }
      remote = remotes.sorted { $0.key < $1.key }.map(\.value)
      let launchers = Set(entries.compactMap(\.launcherId))
      for (index, entry) in entries.enumerated() {
        guard entry.agent?["origin"]?.string == "provider_native", let parent = entry.agent?["parentNodeId"]?.string,
          launchers.contains(parent), parent != entry.launcherId
        else { continue }
        nested[parent, default: []].append(index)
      }
    }

    /// `selectLatestSubagentsByChildThread`: a running record beats a settled or queued one.
    private static func supersedes(_ next: JSON, _ previous: JSON) -> Bool {
      let running = { (agent: JSON) in ["running", "waiting"].contains(agent["status"]?.string ?? "") }
      if running(previous) != running(next) { return running(next) }
      return order(next) >= order(previous)
    }

    private static func order(_ agent: JSON) -> Double { time(agent, "startedAt") ?? time(agent, "updatedAt") ?? 0 }

    private static func preferredRemote(_ next: JSON, _ previous: JSON) -> Bool {
      let rank = { (agent: JSON) -> Int in
        let status = normalize(agent["status"]?.string)
        return !active(status) ? 0 : status == "pending" ? 1 : 2
      }
      let ranks = (rank(next), rank(previous))
      if ranks.0 != ranks.1 { return ranks.0 > ranks.1 }
      if order(next) != order(previous) { return order(next) > order(previous) }
      return (time(next, "updatedAt") ?? 0, next.id ?? "") >= (time(previous, "updatedAt") ?? 0, previous.id ?? "")
    }

    mutating func build() -> [Row] {
      var placed: Set<Int> = []
      var nodes: [Node] = []
      let inner = Set(nested.values.flatMap { $0 })
      // Live agents claim a child both this thread and another agent list.
      let roots = entries.indices.filter { !inner.contains($0) }
      let live = roots.filter { isActive(entries[$0]) }
      for index in live + roots.filter({ !live.contains($0) }) + entries.indices.filter(inner.contains) {
        if let node = place(index, depth: 0, placed: &placed) { nodes.append(node) }
      }
      for agent in remote {
        nodes.append(Node(row: row(key: "remote:\(agent.id ?? "")", depth: 0, child: nil, agent: agent, children: []), children: []))
      }
      return nodes.sorted(by: Node.before).flatMap(\.flat)
    }

    private func isActive(_ entry: Entry) -> Bool {
      if let agent = entry.agent, active(normalize(agent["status"]?.string)) { return true }
      return entry.childThreadId.flatMap { shellsById[$0] }.map { active(shellStatus($0)) } == true
    }

    private mutating func place(_ index: Int, depth: Int, placed: inout Set<Int>) -> Node? {
      let entry = entries[index]
      guard !placed.contains(index), entry.childThreadId.map({ !visited.contains($0) }) ?? true else { return nil }
      placed.insert(index)
      if let child = entry.childThreadId { visited.insert(child) }
      var children: [Node] = []
      for inner in entry.launcherId.flatMap({ nested[$0] }) ?? [] {
        if let node = place(inner, depth: depth + 1, placed: &placed) { children.append(node) }
      }
      if let child = entry.childThreadId { children += descendants(of: child, depth: depth + 1) }
      children.sort(by: Node.before)
      return Node(
        row: row(key: entry.key, depth: depth, child: entry.childThreadId, agent: entry.agent, children: children),
        children: children)
    }

    private mutating func descendants(of parent: String, depth: Int) -> [Node] {
      var nodes: [Node] = []
      for shell in childrenByParent[parent] ?? [] {
        guard let id = shell.id, visited.insert(id).inserted else { continue }
        let children = descendants(of: id, depth: depth + 1).sorted(by: Node.before)
        nodes.append(Node(row: row(key: "thread:\(id)", depth: depth, child: id, agent: nil, children: children), children: children))
      }
      return nodes
    }

    private func row(key: String, depth: Int, child: String?, agent: JSON?, children: [Node]) -> Row {
      let shell = child.flatMap { shellsById[$0] }
      let workflow = agent?["workflow"].flatMap { $0.isNull ? nil : $0 }
      var status = agent.map { normalize($0["status"]?.string) } ?? shell.map(shellStatus) ?? "idle"
      var startedAt = time(agent, "startedAt")
      var completedAt = time(agent, "completedAt")
      var stale = false
      if agent == nil, let shell {
        startedAt = active(status)
          ? time(shell, "activityRunStartedAt") : time(shell, "latestRunStartedAt") ?? time(shell, "createdAt")
        completedAt = active(status) ? nil : time(shell, "latestRunCompletedAt")
      } else if let shell, workflow == nil, !active(status) {
        // `reconcileProjectedSubagentWithShell`: a child sent more work after its task ended.
        let settled = completedAt ?? time(agent, "updatedAt") ?? startedAt ?? 0
        let live = shell["activityRunStatus"]?.string ?? (shell["status"]?.string == "queued" ? "queued" : nil)
        let latest = max(time(shell, "latestRunRequestedAt") ?? 0, time(shell, "latestRunStartedAt") ?? 0)
        if live != nil || (latest > 0 && latest > settled) {
          status = normalize(live ?? shell["status"]?.string)
          startedAt = time(shell, live != nil ? "activityRunStartedAt" : "latestRunStartedAt")
          completedAt = live != nil ? nil : time(shell, "latestRunCompletedAt")
          stale = true
        }
      }
      if active(status) { completedAt = nil }
      let members = (workflow?["agents"]?.array ?? []).enumerated().map { offset, member in
        // `workflowMembersToRuntime`: a member still open when its workflow ended ended with it.
        let own = member["stopped"]?.bool == true ? "interrupted" : normalize(member["state"]?.string)
        let settled = active(own) && !active(status) && status != "idle" ? status : own
        let start = member["startedAt"]?.number
        let end = member["completedAt"]?.number ?? member["durationMs"]?.number.flatMap { length in start.map { $0 + length } }
        return Member(
          index: member["index"]?.int ?? offset, label: member["label"]?.string ?? "Agent \(offset + 1)", status: settled,
          model: member["model"]?.string, phase: member["phaseTitle"]?.string, phaseIndex: member["phaseIndex"]?.int,
          childThreadId: member["childThreadId"]?.string, result: member["result"]?.string,
          cached: member["cached"]?.bool == true, startedAt: start,
          completedAt: active(settled) || settled == "idle" ? nil : end ?? completedAt)
      }
      var phaseTitles: [Int: String] = [:]
      for phase in workflow?["phases"]?.array ?? [] {
        if let index = phase["index"]?.int, let title = phase["title"]?.string { phaseTitles[index] = title }
      }
      let prompt = agent?["prompt"]?.string.map { String($0.prefix(80)) }
      let title = displayTitle(shell?["title"]?.string) ?? displayTitle(agent?["title"]?.string)
        ?? workflow?["name"]?.string ?? displayTitle(prompt) ?? "Subagent"
      let selection = shell?["modelSelection"] ?? agent?["modelSelection"]
      return Row(
        key: key, depth: depth, subagentId: agent?.id, childThreadId: child,
        remote: agent?["remoteChild"].flatMap { there in
          there["environmentId"]?.string.map { ($0, there["threadId"]?.string ?? "", there["label"]?.string ?? $0) }
        },
        title: title,
        model: agent?["executedModel"]?.string ?? agent?["model"]?.string ?? selection?["model"]?.string,
        instanceId: selection?["instanceId"]?.string ?? agent?["providerInstanceId"]?.string,
        preview: stale ? nil : Self.preview(agent, status: status), status: status,
        parked: status == "idle" && agent?["parked"]?.bool == true, request: Self.request(shell),
        startedAt: startedAt, completedAt: completedAt,
        updatedAt: time(shell, "updatedAt") ?? completedAt ?? time(agent, "updatedAt") ?? startedAt,
        branch: shell?["branch"]?.string, childCount: children.count, members: members, phaseTitles: phaseTitles,
        stop: stop(agent: agent, child: child, shell: shell, active: active(status)),
        subtreeActive: active(status) || children.contains { $0.row.subtreeActive }
          || members.contains { $0.childThreadId.flatMap { shellsById[$0] }.map { active(shellStatus($0)) } == true },
        sortTime: [
          startedAt, completedAt, time(agent, "updatedAt"), time(shell, "updatedAt"), time(shell, "createdAt"),
        ].compactMap { $0 }.max() ?? 0)
    }

    private static func preview(_ agent: JSON?, status: String) -> String? {
      let text = active(status) ? agent?["progress"]?.string : agent?["result"]?.string ?? agent?["progress"]?.string
      guard let line = text?.split(whereSeparator: \.isNewline).lazy.map({ $0.trimmingCharacters(in: .whitespaces) })
        .first(where: { !$0.isEmpty }), !line.hasPrefix("Child task ended with status")
      else { return nil }
      return String(line.prefix(280))
    }

    private static func request(_ shell: JSON?) -> String? {
      guard let request = shell?["pendingRuntimeRequest"], !request.isNull else { return nil }
      return request["kind"]?.string == "user_input" ? "input" : "approval"
    }

    /// `resolveOverviewSubagentStopTarget`.
    private func stop(agent: JSON?, child: String?, shell: JSON?, active live: Bool) -> StopTarget? {
      if let agent, let id = agent.id {
        let owner = agent["threadId"]?.string ?? threadId
        let status = normalize(agent["status"]?.string)
        let native = agent["origin"]?.string == "provider_native"
        let task = agent["nativeTaskRef"]
        let nativeId = task?["nativeId"]?.string ?? ""
        if active(status) {
          if agent["workflow"].map({ !$0.isNull }) == true {
            return status == "running" && native && agent["driver"]?.string == "claudeAgent" && !nativeId.isEmpty
              ? .workflow(threadId: owner, subagentId: id) : nil
          }
          if !native, let child { return .subagent(threadId: owner, runId: agent["runId"]?.string, subagentId: id, child: child) }
          // contracts `canStopNativeSubagent`.
          if native, ["claudeAgent", "githubCopilot"].contains(agent["driver"]?.string ?? ""),
            let run = agent["runId"]?.string, task?["strength"]?.string == "strong", !nativeId.isEmpty
          {
            return .subagent(threadId: owner, runId: run, subagentId: id, child: nil)
          }
        }
        if native { return nil }
      }
      guard live, let child, let shell, shell["lineage"]?["relationshipToParent"]?.string == "subagent",
        shell["creationSource"]?.string != "provider"
      else { return nil }
      return .thread(child)
    }
  }
}
