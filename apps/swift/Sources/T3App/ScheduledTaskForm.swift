import AppKit
import SwiftUI
import T3Core
import T3Net

/// The task editor (ScheduledTasksSettings.tsx `ScheduledTaskEditorForm`), inside a dialog.
struct ScheduledTaskForm: View {
  let scope: SettingsScope
  let environments: [AppModel]
  /// An environment's tasks as the stream has them now, which another device may have changed since this opened.
  let feed: (AppModel) -> ScheduledTaskFeed?
  @State private var environment: AppModel
  @State private var draft: ScheduledTaskDraft
  @State private var refs: [JSON]?
  @State private var saving = false
  @State private var rotating = false
  @State private var askingRotation = false
  @State private var copied = false
  @State private var threadQuery = ""
  @State private var branchQuery = ""
  @State private var branches: [JSON] = []
  @Environment(\.webDismiss) private var dismiss

  init(
    scope: SettingsScope, environments: [AppModel], environment: AppModel, task: JSON?, template: ScheduledTasks.Template?,
    feed: @escaping (AppModel) -> ScheduledTaskFeed?
  ) {
    (self.scope, self.environments, self.feed) = (scope, environments, feed)
    _environment = State(initialValue: environment)
    var draft: ScheduledTaskDraft
    if let task {
      draft = ScheduledTaskDraft(task: task, now: .now)
    } else {
      let project = Self.defaultProject(environment, scope)
      draft = ScheduledTaskDraft(projectId: project, modelSelection: Self.defaultModel(environment, project), now: .now)
    }
    if let template { draft.apply(template) }
    _draft = State(initialValue: draft)
  }

  private var task: JSON? { draft.saved }
  private var live: JSON? { feed(environment)?.tasks == nil ? task : feed(environment)?.tasks?.first { $0.id == task?.id } }
  private var isMissing: Bool { task != nil && live == nil }
  private var connected: Bool { environment.phase == .live && !environment.serverSettings.isNull }
  private func offers(_ capability: String) -> Bool { environment.capabilities[capability]?.bool == true }
  private var offersOnce: Bool { offers("oneTimeSchedules") || task?["schedule"]?["type"]?.string == "once" }
  private var canOperate: Bool { environment.viewConnection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }
  private var hasSecret: Bool { live?["schedule"]?["type"]?.string == "webhook" && live?["webhook"]?["hasSecret"]?.bool == true }
  /// Until the project's branches load, the automatic base would be saved as `main`.
  private var baseLoading: Bool { draft.workspace == "worktree" && draft.baseRef.isEmpty && !draft.projectId.isEmpty && refs == nil }

