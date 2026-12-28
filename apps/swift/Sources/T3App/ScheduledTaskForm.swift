import SwiftUI
import T3Core
import T3Net

/// The task editor (ScheduledTasksSettings.tsx `ScheduledTaskEditor`).
struct ScheduledTaskForm: View {
  let model: AppModel
  /// The task as the stream has it now, which another device may have changed since this opened.
  let live: JSON?
  let timeZone: String?
  let done: () -> Void
  @State private var draft: ScheduledTaskDraft
  @State private var refs: [JSON] = []
  @State private var saving = false
  @State private var error: String?
  @State private var choosingThread = false

  init(model: AppModel, task: JSON?, template: ScheduledTasks.Template?, live: JSON?, timeZone: String?, done: @escaping () -> Void) {
    self.model = model
    self.live = live
    self.timeZone = timeZone
    self.done = done
    let projects = (model.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil }
    let projectId = (projects.first { $0["pinnedAt"]?.string != nil } ?? projects.first)?.id ?? ""
    var draft: ScheduledTaskDraft
    if let task {
      draft = ScheduledTaskDraft(task: task, now: .now)
    } else {
      let settings = ComposerSettings.defaults(model.newThreadDefaults(projectId: projectId), providers: model.providers)
      draft = ScheduledTaskDraft(projectId: projectId, modelSelection: settings.modelSelection, now: .now)
    }
    if let template { draft.apply(template) }
    _draft = State(initialValue: draft)
  }

