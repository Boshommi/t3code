import AppKit
import SwiftUI
import T3Core
import T3Net

/// One environment's tasks, following the server's stream while the page is on screen.
@MainActor @Observable
final class ScheduledTaskFeed {
  private(set) var tasks: [JSON]?
  private(set) var timeZone: String?
  private(set) var error: String?

  func follow(_ connection: RpcConnection) async {
    await SessionScopes.shared.load(connection)
    error = nil
    do {
      for try await updates in connection.stream("scheduledTasks.subscribe", payload: [:]) {
        if let update = updates.last { show(update) }
      }
    } catch {
      guard !Task.isCancelled else { return }
      // Servers before the stream answer the list once.
      if tasks == nil, let answer = try? await connection.call("scheduledTasks.list", payload: [:]) {
        show(answer)
      } else {
        self.error = IssueFailure.describe(error)
      }
    }
  }

  private func show(_ update: JSON) {
    let next = update["tasks"]?.array ?? []
    if next != tasks { tasks = next }
    timeZone = update["timeZone"]?.string
  }
}

extension AppModel {
  /// `isServerConfigPending`'s opposite: its settings can be read.
  fileprivate var isReady: Bool { phase == .live && !serverSettings.isNull }
  fileprivate var schedulesTasks: Bool { isReady && viewConnection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }

  fileprivate var statusTitle: String {
    switch phase {
    case .live: isReady ? "Connected" : "Connecting"
    case .connecting: "Connecting"
    case .needsPairing, .failed: "Offline"
    }
  }
}

/// Settings → Scheduled tasks (ScheduledTasksSettings.tsx).
struct ScheduledTasksView: View {
  let scope: SettingsScope
  @State private var feeds: [String: ScheduledTaskFeed] = [:]
  @State private var editor: Editing?

  /// A task to edit, or a new one, from a template or blank.
  @MainActor private struct Editing: @MainActor Identifiable {
    let environment: AppModel
    var task: JSON?
    var template: ScheduledTasks.Template?
    var id: String { "\(environment.key)|\(task?.id ?? "new")" }
  }

  private var environments: [AppModel] {
    let picked = SettingsModel.shared.machine
    return scope.state.environments.filter { model in
      picked.map { $0 == model.key } ?? (scope.project?.members.contains { $0.environment == model.key } ?? true)
    }
  }

  private func shown(_ task: JSON, on model: AppModel) -> Bool {
    guard let project = scope.project else { return true }
    return project.members.contains { $0.environment == model.key && $0.projectId == task["projectId"]?.string }
  }

  private func tasks(_ model: AppModel) -> [JSON]? { feeds[model.key]?.tasks?.filter { shown($0, on: model) } }

  var body: some View {
    let environments = environments
    let creator = environments.first { $0 === scope.model && $0.schedulesTasks } ?? environments.first(where: \.schedulesTasks)
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      HStack(spacing: Zoom.px(16)) {
        Text("Scheduled tasks").textStyle(.base, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        WebButton("New task", icon: .plus, variant: .ghostMuted, size: .xs) { creator.map { editor = Editing(environment: $0) } }
          .disabled(creator == nil)
      }
      .frame(minHeight: Zoom.px(28)).padding(.horizontal, Zoom.px(16))
      .settingsTarget("Scheduled tasks")
      if environments.isEmpty {
        WebEmpty("No environments available", icon: .clock3, description: "Connect an environment to manage scheduled tasks.")
      } else {
        TimelineView(.everyMinute) { timeline in
          VStack(alignment: .leading, spacing: Zoom.px(32)) {
            if environments.count > 1 {
              several(environments, creator: creator, now: timeline.date)
            } else {
              single(environments[0], creator: creator, now: timeline.date)
            }
          }
        }
      }
    }
    .background {
      ForEach(environments.filter(\.isReady), id: \.key) { model in
        Color.clear.task(id: model.viewConnection.map(ObjectIdentifier.init)) {
          guard let connection = model.viewConnection else { return }
          let feed = feeds[model.key] ?? ScheduledTaskFeed()
          feeds[model.key] = feed
          await feed.follow(connection)
        }
      }
    }
    .onChange(of: scope.model.key + (feeds[scope.model.key]?.tasks == nil ? "" : "|"), initial: true) { openScripted() }
    .webDialog(item: $editor, width: 576) { item in
      ScheduledTaskForm(
        scope: scope, environments: environments.filter(\.isReady), environment: item.environment, task: item.task, template: item.template,
        feed: { feeds[$0.key] })
    }
  }