  var body: some View {
    WebDialog(
      task == nil ? "New task" : "Edit task",
      description: "Run a prompt automatically on an interval, at a fixed time, once at a set date, or when a webhook is called."
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(20)) {
        if !connected { Text("Reconnect this environment before saving.").textStyle(.sm).foregroundStyle(Theme.destructive) }
        ScheduledField("Runs on") { environmentPicker }
        if let error = feed(environment)?.error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
        if isMissing { Text("This scheduled task no longer exists.").textStyle(.xs).foregroundStyle(Theme.destructive) }
        ScheduledField("Name") { WebInput("e.g. Check for Sentry issues", text: $draft.title).accessibilityLabel("Name") }
        destination
        if draft.threadMode == "continue", offers("scheduledTaskSendMode") { delivery }
        workspace
        ScheduledField("Prompt") {
          WebTextArea("What should the agent do each time this runs?", text: $draft.prompt).accessibilityLabel("Prompt")
        }
        ScheduledField("Model") { model }
        schedule
        if offers("scheduledTaskGateScripts"), draft.trigger != "webhook" {
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            ScheduledField("Gate script", hint: "optional") {
              WebInput("test -n \"$(git status --porcelain)\"", text: $draft.gateScript).accessibilityLabel("Gate script")
            }
            caption("Runs before each scheduled run. The agent starts only if it exits 0.")
          }
        }
        ScheduledSwitch("Enabled", detail: "Disabled tasks stay saved but do not run.", isOn: $draft.enabled)
      }
      .disabled(saving)
    } footer: {
      WebButton("Cancel", variant: .outline, size: .sm) { dismiss() }.disabled(saving)
      WebButton(task == nil ? "Create task" : "Save task", size: .sm) { Task { await save() } }
        .disabled(!canOperate || saving || isMissing || !connected || feed(environment)?.tasks == nil || baseLoading)
    }
    .webIgnoresOutsideClicks()
    .webAlert("Rotate this webhook URL?", isPresented: $askingRotation, message: "The current URL stops working.") {
      WebButton("Confirm", variant: .destructive) {
        askingRotation = false
        Task { await rotate() }
      }
    }
    .task(id: "\(environment.key)|\(draft.projectId)") {
      refs = nil
      let found = await listRefs("")
      if !Task.isCancelled { refs = found ?? [] }
    }
    .task(id: "\(environment.key)|\(draft.projectId)|\(branchQuery)") {
      if !branchQuery.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled, let found = await listRefs(branchQuery), !Task.isCancelled else { return }
      branches = found
    }
  }

  private func caption(_ text: String) -> some View { Text(verbatim: text).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
  private func detail(_ text: String) -> some View { Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }

  // MARK: Environment and project

  private static func projects(_ model: AppModel, _ scope: SettingsScope) -> [JSON] {
    (model.snapshot?["projects"]?.array ?? []).filter { project in
      scope.project?.members.contains { $0.environment == model.key && $0.projectId == project.id } ?? true
    }
  }

  /// `defaultScheduledTaskProjectId`.
  private static func defaultProject(_ model: AppModel, _ scope: SettingsScope) -> String {
    let all = projects(model, scope)
    let open = all.filter { $0["archivedAt"]?.string == nil }
    return (open.first { $0["pinnedAt"]?.string != nil } ?? open.first ?? (scope.project == nil ? nil : all.first))?.id ?? ""
  }

  private static func defaultModel(_ model: AppModel, _ project: String) -> JSON {
    ComposerSettings.defaults(model.newThreadDefaults(projectId: project), providers: model.providers).modelSelection
  }

  private var environmentPicker: some View {
    WebMenu(
      placement: WebPopupPlacement(align: .start), options: WebMenuOptions(minWidth: 0, matchesAnchor: true),
      content: {
        environments.map { model in
          var entry = WebMenuEntry(title: model.label, mark: .selected(model === environment)) {
            guard model !== environment else { return }
            environment = model
            let project = Self.defaultProject(model, scope)
            draft.moveEnvironment(projectId: project, modelSelection: Self.defaultModel(model, project))
          }
          entry.image = AnyView(MachineIcon(kind: model.machineKind, size: 16))
          if environments.contains(where: { $0 !== model && $0.label == model.label }) { entry.description = scope.state.address(model) }
          return entry
        }
      }
    ) {
      HStack(spacing: Zoom.px(8)) {
        MachineIcon(kind: environment.machineKind, size: 16)
        Text(environment.label)
      }
    }
    .buttonStyle(.webSelect(size: .sm, fill: true)).disabled(task != nil).accessibilityLabel("Runs on")
  }

  @ViewBuilder private var workspace: some View {
    let all = environment.snapshot?["projects"]?.array ?? []
    let listed = Self.projects(environment, scope)
      .filter { $0["archivedAt"]?.string == nil || $0.id == draft.projectId || $0.id == task?["projectId"]?.string }
    let sorted = listed.filter { $0["pinnedAt"]?.string != nil } + listed.filter { $0["pinnedAt"]?.string == nil }
    HStack(alignment: .top, spacing: Zoom.px(12)) {
      ScheduledField("Project") {
        WebSelect(
          "Project", selection: Binding { draft.projectId } set: { draft.setProject($0) },
          options: sorted.map { project in
            let title = project["title"]?.string ?? ""
            let twin = all.contains { $0.id != project.id && $0["title"]?.string == title }
            return WebOption(project.id ?? "", title, description: twin ? project["workspaceRoot"]?.string : nil)
          }, placeholder: "Select a project", size: .sm, fill: true)
      }
      ScheduledField("Workspace") {
        WebSelect(
          "Workspace", selection: $draft.workspace,
          options: [
            WebOption("worktree", "Create a new worktree"), WebOption("root", "Use the project checkout"),
            WebOption("existing_worktree", "Use a specific checkout"),
          ], size: .sm, fill: true)
      }
    }
    if draft.workspace == "worktree" { ScheduledField("Base branch") { baseBranch } }
    if draft.workspace == "existing_worktree" {
      ScheduledField("Checkout path") { WebInput("/path/to/checkout", text: $draft.worktreePath).accessibilityLabel("Checkout path") }
    }
  }

  // MARK: Destination

  private static let modes = [
    WebOption("new_thread", "New thread each run"), WebOption("continue", "One thread, continuing the conversation"),
    WebOption("fresh_session", "One thread, fresh session each run"),
  ]

  private var destination: some View {
    ScheduledField("Destination") {
      if offers("scheduledTaskThreadModes") {
        WebSelect(
          "Destination", selection: Binding { draft.threadMode } set: { draft.setThreadMode($0) }, options: Self.modes,
          placeholder: draft.threadMode, size: .sm, fill: true)
      }
      if draft.threadMode != "new_thread" { threadPicker }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        detail(destinationDetail)
        if draft.threadMode != "new_thread" { detail("Deleting the thread also deletes this task.") }
      }
    }
  }

  private var destinationDetail: String {
    let continues = draft.threadMode == "continue"
    if draft.threadMode == "new_thread" { return "Each run starts a new thread with the workspace and model below." }
    if draft.threadId == nil {
      return "The first run starts a thread with the workspace and model below. Later runs "
        + (continues ? "continue that conversation." : "post there, each in a fresh session without earlier runs' context.")
    }
    return continues
      ? "Each run continues this conversation, in its workspace and with its current model."
      : "Each run starts a fresh session in this thread, without earlier runs' context."
  }

  private func title(_ thread: JSON?) -> String? {
    thread.map { ($0["title"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }.map { $0.isEmpty ? "Untitled thread" : $0 }
  }

  private var threadPicker: some View {
    let all = environment.snapshot?["threads"]?.array ?? []
    let current = draft.threadId.map { id in title(all.first { $0.id == id }) ?? "Thread \(id)" } ?? "Started by the first run"
    return WebCombobox(search: "Search all threads...", empty: "No threads found.", query: $threadQuery, width: 320) {
      // The current thread, then the project's others, newest first.
      let matches = { (title: String) in threadQuery.isEmpty || title.localizedCaseInsensitiveContains(threadQuery) }
      let others = all.filter {
        $0["projectId"]?.string == draft.projectId && $0.id != draft.threadId && $0["archivedAt"]?.string == nil
          && $0["lineage"]?["parentThreadId"]?.string == nil
      }
      .sorted { ($0["updatedAt"]?.string ?? "") > ($1["updatedAt"]?.string ?? "") }
      let rows = (draft.threadId.map { [($0, current)] } ?? []) + others.compactMap { thread in thread.id.map { ($0, title(thread) ?? "") } }
      rows.filter { matches($0.1) }.map { id, title in
        WebMenuEntry(title: title, mark: .selected(id == draft.threadId)) { draft.threadId = id }
      }
    } label: {
      ScheduledPickerLabel(icon: .messageSquare, title: current)
    }
    .buttonStyle(.web(.outline, size: .sm, fill: true))
    // Without thread modes there is no way back to a new thread each run.
    .disabled(!connected || !offers("scheduledTaskThreadModes"))
    .accessibilityLabel("Destination thread").accessibilityValue(current)
  }

  private var delivery: some View {
    ScheduledField("Delivery") {
      WebSelect(
        "Delivery", selection: $draft.sendMode, options: [WebOption("queue", "Queue"), WebOption("auto", "Steer or start")], size: .sm, fill: true)
      caption(
        draft.sendMode == "auto"
          ? "Steers the current turn when it can take new input. Otherwise works like Queue, which starts a new turn when the thread is idle."
          : "Waits for the current turn to finish, then starts a new turn.")
    }
  }

  // MARK: Base branch (WorktreeBaseBranchPicker.tsx)

  private var baseBranch: some View {
    let base = baseLoading ? "" : ScheduledTaskDraft.worktreeBase(draft.baseRef, refs: refs ?? [])
    let root = environment.project(draft.projectId)?["workspaceRoot"]?.string
    let isLocal = ((refs ?? []) + branches).first { $0["name"]?.string == base }.map { $0["isRemote"]?.bool != true } ?? false
    let label = base.isEmpty ? "Select ref" : draft.startFromOrigin && isLocal ? "From \(base) (remote)" : "From \(base)"
    return WebCombobox(search: "Search refs...", empty: "No refs found.", query: $branchQuery, width: 320) {
      WebMenuCustom { ScheduledOriginSwitch(isOn: $draft.startFromOrigin) }
      for ref in branches {
        let name = ref["name"]?.string ?? ""
        [branchEntry(ref, name: name, selected: name == base, root: root)]
      }
    } label: {
      ScheduledPickerLabel(icon: .gitBranch, title: label)
    }
    .buttonStyle(.web(.outline, size: .sm, fill: true)).disabled(!connected || root == nil)
    .accessibilityLabel("Base branch").accessibilityValue(label)
  }

  private func branchEntry(_ ref: JSON, name: String, selected: Bool, root: String?) -> WebMenuEntry {
    var entry = WebMenuEntry(title: name, mark: .selected(selected)) { draft.baseRef = name }
    let elsewhere = ref["worktreePath"]?.string.map { $0 != root } ?? false
    entry.detail = ref["current"]?.bool == true ? "current" : elsewhere ? "worktree" : ref["isRemote"]?.bool == true ? "remote"
      : ref["isDefault"]?.bool == true ? "default" : nil
    entry.smallDetail = true
    return entry
  }

  private func listRefs(_ query: String) async -> [JSON]? {
    guard let connection = environment.viewConnection, let root = environment.project(draft.projectId)?["workspaceRoot"]?.string
    else { return [] }
    var payload: JSON = ["cwd": .string(root), "limit": 100]
    if !query.isEmpty { payload = payload.setting("query", .string(query)) }
    return try? await connection.call("vcs.listRefs", payload: payload)["refs"]?.array ?? []
  }

  // MARK: Model

  private var model: some View {
    let bound = draft.threadId.flatMap { id in environment.snapshot?["threads"]?.array?.first { $0.id == id }?["modelSelection"] }
    let settings = ComposerSettings(
      modelSelection: draft.threadId == nil ? draft.modelSelection : bound ?? .null, runtimeMode: draft.runtimeMode, interactionMode: "default")
    let providers = environment.providers
    let descriptors = settings.descriptors(in: providers)
    return IssueFlow(spacing: Zoom.px(6)) {
      WebMenu(align: .start) {
        for provider in providers where provider.available {
          WebMenuSub(provider.name) {
            for option in provider.models {
              [WebMenuEntry(title: option.name, mark: .selected(settings.instanceId == provider.id && settings.model == option.id)) {
                guard settings.instanceId != provider.id || settings.model != option.id else { return }
                draft.modelSelection = ["instanceId": .string(provider.id), "model": .string(option.id)]
              }]
            }
          }
          .image { ProviderMarkView(driver: provider.driver).frame(width: Zoom.px(16), height: Zoom.px(16)) }
        }
      } label: {
        HStack(spacing: Zoom.px(6)) {
          if let provider = providers.first(where: { $0.id == settings.instanceId }) {
            ProviderMarkView(driver: provider.driver).frame(width: Zoom.px(16), height: Zoom.px(16))
          }
          Text(settings.label(in: providers)).fontWeight(.regular)
          Icon(.chevronDown, size: 14).opacity(0.7)
        }
      }
      // The saved model only starts new threads; a bound run uses its thread's.
      .buttonStyle(.web(.outline, size: .sm)).disabled(!connected || draft.threadId != nil).accessibilityLabel("Model")
      if draft.threadId == nil, !descriptors.isEmpty {
        WebMenu(align: .start) {
          for descriptor in descriptors {
            if descriptor.choices != nil {
              WebMenuSection(descriptor.label) {
                WebMenuPicker(
                  selection: Binding { settings.value(of: descriptor).string ?? "" } set: {
                    draft.modelSelection = settings.setting(option: descriptor.id, to: .string($0))
                  }, options: descriptor.pickable.map { WebOption($0.id, $0.label) })
              }
            } else {
              WebMenuToggle(
                descriptor.label,
                isOn: Binding { settings.value(of: descriptor).bool ?? false } set: {
                  draft.modelSelection = settings.setting(option: descriptor.id, to: .bool($0))
                })
            }
          }
        } label: {
          HStack(spacing: Zoom.px(6)) {
            Text(traits(settings, descriptors)).fontWeight(.regular)
            Icon(.chevronDown, size: 14).opacity(0.7)
          }
        }
        .buttonStyle(.web(.outline, size: .sm)).disabled(!connected).accessibilityLabel("Model options")
      }
    }
  }

  private func traits(_ settings: ComposerSettings, _ descriptors: [ProviderOption.OptionDescriptor]) -> String {
    let labels = descriptors.compactMap { descriptor -> String? in
      let value = settings.value(of: descriptor)
      if let choices = descriptor.choices { return choices.first { $0.id == value.string }?.label }
      return value.bool == true ? descriptor.label : nil
    }
    return labels.isEmpty ? "Options" : labels.joined(separator: " · ")
  }

  // MARK: Schedule

  private var schedule: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      if let stored = task?["schedule"], stored["type"]?.string == "interval", (stored["everyMs"]?.number ?? 60_000) < 60_000 {
        detail("This task uses a legacy interval below one minute. Saving updates it to at least one minute.")
      }
      HStack(spacing: Zoom.px(8)) {
        ScheduledLabel("Schedule")
        Spacer(minLength: 0)
        WebToggleGroup(
          selection: Binding { draft.trigger } set: { draft.setTrigger($0) },
          options: [WebOption("fixed_time", "At a time")]
            + (offersOnce || draft.trigger == "once" ? [WebOption("once", "Once")] : [])
            + [WebOption("interval", "Every interval"), WebOption("webhook", "On webhook")])
          .accessibilityElement(children: .contain).accessibilityLabel("Schedule type")
      }
      switch draft.trigger {
      case "webhook": webhook
      case "once":
        HStack(spacing: Zoom.px(8)) {
          ScheduledLabel("Run on")
          ScheduledDateInput(date: $draft.runAt, elements: [.yearMonthDay, .hourMinute]).frame(width: Zoom.px(224)).accessibilityLabel("Run on")
        }
      case "interval":
        HStack(spacing: Zoom.px(8)) {
          ScheduledLabel("Run every")
          WebInput(text: $draft.interval).frame(width: Zoom.px(96)).accessibilityLabel("Run every")
          caption(Double(draft.interval) == 1 ? "minute" : "minutes")
        }
      default: fixedTime
      }
    }
  }

  private static let weekdays = [(1, "Mo"), (2, "Tu"), (3, "We"), (4, "Th"), (5, "Fr"), (6, "Sa"), (0, "Su")]

  private var fixedTime: some View {
    IssueFlow(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        ScheduledLabel("Run at")
        ScheduledDateInput(date: timeOfDay, elements: .hourMinute).frame(width: Zoom.px(128)).accessibilityLabel("Run at")
        if let zone = ScheduledTasks.zoneLabel(feed(environment)?.timeZone, at: nil) { caption(zone) }
        caption("on")
      }
      HStack(spacing: 0) {
        ForEach(Array(Self.weekdays.enumerated()), id: \.element.0) { index, day in
          if index > 0 { Rectangle().fill(Theme.input).frame(width: 1) }
          WebToggle(
            day.1,
            isOn: Binding { draft.weekdays.contains(day.0) } set: { on in
              // At least one day stays: none would read as every day.
              if on { draft.weekdays.insert(day.0) } else if draft.weekdays.count > 1 { draft.weekdays.remove(day.0) }
            }, variant: .outline, size: .sm
          )
          .environment(\.webJoin, WebJoin(index, of: Self.weekdays.count))
          .accessibilityLabel(Calendar.current.shortWeekdaySymbols[day.0])
        }
      }
      .fixedSize()
      .accessibilityElement(children: .contain).accessibilityLabel("Days to run")
    }
  }

  /// The field edits a clock time on a fixed day, so no daylight saving change skips an hour.
  private var timeOfDay: Binding<Date> {
    Binding {
      let parts = draft.timeOfDay.split(separator: ":").compactMap { Int($0) }
      return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: parts.first ?? 9, minute: parts.last ?? 0)) ?? .now
    } set: {
      let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
      draft.timeOfDay = String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0)
    }
  }

  // MARK: Webhook

  private var webhook: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      endpoint
      caption(
        "Each request runs the prompt. Use {{body.path}}, {{headers.name}}, {{query.name}}, {{body}} or {{request}} in the prompt; only what it names reaches the agent.")
      input("Skip requests older than", "minutes, optional", "Run every request", $draft.maxAgeMinutes)
      filters
      input("Duplicate request key", "template, optional", "{{headers.delivery-id}}", $draft.replayKey)
      caption("Requests with the same key run only once within 7 days.")
      input("Coalesce key", "template, optional", "{{body.id}}", $draft.coalesceKey)
      input("Coalesce window", "seconds, 10–3600", "120", $draft.coalesceWindow)
      caption("Coalescing runs the latest payload once when the window from the first delivery closes. Empty keys run normally.")
      ScheduledSwitch("Require signature", detail: "Reject requests without a valid HMAC-SHA256 signature of the body.", isOn: $draft.signed)
      if draft.signed {
        Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(12)) {
          GridRow {
            input("Header", nil, "", $draft.signatureHeader)
            input("Prefix", nil, "None", $draft.signaturePrefix)
          }
          GridRow {
            ScheduledField("Encoding") {
              WebSelect(
                "Encoding", selection: $draft.signatureEncoding, options: [WebOption("hex", "hex"), WebOption("base64", "base64")], size: .sm,
                fill: true)
            }
            ScheduledField("Secret") {
              WebInput(hasSecret ? "Unchanged" : "Shared secret", text: $draft.signatureSecret, secure: true).accessibilityLabel("Secret")
            }
          }
        }
      }
    }
  }

  private func input(_ label: String, _ hint: String?, _ placeholder: String, _ text: Binding<String>) -> some View {
    ScheduledField(label, hint: hint) { WebInput(placeholder, text: text).accessibilityLabel(label) }
  }

  /// `WebhookEndpointField`, with webhookAddress.ts: the public URL, else the address this app reaches the server at.
  @ViewBuilder private var endpoint: some View {
    if let endpoint = live?["webhook"], !endpoint.isNull {
      let path = endpoint["path"]?.string ?? ""
      let publicURL = endpoint["url"]?.string
      let own = environment.viewConnection.flatMap { URL(string: path, relativeTo: $0.server.httpBase)?.absoluteString }
      let url = publicURL ?? own ?? path
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        HStack(spacing: Zoom.px(8)) {
          WebInput(text: .constant(url)).accessibilityLabel("Webhook URL")
          WebButton(copied ? "Copied" : "Copy", icon: .copy, variant: .outline, size: .sm) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
            copied = true
            Task {
              try? await Task.sleep(for: .seconds(2))
              copied = false
            }
          }
          .disabled(publicURL == nil && own == nil)
          WebButton("Rotate", variant: .outline, size: .sm) { askingRotation = true }.disabled(rotating || !canOperate)
        }
        if publicURL == nil {
          caption(
            own == nil
              ? "Link this environment to T3 Connect for a public URL."
              : environment.serverIsLocal
                ? "Only this computer can call this address. Link T3 Connect for a public URL."
                : "Works wherever this environment's address is reachable, for example over Tailscale or your own proxy. Link T3 Connect for a public URL.")
        }
      }
    } else {
      detail("The URL appears after you save.")
    }
  }

  private var filters: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          ScheduledLabel("Filters")
          detail(
            "Run only when every filter matches. Other requests are logged as filtered. Separate “is one of” values with commas; a value can't contain a comma.")
        }
        Spacer(minLength: 0)
        WebButton("Add filter", icon: .plus, variant: .outline, size: .sm) { draft.filters.append(.init()) }
          .disabled(draft.filters.count >= 16)
      }
      ForEach($draft.filters) { $filter in
        let number = (draft.filters.firstIndex { $0.id == filter.id } ?? 0) + 1
        VStack(spacing: Zoom.px(8)) {
          HStack(spacing: Zoom.px(8)) {
            WebInput("body.action", text: $filter.path).accessibilityLabel("Filter \(number) path")
            WebButton(icon: .trash2, label: "Remove filter \(number)", variant: .ghost, size: .iconSm) {
              draft.filters.removeAll { $0.id == filter.id }
            }
          }
          HStack(spacing: Zoom.px(8)) {
            WebSelect(
              "Filter \(number) test", selection: $filter.op,
              options: [
                WebOption("equals", "equals"), WebOption("notEquals", "does not equal"), WebOption("in", "is one of"),
                WebOption("startsWith", "starts with"), WebOption("exists", "exists"),
              ], size: .sm, fill: true
            )
            .frame(width: Zoom.px(176))
            if filter.op == "exists" {
              Spacer(minLength: 0)
            } else {
              WebInput(filter.op == "in" ? "opened, reopened" : "opened", text: $filter.value).accessibilityLabel("Filter \(number) value")
            }
          }
        }
        .padding(.top, Zoom.px(4))
      }
    }
  }

  private func rotate() async {
    guard let connection = environment.viewConnection, let id = task?.id else { return }
    rotating = true
    defer { rotating = false }
    do {
      _ = try await connection.call("scheduledTasks.rotateWebhookToken", payload: ScheduledTasks.id(id))
    } catch {
      WebToasts.show(.error, "Could not rotate webhook URL", description: IssueFailure.describe(error))
    }
  }

  // MARK: Save

  private func save() async {
    guard let connection = environment.viewConnection, !saving else { return }
    let liveType = live?["schedule"]?["type"]?.string
    let problems = draft.problems(hasSecret: hasSecret, liveType: liveType, offersOnce: offersOnce)
    guard problems.isEmpty else {
      for problem in problems { WebToasts.show(.error, problem.title, description: problem.detail) }
      return
    }
    saving = true
    defer { saving = false }
    var sent = draft
    if sent.workspace == "worktree" { sent.baseRef = ScheduledTaskDraft.worktreeBase(sent.baseRef, refs: refs ?? []) }
    do {
      _ = try await connection.call("scheduledTasks.upsert", payload: sent.input(capabilities: environment.capabilities, liveType: liveType))
      dismiss()
    } catch {
      WebToasts.show(.error, "Could not save scheduled task", description: IssueFailure.describe(error))
    }
  }
}

