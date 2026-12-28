import SwiftUI
import T3Core

/// Settings → Providers (ProviderSettingsPanel.tsx): the accounts beside the open one, then where usage
/// limits and short texts come from.
struct ProvidersSettingsView: View {
  let model: AppModel
  /// The project scope; empty edits the environment itself.
  let projectIds: [String]
  @State private var openId: String?
  @State private var refreshing = false
  @State private var updatingAll = false
  @State private var updating: Set<String> = []
  @State private var adding = false
  /// Below 768 the list lies above the details.
  @State private var narrow = false

  private var live: [JSON] { model.config["providers"]?.array ?? [] }
  private var readOnly: Bool { !SessionAccess.shared.allows("providers:manage", on: model) }
  private var limits: JSON? { model.config["managedPolicy"]?["limits"]?["providers"] }

  var body: some View {
    let rows = ProviderInstanceRow.rows(settings: model.serverSettings, live: live)
    // A provider that was open but is gone is not swapped for another account.
    let open = openId == nil ? rows.first : rows.first { $0.id == openId }
    if readOnly {
      WebCallout(
        "Limited permissions", icon: .info,
        description: "This session can view \(model.label)'s providers but can't change their settings.", variant: .info)
    }
    SettingsSection("Providers") {
      header
    } content: {
      card(rows, open: open).padding(-Theme.borderWidth)
    }
    .environment(\.settingsPlainCards, true)
    .settingsTarget("Providers")
    .onAppear { if Debug.settingsSheet("add-provider") { adding = true } }
    .webDialog(isPresented: $adding, width: 768) {
      AddProviderDialog(model: model) { openId = $0 }
    }
    UsageProvidersSection(model: model, readOnly: readOnly)
    // The server drops text generators under a provider allow-list.
    if limits?["allowedDrivers"]?.array == nil { TextGeneratorsSection(model: model, readOnly: readOnly) }
    ProvidersAdvancedSection(model: model, readOnly: readOnly)
  }