  @MainActor private static var scripted = false

  /// `T3_OPEN_TASK=new` or a task's id opens its editor once, for scripted checks.
  private func openScripted() {
    guard !Self.scripted, let id = Debug.environment["T3_OPEN_TASK"], let tasks = feeds[scope.model.key]?.tasks else { return }
    Self.scripted = true
    if id == "new" { editor = Editing(environment: scope.model) }
    if let task = tasks.first(where: { $0.id == id }) { editor = Editing(environment: scope.model, task: task) }
  }

  // MARK: Lists

  @ViewBuilder private func single(_ model: AppModel, creator: AppModel?, now: Date) -> some View {
    let (feed, tasks) = (feeds[model.key], tasks(model))
    let none = model.isReady && feed?.error == nil && feed?.tasks?.isEmpty == true
    SettingsCard {
      if model.phase != .live, model.phase != .connecting {
        SettingsRow("Environment disconnected", description: "Reconnect \(model.label) to view its scheduled tasks.")
      } else if let error = feed?.error {
        SettingsRow("Could not load scheduled tasks", description: error)
      } else if let tasks {
        if none {
          WebPageEmpty(
            "No scheduled tasks yet", icon: .calendarClock,
            description: "A task runs a prompt on a schedule, in a project checkout or a new worktree, and shows up in the sidebar as a thread when it runs.")
            .padding(.vertical, Zoom.px(32))
        } else if tasks.isEmpty {
          SettingsRow("No scheduled tasks", description: "No tasks match this environment and project selection.")
        }
        ForEach(tasks, id: \.id) { row($0, on: model, now: now) }
      } else {
        ScheduledTaskSkeleton()
        ScheduledTaskSkeleton()
      }
    }
    if none { hints(creator) }
  }

  @ViewBuilder private func several(_ environments: [AppModel], creator: AppModel?, now: Date) -> some View {
    let loaded = environments.filter { $0.isReady && feeds[$0.key]?.error == nil && tasks($0) != nil }
    let populated = loaded.filter { tasks($0)?.isEmpty == false }
    let pending = environments.filter { ($0.isReady || $0.phase == .connecting || $0.phase == .live) && feeds[$0.key]?.error == nil && tasks($0) == nil }
    let empty = populated.isEmpty && !loaded.isEmpty && pending.isEmpty
    SettingsCard {
      ForEach(populated, id: \.key) { model in
        environmentRow(model)
        ForEach(tasks(model) ?? [], id: \.id) { row($0, on: model, now: now) }
      }
      if !pending.isEmpty, populated.isEmpty {
        ScheduledTaskSkeleton()
        ScheduledTaskSkeleton()
      }
      if empty { SettingsRow("No scheduled tasks", description: "No tasks match this environment and project selection.") }
      ForEach(summaries(environments, loaded: loaded, populated: populated, pending: pending), id: \.self) { summary in
        Text(summary).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
          .webTooltip(summary)
      }
    }
    if empty, loaded.allSatisfy({ feeds[$0.key]?.tasks?.isEmpty == true }) { hints(creator) }
  }

  private func summaries(_ environments: [AppModel], loaded: [AppModel], populated: [AppModel], pending: [AppModel]) -> [String] {
    let names = { (models: [AppModel]) in models.map(scope.state.label).joined(separator: ", ") }
    let offline = environments.filter { model in !model.isReady && !pending.contains { $0 === model } }
    let failed = environments.compactMap { model in feeds[model.key]?.error.map { "\(scope.state.label(model)): \($0)" } }
    let bare = loaded.filter { model in !populated.contains { $0 === model } }
    return [
      offline.isEmpty ? nil : "Not connected: \(offline.map { "\(scope.state.label($0)) (\($0.statusTitle))" }.joined(separator: ", "))",
      pending.isEmpty || populated.isEmpty ? nil : "Loading scheduled tasks on \(names(pending))",
      failed.isEmpty ? nil : "Could not load scheduled tasks: \(failed.joined(separator: ", "))",
      bare.isEmpty || populated.isEmpty ? nil : "No tasks on \(names(bare))",
    ].compactMap { $0 }
  }