// MARK: - Parts

private struct ScheduledLabel: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View { Text(text).textStyle(.sm.leading(16), .medium).foregroundStyle(Theme.foreground).fixedSize() }
}

/// A label, a small hint at its end, and the control below.
private struct ScheduledField<Content: View>: View {
  let label: String
  let hint: String?
  let content: Content

  init(_ label: String, hint: String? = nil, @ViewBuilder content: () -> Content) { (self.label, self.hint, self.content) = (label, hint, content()) }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        ScheduledLabel(label)
        Spacer(minLength: 0)
        if let hint { Text(hint).textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.8)) }
      }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct ScheduledSwitch: View {
  let title: String
  let detail: String
  @Binding var isOn: Bool

  init(_ title: String, detail: String, isOn: Binding<Bool>) {
    (self.title, self.detail) = (title, detail)
    _isOn = isOn
  }

  var body: some View {
    HStack(spacing: Zoom.px(16)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        ScheduledLabel(title)
        Text(detail).textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebSwitch(isOn: $isOn, label: title)
    }
  }
}

/// The inside of a full-width outline button that opens a searchable list.
private struct ScheduledPickerLabel: View {
  let icon: Lucide
  let title: String

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Icon(icon, size: 14).foregroundStyle(Theme.mutedForeground)
      Text(title).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
      Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground)
    }
    .frame(maxWidth: .infinity)
  }
}

