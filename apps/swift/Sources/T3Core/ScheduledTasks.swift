import Foundation

/// Reading a scheduled task off the wire (packages/contracts/src/scheduledTask.ts).
public enum ScheduledTasks {
  /// Servers before thread modes omit it; their bound tasks continue the conversation.
  public static func threadMode(_ task: JSON) -> String {
    task["threadMode"]?.string ?? (task["threadId"]?.string == nil ? "new_thread" : "continue")
  }

  /// `reportedScheduledRunStatus`: sent is not finished while the message queues or its turn runs.
  public static func runStatus(_ task: JSON) -> String {
    let status = task["lastRunStatus"]?.string ?? "never"
    guard status == "succeeded" else { return status }
    return task["lastRunQueued"]?.bool == true ? "queued" : task["lastRunInProgress"]?.bool == true ? "running" : "succeeded"
  }

  /// `scheduleLabel`; `time` and `date` format in the reader's clock.
  public static func scheduleLabel(
    _ schedule: JSON, zone: String?, time: (String) -> String, date: (String) -> String, weekday: (Int) -> String
  ) -> String {
    switch schedule["type"]?.string {
    case "webhook": return "On webhook"
    case "once": return "Once, \(date(schedule["runAt"]?.string ?? ""))"
    case "interval":
      let everyMs = schedule["everyMs"]?.number ?? 0
      let minutes = everyMs / 60_000
      return minutes == minutes.rounded() ? "Every \(Int(minutes)) min" : "Every \(Int((everyMs / 1000).rounded())) sec"
    case "fixed_time":
      let days = Set((schedule["weekdays"]?.array ?? []).compactMap(\.int)).filter { (0...6).contains($0) }.sorted()
      let at = "\(time(schedule["timeOfDay"]?.string ?? ""))\(zone.map { " \($0)" } ?? "")"
      if days.isEmpty || days.count == 7 { return "Daily at \(at)" }
      if days == [1, 2, 3, 4, 5] { return "Weekdays at \(at)" }
      return "\(days.map(weekday).joined(separator: ", ")) at \(at)"
    default: return "Runs on a schedule this version of the app does not know"
    }
  }

  /// `scheduledRelativeLabel` for a run still ahead.
  public static func relativeLabel(minutesAhead diffMs: Double) -> String {
    let minutes = (diffMs / 60_000).rounded(.up)
    if minutes < 2 { return "in under a minute" }
    if minutes < 60 { return "in \(Int(minutes))m" }
    let hours = (minutes / 60).rounded()
    return hours < 24 ? "in \(Int(hours))h" : "in \(Int((hours / 24).rounded()))d"
  }

  /// `webhookDeliveryLabel`; an outcome added later reads as its own words.
  public static func deliveryLabel(_ delivery: JSON) -> String {
    switch delivery["outcome"]?.string ?? "" {
    case "accepted": delivery["pendingWindow"]?.bool == true ? "Opened window" : "Ran"
    case "dispatch_failed": "Run failed"
    case "duplicate": "Duplicate"
    case "coalesced": "Coalesced"
    case "filtered": "Filtered"
    case "rejected_signature": "Bad signature"
    case "disabled": "Task paused"
    case "rate_limited": "Rate limited"
    case "expired": "Too old"
    case let outcome: outcome.replacingOccurrences(of: "_", with: " ")
    }
  }

  /// The short name of the server's zone, as `scheduleTimeZoneLabel`; nil when the server did not say.
  public static func zoneLabel(_ identifier: String?, at date: Date?) -> String? {
    guard let identifier, let zone = TimeZone(identifier: identifier) else { return nil }
    if ["Etc/UTC", "UTC", "GMT"].contains(identifier) { return "UTC" }
    let english = Locale(identifier: "en_US")
    guard let date else { return zone.localizedName(for: .shortGeneric, locale: english) }
    return zone.localizedName(for: zone.isDaylightSavingTime(for: date) ? .shortDaylightSaving : .shortStandard, locale: english)
  }

  /// scheduledTaskTemplates.ts: the description is also the prompt.
  public struct Template: Identifiable, Sendable {
    public let id: String
    public let badge: String
    public let title: String
    public let prompt: String
    public let schedule: JSON
  }