  private var capabilities: JSON { model.capabilities }
  private func offers(_ capability: String) -> Bool { capabilities[capability]?.bool == true }
  private var isNew: Bool { draft.saved == nil }
  private var hasSecret: Bool { live?["schedule"]?["type"]?.string == "webhook" && live?["webhook"]?["hasSecret"]?.bool == true }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          TextField("Name", text: $draft.title, prompt: Text("e.g. Check for Sentry issues"))
          Picker("Project", selection: Binding(get: { draft.projectId }, set: { draft.setProject($0) })) {
            ForEach(model.snapshot?["projects"]?.array ?? [], id: \.id) { project in
              if project["archivedAt"]?.string == nil || project.id == draft.projectId {
                Text(project["title"]?.string ?? "Untitled").tag(project.id ?? "")
              }
            }
          }
          LabeledContent("Prompt") {
            TextEditor(text: $draft.prompt).font(Theme.Text.sm).frame(height: 110).issueFieldStyle()
              .accessibilityLabel("Prompt")
          }
        }
        Section("Schedule") { schedule }
        Section("Where it runs") {
          destination
          workspace
        }
        Section {
          if draft.threadId == nil { modelRows } else { LabeledContent("Model", value: "The thread's own") }
          if offers("scheduledTaskGateScripts"), draft.trigger != "webhook" {
            TextField("Gate script", text: $draft.gateScript, prompt: Text(verbatim: "Optional, e.g. test -n \"$(git status --porcelain)\""), axis: .vertical).font(Theme.Text.mono)
            caption("Runs before each scheduled run. The agent starts only if it exits 0.")
          }
          Toggle("Enabled", isOn: $draft.enabled)
        }
      }
      .formStyle(.grouped)
      Divider()
      HStack {
        if let problem = error ?? (live == nil && !isNew ? "This scheduled task no longer exists." : nil) {
          Text(problem).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled)
        } else if let problem = draft.problem(hasSecret: hasSecret) {
          caption(problem)
        }
        Spacer()
        Button("Cancel", action: done).keyboardShortcut(.cancelAction)
        Button(isNew ? "Create Task" : "Save") { Task { await save() } }
          .keyboardShortcut(.defaultAction)
          .disabled(saving || draft.problem(hasSecret: hasSecret) != nil || (live == nil && !isNew))
      }
      .padding(12)
    }
    .frame(width: 600, height: 680)
    .task(id: draft.projectId) { await loadBranches() }
  }

  private func caption(_ text: String) -> some View {
    Text(text).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
  }

  // MARK: Schedule

  @ViewBuilder private var schedule: some View {
    Picker("Runs", selection: Binding(get: { draft.trigger }, set: { draft.setTrigger($0) })) {
      Text("At a time").tag("fixed_time")
      if offers("oneTimeSchedules") || draft.trigger == "once" { Text("Once").tag("once") }
      Text("Every interval").tag("interval")
      Text("On webhook").tag("webhook")
    }
    .pickerStyle(.segmented)
    switch draft.trigger {
    case "once":
      DatePicker("Run on", selection: $draft.runAt, displayedComponents: [.date, .hourAndMinute])
      if draft.runAt < .now { caption("This time has passed.") }
    case "interval":
      Stepper(value: $draft.intervalMinutes, in: 1...10_080) {
        HStack {
          Text("Every")
          TextField("Minutes", value: $draft.intervalMinutes, format: .number).labelsHidden().frame(width: 70)
          Text("minutes")
        }
      }
    case "webhook": webhook
    default:
      DatePicker("Run at", selection: timeOfDay, displayedComponents: .hourAndMinute)
      if let zone = ScheduledTasks.zoneLabel(timeZone, at: nil) { caption("In the server's time zone, \(zone).") }
      LabeledContent("On") {
        HStack(spacing: 4) {
          ForEach(0..<7, id: \.self) { day in
            Toggle(Calendar.current.shortWeekdaySymbols[day], isOn: Binding(
              get: { draft.weekdays.contains(day) },
              // At least one day stays: none would read as every day.
              set: { if $0 { draft.weekdays.insert(day) } else if draft.weekdays.count > 1 { draft.weekdays.remove(day) } }))
            .toggleStyle(.button)
          }
        }
      }
    }
  }

  /// The picker edits a clock time on a fixed day, so no daylight saving change skips an hour.
  private var timeOfDay: Binding<Date> {
    Binding(
      get: {
        let parts = draft.timeOfDay.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: parts.first ?? 9, minute: parts.last ?? 0)) ?? .now
      },
      set: {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
        draft.timeOfDay = String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0)
      })
  }

  @ViewBuilder private var webhook: some View {
    if live?["webhook"] == nil || live?["schedule"]?["type"]?.string != "webhook" {
      caption("The URL appears after you save.")
    }
    caption(
      "Each request runs the prompt. Use {{body.path}}, {{headers.name}}, {{query.name}}, {{body}} or {{request}} in the prompt; only what it names reaches the agent.")
    TextField("Skip requests older than (minutes)", text: $draft.maxAgeMinutes, prompt: Text("Run every request"))
    ForEach($draft.filters) { $filter in
      HStack {
        TextField("Path", text: $filter.path, prompt: Text("body.action")).labelsHidden()
        Picker("Comparison", selection: $filter.op) {
          Text("equals").tag("equals")
          Text("does not equal").tag("notEquals")
          Text("is one of").tag("in")
          Text("starts with").tag("startsWith")
          Text("exists").tag("exists")
        }
        .labelsHidden().fixedSize()
        if filter.op != "exists" {
          TextField("Value", text: $filter.value, prompt: Text(filter.op == "in" ? "opened, reopened" : "opened")).labelsHidden()
        }
        SettingsIconButton(icon: Lucide("circle-minus"), label: "Remove filter") { draft.filters.removeAll { $0.id == filter.id } }
      }
    }
    HStack {
      caption(draft.filters.isEmpty ? "Without filters every request runs." : "Only requests that match every filter run.")
      Spacer()
      Button("Add Filter") { draft.filters.append(.init()) }.controlSize(.small).disabled(draft.filters.count >= 16)
    }
    TextField("Duplicate request key", text: $draft.replayKey, prompt: Text(verbatim: "{{headers.delivery-id}}"))
    caption("Requests with the same key run only once within 7 days.")
    TextField("Coalesce key", text: $draft.coalesceKey, prompt: Text(verbatim: "{{body.id}}"))
    TextField("Coalesce window (seconds, 10–3600)", text: $draft.coalesceWindow, prompt: Text("120"))
    caption("Coalescing runs the latest payload once when the window from the first delivery closes. Empty keys run normally.")
    Toggle("Require signature", isOn: $draft.signed)
    caption("Reject requests without a valid HMAC-SHA256 signature of the body.")
    if draft.signed {
      TextField("Header", text: $draft.signatureHeader)
      TextField("Prefix", text: $draft.signaturePrefix, prompt: Text("None"))
      Picker("Encoding", selection: $draft.signatureEncoding) {
        Text("hex").tag("hex")
        Text("base64").tag("base64")
      }
      SecureField("Secret", text: $draft.signatureSecret, prompt: Text(hasSecret ? "Unchanged" : "Shared secret"))
    }
  }

  // MARK: Destination

  private static let modes = [
    ("new_thread", "New thread each run"), ("continue", "One thread, continuing the conversation"),
    ("fresh_session", "One thread, fresh session each run"),
  ]

  /// Threads of the task's project, newest first.
  private var threads: [JSON] {
    (model.snapshot?["threads"]?.array ?? [])
      .filter { $0["projectId"]?.string == draft.projectId && $0["archivedAt"]?.string == nil && $0["lineage"]?["parentThreadId"]?.string == nil }
      .sorted { ($0["updatedAt"]?.string ?? "") > ($1["updatedAt"]?.string ?? "") }
  }

  private func title(_ id: String) -> String {
    model.snapshot?["threads"]?.array?.first { $0.id == id }?["title"]?.string ?? "A thread not listed here"
  }

  @ViewBuilder private var destination: some View {
    if offers("scheduledTaskThreadModes") {
      Picker("Threads", selection: Binding(get: { draft.threadMode }, set: { draft.setThreadMode($0) })) {
        ForEach(Self.modes, id: \.0) { Text($0.1).tag($0.0) }
        if !Self.modes.contains(where: { $0.0 == draft.threadMode }) { Text(draft.threadMode).tag(draft.threadMode) }
      }
      if draft.threadMode != "new_thread" {
        LabeledContent("Thread") {
          HStack {
            Text(draft.threadId.map(title) ?? "Started by the first run").lineLimit(1)
            Button(draft.threadId == nil ? "Choose…" : "Move…") { choosingThread = true }
              .popover(isPresented: $choosingThread, arrowEdge: .bottom) { threadPicker }
            if draft.threadId != nil { Button("Clear") { draft.unbindThread() } }
          }
          .controlSize(.small)
        }
        caption(
          draft.threadMode == "continue"
            ? "Every run is another message in the same conversation. Deleting the thread also deletes this task."
            : "Every run starts without the earlier conversation, in the same thread. Deleting the thread also deletes this task.")
      }
    } else if let thread = draft.threadId {
      LabeledContent("Thread", value: title(thread))
      caption("Update this environment's T3 Code server to move the task to another thread.")
    }
    if draft.threadMode == "continue", offers("scheduledTaskSendMode") {
      Picker("Delivery", selection: $draft.sendMode) {
        Text("Queue").tag("queue")
        Text("Steer or start").tag("auto")
      }
      caption(
        draft.sendMode == "auto"
          ? "Steers the current turn when it can take new input. Otherwise works like Queue, which starts a new turn when the thread is idle."
          : "Waits for the current turn to finish, then starts a new turn.")
    }
  }

  private var threadPicker: some View {
    IssueChecklist(
      placeholder: "Find a thread", options: threads.compactMap { thread in thread.id.map { .init(id: $0, title: thread["title"]?.string ?? "Untitled") } },
      empty: "No threads in this project.", isPicked: { $0 == draft.threadId },
      toggle: {
        draft.threadId = $0
        choosingThread = false
      })
  }

  // A bound thread already has its folder.
  @ViewBuilder private var workspace: some View {
    if draft.threadId == nil {
      Picker("Workspace", selection: $draft.workspace) {
        Text("Create a new worktree").tag("worktree")
        Text("Use the project checkout").tag("root")
        Text("Use a specific checkout").tag("existing_worktree")
      }
      if draft.workspace == "worktree" {
        let base = ScheduledTaskDraft.worktreeBase(draft.baseRef, refs: refs)
        let names = refs.filter { $0["isRemote"]?.bool != true }.compactMap { $0["name"]?.string }
        Picker("Base branch", selection: Binding(get: { base }, set: { draft.baseRef = $0 })) {
          ForEach(names.contains(base) ? names : [base] + names, id: \.self) { Text($0).tag($0) }
        }
        Toggle("Start from the latest on origin", isOn: $draft.startFromOrigin)
      } else if draft.workspace == "existing_worktree" {
        TextField("Checkout path", text: $draft.worktreePath, prompt: Text("/path/to/checkout"))
      }
    }
  }

  // MARK: Model

  @ViewBuilder private var modelRows: some View {
    let settings = ComposerSettings(modelSelection: draft.modelSelection, runtimeMode: draft.runtimeMode, interactionMode: "default")
    LabeledContent("Model") {
      Menu(settings.label(in: model.providers)) {
        ForEach(model.providers.filter(\.available)) { provider in
          Menu(provider.name) {
            ForEach(provider.models) { option in
              Button(option.name) {
                if settings.instanceId != provider.id || settings.model != option.id {
                  draft.modelSelection = ["instanceId": .string(provider.id), "model": .string(option.id)]
                }
              }
            }
          }
        }
      }
      .fixedSize()
    }
    ForEach(settings.descriptors(in: model.providers)) { descriptor in
      if let choices = descriptor.choices {
        Picker(descriptor.label, selection: Binding(
          get: { settings.value(of: descriptor).string ?? "" },
          set: { draft.modelSelection = settings.setting(option: descriptor.id, to: .string($0)) })
        ) {
          ForEach(choices, id: \.id) { Text($0.label).tag($0.id) }
        }
      } else {
        Toggle(descriptor.label, isOn: Binding(
          get: { settings.value(of: descriptor).bool ?? false },
          set: { draft.modelSelection = settings.setting(option: descriptor.id, to: .bool($0)) }))
      }
    }
    Picker("Permissions", selection: $draft.runtimeMode) {
      ForEach(ComposerSettings.runtimeModes, id: \.id) { Text($0.label).tag($0.id) }
    }
  }

  // MARK: Server

  private func loadBranches() async {
    refs = []
    guard let connection = model.viewConnection, let root = model.project(draft.projectId)?["workspaceRoot"]?.string else { return }
    let answer = try? await connection.call("vcs.listRefs", payload: ["cwd": .string(root), "limit": 200])
    if !Task.isCancelled { refs = answer?["refs"]?.array ?? [] }
  }

  private func save() async {
    guard let connection = model.viewConnection else { return }
    saving = true
    defer { saving = false }
    var sent = draft
    if sent.workspace == "worktree" { sent.baseRef = ScheduledTaskDraft.worktreeBase(sent.baseRef, refs: refs) }
    do {
      _ = try await connection.call(
        "scheduledTasks.upsert", payload: sent.input(capabilities: capabilities, liveType: live?["schedule"]?["type"]?.string))
      done()
    } catch {
      self.error = IssueFailure.describe(error)
    }
  }
}