  @ViewBuilder private var header: some View {
    if refreshing {
      Text("Checking…").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    } else if let checked = live.compactMap({ $0["checkedAt"]?.string }).max() {
      TimelineView(.everyMinute) { context in
        if let relative = ProviderStatus.relative(checked, now: context.date) {
          Text("Checked \(relative)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        }
      }
    }
    Button { Task { await refresh() } } label: { WebRefreshIcon(refreshing: refreshing) }
      .buttonStyle(.web(.ghostMuted, size: .iconXs))
      .accessibilityLabel("Refresh provider status")
      .webTooltip("Refresh provider status", describes: false)
      .disabled(refreshing || !SessionAccess.shared.allows("orchestration:read", on: model))
    let candidates = readOnly ? [] : ProviderStatus.updateAllCandidates(live)
    if !candidates.isEmpty || updatingAll {
      WebButton(updatingAll ? "Updating…" : "Update all", variant: .ghostMuted, size: .xs) { Task { await updateAll(candidates) } }
        .disabled(updatingAll)
        .webTooltip("\(model.label): " + candidates.map { Self.driverName($0) }.joined(separator: ", "))
    }
    if !readOnly, limits?["allowedDrivers"]?.array?.isEmpty != true {
      WebButton("Add provider", icon: .plus, variant: .outline, size: .xs) { adding = true }
    }
  }

  private func card(_ rows: [ProviderInstanceRow], open: ProviderInstanceRow?) -> some View {
    let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
    return layout {
      if !rows.isEmpty {
        Group {
          if narrow {
            WebScrollArea(.horizontal, fade: true) { list(rows, open: open).fixedSize() }
          } else {
            WebScrollArea(fade: true) { list(rows, open: open) }.frame(width: Zoom.px(239))
          }
        }
        .overlay(alignment: narrow ? .bottom : .trailing) {
          Theme.border.opacity(0.6)
            .frame(width: narrow ? nil : Theme.borderWidth, height: narrow ? Theme.borderWidth : nil)
            .offset(x: narrow ? 0 : Theme.borderWidth)
        }
        .padding(narrow ? .bottom : .trailing, Theme.borderWidth)
      }
      if let open {
        let detail = ProviderDetailView(
          model: model, row: open, projectIds: projectIds, readOnly: readOnly, dispatching: updating.contains(open.id),
          runUpdate: { target in Task { await runUpdate(open, target: target) } }, removed: { if openId == open.id { openId = nil } }
        )
        .id(open.id)
        if narrow { detail } else { WebScrollArea(fade: true) { detail }.id(open.id) }
      } else {
        Text(rows.isEmpty ? "No providers yet. Add one to start working with an agent." : "This provider is no longer available on this device.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(24))
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(Theme.borderWidth)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .modifier(ProviderCardHeight(fixed: !narrow))
    .clipShape(rounded(Theme.Radius.xl2))
    .webCard()
    .onGeometryChange(for: Bool.self) { $0.size.width < Zoom.px(768) } action: { narrow = $0 }
  }

  private func list(_ rows: [ProviderInstanceRow], open: ProviderInstanceRow?) -> some View {
    let layout = narrow ? AnyLayout(HStackLayout(spacing: Zoom.px(2))) : AnyLayout(VStackLayout(spacing: Zoom.px(2)))
    return layout {
      ForEach(rows) { row in
        ProviderListRow(
          row: row, enablement: .init(model: model, row: row, projectIds: projectIds), selected: row.id == open?.id,
          dispatching: updating.contains(row.id)
        ) { openId = row.id }
        .frame(width: narrow ? Zoom.px(224) : nil)
      }
    }
    .padding(Zoom.px(6))
    .accessibilityElement(children: .contain).accessibilityLabel("Providers")
  }

  static func driverName(_ provider: JSON) -> String {
    let driver = provider["driver"]?.string ?? ""
    return ProviderDriver.label(driver) ?? driver
  }

  private func refresh() async {
    refreshing = true
    await model.settingsCall(
      "server.refreshProviders", ["refreshModels": true, "reloadSecrets": true], failure: "Could not refresh providers",
      fallback: "The environment did not answer.")
    refreshing = false
  }

  private func runUpdate(_ row: ProviderInstanceRow, target: String?) async {
    guard !readOnly, updating.insert(row.id).inserted, !ProviderStatus.updateActive(row.live) else { return }
    var input: [String: JSON] = ["provider": .string(row.driver), "instanceId": .string(row.id)]
    input["targetVersion"] = target.map(JSON.string)
    do { _ = try await model.setupCall("server.updateProvider", .object(input)) } catch {
      WebToasts.show(
        .error, "Could not update \(ProviderDriver.label(row.driver) ?? row.driver)",
        description: setupErrorMessage(error, fallback: "The provider update command could not be started."), stacked: true)
    }
    updating.remove(row.id)
  }

  /// Why an update did not go through.
  private func updateProblem(_ candidate: JSON) async -> String? {
    do {
      let input: JSON = ["provider": candidate["driver"] ?? .null, "instanceId": candidate["instanceId"] ?? .null]
      let result = try await model.setupCall("server.updateProvider", input)
      let state = result["providers"]?.array?.first { $0["instanceId"] == candidate["instanceId"] }?["updateState"]
      guard ["failed", "unchanged"].contains(state?["status"]?.string ?? "") else { return nil }
      return "\(Self.driverName(candidate)): \(state?["message"]?.string ?? "Update failed.")"
    } catch {
      return "\(Self.driverName(candidate)): \(setupErrorMessage(error, fallback: "Update failed."))"
    }
  }

  private func updateAll(_ candidates: [JSON]) async {
    updatingAll = true
    let runs = candidates.map { candidate in Task { await updateProblem(candidate) } }
    var problems: [String] = []
    for run in runs { if let problem = await run.value { problems.append(problem) } }
    let done = candidates.count - problems.count
    updatingAll = false
    if problems.isEmpty {
      WebToasts.show(
        .success, done == 1 ? "Provider updated" : "\(done) providers updated",
        description: "New sessions will use the updated \(done == 1 ? "provider" : "providers").", stacked: true)
    } else {
      let title = done > 0 ? "\(problems.count) of \(done + problems.count) provider updates failed"
        : problems.count == 1 ? "Provider update failed" : "Provider updates failed"
      WebToasts.show(.error, title, description: problems.joined(separator: "\n"), stacked: true)
    }
  }
}

/// `h-[min(48rem,calc(100dvh-16.5rem))] min-h-[28rem]`: the page shows 142 less than the window.
private struct ProviderCardHeight: ViewModifier {
  let fixed: Bool

  func body(content: Content) -> some View {
    if fixed {
      content.containerRelativeFrame(.vertical, alignment: .topLeading) { height, _ in
        min(Zoom.px(768), max(Zoom.px(448), height - Zoom.px(122)))
      }
    } else {
      content
    }
  }
}

/// Whether an instance runs, for the selected project where there is one (`resolveProviderInstanceEnablement`).
@MainActor struct ProviderEnablement {
  let projectScoped: Bool
  let overridden: Bool
  let mixed: Bool
  /// What the switch shows.
  let switchedOn: Bool
  /// On in some of a project's checkouts still runs there, so its status shows.
  var enabled: Bool { switchedOn || mixed }

  init(model: AppModel, row: ProviderInstanceRow, projectIds: [String]) {
    projectScoped = !projectIds.isEmpty && model.capabilities["projectProviderInstanceOverrides"]?.bool == true
    let own = projectScoped ? projectIds.map {
      model.serverSettings["projectSettingsOverrides"]?[$0]?["providerInstances"]?[row.id]?["enabled"]?.bool
    } : []
    let values = Set(own.map { $0 ?? row.enabled })
    overridden = own.contains { $0 != nil }
    mixed = values.count > 1
    switchedOn = mixed ? false : values.first ?? row.enabled
  }
}

/// ProviderInstanceRow.tsx: the mark, name and version over the account's state.
private struct ProviderListRow: View {
  let row: ProviderInstanceRow
  let enablement: ProviderEnablement
  let selected: Bool
  let dispatching: Bool
  let select: () -> Void

  var body: some View {
    let enabled = enablement.enabled
    let summary = ProviderStatus.summary(row.live, enabled: enabled)
    let version = ProviderStatus.version(row.live, enabled: enabled, dispatching: dispatching)
    // Next to a green dot, the plan alone says it is signed in.
    let state = version.progress ?? summary.account ?? summary.headline
    Button(action: select) {
      HStack(spacing: Zoom.px(8)) {
        ProviderInstanceMark(row: row).frame(width: Zoom.px(32)).opacity(enabled ? 1 : 0.5)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: Zoom.px(8)) {
            Text(row.name).textStyle(.sm, .medium).foregroundStyle(enabled ? Theme.foreground : Theme.mutedForeground).lineLimit(1)
            if let label = ProviderStatus.installedVersion(row.live) {
              Text(label).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).lineLimit(1)
                .frame(maxWidth: Zoom.px(96), alignment: .leading).fixedSize()
                .padding(.top, Zoom.px(1))
            }
            if let notice = version.problem ?? version.advisory?.title {
              let warns = version.problem != nil || version.isIncompatible
              Icon(version.problem == nil && version.advisory?.checkFailed == true ? .info : .circleArrowUp, size: 14)
                .foregroundStyle(warns ? Theme.warning : Theme.mutedForeground).accessibilityLabel(notice)
            }
          }
          HStack(spacing: Zoom.px(6)) {
            Circle().fill(ProviderStatus.tone(row.live, enabled: enabled)).frame(width: Zoom.px(6), height: Zoom.px(6))
            Text(state).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .contentShape(rounded(Theme.Radius.lg))
    }
    .buttonStyle(ProviderListRowStyle(selected: selected))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct ProviderListRowStyle: ButtonStyle {
  let selected: Bool
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(Theme.foreground.opacity(selected ? 0.08 : hovering ? 0.04 : 0), in: rounded(Theme.Radius.lg))
      .onHover { hovering = $0 }
      .webPointer()
  }
}

/// How the environment keeps its providers current.
private struct ProvidersAdvancedSection: View {
  let model: AppModel
  let readOnly: Bool

  var body: some View {
    let settings = model.serverSettings
    let locked = !SessionAccess.shared.allows("settings:write", on: model)
    let seconds = SettingsPatch.intervalSeconds(settings, "providerHealthRefreshInterval")
    let preset = SettingsPatch.presetSeconds(settings, "providerHealthRefreshInterval")
    SettingsSection("Advanced") {
      SettingsRow(
        "Automatically update provider CLIs",
        description: "Install newer provider CLIs when no agent is working. Needs provider update checks; pinned or manually installed CLIs are left alone."
      ) {
        WebSwitch(
          isOn: Binding(
            get: { settings["autoUpdateProviders"]?.bool ?? false },
            set: { on in Task { await model.saveSettings(SettingsPatch.set("autoUpdateProviders", .bool(on))) } }),
          label: "Automatically update provider CLIs"
        )
        .disabled(readOnly)
      }
      SettingsRow(
        "Provider health check interval", description: "Refresh provider status, versions, and models in the background. Set to 0 to disable.",
        reset: seconds == preset || locked ? nil : {
          Task { await model.saveSettings(SettingsPatch.providerHealthInterval(seconds: preset)) }
        }
      ) {
        IntervalSecondsField(label: "Provider health check interval in seconds", seconds: seconds) { seconds in
          Task { await model.saveSettings(SettingsPatch.providerHealthInterval(seconds: seconds)) }
        }
        .disabled(locked)
      }
      .titleAccessory(
        WebButton(icon: .info, label: "Background policy details", variant: .ghostMuted, size: .iconMicro, iconSize: 14) {}
          .webTooltip(
            "This interval is configured here, then the shared Background activity policy decides whether provider probes may run when the timer fires. Custom intervals appear as Advanced in Maintenance settings."
          ))
      CompactIdleThreadsRow(model: model)
    }
  }
}

/// `IntervalSecondsField`: saved once typing or stepping stops.
struct IntervalSecondsField: View {
  let label: String
  let seconds: Int
  let commit: (Int) -> Void
  @State private var draft: Int?

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      WebNumberField(label, value: Binding(get: { draft ?? seconds }, set: { draft = $0 }), in: 0...86_400, step: 30, size: .sm)
        .frame(width: Zoom.px(128))
      Text((draft ?? seconds) == 1 ? "second" : "seconds").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    }
    .task(id: draft) {
      guard let draft, draft != seconds, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
      commit(draft)
    }
    .onChange(of: seconds) { draft = nil }
  }
}

/// When an idle Claude thread is compacted. A server from before modes has only the on/off switch.
private struct CompactIdleThreadsRow: View {
  let model: AppModel

  var body: some View {
    let settings = model.serverSettings
    let mode = SettingsPatch.idleCompactionMode(settings)
    let save = { (mode: String) in
      _ = Task { await model.saveSettings(SettingsPatch.idleCompaction(mode, settings: settings)) }
    }
    SettingsRow(
      "Compact idle threads",
      description: "When to compact an idle Claude thread over 200,000 tokens: after you return, just before its prompt cache expires, or never. Each Claude provider can override this.",
      reset: mode == "onReturn" ? nil : { save("onReturn") }
    ) {
      WebSelect(
        "Compact idle threads", selection: Binding(get: { mode }, set: { save($0) }),
        options: [
          WebOption("onReturn", "When you return"), WebOption("beforeCacheExpires", "Before the cache expires (beta)"),
          WebOption("off", "Never", disabled: !SettingsPatch.hasIdleCompactionModes(settings)),
        ], size: .sm, fill: true, align: .end
      )
      .frame(width: Zoom.px(224))
    }
    .settingsLock(SessionAccess.shared.allows("settings:write", on: model) ? nil : "This connection lacks permission to change settings on \(model.label).")
  }
}
