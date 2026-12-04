import SwiftUI
import T3Core
import T3Net

extension AppModel {
  /// `server.updateSettings`; the reply is the full ServerSettings.
  func updateSettings(_ payload: JSON) async {
    guard let connection = viewConnection else { return }
    do {
      serverSettings = try await connection.call("server.updateSettings", payload: payload)
      actionError = nil
    } catch {
      actionError = "\(error)"
    }
  }

  func settingToggle(_ key: String) -> Binding<Bool> {
    Binding(
      get: { self.serverSettings[key]?.bool ?? false },
      set: { value in Task { await self.updateSettings(SettingsPatch.set(key, .bool(value))) } })
  }

  /// A string setting for a Picker; the empty tag stands for `null`.
  func settingChoice(_ key: String) -> Binding<String> {
    Binding(
      get: { self.serverSettings[key]?.string ?? "" },
      set: { value in
        Task { await self.updateSettings(SettingsPatch.set(key, value.isEmpty ? .null : .string(value))) }
      })
  }
}

/// Server values are Effect `Option`s on the wire: `{_tag: "Some", value}`.
private func someValue(_ value: JSON?) -> JSON? { value?["_tag"]?.string == "Some" ? value?["value"] : nil }

struct SettingsErrorRow: View {
  let model: AppModel

  var body: some View {
    if let error = model.actionError { Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled) }
  }
}

/// A text setting saved on Return or Save rather than per keystroke.
struct CommitTextField: View {
  let title: String
  let value: String
  var prompt = ""
  var multiline = false
  let commit: (String) async -> Void
  @State private var draft: String?

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      TextField(
        title, text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: Text(prompt),
        axis: multiline ? .vertical : .horizontal
      )
      .lineLimit(multiline ? 2...6 : 1...1)
      .onSubmit(save)
      if let draft, draft != value { Button("Save", action: save) }
    }
  }

  private func save() {
    guard let draft else { return }
    Task {
      await commit(draft.trimmingCharacters(in: .whitespacesAndNewlines))
      self.draft = nil
    }
  }
}

/// `{instanceId, model}` from the enabled providers; `noneLabel` offers `nil`.
struct ModelSelectionPicker: View {
  let title: String
  let model: AppModel
  let selection: JSON?
  var noneLabel: String?
  let onChange: (JSON?) -> Void

  private static func tag(_ instanceId: String, _ model: String) -> String { "\(instanceId)\n\(model)" }

  var body: some View {
    let current = selection.flatMap { value in
      value["instanceId"]?.string.map { Self.tag($0, value["model"]?.string ?? "") }
    } ?? ""
    let known = Set(model.providers.flatMap { provider in provider.models.map { Self.tag(provider.id, $0.id) } })
    Picker(
      title,
      selection: Binding(
        get: { current },
        set: { tag in
          let parts = tag.split(separator: "\n", maxSplits: 1).map(String.init)
          onChange(parts.count == 2 ? SettingsPatch.selection(instanceId: parts[0], model: parts[1]) : nil)
        })
    ) {
      if let noneLabel { Text(noneLabel).tag("") }
      if !current.isEmpty, !known.contains(current) {
        Text(current.replacingOccurrences(of: "\n", with: " · ")).tag(current)
      }
      ForEach(model.providers) { provider in
        Section(provider.name) {
          ForEach(provider.models) { item in Text(item.name).tag(Self.tag(provider.id, item.id)) }
        }
      }
    }
  }
}

/// The server-stored parts of Settings → General.
struct GeneralServerSettingsSections: View {
  let model: AppModel
  private static let settleDays = [1, 2, 3, 5, 7, 14, 30, 60, 90]