/// `BranchPicker`'s `originControl`.
private struct ScheduledOriginSwitch: View {
  @Binding var isOn: Bool

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(6)) {
        Icon(.refreshCw, size: 12)
        Text("Start from remote").textStyle(.xs, .medium)
      }
      .foregroundStyle(Theme.mutedForeground)
      Spacer(minLength: 0)
      WebSwitch(isOn: $isOn, label: "Start worktree from remote", size: .sm)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .divider(.bottom, Theme.border.opacity(0.6))
    .webTooltip(
      side: .leading
    ) {
      Text(
        "Uses the latest commit of the base branch’s tracked remote branch, even if its name differs. Otherwise uses the same-named branch on origin. Uses your local branch if that remote branch is missing.")
        .frame(width: Zoom.px(272), alignment: .leading)
    }
  }
}

/// `type="time"` and `type="datetime-local"` in an input's surface.
private struct ScheduledDateInput: View {
  @Binding var date: Date
  let elements: NSDatePicker.ElementFlags
  @State private var focused = false

  var body: some View {
    HStack(spacing: 0) {
      ScheduledDateField(date: $date, elements: elements, size: Zoom.px(14)) { focused = $0 }
      Spacer(minLength: 0)
      Icon(elements.contains(.yearMonthDay) ? .calendar : .clock, size: 14).foregroundStyle(Theme.foreground)
    }
    .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(32))
    .background { WebFieldSurface(shape: WebShape(radius: Zoom.px(8)), focused: focused) }
  }
}