  /// `EnvironmentRow`.
  private func environmentRow(_ model: AppModel) -> some View {
    HStack(spacing: Zoom.px(12)) {
      MachineIcon(kind: model.machineKind, size: 16).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(model.label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(model.serverIsLocal ? "This machine" : scope.state.address(model)).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Zoom.px(4)) {
        Circle().fill(model.isReady ? Theme.success : Theme.warning).frame(width: Zoom.px(8), height: Zoom.px(8))
          .frame(width: Zoom.px(12), height: Zoom.px(12))
        Text(model.statusTitle).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
  }

  private func row(_ task: JSON, on model: AppModel, now: Date) -> some View {
    ScheduledTaskRow(task: task, model: model, timeZone: feeds[model.key]?.timeZone, now: now) { editor = Editing(environment: model, task: task) }
  }

  @ViewBuilder private func hints(_ creator: AppModel?) -> some View {
    if let creator {
      WebEmptyTiles("Start from an example", wide: true) {
        ForEach(ScheduledTasks.templates) { template in
          WebEmptyTile(
            template.title, icon: ["dependency-check": .package, "triage-issues": .inbox][template.id] ?? .flaskConical, description: template.prompt
          ) {
            WebBadge(template.badge, variant: .secondary)
          } action: {
            WebButton("Use template", trailingIcon: .arrowRight, variant: .ghost, size: .xs) {
              editor = Editing(environment: creator, template: template)
            }
          }
        }
      }
    }
    WebEmptyTiles("How a run works", wide: true) {
      WebEmptyTile("On schedule", icon: .alarmClock, description: "The task starts at its time as long as the environment is running.")
      WebEmptyTile("In its workspace", icon: .gitBranch, description: "A project checkout or a fresh worktree, with the model you chose.")
      WebEmptyTile("As a thread", icon: .messageSquare, description: "It lands in the sidebar as a thread, like any other run.")
    }
  }
}

private struct ScheduledTaskSkeleton: View {
  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebSkeleton(.pill).frame(width: Zoom.px(160), height: Zoom.px(16))
        WebSkeleton(.pill).frame(maxWidth: Zoom.px(384)).frame(height: Zoom.px(12))
        WebSkeleton(.pill).frame(width: Zoom.px(192), height: Zoom.px(12))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebSkeleton(.pill).frame(width: Zoom.px(36), height: Zoom.px(20))
      WebSkeleton().frame(width: Zoom.px(28), height: Zoom.px(28))
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    .accessibilityElement(children: .ignore).accessibilityLabel("Loading scheduled tasks…")
  }
}

// MARK: - A row

private struct ScheduledTaskRow: View {
  let task: JSON
  let model: AppModel
  let timeZone: String?
  let now: Date
  let edit: () -> Void
  @State private var busy = false
  @State private var deleting = false
  @State private var reading = false

  private var title: String { task["title"]?.string ?? "" }
  private var isWebhook: Bool { task["schedule"]?["type"]?.string == "webhook" }

  var body: some View {
    let locked = busy || !model.schedulesTasks
    SettingsRow(title, description: task["prompt"]?.string) {
      IssueFlow(spacing: Zoom.px(8)) { status }
    } control: {
      WebSwitch(
        isOn: Binding { task["enabled"]?.bool ?? false } set: { act("scheduledTasks.setEnabled", ScheduledTasks.setEnabled(task.id ?? "", $0)) },
        label: "Enable \(title)"
      )
      .disabled(locked)
      WebMenu(align: .end) {
        WebMenuItem("Edit", icon: .pencil) { edit() }
        if isWebhook {
          WebMenuItem("Deliveries", icon: .inbox) { reading = true }
        } else {
          WebMenuItem("Run now", icon: .play) { act("scheduledTasks.runNow", ScheduledTasks.id(task.id ?? "")) }
        }
        WebMenuDivider()
        WebMenuItem("Delete", icon: .trash2) { deleting = true }
      } label: {
        Icon(.ellipsis, size: 16)
      }
      .buttonStyle(.web(.ghost, size: .iconSm)).disabled(locked).accessibilityLabel("Actions for \(title)")
    }
    .quoting(lines: 2)
    .webAlert("Delete \"\(title)\"?", isPresented: $deleting, message: "This cannot be undone.") {
      WebButton("Confirm", variant: .destructive) {
        deleting = false
        act("scheduledTasks.delete", ScheduledTasks.id(task.id ?? ""))
      }
    }
    .webDialog(isPresented: $reading, width: 672) { WebhookDeliveriesDialog(model: model, task: task) }
  }