  public static let templates = [
    Template(
      id: "dependency-check", badge: "Daily at 02:00", title: "Nightly dependency check",
      prompt: "Update outdated dependencies and open a PR if tests pass.",
      schedule: ["type": "fixed_time", "timeOfDay": "02:00", "weekdays": [0, 1, 2, 3, 4, 5, 6]]),
    Template(
      id: "triage-issues", badge: "Weekdays at 09:30", title: "Triage new issues",
      prompt: "Label and summarize issues opened since yesterday.",
      schedule: ["type": "fixed_time", "timeOfDay": "09:30", "weekdays": [1, 2, 3, 4, 5]]),
    Template(
      id: "flaky-tests", badge: "Every 6 hours", title: "Watch flaky tests",
      prompt: "Rerun the flaky suite and report tests that failed twice.",
      schedule: ["type": "interval", "everyMs": 21_600_000]),
  ]

  public static let defaultWebhookPrompt = "Handle this webhook:\n{{body}}"

  public static func id(_ id: String) -> JSON { ["id": .string(id)] }
  public static func setEnabled(_ id: String, _ enabled: Bool) -> JSON { ["id": .string(id), "enabled": .bool(enabled)] }
  /// Without `acceptAnyOutcome` the server leaves out rows with newer outcomes.
  public static func deliveries(_ id: String) -> JSON { ["id": .string(id), "acceptAnyOutcome": true] }
  public static func delivery(_ id: String, _ deliveryId: String) -> JSON {
    ["id": .string(id), "deliveryId": .string(deliveryId), "acceptAnyOutcome": true]
  }
}

/// The task editor's state (scheduledTasksSettings.logic.ts `DraftState`): what it opened with is
/// kept, so a save sends only what the user may have changed since.
public struct ScheduledTaskDraft: Equatable, Sendable {
  public struct Filter: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var path: String
    /// equals, notEquals, in, startsWith or exists.
    public var op: String
    /// `in` edits as a comma-separated list; its values cannot contain commas.
    public var value: String

    public init(path: String = "", op: String = "equals", value: String = "") {
      id = UUID()
      (self.path, self.op, self.value) = (path, op, value)
    }

    init(_ json: JSON) {
      self.init(
        path: json["path"]?.string ?? "", op: json["op"]?.string ?? "equals",
        value: json["value"]?.string ?? (json["value"]?.array ?? []).compactMap(\.string).joined(separator: ", "))
    }

    func same(_ other: Filter) -> Bool { path == other.path && op == other.op && (op == "exists" || value == other.value) }