  var body: some View {
    let settings = model.serverSettings
    Section("New threads") {
      ModelSelectionPicker(
        title: "Model", model: model, selection: settings["defaultModelSelection"], noneLabel: "Automatic"
      ) { value in Task { await model.updateSettings(SettingsPatch.set("defaultModelSelection", value ?? .null)) } }
      Picker("Permissions", selection: model.settingChoice("defaultRuntimeMode")) {
        ForEach(ComposerSettings.runtimeModes, id: \.id) { Text($0.label).tag($0.id) }
      }
      Picker("Workspace", selection: model.settingChoice("defaultThreadEnvMode")) {
        Text("Default").tag("")
        Text("Project folder").tag("local")
        Text("New worktree").tag("worktree")
      }
      Picker("Submodules in new worktrees", selection: model.settingChoice("worktreeSubmodules")) {
        Text("Default").tag("")
        Text("All, recursively").tag("recursive")
        Text("Top level only").tag("top-level")
        Text("None").tag("none")
      }
      Toggle("New worktrees start from the remote branch", isOn: model.settingToggle("newWorktreesStartFromOrigin"))
      CommitTextField(
        title: "Add Project starts in", value: settings["addProjectBaseDirectory"]?.string ?? "", prompt: "~/"
      ) { value in await model.updateSettings(SettingsPatch.set("addProjectBaseDirectory", .string(value))) }
    }
    Section("Usage limits") {
      Toggle("Spend a banked Codex reset near the limit", isOn: model.settingToggle("autoResetCodexUsage"))
      Toggle("Resume limited threads at the reset time", isOn: model.settingToggle("autoResumeLimitedThreads"))
      Toggle("Snooze limited threads until the reset time", isOn: model.settingToggle("snoozeLimitedThreads"))
      Toggle("Switch accounts at limits", isOn: model.settingToggle("switchLimitedAccounts"))
      Toggle("Spread delegated tasks across accounts", isOn: model.settingToggle("spreadDelegatedTasks"))
      Toggle("Compact idle Claude threads before the cache expires", isOn: model.settingToggle("compactIdleThreads"))
    }
    if model.capabilities["threadAutoSettlement"]?.bool == true {
      Section("Auto-settle") {
        Toggle("Settle a thread when its pull request merges", isOn: model.settingToggle("sidebarAutoSettleOnMerge"))
        let days = settings["sidebarAutoSettleAfterDays"]?.int ?? 0
        Picker(
          "Settle inactive threads after",
          selection: Binding(
            get: { days },
            set: { value in Task { await model.updateSettings(SettingsPatch.autoSettleAfterDays(value == 0 ? nil : value)) } })
        ) {
          Text("Never").tag(0)
          ForEach(Self.settleDays.contains(days) || days == 0 ? Self.settleDays : [days] + Self.settleDays, id: \.self) {
            Text($0 == 1 ? "1 day" : "\($0) days").tag($0)
          }
        }
        if days != 0 {
          Toggle("Keep threads with a pull request", isOn: model.settingToggle("sidebarAutoSettleKeepPullRequests"))
        }
      }
    }
    Section("Behavior") {
      Picker("Response streaming", selection: model.settingChoice("responseStreamingMode")) {
        Text("By paragraph").tag("paragraph")
        Text("Whole turn").tag("turn")
      }
      let profile = settings["backgroundActivity"]?["profile"]?.string ?? "balanced"
      Picker(
        "Background activity",
        selection: Binding(
          get: { profile },
          set: { value in Task { await model.updateSettings(SettingsPatch.backgroundProfile(value)) } })
      ) {
        Text("Balanced").tag("balanced")
        Text("Performance").tag("performance")
        Text("Battery saver").tag("battery-saver")
        if profile == "custom" { Text("Custom").tag("custom") }
      }
      Toggle("Check providers for updates and new models", isOn: model.settingToggle("enableProviderUpdateChecks"))
      Toggle("Continue interrupted threads after a server restart", isOn: model.settingToggle("continueThreadsAfterServerUpdate"))
      if let selection = settings["textGenerationModelSelection"], !selection.isNull {
        ModelSelectionPicker(title: "Text generation model", model: model, selection: selection) { value in
          guard let value, let instanceId = value["instanceId"]?.string, let id = value["model"]?.string else { return }
          Task { await model.updateSettings(SettingsPatch.textGenerationModel(instanceId: instanceId, model: id)) }
        }
      }
    }
  }
}

