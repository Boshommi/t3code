import Foundation

/// The runs a server's workflows made and the questions they wait on (packages/contracts/src/workflow.ts).
public struct Workflows: Sendable {
  public private(set) var workflows: [JSON] = []
  public private(set) var runs: [JSON] = []
  public private(set) var questions: [JSON] = []
  /// The workflow files on disk are not what runs.
  public private(set) var hasProblem = false

  public init() {}

  public static let subscribe: JSON = ["changes": true]

  public static func answer(runId: String, name: String, choice: String, reason: String?) -> JSON {
    .object(["runId": .string(runId), "name": .string(name), "choice": .string(choice)]
      .merging(reason.map { ["reason": .string($0)] } ?? [:]) { $1 })
  }

  /// `applyWorkflowRunsUpdate`: a whole list, or with `_tag` what changed since the last frame.
  public mutating func apply(_ update: JSON) {
    let (nextRuns, nextQuestions) = (update["runs"]?.array ?? [], update["questions"]?.array ?? [])
    guard update["_tag"] != nil else {
      workflows = update["workflows"]?.array ?? []
      (runs, questions) = (nextRuns, nextQuestions)
      hasProblem = update["definition"]?["problem"]?.string != nil
      return
    }
    let removed = Set((update["removed"]?.array ?? []).compactMap(\.string))
    runs = Self.merged(runs, nextRuns, key: { $0["runId"]?.string ?? "" }, gone: removed)
    runs = Self.sorted(runs) { ($0["startedAt"]?.string ?? "") > ($1["startedAt"]?.string ?? "") }
    let closed = Set((update["closed"]?.array ?? []).map(Self.questionKey))
    questions = Self.sorted(Self.merged(questions, nextQuestions, key: Self.questionKey, gone: closed)) { left, right in
      for field in ["askedAt", "runId", "name"] {
        let (a, b) = (left[field]?.string ?? "", right[field]?.string ?? "")
        if a != b { return a < b }
      }
      return false
    }
  }

  mutating func append(_ run: JSON, questions more: [JSON]) {
    runs.append(run)
    questions += more
  }

  public static func questionKey(_ question: JSON) -> String {
    "\(question["runId"]?.string ?? "")\n\(question["name"]?.string ?? "")"
  }

  private static func merged(_ held: [JSON], _ changed: [JSON], key: (JSON) -> String, gone: Set<String>) -> [JSON] {
    let fresh = Dictionary(changed.map { (key($0), $0) }, uniquingKeysWith: { $1 })
    var placed = Set<String>()
    let kept = held.compactMap { entry -> JSON? in
      let id = key(entry)
      guard !gone.contains(id) else { return nil }
      placed.insert(id)
      return fresh[id] ?? entry
    }
    return changed.filter { !placed.contains(key($0)) } + kept
  }

  private static func sorted(_ entries: [JSON], _ before: (JSON, JSON) -> Bool) -> [JSON] {
    entries.enumerated().sorted {
      before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset)
    }.map(\.element)
  }
}
