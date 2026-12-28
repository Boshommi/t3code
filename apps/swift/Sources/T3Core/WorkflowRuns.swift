import Foundation

/// packages/client-runtime/src/workflows.ts: how runs, questions and steps read.
public struct WorkflowQuestionText: Sendable {
  public struct Choice: Identifiable, Sendable {
    public let value: String
    /// What picking it does.
    public let description: String?
    /// The server refuses it without a reason.
    public let requireReason: Bool
    public var id: String { value }
  }

  public let title: String
  public let choices: [Choice]
  public let body: String?
  public let links: [(label: String, url: String)]

  /// `readWorkflowQuestion`: `request` is whatever the workflow asked with, so a part of another shape is left out.
  public init(_ question: JSON) {
    let request = question["request"]
    let details = request?["choiceDetails"]?.array ?? []
    title = Self.text(request?["title"]) ?? question["name"]?.string ?? ""
    choices = (request?["choices"]?.array ?? []).compactMap(\.string).map { value in
      let detail = details.first { $0["value"]?.string == value }
      return Choice(value: value, description: Self.text(detail?["description"]), requireReason: detail?["requireReason"]?.bool == true)
    }
    body = Self.text(request?["data"]?["body"])
    links = (request?["links"]?.array ?? []).compactMap { link in
      guard let label = Self.text(link["label"]), let url = link["url"]?.string, url.hasPrefix("https://") || url.hasPrefix("http://")
      else { return nil }
      return (label, url)
    }
  }

  static func text(_ value: JSON?) -> String? {
    value?.string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
  }
}

public enum WorkflowTone: Sendable { case input, failed, working, quiet, done }

/// A run with the runs it invoked and the questions open on it.
public struct WorkflowNode: Identifiable, Sendable {
  public let run: JSON
  public let children: [WorkflowNode]
  public let questions: [JSON]

  public var id: String { run["runId"]?.string ?? "" }
  public var ended: Bool { run["endedAt"]?.string != nil }
  public var status: String { run["status"]?.string ?? "" }

  /// A question is open or it is paused, itself or below it.
  public var needsPerson: Bool { !questions.isEmpty || status == "paused" || children.contains(where: \.needsPerson) }
  public var flattened: [WorkflowNode] { [self] + children.flatMap(\.flattened) }
  public var firstQuestion: JSON? { questions.first ?? children.lazy.compactMap(\.firstQuestion).first }
  public func involves(_ workflow: String) -> Bool { run["workflow"]?.string == workflow || children.contains { $0.involves(workflow) } }

  /// `workflowRunState`: the one word the thread list would use for it.
  public var state: (word: String, tone: WorkflowTone) {
    if !questions.isEmpty { return ("Needs you", .input) }
    let detail = run["detail"]?.string ?? ""
    switch status {
    case "paused": return ("Paused", .failed)
    case "running", "waiting":
      if children.contains(where: \.needsPerson) { return ("Needs you", .input) }
      if status == "running" || detail.hasPrefix("agent ") { return ("Working", .working) }
      if detail.hasPrefix("sleep ") { return ("Sleeping", .quiet) }
      return (detail.hasPrefix("queue ") ? "Queued" : "Waiting", .quiet)
    case "completed": return ("Done", .done)
    default: return (status.prefix(1).uppercased() + status.dropFirst(), .quiet)
    }
  }

  /// `useWorkflowRunPhase`: the step it is on while it works, else its state, and since when.
  public func phase(now: Date) -> (text: String, tone: WorkflowTone, since: String?) {
    let state = state
    let step = run["progress"]?["step"]
    let name = ended || state.tone != .working ? nil : step?["name"]?.string
    let updated = run["updatedAt"]?.string
    let changed = max(updated.flatMap(Sidebar.parse) ?? 0, step?["startedAt"]?.string.flatMap(Sidebar.parse) ?? 0)
    // Past this long without a change, a run that says it is working is worth a second look.
    let stalled = !ended && state.tone == .working && now.timeIntervalSince1970 * 1000 - changed > 15 * 60_000
    let text = name.map { $0.replacing(/[-_]/, with: " ") } ?? state.word
    return (
      stalled ? "\(text) · may be stalled" : text, stalled ? .input : state.tone,
      ended ? run["endedAt"]?.string : name == nil ? updated : step?["startedAt"]?.string
    )
  }