/// Settings → Source control: tools on the server host, GitHub accounts and
/// token, Git behavior, branch names, and agent-written text.
struct SourceControlSettingsView: View {
  let model: AppModel
  @State private var discovery: JSON = .null
  @State private var scanning = false
  @State private var tokenHost = "github.com"
  @State private var token = ""

  var body: some View {
    let settings = model.serverSettings
    let github = settings["sourceControlHosts"]?["github"] ?? .null
    Form {
      Section {
        ForEach((discovery["versionControlSystems"]?.array ?? []) + (discovery["sourceControlProviders"]?.array ?? []), id: \.self) { tool in
          HStack {
            Text(tool["label"]?.string ?? tool["kind"]?.string ?? "")
            Spacer()
            Text(Self.toolStatus(tool)).font(.caption).foregroundStyle(.secondary)
          }
        }
      } header: {
        HStack {
          Text("Tools on the server")
          Spacer()
          Button(scanning ? "Scanning…" : "Rescan") { Task { await scan() } }.disabled(scanning)
        }
      }
      Section("GitHub accounts") {
        let accounts = discovery["sourceControlProviders"]?.array?.first { $0["kind"]?.string == "github" }?["auth"]?["accounts"]?.array ?? []
        let hosts = Array(Set(accounts.compactMap { $0["host"]?.string })).sorted()
        if hosts.isEmpty {
          Text("Sign in with `gh auth login` on the server host, then rescan.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(hosts, id: \.self) { host in
          let choice = github["hosts"]?[host]
          let logins = accounts.filter {
            $0["host"]?.string == host && $0["authenticated"]?.bool == true && $0["environmentVariable"] == nil
          }.compactMap { $0["account"]?.string }
          Toggle(host, isOn: Binding(
            get: { choice?["enabled"]?.bool ?? true },
            set: { value in Task { await model.updateSettings(SettingsPatch.githubHost(current: github["hosts"], host: host, enabled: value)) } }))
          Picker("Account on \(host)", selection: Binding(
            get: { choice?["account"]?.string ?? "" },
            set: { value in
              Task { await model.updateSettings(SettingsPatch.githubHost(current: github["hosts"], host: host, account: .some(value.isEmpty ? nil : value))) }
            })
          ) {
            Text("Active gh account").tag("")
            ForEach(logins, id: \.self) { Text($0).tag($0) }
          }
        }
      }
      Section("GitHub token") {
        ForEach((github["tokens"]?.object ?? [:]).keys.sorted(), id: \.self) { host in
          HStack {
            Text("Saved for \(host)")
            Spacer()
            Button("Remove", role: .destructive) {
              Task { await model.updateSettings(SettingsPatch.githubToken(current: github["tokens"], host: host, token: "")) }
            }
          }
        }
        TextField("Host", text: $tokenHost)
        SecureField("Token", text: $token)
        Button("Save token") {
          Task {
            await model.updateSettings(SettingsPatch.githubToken(current: github["tokens"], host: tokenHost, token: token))
            token = ""
          }
        }
        .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || tokenHost.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      Section("Git") {
        Toggle("Automatically pull", isOn: model.settingToggle("defaultAutoPull"))
        // Read-only: the server's RPC authorization re-decodes the decoded patch, so any
        // Duration field answers with a Defect that drops the connection
        // (auth/RpcAuthorization.ts `requiredScopesForSettingsUpdate`).
        let seconds = (settings["automaticGitFetchInterval"]?.int ?? 30_000) / 1000
        LabeledContent("Git fetch interval", value: seconds == 0 ? "Off" : "\(seconds)s")
        Picker("Default merge method", selection: model.settingChoice("pullRequestMergeMethod")) {
          Text("Repository default").tag("")
          Text("Merge commit").tag("merge")
          Text("Squash").tag("squash")
          Text("Rebase").tag("rebase")
        }
        Toggle("Remove agent credits when merging", isOn: model.settingToggle("removeAgentCreditsOnMerge"))
      }
      Section("Worktree branch naming") {
        Picker("Naming", selection: model.settingChoice("branchNamingMode")) {
          Text("Prefix and task").tag("static")
          Text("Semantic").tag("semantic")
          Text("Custom instructions").tag("custom")
        }
        switch settings["branchNamingMode"]?.string {
        case "static":
          CommitTextField(title: "Branch prefix", value: settings["branchNamePrefix"]?.string ?? "", prompt: "No prefix") {
            await model.updateSettings(SettingsPatch.set("branchNamePrefix", .string($0)))
          }
        case "custom":
          CommitTextField(title: "Instructions", value: settings["branchNameInstructions"]?.string ?? "", multiline: true) {
            await model.updateSettings(SettingsPatch.set("branchNameInstructions", .string($0)))
          }
        default: EmptyView()
        }
      }
      let style = settings["sourceControlWritingStyle"] ?? .null
      let mode = style["mode"]?.string ?? "repo_conventions"
      let instructions = style["customInstructions"]?.string ?? ""
      let followTemplates = style["followChangeRequestTemplates"]?.bool ?? true
      Section("Commit and pull request writing") {
        Picker("Style", selection: Binding(
          get: { mode },
          set: { value in
            Task { await model.updateSettings(SettingsPatch.writingStyle(mode: value, customInstructions: instructions, followTemplates: followTemplates)) }
          })
        ) {
          Text("Repository conventions").tag("repo_conventions")
          Text("Conventional Commits").tag("conventional_commits")
          Text("Custom").tag("custom")
        }
        if mode == "custom" {
          CommitTextField(title: "Instructions", value: instructions, multiline: true) {
            await model.updateSettings(SettingsPatch.writingStyle(mode: mode, customInstructions: $0, followTemplates: followTemplates))
          }
        }
        Toggle("Follow pull request templates", isOn: Binding(
          get: { followTemplates },
          set: { value in
            Task { await model.updateSettings(SettingsPatch.writingStyle(mode: mode, customInstructions: instructions, followTemplates: value)) }
          }))
        ModelSelectionPicker(
          title: "Writer model", model: model, selection: settings["sourceControlWriterModelSelection"],
          noneLabel: "Text generation model"
        ) { value in Task { await model.updateSettings(SettingsPatch.set("sourceControlWriterModelSelection", value ?? .null)) } }
      }
      Section("Review guides (beta)") {
        Toggle("Write review guides for pull requests", isOn: model.settingToggle("reviewGuidesEnabled"))
        ModelSelectionPicker(
          title: "Review guide model", model: model, selection: settings["reviewGuideModelSelection"],
          noneLabel: "Text generation model"
        ) { value in Task { await model.updateSettings(SettingsPatch.set("reviewGuideModelSelection", value ?? .null)) } }
        CommitTextField(title: "Instructions", value: settings["reviewGuideInstructions"]?.string ?? "", multiline: true) {
          await model.updateSettings(SettingsPatch.set("reviewGuideInstructions", .string($0)))
        }
      }
      SettingsErrorRow(model: model)
    }
    .formStyle(.grouped)
    .task { await scan() }
  }

  static func toolStatus(_ tool: JSON) -> String {
    guard tool["status"]?.string == "available" else { return "Not installed" }
    let auth = tool["auth"]
    return [
      someValue(tool["version"])?.string,
      auth.flatMap { auth in
        auth["status"]?.string == "authenticated"
          ? someValue(auth["account"])?.string.map { "signed in as \($0)" } ?? "signed in"
          : auth["status"]?.string.map { $0.replacingOccurrences(of: "_", with: " ") }
      },
    ].compactMap { $0 }.joined(separator: " · ")
  }

  private func scan() async {
    guard let connection = model.viewConnection else { return }
    scanning = true
    defer { scanning = false }
    if let result = try? await connection.call("server.discoverSourceControl", payload: [:]) { discovery = result }
  }
}

/// Settings → Integrations.
struct IntegrationsSettingsView: View {
  let model: AppModel

  var body: some View {
    Form {
      Toggle("Agent browser access", isOn: model.settingToggle("enableAgentBrowserAccess"))
      Text("Allow agents to use the shared browser. Applies when an agent session next starts.")
        .font(.caption).foregroundStyle(.secondary)
      SettingsErrorRow(model: model)
    }
    .formStyle(.grouped)
  }
}

/// Settings → Projects: names and per-project new-thread defaults.
struct ProjectsSettingsView: View {
  let model: AppModel

  var body: some View {
    let overrides = model.serverSettings["projectSettingsOverrides"] ?? .null
    Form {
      ForEach(model.sections.flatMap { $0.members.map(\.projectId) }, id: \.self) { projectId in
        let project = model.project(projectId) ?? .null
        let entry = overrides[projectId]
        Section {
          CommitTextField(title: "Name", value: project["title"]?.string ?? "") { await model.renameProject(projectId, title: $0) }
          ModelSelectionPicker(
            title: "Model", model: model, selection: entry?["defaultModelSelection"], noneLabel: "Environment default"
          ) { value in save(projectId, "defaultModelSelection", value) }
          Picker("Workspace", selection: Binding(
            get: { entry?["defaultThreadEnvMode"]?.string ?? "" },
            set: { value in save(projectId, "defaultThreadEnvMode", value.isEmpty ? nil : .string(value)) })
          ) {
            Text("Environment default").tag("")
            Text("Project folder").tag("local")
            Text("New worktree").tag("worktree")
          }
        } header: {
          Text(project["workspaceRoot"]?.string ?? projectId).textSelection(.enabled)
        }
      }
      SettingsErrorRow(model: model)
    }
    .formStyle(.grouped)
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
    Form {
      Section {
        if let error = someValue(processes["error"])?["message"]?.string { Text(error).font(.caption).foregroundStyle(.secondary) }
        LabeledContent("Server process", value: processes["serverPid"]?.int.map(String.init) ?? "—")
        LabeledContent(
          "Child processes",
          value: "\(processes["processCount"]?.int ?? 0) · \(StorageSettingsView.bytes(processes["totalRssBytes"]?.number)) · \(Self.percent(processes["totalCpuPercent"]?.number))")
        ForEach(processes["processes"]?.array ?? [], id: \.self) { process in
          HStack {
            Text(process["command"]?.string ?? "").font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
              .padding(.leading, CGFloat(process["depth"]?.int ?? 0) * 12)
            Spacer()
            Text("\(process["pid"]?.int ?? 0) · \(Self.percent(process["cpuPercent"]?.number)) · \(StorageSettingsView.bytes(process["rssBytes"]?.number))")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        let buckets = history["buckets"]?.array ?? []
        LabeledContent(
          "Last hour peak",
          value: "\(Self.percent(buckets.compactMap { $0["maxCpuPercent"]?.number }.max())) CPU · \(StorageSettingsView.bytes(buckets.compactMap { $0["maxRssBytes"]?.number }.max())) memory")
      } header: {
        HStack {
          Text("Processes")
          Spacer()
          Button(loading ? "Loading…" : "Refresh") { Task { await load() } }.disabled(loading)
        }
      }
      Section("Traces") {
        if let error = someValue(traces["error"])?["message"]?.string { Text(error).font(.caption).foregroundStyle(.red) }
        LabeledContent("Spans", value: "\(traces["recordCount"]?.int ?? 0)")
        LabeledContent(
          "Failures · interruptions · slow",
          value: "\(traces["failureCount"]?.int ?? 0) · \(traces["interruptionCount"]?.int ?? 0) · \(traces["slowSpanCount"]?.int ?? 0)")
        ForEach((traces["commonFailures"]?.array ?? []).prefix(5), id: \.self) { failure in
          VStack(alignment: .leading) {
            Text("\(failure["name"]?.string ?? "") ×\(failure["count"]?.int ?? 0)").font(.caption.monospaced())
            Text(failure["cause"]?.string ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        ForEach((traces["latestWarningAndErrorLogs"]?.array ?? []).prefix(5), id: \.self) { log in
          Text("\(log["level"]?.string ?? "") \(log["message"]?.string ?? "")").font(.caption).lineLimit(2)
        }
        if let path = traces["traceFilePath"]?.string {
          Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
      }
      Section("OpenTelemetry export") {
        let traces = observability["otlpTracesUrl"]?.string ?? ""
        let metrics = observability["otlpMetricsUrl"]?.string ?? ""
        let logs = observability["otlpLogsUrl"]?.string ?? ""
        CommitTextField(title: "Traces URL", value: traces, prompt: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: $0, metrics: metrics, logs: logs))
        }
        CommitTextField(title: "Metrics URL", value: metrics, prompt: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: traces, metrics: $0, logs: logs))
        }
        CommitTextField(title: "Logs URL", value: logs, prompt: "Off") {
          await model.updateSettings(SettingsPatch.observability(traces: traces, metrics: metrics, logs: $0))
        }
      }
      SettingsErrorRow(model: model)
    }
    .formStyle(.grouped)
    .task { await load() }
  }

  static func percent(_ value: Double?) -> String { value.map { String(format: "%.1f%%", $0) } ?? "—" }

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

/// Settings → Providers → Models: favorites, hidden models and custom models.
struct ProviderModelsDisclosure: View {
  let model: AppModel
  let instanceId: String
  let driver: String
  @State private var newModel = ""

  var body: some View {
    let provider = model.config["providers"]?.array?.first { $0["instanceId"]?.string == instanceId } ?? .null
    let favorites = Set((model.serverSettings["favorites"]?.array ?? []).compactMap { favorite in
      favorite["provider"]?.string == instanceId ? favorite["model"]?.string : nil
    })
    let hidden = Set((model.serverSettings["providerModelPreferences"]?[instanceId]?["hiddenModels"]?.array ?? []).compactMap(\.string))
    let instance = model.serverSettings["providerInstances"]?[instanceId] ?? ["driver": .string(driver)]
    let custom = Set((instance["config"]?["customModels"]?.array ?? []).compactMap { $0.string ?? $0["slug"]?.string })
    DisclosureGroup("Models") {
      ForEach(provider["models"]?.array ?? [], id: \.self) { item in
        let slug = item["slug"]?.string ?? ""
        HStack {
          Text(item["name"]?.string ?? slug).foregroundStyle(hidden.contains(slug) ? .secondary : .primary)
          Spacer()
          if custom.contains(slug) {
            Button("Remove") { save(SettingsPatch.customModels(instance: instance, instanceId: instanceId, remove: slug)) }
          }
          Button { save(SettingsPatch.favorite(provider: instanceId, model: slug, !favorites.contains(slug))) } label: {
            Image(systemName: favorites.contains(slug) ? "star.fill" : "star")
          }
          .help(favorites.contains(slug) ? "Remove from favorites" : "Add to favorites")
          Button { save(SettingsPatch.hidden(provider: instanceId, model: slug, !hidden.contains(slug))) } label: {
            Image(systemName: hidden.contains(slug) ? "eye.slash" : "eye")
          }
          .help(hidden.contains(slug) ? "Show in the model picker" : "Hide from the model picker")
        }
        .buttonStyle(.borderless)
      }
      // Antigravity has no custom models (ProviderInstanceCard.tsx).
      if driver != "antigravity" {
        HStack {
          TextField("Custom model slug", text: $newModel).onSubmit(addCustom)
          Button("Add", action: addCustom).disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
    }
    .font(.callout)
  }

  private func addCustom() {
    let instance = model.serverSettings["providerInstances"]?[instanceId] ?? ["driver": .string(driver)]
    save(SettingsPatch.customModels(instance: instance, instanceId: instanceId, add: newModel))
    newModel = ""
  }

  private func save(_ payload: JSON) {
    Task {
      await model.updateSettings(payload)
      // Custom models reach the model list through the provider snapshot.
      if payload["providerInstanceMutation"] != nil { await model.reloadConfig() }
    }
  }
}