/// The requests a webhook task got lately and what became of each.
struct WebhookDeliveriesView: View {
  let model: AppModel
  let task: JSON
  let done: () -> Void
  @State private var deliveries: [JSON]?
  @State private var selection: String?
  @State private var delivery: JSON?
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Deliveries · \(task["title"]?.string ?? "")").font(.ui(.headline)).lineLimit(1)
        Spacer()
        SettingsIconButton(icon: .refreshCw, label: "Refresh") { Task { await load() } }
        Button("Done", action: done).keyboardShortcut(.cancelAction)
      }
      .padding(12)
      Divider()
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled).padding(8) }
      HStack(spacing: 0) {
        List(selection: $selection) {
          ForEach(deliveries ?? [], id: \.id) { item in
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text(ScheduledTasks.deliveryLabel(item)).fontWeight(.medium)
                Spacer()
                Text(IssueText.ago(item["receivedAt"]?.string)).foregroundStyle(.secondary)
              }
              Text("\(item["method"]?.string ?? "") · \((item["bodyBytes"]?.int ?? 0).formatted(.byteCount(style: .file)))")
                .font(Theme.Text.xs).foregroundStyle(.secondary)
            }
            .tag(item.id ?? "")
          }
        }
        .frame(width: 240)
        .overlay { if deliveries?.isEmpty == true { Text("No requests yet.").foregroundStyle(.secondary) } }
        Divider()
        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .font(Theme.Text.sm)
    .frame(width: 760, height: 520)
    .task { await load() }
    .task(id: selection) { await read() }
  }

  @ViewBuilder private var detail: some View {
    if let delivery {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(IssueText.date(delivery["receivedAt"]?.string)).foregroundStyle(.secondary)
          if let error = delivery["error"]?.string { Text(error).foregroundStyle(Theme.error) }
          let missing = (delivery["missingFields"]?.array ?? []).compactMap(\.string)
          if !missing.isEmpty { Text("Not in the request: \(missing.joined(separator: ", "))").foregroundStyle(Theme.warning) }
          block("Prompt sent", delivery["renderedPrompt"]?.string)
          block(delivery["bodyTruncated"]?.bool == true ? "Body (cut short)" : "Body", delivery["body"]?.string)
          block("Query", delivery["query"]?.string)
          block("Headers", (delivery["headers"]?.object ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? "")" }.joined(separator: "\n"))
        }
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      Text(selection == nil ? "Pick a request to read it." : "Loading…").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func block(_ title: String, _ text: String?) -> some View {
    if let text, !text.isEmpty {
      Text(title).fontWeight(.medium)
      Text(text).font(Theme.Text.mono)
    }
  }

  private func load() async {
    guard let connection = model.viewConnection, let id = task.id else { return }
    do {
      deliveries = try await connection.call("scheduledTasks.listWebhookDeliveries", payload: ScheduledTasks.deliveries(id))["deliveries"]?.array ?? []
      error = nil
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
  }

  private func read() async {
    delivery = nil
    guard let connection = model.viewConnection, let id = task.id, let selection else { return }
    do {
      let answer = try await connection.call("scheduledTasks.getWebhookDelivery", payload: ScheduledTasks.delivery(id, selection))
      if !Task.isCancelled { delivery = answer["delivery"] }
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
  }
}