  /// `workflowRunNow`: what it is at, as the line under its title.
  public var now: String {
    let detail = (run["detail"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    func first(_ text: String) -> String { text.split(separator: "\n").first.map(String.init) ?? text }
    if let asked = questions.first {
      let title = WorkflowQuestionText(asked).title
      return questions.count > 1 ? "Asks: \(title) and \(questions.count - 1) more" : "Asks: \(title)"
    }
    let below = children.flatMap(\.flattened)
    switch status {
    case "paused": return detail.isEmpty ? "A step failed" : first(detail)
    case "running", "waiting":
      if let holding = below.first(where: { !$0.questions.isEmpty || $0.status == "paused" }) {
        return "\(holding.run["title"]?.string ?? ""): \(holding.now)"
      }
      if status == "running" { return "Running its own steps" }
      if detail.hasPrefix("agent ") { return "\(detail.dropFirst(6)) is working" }
      if detail.hasPrefix("sleep ") { return "Sleeping at \(detail.dropFirst(6))" }
      if detail.hasPrefix("queue ") { return "Queued for \(detail.dropFirst(6))" }
      let open = below.filter { !$0.ended }
      if !open.isEmpty { return open.count == 1 ? "Runs \(open[0].run["title"]?.string ?? "")" : "\(open.count) runs under way" }
      return detail.isEmpty ? "Waiting" : "Waiting for \(detail)"
    case "completed": return WorkflowSteps.lines(run["result"]).first.map { first($0.text) } ?? "Finished"
    default: return detail.isEmpty ? "Ended early" : first(detail)
    }
  }
}

extension Workflows {
  /// `withWorkflowRun`: the list with a run it leaves out, as read on its own.
  public func including(_ detail: JSON?) -> Workflows {
    guard let run = detail?["run"], !run.isNull, !runs.contains(where: { $0["runId"] == run["runId"] }) else { return self }
    var next = self
    next.append(run, questions: detail?["questions"]?.array ?? [])
    return next
  }

  /// `workflowRunLists(…).all`: whole pieces of work: what needs a person, what is under way, what ended, each newest change first.
  public var nodes: [WorkflowNode] {
    let listed = Set(runs.compactMap { $0["runId"]?.string })
    var children: [String: [JSON]] = [:]
    var roots: [JSON] = []
    for run in runs {
      if let parent = run["parentRunId"]?.string, listed.contains(parent) { children[parent, default: []].append(run) } else { roots.append(run) }
    }
    let asked = Dictionary(grouping: questions) { $0["runId"]?.string ?? "" }
    func node(_ run: JSON) -> WorkflowNode {
      let id = run["runId"]?.string ?? ""
      let below = (children[id] ?? []).sorted { ($0["startedAt"]?.string ?? "") < ($1["startedAt"]?.string ?? "") }
      return WorkflowNode(run: run, children: below.map(node), questions: asked[id] ?? [])
    }
    func rank(_ node: WorkflowNode) -> Int { node.needsPerson ? 0 : node.ended ? 2 : 1 }
    return roots.map(node).map { (rank($0), $0) }.sorted { left, right in
      left.0 != right.0 ? left.0 < right.0 : (left.1.run["updatedAt"]?.string ?? "") > (right.1.run["updatedAt"]?.string ?? "")
    }.map(\.1)
  }
}

/// A part of a run's timeline: a step that took time or involved someone, or the quick ones between two of those.
public struct WorkflowBeat: Identifiable, Sendable {
  /// The step's own kind, or `run` for a run it invoked and waited for.
  public let kind: String
  public let step: JSON
  public let start: Double
  /// When it ended, or now while it is under way.
  public let end: Double
  public let child: JSON?

  public var name: String { step["name"]?.string ?? "" }
  public var id: String { name }
  public var running: Bool { step["status"]?.string == "running" }
  public var failed: Bool { step["status"]?.string == "failed" }
  /// Under way without working.
  public var idles: Bool { ["sleep", "wait", "queue"].contains(kind) }
  public var elapsed: Double { let ms = max(0, end - start); return running ? (ms / 1000).rounded(.down) * 1000 : ms }
  fileprivate var openEnd: Double { running ? .infinity : end }
}

public enum WorkflowSteps {
  public enum Row: Identifiable, Sendable {
    case beat(WorkflowBeat)
    case quick([JSON], elapsed: Double)
    case together([WorkflowBeat])

    public var id: String {
      switch self {
      case .beat(let beat): beat.name
      case .quick(let steps, _): "quick:\(steps.first?["name"]?.string ?? "")"
      case .together(let beats): "together:\(beats.first?.name ?? "")"
      }
    }
    public var beats: [WorkflowBeat] {
      switch self {
      case .beat(let beat): [beat]
      case .quick: []
      case .together(let beats): beats
      }
    }
  }

  /// `buildWorkflowTimeline` and `buildWorkflowFeed`: quick steps fold into one row, an invoked run takes the place
  /// of the two steps that started and awaited it, and beats that overlapped become one row.
  public static func feed(run: JSON, steps: [JSON], children: [JSON], now: Double) -> [Row] {
    var childByStep: [String: JSON] = [:]
    for child in children where child["parentRunId"] == run["runId"] {
      if let step = child["parentStep"]?.string { childByStep[step] = child }
    }
    func time(_ value: JSON?) -> Double? { value?.string.flatMap(Sidebar.parse) }
    // A caller's clock can be old. Now is never before anything the run has done.
    let now = max(now, steps.compactMap { time($0["endedAt"]) ?? time($0["startedAt"]) }.max() ?? now)
    var rows: [Row] = []
    var quick: [JSON] = []
    var together: [WorkflowBeat] = []
    func flushQuick() {
      guard let first = quick.first, let last = quick.last else { return }
      rows.append(.quick(quick, elapsed: max(0, (time(last["endedAt"]) ?? now) - (time(first["startedAt"]) ?? now))))
      quick = []
    }
    func flushBeats() {
      if together.count == 1 { rows.append(.beat(together[0])) } else if !together.isEmpty { rows.append(.together(together)) }
      together = []
    }
    for step in steps {
      let (name, kind) = (step["name"]?.string ?? "", step["kind"]?.string ?? "step")
      // The step that started an invoked run is told by the wait that follows it.
      if kind == "step", name.hasSuffix("/start"), childByStep[String(name.dropLast(6))] != nil { continue }
      let start = time(step["startedAt"]) ?? now
      let end = max(start, time(step["endedAt"]) ?? now)
      let child = kind == "wait" ? childByStep[name] : nil
      let bookkeeping = ["step", "queue"].contains(kind) && step["status"]?.string == "completed" && (step["attempts"]?.int ?? 1) <= 1 && end - start < 1_000
      if bookkeeping {
        flushBeats()
        quick.append(step)
        continue
      }
      flushQuick()
      let beat = WorkflowBeat(kind: child == nil ? kind : "run", step: step, start: start, end: end, child: child)
      if let until = together.map(\.openEnd).max(), beat.start >= until { flushBeats() }
      together.append(beat)
    }
    flushBeats()
    flushQuick()
    return rows
  }

  /// `workflowPausedBeat`: the step a paused run stopped at, unless the run went on after it.
  public static func paused(_ rows: [Row], status: String) -> WorkflowBeat? {
    guard status == "paused" else { return nil }
    let beats = rows.flatMap(\.beats)
    guard let index = beats.lastIndex(where: \.failed) else { return nil }
    let failed = beats[index]
    if beats.contains(where: { $0.id != failed.id && $0.start >= failed.end }) { return nil }
    let quick = rows.compactMap { row in
      if case .quick(let steps, _) = row { steps.first?["startedAt"]?.string.flatMap(Sidebar.parse) } else { nil }
    }
    if quick.contains(where: { $0 >= failed.end }) { return nil }
    return failed
  }

  public struct Line: Sendable {
    public let label: String?
    public let value: String
    public var text: String { label.map { "\($0): \(value)" } ?? value }
  }

  /// `workflowResultLines`: a sentence, or the fields of an object.
  public static func lines(_ result: JSON?) -> [Line] {
    guard let result, !result.isNull else { return [] }
    if let fields = result.object {
      return fields.sorted { $0.key < $1.key }.map { Line(label: $0.key, value: $0.value.string ?? $0.value.serialized()) }
    }
    return [Line(label: nil, value: result.string ?? result.serialized())]
  }

  /// `workflowAgentSummary`: its words, and the short facts of its result.
  public static func summary(_ step: JSON) -> (said: String?, facts: [Line]) {
    func trimmed(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    let kept = trimmed(step["said"]?.string)
    let result = step["result"]
    if let text = result?.string { return (kept.isEmpty ? (trimmed(text).isEmpty ? nil : trimmed(text)) : kept, []) }
    guard let fields = result?.object?.sorted(by: { $0.key < $1.key }) else { return (kept.isEmpty ? nil : kept, []) }
    let prose = fields.compactMap { trimmed($0.value.string) }.filter { $0.count >= 80 }.max { $0.count < $1.count }
    let facts = fields.compactMap { key, value in fact(value).map { Line(label: words(key), value: $0) } }.prefix(6)
    return (kept.isEmpty ? prose : kept, Array(facts))
  }

  private static func words(_ key: String) -> String {
    key.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }.replacing(/[_-]+/, with: " ").lowercased()
  }

  private static func fact(_ value: JSON) -> String? {
    if let flag = value.bool { return flag ? "yes" : "no" }
    if value.number != nil { return value.serialized() }
    if let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines) {
      return text.isEmpty || text.count > 48 || text.contains("\n") ? nil : text
    }
    guard let items = value.array, (1...4).contains(items.count) else { return nil }
    let parts = items.compactMap(fact)
    let joined = parts.joined(separator: ", ")
    return parts.count == items.count && joined.count <= 48 ? joined : nil
  }

  /// `workflowSaidStart`: the first paragraphs, or nil when all of it fits.
  public static func start(_ said: String, limit: Int = 320) -> String? {
    guard said.count > limit else { return nil }
    var kept: [String] = []
    var fenced = false
    for paragraph in said.replacing("\r\n", with: "\n").split(separator: /\n{2,}/) {
      let text = String(paragraph)
      if !kept.isEmpty, !fenced, kept.joined(separator: "\n\n").count + text.count + 2 > limit { break }
      kept.append(text)
      if text.components(separatedBy: "\n").filter({ $0.hasPrefix("```") || $0.hasPrefix("~~~") }).count % 2 == 1 { fenced.toggle() }
    }
    let start = kept.joined(separator: "\n\n")
    if start.count > limit * 2 {
      let cut = start.prefix(limit)
      return "\(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)])…"
    }
    return start.count >= said.count ? nil : start
  }

  /// `workflowStepTime`: one shape down a column.
  public static func time(_ ms: Double) -> String? {
    guard ms < 59_500 else { return nil }
    if ms < 9_950, ms.truncatingRemainder(dividingBy: 1000) != 0 { return String(format: "%.1fs", max(ms, 100) / 1000) }
    return "\(Int((ms / 1000).rounded()))s"
  }

  /// `workflowChip`: two letters and one of five colours, the same every time.
  public static func chip(_ name: String) -> (letters: String, tone: Int) {
    let parts = name.split { !$0.isLetter && !$0.isNumber }
    let letters = parts.count > 1 ? "\(parts[0].prefix(1))\(parts[1].prefix(1))" : String((parts.first ?? name[...]).prefix(2))
    return (letters.uppercased(), name.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 9973 } % 5)
  }

