import SwiftUI
import T3Core
import T3Net

extension AppModel {
  /// `server.updateSettings`; the reply is the full ServerSettings. The change
  /// applies at once so controls move under the pointer; the reply replaces
  /// it, and a failure puts the old settings back.
  @discardableResult func updateSettings(_ payload: JSON) async -> Bool {
    guard let connection = viewConnection else { return false }
    let previous = serverSettings
    let optimistic = Self.applying(payload, to: previous)
    serverSettings = optimistic
    do {
      serverSettings = try await connection.call("server.updateSettings", payload: payload)
      actionError = nil
      return true
    } catch {
      // A settings push that landed meanwhile is the server's truth; keep it.
      if serverSettings == optimistic { serverSettings = previous }
      actionError = setupErrorMessage(error, fallback: "\(error)")
      return false
    }
  }

  /// A local stand-in for the server's `applyServerSettingsPatch`: objects
  /// merge, `null` removes, and an instance mutation replaces that instance.
  private static func applying(_ payload: JSON, to settings: JSON) -> JSON {
    var result = merge(settings, payload["patch"] ?? [:])
    // A nullable setting stays present as null, or its row would vanish until the reply.
    for (key, value) in payload["patch"]?.object ?? [:] where value.isNull { result = result.setting(key, .null) }
    result = applyingModels(payload["patch"] ?? [:], to: result)
    if let mutation = payload["providerInstanceMutation"], let id = mutation["instanceId"]?.string {
      var instances = result["providerInstances"]?.object ?? [:]
      instances[id] = mutation["operation"]?.string == "remove" ? nil : mutation["instance"] ?? instances[id]
      result = result.setting("providerInstances", .object(instances))
    }
    return result
  }

  /// The patches that change one model of a list.
  private static func applyingModels(_ patch: JSON, to settings: JSON) -> JSON {
    var fields = settings.object ?? [:]
    for key in ["setModelFavorites", "setModelsHidden", "setProviderModelOrder"] where patch[key] != nil { fields[key] = nil }
    for change in patch["setModelFavorites"]?.array ?? [] {
      var favorites = (fields["favorites"]?.array ?? []).filter { $0["provider"] != change["provider"] || $0["model"] != change["model"] }
      if change["favorite"]?.bool == true { favorites.append(["provider": change["provider"] ?? .null, "model": change["model"] ?? .null]) }
      fields["favorites"] = .array(favorites)
    }
    var preferences = fields["providerModelPreferences"]?.object ?? [:]
    for change in patch["setModelsHidden"]?.array ?? [] {
      guard let provider = change["provider"]?.string, let model = change["model"] else { continue }
      let hidden = (preferences[provider]?["hiddenModels"]?.array ?? []).filter { $0 != model }
      preferences[provider] = (preferences[provider] ?? ["modelOrder": []])
        .setting("hiddenModels", .array(change["hidden"]?.bool == true ? hidden + [model] : hidden))
    }
    if let change = patch["setProviderModelOrder"], let provider = change["provider"]?.string {
      preferences[provider] = (preferences[provider] ?? ["hiddenModels": []]).setting("modelOrder", change["modelOrder"])
    }
    if !preferences.isEmpty { fields["providerModelPreferences"] = .object(preferences) }
    return .object(fields)
  }

  private static func merge(_ base: JSON, _ patch: JSON) -> JSON {
    guard case .object(let fields) = patch else { return patch }
    var object = base.object ?? [:]
    for (key, value) in fields {
      object[key] = value.isNull ? nil : merge(object[key] ?? .null, value)
    }
    return .object(object)
  }

  func settingToggle(_ key: String) -> Binding<Bool> {
    Binding(
      get: { self.serverSettings[key]?.bool ?? false },
      set: { value in Task { await self.updateSettings(SettingsPatch.set(key, .bool(value))) } })
  }
}

extension AppModel {
  /// Older servers report no value for a setting they don't have.
  func hasSetting(_ key: String) -> Bool { serverSettings[key] != nil }
}

/// Server values are Effect `Option`s on the wire: `{_tag: "Some", value}`.
func someValue(_ value: JSON?) -> JSON? { value?["_tag"]?.string == "Some" ? value?["value"] : nil }

/// Settings → Projects: names and per-project new-thread defaults.
struct ProjectsSettingsView: View {
  let model: AppModel

  var body: some View {
    let overrides = model.serverSettings["projectSettingsOverrides"] ?? .null
    ForEach(model.sections.flatMap { $0.members.map(\.projectId) }, id: \.self) { projectId in
      let project = model.project(projectId) ?? .null
      let entry = overrides[projectId]
      SettingsSection(project["workspaceRoot"]?.string ?? projectId) {
        SettingsRow("Name") {
          SettingsTextField(value: project["title"]?.string ?? "") {
            await model.renameProject(projectId, title: $0.trimmingCharacters(in: .whitespacesAndNewlines))
          }
        }
        SettingsRow("Model") {
          ModelSelectionPicker(
            title: "Model", model: model, selection: entry?["defaultModelSelection"], noneLabel: "Environment default"
          ) { value in save(projectId, "defaultModelSelection", value) }
          .settingsPicker()
        }
        SettingsRow("Workspace") {
          Picker("Workspace", selection: Binding(
            get: { entry?["defaultThreadEnvMode"]?.string ?? "" },
            set: { value in save(projectId, "defaultThreadEnvMode", value.isEmpty ? nil : .string(value)) })
          ) {
            Text("Environment default").tag("")
            Text("Project folder").tag("local")
            Text("New worktree").tag("worktree")
          }
          .settingsPicker()
        }
        if !model.isScratch(project) {
          if model.canOrganiseProjects {
            let archived = !(project["archivedAt"] ?? .null).isNull
            SettingsRow(
              "Archive",
              description: archived
                ? "Hidden from project pickers. Threads and files are kept."
                : "Hides the project from project pickers. Threads and files are kept."
            ) {
              WebButton(archived ? "Unarchive" : "Archive", variant: .outline, size: .sm) {
                Task { _ = await model.mutateProject(ThreadOrganise.setProject(projectId, archived: !archived)) }
              }
            }
          }
          SettingsRow("Remove project", description: "Deletes the project entry and its threads. Files on disk are not touched.") {
            WebButton("Remove project", icon: .trash2, variant: .destructiveOutline, size: .sm) {
              Task { await model.removeProject(projectId) }
            }
          }
        }
      }
    }
    SettingsErrorRow(model: model)
  }