    var payload: JSON? {
      let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
      guard path.wholeMatch(of: /(body|headers|query)(\.\s*[^.\s][^.]*)*/) != nil else { return nil }
      switch op {
      case "exists": return ["path": .string(path), "op": "exists"]
      case "in":
        let values = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return values.isEmpty ? nil : ["path": .string(path), "op": "in", "value": .array(values.map(JSON.string))]
      default: return ["path": .string(path), "op": .string(op), "value": .string(value)]
      }
    }
  }

  struct Dedupe: Equatable {
    var replayKey = ""
    var coalesceKey = ""
    var window = ""
  }

  /// The saved task, nil for a new one.
  public private(set) var saved: JSON?
  public var title = ""
  public var prompt = ""
  public var enabled = true
  /// fixed_time, once, interval or webhook.
  public var trigger = "fixed_time"
  /// Minutes, as typed.
  public var interval = "15"
  public var timeOfDay = "09:00"
  public var runAt: Date
  public var weekdays: Set<Int> = [1, 2, 3, 4, 5]
  public var projectId: String
  public var threadId: String?
  /// new_thread, continue or fresh_session.
  public var threadMode = "new_thread"
  /// queue or auto (steer the current turn).
  public var sendMode = "queue"
  /// root, worktree or existing_worktree.
  public var workspace = "worktree"
  public var baseRef = ""
  public var startFromOrigin = true
  public var worktreePath = ""
  public var modelSelection: JSON
  public var runtimeMode = "full-access"
  public var gateScript = ""
  public var signed = false
  public var signatureHeader = "x-hub-signature-256"
  public var signatureEncoding = "hex"
  public var signaturePrefix = "sha256="
  /// Write-only: empty keeps the secret already stored on the server.
  public var signatureSecret = ""
  public var maxAgeMinutes = ""
  public var filters: [Filter] = []
  private var savedFilters: [Filter] = []
  private var dedupe = Dedupe()
  private var savedDedupe = Dedupe()

  public var replayKey: String { get { dedupe.replayKey } set { dedupe.replayKey = newValue } }
  public var coalesceKey: String { get { dedupe.coalesceKey } set { dedupe.coalesceKey = newValue } }
  public var coalesceWindow: String { get { dedupe.window } set { dedupe.window = newValue } }

  /// A new task: weekdays at nine in a new worktree.
  public init(projectId: String, modelSelection: JSON, now: Date) {
    self.projectId = projectId
    self.modelSelection = modelSelection
    runAt = Self.nextHour(now)
  }

  public init(task: JSON, now: Date) {
    self.init(projectId: task["projectId"]?.string ?? "", modelSelection: task["modelSelection"] ?? .null, now: now)
    saved = task
    title = task["title"]?.string ?? ""
    prompt = task["prompt"]?.string ?? ""
    enabled = task["enabled"]?.bool ?? true
    threadId = task["threadId"]?.string
    threadMode = ScheduledTasks.threadMode(task)
    sendMode = task["sendMode"]?.string ?? "queue"
    runtimeMode = task["runtimeMode"]?.string ?? runtimeMode
    gateScript = task["gateScript"]?.string ?? ""
    readWorkspace(task["workspaceStrategy"] ?? .null)
    apply(schedule: task["schedule"] ?? .null)
  }

  public mutating func apply(_ template: ScheduledTasks.Template) {
    title = template.title
    prompt = template.prompt
    apply(schedule: template.schedule)
  }

  private mutating func readWorkspace(_ strategy: JSON) {
    workspace = strategy["type"]?.string ?? "root"
    baseRef = strategy["baseRef"]?.string ?? ""
    startFromOrigin = workspace == "worktree" ? strategy["startFromOrigin"]?.bool ?? false : true
    worktreePath = strategy["worktreePath"]?.string ?? ""
  }

  private mutating func apply(schedule: JSON) {
    trigger = schedule["type"]?.string ?? trigger
    switch trigger {
    case "interval":
      let minutes = max(1, (schedule["everyMs"]?.number ?? 900_000) / 60_000)
      interval = minutes == minutes.rounded() ? String(Int(minutes)) : String(minutes)
    case "fixed_time":
      // An agent may save an unpadded hour such as 9:05.
      let time = schedule["timeOfDay"]?.string ?? timeOfDay
      timeOfDay = time.count == 4 ? "0\(time)" : time
      let days = Set((schedule["weekdays"]?.array ?? []).compactMap(\.int))
      weekdays = days.isEmpty ? Set(0...6) : days
    case "once":
      if let ms = schedule["runAt"]?.string.flatMap(Sidebar.parse) { runAt = Date(timeIntervalSince1970: ms / 1000) }
    case "webhook":
      if let signature = schedule["signature"], !signature.isNull {
        signed = true
        signatureHeader = signature["header"]?.string ?? ""
        signatureEncoding = signature["encoding"]?.string ?? "hex"
        signaturePrefix = signature["prefix"]?.string ?? ""
      }
      maxAgeMinutes = schedule["maxDeliveryAgeMinutes"]?.int.map(String.init) ?? ""
      filters = (schedule["filters"]?.array ?? []).map(Filter.init)
      savedFilters = filters
      dedupe = Dedupe(
        replayKey: schedule["dedupe"]?["replayKey"]?.string ?? "", coalesceKey: schedule["dedupe"]?["coalesceKey"]?.string ?? "",
        window: schedule["dedupe"]?["coalesceWindowSeconds"]?.int.map(String.init) ?? "")
      savedDedupe = dedupe
    default: break
    }
  }

  /// The next full hour, for a new one-time run.
  static func nextHour(_ now: Date) -> Date {
    let next = Calendar.current.nextDate(after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime)
    return next ?? now.addingTimeInterval(3600)
  }

  /// `unbindDraftFromThread`: new threads stay out of the shared checkout.
  public mutating func unbindThread() {
    guard threadId != nil else { return }
    threadId = nil
    if workspace == "root" { (workspace, startFromOrigin) = ("worktree", true) }
  }

  public mutating func setThreadMode(_ mode: String) {
    if mode == "new_thread" { unbindThread() }
    threadMode = mode
  }

  public mutating func setTrigger(_ next: String) {
    trigger = next
    if next == "webhook", prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { prompt = ScheduledTasks.defaultWebhookPrompt }
  }

  /// Another environment knows neither the thread, the project, nor the model.
  public mutating func moveEnvironment(projectId: String, modelSelection: JSON) {
    unbindThread()
    (self.projectId, self.modelSelection) = (projectId, modelSelection)
    (baseRef, startFromOrigin, worktreePath) = ("", true, "")
  }

  /// `changeDraftProject`: back in the task's own project its saved thread and workspace return.
  public mutating func setProject(_ id: String) {
    guard id != projectId else { return }
    if let saved, saved["projectId"]?.string == id {
      projectId = id
      readWorkspace(saved["workspaceStrategy"] ?? .null)
      threadId = saved["threadId"]?.string
      if threadMode == "new_thread" { unbindThread() }
    } else {
      unbindThread()
      (projectId, baseRef, worktreePath) = (id, "", "")
    }
  }

  /// `scheduledTaskWorktreeBaseRef`: an empty base is the default branch, else `main` or `master`.
  public static func worktreeBase(_ picked: String, refs: [JSON]) -> String {
    let picked = picked.trimmingCharacters(in: .whitespacesAndNewlines)
    if !picked.isEmpty { return picked }
    let names = refs.compactMap { $0["name"]?.string }
    return refs.first { $0["isDefault"]?.bool == true }?["name"]?.string
      ?? ["main", "master"].lazy.compactMap { name in names.first { $0 == name || $0 == "origin/\(name)" } }.first ?? "main"
  }

  static func isTemplate(_ text: String) -> Bool {
    let placeholders = text.matches(of: /\{\{([^{}]*)\}\}/)
    let rest = text.replacing(/\{\{([^{}]*)\}\}/, with: "")
    return !placeholders.isEmpty && !rest.contains("{{") && !rest.contains("}}")
      && placeholders.allSatisfy {
        $0.1.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(body|headers|query)(\.\s*[^.\s][^.]*)*|request/) != nil
      }
  }

  /// Why this cannot be saved yet, in the web form's words and order: only the first kind of problem is told.
  public func problems(hasSecret: Bool = false, liveType: String? = nil, offersOnce: Bool = true) -> [(title: String, detail: String)] {
    func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if blank(title) || blank(prompt) || projectId.isEmpty || modelSelection["model"]?.string?.isEmpty != false {
      return [("Scheduled task is incomplete", "Add a title, prompt, project, and model.")]
    }
    switch trigger {
    case "webhook":
      let found = webhookProblems(hasSecret: hasSecret, liveType: liveType)
      if !found.isEmpty { return found }
    case "interval":
      if everyMs < 60_000 { return [("Invalid interval", "Enter an interval of at least one minute.")] }
    case "once":
      if !offersOnce {
        return [(
          "Once is not available here",
          "This environment runs an older T3 Code. Update it to schedule a one-time task, or pick another schedule."
        )]
      }
    default:
      if timeOfDay.wholeMatch(of: /([01]\d|2[0-3]):[0-5]\d/) == nil { return [("Invalid run time", "Pick a time.")] }
    }
    if workspace == "existing_worktree", blank(worktreePath) {
      return [("Checkout path is required", "Enter the path of the checkout to run in.")]
    }
    return []
  }

  private func webhookProblems(hasSecret: Bool, liveType: String?) -> [(title: String, detail: String)] {
    func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    if sendsWebhookSettings(liveType) || filtersChanged {
      if filters.count > 16 { return [("Invalid filter", "Use at most 16 filters.")] }
      if let index = filters.firstIndex(where: { $0.payload == nil }) {
        let needs = ["exists": "", "in": ", and at least one value"][filters[index].op] ?? ", and a value"
        return [("Invalid filter", "Filter \(index + 1) needs a path under body, headers or query\(needs).")]
      }
    }
    if !trimmed(maxAgeMinutes).isEmpty, !(1...1440).contains(Int(trimmed(maxAgeMinutes)) ?? 0) {
      return [("Invalid age limit", "Enter whole minutes from 1 to 1440, or leave it blank.")]
    }
    var found: [(title: String, detail: String)] = []
    for (name, key) in [("Duplicate request key", replayKey), ("Coalesce key", coalesceKey)]
    where !trimmed(key).isEmpty && !Self.isTemplate(trimmed(key)) {
      found.append(("Invalid webhook settings", "\(name) must contain a valid request placeholder."))
    }
    if !trimmed(coalesceWindow).isEmpty, !(10...3600).contains(Int(trimmed(coalesceWindow)) ?? 0) {
      found.append(("Invalid webhook settings", "Coalesce window must be whole seconds from 10 to 3600."))
    }
    if found.isEmpty, signed, trimmed(signatureHeader).isEmpty || (trimmed(signatureSecret).isEmpty && !hasSecret) {
      return [("Signing secret is required", "Enter the signature header and secret.")]
    }
    return found
  }

  private var everyMs: Double {
    let minutes = Double(interval.trimmingCharacters(in: .whitespaces)) ?? 0
    return minutes.isFinite ? (minutes * 60_000).rounded() : 0
  }

  private var filtersChanged: Bool {
    filters.count != savedFilters.count || !zip(filters, savedFilters).allSatisfy { $0.same($1) }
  }

  /// `cannotInheritWebhookSettings`: the server has none to keep for the settings left out.
  private func sendsWebhookSettings(_ liveType: String?) -> Bool {
    liveType != nil && !(saved?["schedule"]?["type"]?.string == "webhook" && liveType == "webhook")
  }

  /// `scheduleFromDraft`. Filters and dedupe are left out while unchanged, so the server keeps the
  /// ones another device may have edited; `sendWebhookSettings` when it has none to inherit.
  public func schedule(sendWebhookSettings: Bool = false) -> JSON {
    let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
    switch trigger {
    case "interval": return ["type": "interval", "everyMs": .number(everyMs)]
    case "once":
      // The saved text goes back unchanged when the time was not edited.
      if let stored = saved?["schedule"], stored["type"]?.string == "once", let text = stored["runAt"]?.string,
        Sidebar.parse(text) == runAt.timeIntervalSince1970 * 1000
      { return ["type": "once", "runAt": .string(text)] }
      return ["type": "once", "runAt": .string(runAt.formatted(.iso8601))]
    case "webhook":
      var signature = JSON.null
      if signed {
        signature = [
          "header": .string(trimmed(signatureHeader)), "encoding": .string(signatureEncoding), "prefix": .string(signaturePrefix),
        ]
        if !trimmed(signatureSecret).isEmpty { signature = signature.setting("secret", .string(trimmed(signatureSecret))) }
      }
      var schedule: [String: JSON] = [
        "type": "webhook", "signature": signature,
        "maxDeliveryAgeMinutes": Int(trimmed(maxAgeMinutes)).map { .number(Double($0)) } ?? .null,
      ]
      if sendWebhookSettings || dedupe != savedDedupe {
        var fields: [String: JSON] = [:]
        if !trimmed(replayKey).isEmpty { fields["replayKey"] = .string(trimmed(replayKey)) }
        if !trimmed(coalesceKey).isEmpty { fields["coalesceKey"] = .string(trimmed(coalesceKey)) }
        if let window = Int(trimmed(coalesceWindow)) { fields["coalesceWindowSeconds"] = .number(Double(window)) }
        schedule["dedupe"] = .object(fields)
      }
      if sendWebhookSettings || filtersChanged {
        schedule["filters"] = .array(filters.compactMap(\.payload))
      }
      return .object(schedule)
    default:
      var schedule: [String: JSON] = ["type": "fixed_time", "timeOfDay": .string(timeOfDay)]
      if !weekdays.isEmpty, weekdays.count < 7 { schedule["weekdays"] = .array(weekdays.sorted().map { .number(Double($0)) }) }
      return .object(schedule)
    }
  }

  private var workspaceStrategy: JSON {
    // Fields this form does not edit (branch, repositories) stay as they were saved.
    let stored = saved?["workspaceStrategy"]
    let base = stored?["type"]?.string == workspace && saved?["projectId"]?.string == projectId ? stored! : ["type": .string(workspace)]
    switch workspace {
    case "worktree":
      return base.setting("baseRef", .string(baseRef.trimmingCharacters(in: .whitespacesAndNewlines)))
        .setting("startFromOrigin", .bool(startFromOrigin))
    case "existing_worktree": return base.setting("worktreePath", .string(worktreePath.trimmingCharacters(in: .whitespacesAndNewlines)))
    default: return base
    }
  }

  /// `scheduledTasks.upsert`. `liveType` is the stored schedule's type now, which another device
  /// may have changed since the form opened.
  public func input(capabilities: JSON, liveType: String?) -> JSON {
    let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var input: [String: JSON] = [
      "title": .string(trimmed(title)), "prompt": .string(trimmed(prompt)), "enabled": .bool(enabled),
      "schedule": schedule(sendWebhookSettings: sendsWebhookSettings(liveType)), "projectId": .string(projectId),
      "threadId": threadId.map(JSON.string) ?? .null, "workspaceStrategy": workspaceStrategy,
      "modelSelection": modelSelection, "runtimeMode": .string(runtimeMode),
      "interactionMode": saved?["interactionMode"] ?? "default", "creationSource": "web",
    ]
    if let id = saved?.id {
      input["id"] = .string(id)
      input["requireExisting"] = true
    }
    if threadId == nil, saved?["threadId"]?.string != nil { input["unbindThread"] = true }
    if capabilities["scheduledTaskThreadModes"]?.bool == true { input["threadMode"] = .string(threadMode) }
    if capabilities["scheduledTaskSendMode"]?.bool == true, sendMode != saved?["sendMode"]?.string ?? "queue" {
      input["sendMode"] = .string(sendMode)
    }
    if capabilities["scheduledTaskGateScripts"]?.bool == true {
      input["gateScript"] = trimmed(gateScript).isEmpty ? .null : .string(trimmed(gateScript))
    }
    return .object(input)
  }

  public static var catalog: [(method: String, payload: JSON)] {
    let now = Date(timeIntervalSince1970: 1_800_000_123)
    let all: JSON = ["scheduledTaskThreadModes": true, "scheduledTaskSendMode": true, "scheduledTaskGateScripts": true]
    let fresh = ScheduledTaskDraft(projectId: "p1", modelSelection: ["instanceId": "codex", "model": "gpt-5"], now: now)
    var fixed = fresh
    (fixed.title, fixed.prompt, fixed.baseRef) = ("Nightly", "Check", "main")
    let make = { (edit: (inout ScheduledTaskDraft) -> Void) -> ScheduledTaskDraft in
      var draft = fixed
      edit(&draft)
      return draft
    }
    let once = make { $0.trigger = "once" }
    let bound = make {
      ($0.workspace, $0.threadId, $0.threadMode) = ("root", "thread-1", "fresh_session")
      ($0.gateScript, $0.sendMode) = ("test -f go", "auto")
    }
    let webhook = make {
      $0.setTrigger("webhook")
      ($0.signed, $0.signatureSecret, $0.maxAgeMinutes, $0.replayKey) = (true, "s", "30", "{{headers.delivery-id}}")
      ($0.coalesceKey, $0.coalesceWindow) = ("{{body.id}}", "120")
      $0.filters = [
        Filter(path: "body.action", op: "equals", value: "opened"), Filter(path: "headers.x-event", op: "in", value: "a, b"),
        Filter(path: "query", op: "exists"), Filter(path: "body.name", op: "notEquals", value: ""),
      ]
    }
    let saved: JSON = [
      "id": "t1", "title": "T", "prompt": "P", "enabled": true, "projectId": "p1", "threadId": "thread-1", "sendMode": "queue",
      "schedule": ["type": "webhook", "signature": ["header": "x", "encoding": "hex", "prefix": ""], "filters": [["path": "body.a", "op": "exists"]]],
      "workspaceStrategy": ["type": "existing_worktree", "worktreePath": "/w", "branch": "b"],
      "modelSelection": ["instanceId": "codex", "model": "gpt-5"], "runtimeMode": "full-access", "interactionMode": "default",
    ]
    var edited = ScheduledTaskDraft(task: saved, now: now)
    let untouched = edited
    edited.setThreadMode("new_thread")
    edited.setTrigger("interval")
    var path = fixed
    (path.workspace, path.worktreePath) = ("existing_worktree", "/w")
    let upserts = [fixed, once, bound, webhook, edited, untouched, path].map { draft in
      ("scheduledTasks.upsert", draft.input(capabilities: all, liveType: draft.saved?["schedule"]?["type"]?.string))
    }
    return upserts + [
      ("scheduledTasks.upsert", bound.input(capabilities: .null, liveType: nil)),
      ("scheduledTasks.upsert", untouched.input(capabilities: all, liveType: "interval")),
      ("scheduledTasks.subscribe", [:]), ("scheduledTasks.setEnabled", ScheduledTasks.setEnabled("t1", false)),
      ("scheduledTasks.delete", ScheduledTasks.id("t1")), ("scheduledTasks.runNow", ScheduledTasks.id("t1")),
      ("scheduledTasks.rotateWebhookToken", ScheduledTasks.id("t1")),
      ("scheduledTasks.listWebhookDeliveries", ScheduledTasks.deliveries("t1")),
      ("scheduledTasks.getWebhookDelivery", ScheduledTasks.delivery("t1", "d1")),
      ("workflows.subscribe", Workflows.subscribe), ("workflows.answer", Workflows.answer(runId: "r1", name: "ok?", choice: "yes", reason: nil)),
      ("workflows.answer", Workflows.answer(runId: "r1", name: "ok?", choice: "no", reason: "Not yet")),
    ]
  }
}