  /// "1st try".
  public static func nthTry(_ count: Int) -> String {
    let suffix = (11...13).contains(count % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][count % 10] ?? "th"
    return "\(count)\(suffix) try"
  }
}

/// Something a run is about or touched.
public enum WorkflowReference {
  public static func key(_ reference: JSON) -> String { "\(reference["kind"]?.string ?? ""):\(reference["key"]?.string ?? "")" }

  public static func issue(_ reference: JSON) -> IssueRef? {
    reference["kind"]?.string == "issue" ? reference["address"].flatMap(IssueRef.init) : nil
  }

  public static func thread(_ reference: JSON) -> String? {
    reference["kind"]?.string == "thread" ? reference["address"]?["threadId"]?.string : nil
  }

  /// `workflowReferenceLabel`: `#412`, a tracker's own key, else the title or the host of its address.
  public static func label(_ reference: JSON) -> String {
    if reference["kind"]?.string == "pullRequest", let number = reference["address"]?["number"]?.int { return "#\(number)" }
    if let issue = issue(reference) { return issue.key.allSatisfy(\.isNumber) ? "#\(issue.key)" : issue.key }
    if let title = reference["title"]?.string, !title.isEmpty { return title }
    return reference["url"]?.string.flatMap { URL(string: $0)?.host() } ?? reference["kind"]?.string ?? ""
  }

  /// What a run's row is marked as.
  public static func item(_ subject: JSON?) -> String {
    switch subject?["kind"]?.string {
    case "pullRequest": return "pr"
    case "issue": return "issue"
    default:
      let path = subject?["url"]?.string.flatMap { URL(string: $0)?.path() } ?? ""
      return path.contains(/\/pulls?\/\d+/) ? "pr" : path.contains(/\/issues\/\d+/) ? "issue" : "other"
    }
  }
}