  private func save(_ projectId: String, _ key: String, _ value: JSON?) {
    let current = model.serverSettings["projectSettingsOverrides"]?[projectId]
    Task { await model.updateSettings(SettingsPatch.projectOverride(current: current, projectId: projectId, key: key, value: value)) }
  }
}

/// Settings → Diagnostics: server processes, resource history, trace summary
/// and OpenTelemetry export.
struct DiagnosticsSettingsView: View {
  let model: AppModel
  @State private var processes: JSON = .null
  @State private var history: JSON = .null
  @State private var traces: JSON = .null
  @State private var loading = false

  var body: some View {
    let observability = model.serverSettings["observability"] ?? .null
    SettingsSection("Processes") {
      SettingsGhostButton(title: loading ? "Loading…" : "Refresh") { Task { await load() } }.disabled(loading)
    } content: {
      if let error = someValue(processes["error"])?["message"]?.string { SettingsRow("Unavailable", description: error) }
      SettingsRow("Server process") { value(processes["serverPid"]?.int.map(String.init) ?? "—") }
      SettingsRow("Child processes") {
        value("\(processes["processCount"]?.int ?? 0) · \(SettingsFormat.bytes(processes["totalRssBytes"]?.number)) · \(Self.percent(processes["totalCpuPercent"]?.number))")
      }
      ForEach(processes["processes"]?.array ?? [], id: \.["pid"]?.int) { process in
        HStack {
          Text(process["command"]?.string ?? "").font(Theme.Text.mono).lineLimit(1).truncationMode(.middle)
            .padding(.leading, CGFloat(process["depth"]?.int ?? 0) * 12)
          Spacer()
          value("\(process["pid"]?.int ?? 0) · \(Self.percent(process["cpuPercent"]?.number)) · \(SettingsFormat.bytes(process["rssBytes"]?.number))")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      }
      let buckets = history["buckets"]?.array ?? []
      SettingsRow("Last hour peak") {
        value("\(Self.percent(buckets.compactMap { $0["maxCpuPercent"]?.number }.max())) CPU · \(SettingsFormat.bytes(buckets.compactMap { $0["maxRssBytes"]?.number }.max())) memory")
      }
    }
    .task { await load() }
    SettingsSection("Traces") {
      if let error = someValue(traces["error"])?["message"]?.string { SettingsRow("Unavailable", description: error) }
      SettingsRow("Spans") { value("\(traces["recordCount"]?.int ?? 0)") }
      SettingsRow("Failures · interruptions · slow") {
        value("\(traces["failureCount"]?.int ?? 0) · \(traces["interruptionCount"]?.int ?? 0) · \(traces["slowSpanCount"]?.int ?? 0)")
      }
      ForEach((traces["commonFailures"]?.array ?? []).prefix(5), id: \.["name"]?.string) { failure in
        SettingsRow("\(failure["name"]?.string ?? "") ×\(failure["count"]?.int ?? 0)", description: failure["cause"]?.string)
      }
      // Read-only snapshot rows with no id of their own; position is identity enough.
      ForEach(Array((traces["latestWarningAndErrorLogs"]?.array ?? []).prefix(5).enumerated()), id: \.offset) { _, log in
        SettingsRow(log["level"]?.string ?? "", description: log["message"]?.string)
      }
      if let path = traces["traceFilePath"]?.string {
        SettingsRow("Trace file") {
          Text(path).font(Theme.Text.mono).foregroundStyle(Theme.mutedForeground).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
      }
    }
    SettingsSection("OpenTelemetry export") {
      let traces = observability["otlpTracesUrl"]?.string ?? ""
      let metrics = observability["otlpMetricsUrl"]?.string ?? ""
      let logs = observability["otlpLogsUrl"]?.string ?? ""
      SettingsRow("Traces URL") {
        SettingsTextField(value: traces, placeholder: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: $0, metrics: metrics, logs: logs))
        }
      }
      SettingsRow("Metrics URL") {
        SettingsTextField(value: metrics, placeholder: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: traces, metrics: $0, logs: logs))
        }
      }
      SettingsRow("Logs URL") {
        SettingsTextField(value: logs, placeholder: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: traces, metrics: metrics, logs: $0))
        }
      }
    }
    SettingsErrorRow(model: model)
  }

  static func percent(_ value: Double?) -> String { value.map { String(format: "%.1f%%", $0) } ?? "—" }

  private func value(_ text: String) -> some View {
    Text(text).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).monospacedDigit()
  }

  private func load() async {
    guard let connection = model.viewConnection else { return }
    loading = true
    defer { loading = false }
    async let processes = try? connection.call("server.getProcessDiagnostics", payload: [:])
    async let history = try? connection.call(
      "server.getResourceTelemetryHistory", payload: ["windowMs": 3_600_000, "bucketMs": 300_000])
    async let traces = try? connection.call("server.getTraceDiagnostics", payload: [:])
    self.processes = await processes ?? .null
    self.history = await history ?? .null
    self.traces = await traces ?? .null
  }
}