  @ViewBuilder private var status: some View {
    let run = ScheduledTasks.runStatus(task)
    Text("\(schedule) · \(next)")
    switch run {
    case "never": EmptyView()
    case "queued": WebBadge("Queued", variant: .outline)
    case "running": WebBadge("Running", variant: .info)
    case "succeeded": WebBadge("Succeeded", variant: .success)
    case "failed": WebBadge("Failed", variant: .error)
    default: WebBadge(run, variant: .outline)
    }
    if let thread = task["threadId"]?.string, ScheduledTasks.threadMode(task) != "new_thread" { threadLink(thread, nil) }
    if let origin = task["createdFrom"], let thread = origin["threadId"]?.string, thread != task["threadId"]?.string {
      HStack(spacing: Zoom.px(4)) {
        Text("Scheduled by")
        threadLink(thread, origin["title"]?.string)
      }
    }
    if let error = task["lastRunError"]?.string, !error.isEmpty { Text(error).foregroundStyle(Theme.destructive) }
  }

  private var schedule: String {
    let next = task["nextRunAt"]?.string.flatMap(Sidebar.parse).map { Date(timeIntervalSince1970: $0 / 1000) }
    return ScheduledTasksView.scheduleLabel(task["schedule"] ?? .null, timeZone: timeZone, nextRun: next)
  }

  private var next: String {
    if let reason = task["blockedByPolicy"]?.string { return reason }
    if task["enabled"]?.bool != true { return "Paused" }
    if isWebhook { return "Listening" }
    guard let next = task["nextRunAt"]?.string, let time = Sidebar.parse(next) else { return "Not scheduled" }
    let ahead = time - now.timeIntervalSince1970 * 1000
    return "Next run \(ahead > 0 ? ScheduledTasks.relativeLabel(minutesAhead: ahead) : IssueText.ago(next, now: now))"
  }

  private func threadLink(_ id: String, _ known: String?) -> some View {
    let title = model.snapshot?["threads"]?.array?.first { $0.id == id }?["title"]?.string ?? known ?? ""
    return ScheduledThreadLink(title: title.isEmpty ? "Open thread" : title) {
      model.open(threadId: id)
      SettingsModel.shared.close()
    }
  }

  private func act(_ method: String, _ payload: JSON) {
    guard !busy, let connection = model.viewConnection else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await connection.call(method, payload: payload)
      } catch {
        WebToasts.show(.error, "Could not update scheduled task", description: IssueFailure.describe(error))
      }
    }
  }
}

/// `max-w-64 truncate underline underline-offset-2 hover:text-foreground`.
private struct ScheduledThreadLink: View {
  let title: String
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      Text(title).underline().lineLimit(1).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground).frame(maxWidth: Zoom.px(256))
        .fixedSize(horizontal: title.count < 24, vertical: false)
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
  }
}

// MARK: - Deliveries

/// The requests a webhook task got lately and what became of each.
private struct WebhookDeliveriesDialog: View {
  let model: AppModel
  let task: JSON
  @State private var deliveries: [JSON]?
  @State private var selection: String?
  @State private var delivery: JSON?
  @State private var error: String?
  @State private var loading = false

  var body: some View {
    WebDialog("Deliveries · \(task["title"]?.string ?? "")", description: "Recent requests to this task's webhook URL.") {
      if let error { note(error, Theme.destructive) }
      if let delivery {
        detail(delivery)
      } else if selection != nil {
        if error == nil { note("Loading delivery…") }
      } else if let deliveries {
        if deliveries.isEmpty { note("No requests yet.") }
        LazyVStack(spacing: 0) {
          ForEach(deliveries, id: \.id) { item in
            WebhookDeliveryRow(delivery: item) { selection = item.id }
              .divider(.bottom, item.id == deliveries.last?.id ? .clear : Theme.border)
          }
        }
      } else if error == nil {
        note("Loading deliveries…")
      }
    } footer: {
      if selection != nil {
        WebButton("Back", variant: .outline, size: .sm) { (selection, delivery, error) = (nil, nil, nil) }
      } else {
        WebButton("Refresh", variant: .outline, size: .sm) { Task { await load() } }.disabled(loading)
      }
      ScheduledDialogDone()
    }
    .task { await load() }
    .task(id: selection) { await read() }
  }