private struct ScheduledDateField: NSViewRepresentable {
  @Binding var date: Date
  let elements: NSDatePicker.ElementFlags
  let size: CGFloat
  let focus: (Bool) -> Void

  final class Picker: NSDatePicker {
    var focus: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
      let took = super.becomeFirstResponder()
      if took { focus?(true) }
      return took
    }
    override func resignFirstResponder() -> Bool {
      let left = super.resignFirstResponder()
      if left { focus?(false) }
      return left
    }
  }

  final class Coordinator: NSObject {
    var change: ((Date) -> Void)?
    @MainActor @objc func changed(_ sender: NSDatePicker) { change?(sender.dateValue) }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> Picker {
    let picker = Picker()
    picker.datePickerStyle = .textField
    (picker.isBezeled, picker.isBordered, picker.drawsBackground) = (false, false, false)
    picker.focusRingType = .none
    picker.target = context.coordinator
    picker.action = #selector(Coordinator.changed)
    picker.setContentHuggingPriority(.required, for: .horizontal)
    return picker
  }

  func updateNSView(_ picker: Picker, context: Context) {
    picker.focus = focus
    context.coordinator.change = { date = $0 }
    picker.datePickerElements = elements
    picker.font = .systemFont(ofSize: size)
    picker.textColor = NSColor(Theme.foreground)
    picker.isEnabled = context.environment.isEnabled
    if picker.dateValue != date { picker.dateValue = date }
  }
}
