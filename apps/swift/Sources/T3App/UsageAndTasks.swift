import SwiftUI
import T3Core
import T3Net

/// Settings → Scheduled tasks (ScheduledTasksSettings.tsx). The list follows the server's stream
/// while the page is on screen.
struct ScheduledTasksView: View {
  let model: AppModel
  @State private var tasks: [JSON] = []
  @State private var timeZone: String?
  @State private var loaded = false
  @State private var editing: Editing?
  @State private var reading: Editing?
  @State private var rotating: JSON?
  @State private var deleting: JSON?
  @State private var error: String?

  /// A task to edit, or a new one, from a template or blank.
  private struct Editing: Identifiable {
    var task: JSON?
    var template: ScheduledTasks.Template?
    var id: String { task?.id ?? template?.id ?? "new" }
  }

  private var canWrite: Bool { model.viewConnection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }

  var body: some View {
    SettingsSection("Scheduled tasks") {
      SettingsGhostButton(icon: "plus", action: { editing = Editing() }) { Text("New task") }.disabled(!canWrite)
    } content: {
      if tasks.isEmpty {
        SettingsRow(
          loaded || error != nil ? "No scheduled tasks" : "Loading tasks…",
          description: "Prompts that run on a schedule, once at a set time, or when a webhook is called.")
      }
      ForEach(tasks, id: \.id) { row($0) }
    }
    .task(id: model.viewConnection.map(ObjectIdentifier.init)) { await follow() }
    .sheet(item: $editing) { item in
      ScheduledTaskForm(
        model: model, task: item.task, template: item.template,
        live: item.task?.id.flatMap { id in tasks.first { $0.id == id } }, timeZone: timeZone) { editing = nil }
    }
    .sheet(item: $reading) { item in
      WebhookDeliveriesView(model: model, task: item.task ?? .null) { reading = nil }
    }
    .confirmationDialog("Rotate this webhook URL?", isPresented: presence($rotating), presenting: rotating) { task in
      Button("Rotate URL", role: .destructive) { call("scheduledTasks.rotateWebhookToken", ScheduledTasks.id(task.id ?? "")) }
    } message: { _ in
      Text("The current URL stops working.")
    }
    .confirmationDialog("Delete this task?", isPresented: presence($deleting), presenting: deleting) { task in
      Button("Delete", role: .destructive) { call("scheduledTasks.delete", ScheduledTasks.id(task.id ?? "")) }
    } message: { task in
      Text("“\(task["title"]?.string ?? "")” will not run again. Its threads stay.")
    }
    if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled).padding(.horizontal, 16) }
    if loaded, tasks.isEmpty {
      SettingsSection("Examples") {
        ForEach(ScheduledTasks.templates) { template in
          SettingsRow(template.title, description: "\(template.badge) · \(template.prompt)") {
            Button("Use") { editing = Editing(template: template) }.controlSize(.small).disabled(!canWrite)
          }
        }
      }
    }
  }

  private func presence(_ task: Binding<JSON?>) -> Binding<Bool> {
    Binding(get: { task.wrappedValue != nil }, set: { if !$0 { task.wrappedValue = nil } })
  }

  // MARK: Rows

  private func row(_ task: JSON) -> some View {
    let id = task.id ?? ""
    let webhook = task["schedule"]?["type"]?.string == "webhook"
    return SettingsRow(task["title"]?.string ?? "", description: Self.describe(task, timeZone: timeZone)) {
      VStack(alignment: .leading, spacing: 4) {
        if let failure = task["lastRunError"]?.string, task["lastRunStatus"]?.string == "failed" {
          Text(failure).foregroundStyle(Theme.error).lineLimit(3).textSelection(.enabled)
        }
        if let thread = task["threadId"]?.string {
          threadLink(prefix: "Runs in", id: thread, title: title(of: thread))
        }
        if let origin = task["createdFrom"], let thread = origin["threadId"]?.string {
          threadLink(prefix: "Scheduled by", id: thread, title: title(of: thread) ?? origin["title"]?.string)
        }
        if webhook, let endpoint = task["webhook"] { WebhookAddressRow(endpoint: endpoint, model: model) }
      }
    } control: {
      if webhook {
        SettingsIconButton(icon: "tray.and.arrow.down", label: "Deliveries") { reading = Editing(task: task) }.disabled(!canWrite)
      } else {
        SettingsIconButton(icon: "play", label: "Run now") { call("scheduledTasks.runNow", ScheduledTasks.id(id)) }
          .disabled(!canWrite || task["blockedByPolicy"]?.string != nil)
      }
      SettingsIconButton(icon: "pencil", label: "Edit") { editing = Editing(task: task) }.disabled(!canWrite)
      Menu {
        if webhook { Button("Rotate Webhook URL…") { rotating = task } }
        Button("Delete…", role: .destructive) { deleting = task }
      } label: {
        Image(systemName: "ellipsis")
      }
      .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().disabled(!canWrite)
      .accessibilityLabel("More actions")
      SettingsSwitch(isOn: Binding(
        get: { task["enabled"]?.bool ?? false }, set: { call("scheduledTasks.setEnabled", ScheduledTasks.setEnabled(id, $0)) }))
      .disabled(!canWrite)
      .accessibilityLabel("Enabled")
    }
  }

  private func title(of thread: String) -> String? {
    model.snapshot?["threads"]?.array?.first { $0.id == thread }?["title"]?.string
  }

  /// A thread this server no longer lists reads by its last title, without a link.
  private func threadLink(prefix: String, id: String, title: String?) -> some View {
    HStack(spacing: 4) {
      Text(prefix)
      if self.title(of: id) != nil {
        Button(title ?? "Untitled") {
          model.open(threadId: id)
          NotificationCenter.default.post(name: .closeSettings, object: nil)
        }
        .buttonStyle(.link).lineLimit(1)
      } else {
        Text(title ?? "a thread that is archived or deleted")
      }
    }
  }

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

  static func describe(_ task: JSON, timeZone: String?, now: Date = .now) -> String {
    let next = task["nextRunAt"]?.string.flatMap(Sidebar.parse).map { Date(timeIntervalSince1970: $0 / 1000) }
    let schedule = task["schedule"] ?? .null
    var parts = [scheduleLabel(schedule, timeZone: timeZone, nextRun: next)]
    if let reason = task["blockedByPolicy"]?.string {
      parts.append(reason)
    } else if task["enabled"]?.bool != true {
      parts.append("Paused")
    } else if schedule["type"]?.string == "webhook" {
      parts.append("Listening")
    } else if let next {
      let ahead = next.timeIntervalSince(now) * 1000
      parts.append(ahead > 0 ? "Next run \(ScheduledTasks.relativeLabel(minutesAhead: ahead))" : "Due now")
    } else {
      parts.append("Not scheduled")
    }
    let ago = IssueText.ago(task["lastRunAt"]?.string, now: now)
    switch ScheduledTasks.runStatus(task) {
    case "never": break
    case "running": parts.append("Running")
    case "queued": parts.append("Queued")
    case "succeeded": parts.append("Last run succeeded \(ago)")
    case "failed": parts.append("Last run failed \(ago)")
    case let status: parts.append("Last run \(status) \(ago)")
    }
    return parts.joined(separator: " · ")
  }

  // MARK: Server

  private func follow() async {
    guard let connection = model.viewConnection else { return }
    await SessionScopes.shared.load(connection)
    do {
      for try await updates in connection.stream("scheduledTasks.subscribe", payload: [:]) {
        if let update = updates.last { show(update) }
      }
    } catch {
      guard !Task.isCancelled else { return }
      // Servers before the stream answer the list once.
      if !loaded, let answer = try? await connection.call("scheduledTasks.list", payload: [:]) {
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
    loaded = true
    if editing == nil, let id = Debug.environment["T3_OPEN_TASK"] {
      // `T3_OPEN_TASK=new` or a task's id opens its editor once, for scripted checks.
      guard !Self.scripted else { return }
      Self.scripted = true
      editing = id == "new" ? Editing() : next.first { $0.id == id }.map { Editing(task: $0) }
    }
  }

  @MainActor private static var scripted = false

  private func call(_ method: String, _ payload: JSON) {
    Task {
      guard let connection = model.viewConnection else { return }
      do {
        _ = try await connection.call(method, payload: payload)
        error = nil
      } catch {
        self.error = IssueFailure.describe(error)
      }
    }
  }
}

/// webhookAddress.ts: the public URL, else the address this app reaches the server at.
private struct WebhookAddressRow: View {
  let endpoint: JSON
  let model: AppModel

  var body: some View {
    let path = endpoint["path"]?.string ?? ""
    let url = endpoint["url"]?.string ?? model.viewConnection.flatMap { URL(string: path, relativeTo: $0.server.httpBase)?.absoluteString } ?? path
    HStack(spacing: 6) {
      Text(Self.masked(url)).font(Theme.Text.mono).lineLimit(1).truncationMode(.middle)
      Button("Copy URL") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
      }
      .buttonStyle(.link)
    }
    if endpoint["url"]?.string == nil {
      Text(
        model.serverIsLocal
          ? "Only this computer can call this address. Link T3 Connect for a public URL."
          : "Works wherever this environment's address is reachable, for example over Tailscale or your own proxy. Link T3 Connect for a public URL.")
    }
  }

  /// The last part is the secret; it is copied, not shown on screen.
  private static func masked(_ url: String) -> String {
    guard let slash = url.lastIndex(of: "/") else { return url }
    return url[...slash] + "••••••"
  }
}