  private func note(_ text: String, _ color: Color = Theme.mutedForeground) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(color)
  }

  @ViewBuilder private func detail(_ delivery: JSON) -> some View {
    let pending = delivery["pendingWindow"]?.bool == true
    let missing = (delivery["missingFields"]?.array ?? []).compactMap(\.string)
    HStack(spacing: Zoom.px(8)) {
      WebhookOutcome(delivery: delivery)
      Text("\(delivery["method"]?.string ?? "") · \(IssueText.ago(delivery["receivedAt"]?.string))")
      if delivery["signatureVerified"]?.bool == true { Text("Signature verified").foregroundStyle(Theme.mutedForeground) }
    }
    .textStyle(.sm)
    if let error = delivery["error"]?.string, !error.isEmpty {
      note(error, delivery["outcome"]?.string == "filtered" ? Theme.mutedForeground : Theme.destructive)
    }
    block(
      pending ? "Scheduled run" : "Prompt sent to the agent",
      delivery["renderedPrompt"]?.string
        ?? (pending ? "Run scheduled when the window closes; no run started yet." : "No run was started for this request."))
    if !missing.isEmpty { note("Empty placeholders: \(missing.joined(separator: ", "))") }
    block("Headers", (delivery["headers"]?.object ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? "")" }.joined(separator: "\n"))
    if let query = delivery["query"]?.string, !query.isEmpty { block("Query", query) }
    let body = delivery["body"]?.string ?? ""
    block(delivery["bodyTruncated"]?.bool == true ? "Body (truncated)" : "Body", body.isEmpty ? "(empty)" : body)
  }

  /// `DeliveryBlock`.
  private func block(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Text(title).textStyle(.sm.leading(16), .medium).foregroundStyle(Theme.foreground)
      ScrollView {
        Text(text).textStyle(.xs, mono: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(8))
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: Zoom.px(256)).fixedSize(horizontal: false, vertical: true)
      .background(Theme.muted, in: rounded(Theme.Radius.md))
    }
  }

  private func load() async {
    guard let connection = model.viewConnection, let id = task.id else { return }
    loading = true
    defer { loading = false }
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
    error = nil
    do {
      let answer = try await connection.call("scheduledTasks.getWebhookDelivery", payload: ScheduledTasks.delivery(id, selection))
      if !Task.isCancelled { delivery = answer["delivery"] }
    } catch {
      if !Task.isCancelled { self.error = IssueFailure.describe(error) }
    }
  }
}

private struct ScheduledDialogDone: View {
  @Environment(\.webDismiss) private var dismiss
  var body: some View { WebButton("Done", size: .sm) { dismiss() } }
}

private struct WebhookOutcome: View {
  let delivery: JSON

  var body: some View {
    let outcome = delivery["pendingWindow"]?.bool == true ? "coalesced" : delivery["outcome"]?.string ?? ""
    let variant: WebBadge.Variant =
      switch outcome {
      case "accepted": .success
      case "duplicate", "coalesced", "disabled", "rate_limited", "expired": .warning
      case "dispatch_failed", "rejected_signature": .error
      default: .outline
      }
    WebBadge(ScheduledTasks.deliveryLabel(delivery), variant: variant)
  }
}

private struct WebhookDeliveryRow: View {
  let delivery: JSON
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    let missing = delivery["missingFields"]?.array?.count ?? 0
    Button(action: open) {
      IssueFlow(spacing: Zoom.px(8)) {
        WebhookOutcome(delivery: delivery)
        Text(delivery["method"]?.string ?? "").foregroundStyle(Theme.foreground)
        Text(IssueText.ago(delivery["receivedAt"]?.string))
        if delivery["outcome"]?.string == "filtered", let error = delivery["error"]?.string { Text(error) }
        if missing > 0 { Text("\(missing) empty \(missing == 1 ? "placeholder" : "placeholders")") }
      }
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Zoom.px(8))
      .background(hovering ? Theme.accent.opacity(0.4) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
  }
}

extension ScheduledTasksView {
  /// When a task runs, in the reader's clock.
  static func scheduleLabel(_ schedule: JSON, timeZone: String?, nextRun: Date?) -> String {
    ScheduledTasks.scheduleLabel(
      schedule, zone: ScheduledTasks.zoneLabel(timeZone, at: nextRun),
      time: { text in
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let date = Calendar.current.date(from: DateComponents(year: 2001, hour: parts[0], minute: parts[1]))
        else { return text }
        return ClientSettings.formatTime(date)
      },
      date: { IssueText.date($0) }, weekday: { Calendar.current.shortWeekdaySymbols[$0] })
  }
}
