import SwiftUI
import T3Core

/// DeviceSourcesSettings.tsx: every source the selected environments can open, one row each.
struct DeviceSourcesSection: View {
  let scope: SettingsScope
  let states: [String: JSON]
  @State private var editing: Editing?
  @State private var busy = false
  @State private var testing: Set<String> = []

  /// The host in the open dialog.
  struct Editing: Identifiable {
    let host: JSON
    var isNew = false
    /// The environments a save reaches, for a host that differs between them; nil is all of them.
    var only: Set<String>?
    var id: String { host.hostId }
  }

  fileprivate struct Status {
    enum Tone { case pending, warning, error }
    let tone: Tone
    var label: String
    var detail: String?
    var action: (title: String, run: () -> Void)?
  }

  /// A source on one environment whose devices are on.
  fileprivate struct Place: Identifiable {
    let id: String
    let label: String
    let added: Bool
    var status: Status?
    /// Unknown until the environment has reached the source.
    var platforms: [JSON]?
  }

  private struct Row: Identifiable {
    let id: String
    let title: String
    var kind: String?
    let description: String
    let places: [Place]
    /// One machine or account that every environment reaches the same way.
    var shared = true
    var host: JSON?
    var only: Set<String>?
    var editable = true
  }

  private var models: [AppModel] { scope.models }
  private var active: [AppModel] { models.filter { $0.serverSettings["enableDeviceSupport"]?.bool == true } }
  private var disabled: Bool {
    scope.project != nil || busy || models.isEmpty || !models.contains { SessionAccess.shared.allows("settings:write", on: $0) }
  }
  private var supportsExpo: Bool { states[scope.model.key]?["supportsEasHosts"]?.bool == true }
  private var supportsSimlock: Bool { states[scope.model.key]?["supportsSimlockHosts"]?.bool == true }
  /// A policy that fixes the pools refuses any save there.
  private var simlockModels: [AppModel] { models.filter { $0.managedReason("simlockDeviceHosts") == nil } }

  private func hosts(_ key: String, _ model: AppModel) -> [JSON] { model.serverSettings[key]?.array ?? [] }

  var body: some View {
    SettingsSection("Device sources") {
      WebMenu(align: .end) {
        WebMenuItem("Machine over SSH") { add(["kind": "ssh", "id": .string(UUID().uuidString.lowercased())]) }
        if supportsExpo { WebMenuItem("Expo Simulators") { add(DeviceSources.newExpo(id: UUID().uuidString.lowercased())) } }
        if supportsSimlock, !simlockModels.isEmpty {
          WebMenuItem("Simlock pool") { add(DeviceSources.newSimlock(id: UUID().uuidString.lowercased())) }
        }
      } label: {
        WebButtonLabel(title: "Add source", icon: .plus, trailingIcon: .chevronDown, variant: .outline, size: .sm)
      }
      .buttonStyle(.web(.outline, size: .sm)).disabled(disabled || editing != nil)
    } content: {
      if scope.project != nil {
        Text("Environment-wide setting. Select All projects to change it.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
      }
      ForEach(rows) { row($0) }
    }
    .settingsTarget("Device sources")
    .webDialog(item: $editing, closable: !busy) { editing in
      switch editing.host.hostKind {
      case "eas": ExpoHostDialog(model: checkModel(editing), host: editing.host, isNew: editing.isNew, removed: removed(editing), busy: busy) { save($0, editing) }
      case "simlock": SimlockHostDialog(models: simlockModels, label: scope.state.label, host: editing.host, isNew: editing.isNew, busy: busy, save: saveSimlock)
      default: SshHostDialog(models: models, label: scope.state.label, host: editing.host, isNew: editing.isNew, removed: removed(editing), busy: busy) { save($0, editing) }
      }
    }
    .onAppear {
      if Debug.settingsSheet("device-host") { add(["kind": "ssh", "id": .string(UUID().uuidString.lowercased())]) }
      if Debug.settingsSheet("expo-host") { add(DeviceSources.newExpo(id: UUID().uuidString.lowercased())) }
      if Debug.settingsSheet("simlock-host") { add(DeviceSources.newSimlock(id: UUID().uuidString.lowercased())) }
    }
  }

  private func add(_ host: JSON) { editing = Editing(host: host, isNew: true) }

  // MARK: Rows

  private var rows: [Row] {
    let local = Row(
      id: "local", title: "Local simulators",
      description: models.count > 1
        ? "Simulators and emulators installed on each environment's own machine." : "Simulators and emulators installed on this environment's machine.",
      places: active.map { model in
        let host = states[model.key].map(DeviceSources.hosts)?.first { $0.hostKind == "local" }
        var status = status(model, host?.hostId ?? "")
        if status?.tone == .error { status?.action = ("Refresh", { refresh(model, DeviceSources.list()) }) }
        return place(model, status: status, platforms: host?["platforms"]?.array)
      }, shared: false)
    let grouped = DeviceSources.group(models.map { ($0.key, hosts("deviceHosts", $0)) })
    // Hosts that cannot be matched across environments stay one row per environment.
    let groups = grouped ?? models.flatMap { model in
      hosts("deviceHosts", model).map { DeviceSources.Group(host: $0, members: [(model.key, $0)]) }
    }
    let ssh = groups.map { group in
      Row(
        id: "ssh:\(group.host.hostId):\(group.members.map(\.environment).joined(separator: ","))", title: group.host["label"]?.string ?? "", kind: "SSH",
        description: group.host["target"]?.string ?? "",
        places: active.map { model in
          guard let held = group.members.first(where: { $0.environment == model.key })?.host else { return missing(model) }
          var status = testing.contains(held.hostId) ? Status(tone: .pending, label: "Testing connection") : status(model, held.hostId)
          if status?.tone == .error, states[model.key]?["supportsHostRetry"]?.bool == true {
            status?.label = "Can't connect"
            status?.action = ("Retry", { refresh(model, DeviceSources.list(retry: held.hostId)) })
          }
          return place(model, status: status, platforms: platforms(model, held.hostId))
        }, host: group.host, only: grouped == nil ? Set(group.members.map(\.environment)) : nil)
    }
    return [local] + ssh
      + (supportsExpo ? shared("easDeviceHosts", "Expo") { (DeviceSources.expoLimits($0), true) } : [])
      + (supportsSimlock
        ? shared("simlockDeviceHosts", "Simlock") { host in
          let gateway = (host["gatewayUrl"]?.string ?? "").replacing(/^https?:\/\//, with: "")
          return ("\(gateway) · \(DeviceSources.simlockLimits(host))", simlockModels.contains { hosts("simlockDeviceHosts", $0).contains { $0.hostId == host.hostId } })
        } : [])
  }

  /// Expo and Simlock hosts have one id everywhere.
  private func shared(_ key: String, _ kind: String, _ about: (JSON) -> (description: String, editable: Bool)) -> [Row] {
    var seen: Set<String> = []
    return models.flatMap { hosts(key, $0) }.filter { seen.insert($0.hostId).inserted }.map { host in
      let about = about(host)
      return Row(
        id: "\(kind):\(host.hostId)", title: host["label"]?.string ?? "", kind: kind, description: about.description,
        places: active.map { model in
          guard hosts(key, model).contains(where: { $0.hostId == host.hostId }) else { return missing(model) }
          return place(model, status: status(model, host.hostId), platforms: platforms(model, host.hostId))
        }, host: host, editable: about.editable)
    }
  }

  private func missing(_ model: AppModel) -> Place { Place(id: model.key, label: scope.state.label(model), added: false) }
  private func place(_ model: AppModel, status: Status?, platforms: [JSON]?) -> Place {
    Place(id: model.key, label: scope.state.label(model), added: true, status: status, platforms: platforms)
  }
  private func platforms(_ model: AppModel, _ host: String) -> [JSON]? {
    states[model.key].map(DeviceSources.hosts)?.first { $0.hostId == host }?["platforms"]?.array
  }

  /// `hostStatus`: what a host is doing when it is not simply working.
  private func status(_ model: AppModel, _ host: String) -> Status? {
    guard let state = states[model.key] else { return Status(tone: .pending, label: "Loading") }
    let status = state["hostStatuses"]?[host]
    let detail = status?["detail"]?.string
    switch status?["status"]?.string {
    case "ready":
      let incomplete = DeviceSources.incomplete(status)
      guard let first = incomplete.first else { return nil }
      return Status(
        tone: .warning,
        label: incomplete.count > 1 ? "Device list may be incomplete" : first == "ios" ? "iOS list may be incomplete" : "Android list may be incomplete",
        detail: detail)
    case "installing", "starting": return Status(tone: .pending, label: "Starting", detail: detail)
    case "failed": return Status(tone: .error, label: "Failed", detail: detail)
    default: return nil
    }
  }

  private func row(_ row: Row) -> some View {
    let several = row.places.count > 1
    let issues = row.places.compactMap { place in place.status.map { (place, $0) } }
    let pending = issues.first { $0.1.tone == .pending }?.1
    return HStack(spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(6)) {
          Text(row.title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          if let kind = row.kind {
            Text(kind.uppercased()).textStyle(.xs3).kerning(Zoom.px(0.25)).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(4) + Theme.borderWidth).padding(.vertical, Theme.borderWidth)
              .overlay { rounded(Zoom.px(4)).strokeBorder(Theme.border, lineWidth: Theme.borderWidth) }.fixedSize()
          }
        }
        Text(row.description).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        ForEach(issues.filter { $0.1.tone != .pending }, id: \.0.id) { place, status in
          DeviceSourceProblem(
            text: (several ? "\(place.label): " : "") + (status.tone == .error && !several ? status.detail ?? status.label : status.label),
            detail: several || status.tone == .warning ? status.detail : nil, isError: status.tone == .error, action: status.action
          )
          .padding(.top, Zoom.px(4))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let pending {
        HStack(spacing: Zoom.px(6)) {
          WebSpinner(size: 12)
          Text(pending.label).textStyle(.xs)
        }
        .foregroundStyle(Theme.mutedForeground).fixedSize()
      } else {
        HStack(spacing: Zoom.px(2)) {
          ForEach(["ios", "android"], id: \.self) { DevicePlatformIcon(platform: $0, title: row.title, places: row.places, shared: row.shared) }
        }
      }
      if let host = row.host, row.editable {
        HStack(spacing: Zoom.px(4)) {
          WebButton("Edit", variant: .outline, size: .sm) { editing = Editing(host: host, only: row.only) }.disabled(disabled)
          WebMenu(align: .end) {
            if row.kind == "SSH" { WebMenuItem("Test connection") { test(host, row.id) } }
            WebMenuItem("Remove", role: .destructive) { Task { await remove(host) } }
          } label: {
            WebButtonLabel(icon: .moreVertical, variant: .ghostMuted, size: .iconSm)
          }
          .buttonStyle(.web(.ghostMuted, size: .iconSm)).accessibilityLabel("More").disabled(disabled)
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  // MARK: Changes

  private func refresh(_ model: AppModel, _ payload: JSON) { Task { _ = try? await model.setupCall("device.list", payload) } }

  /// Writes one list for each environment and names those it could not change.
  private func write(_ key: String, _ failure: String, _ changes: [(AppModel, [JSON])]) async -> Bool {
    let denied = changes.map(\.0).filter { !SessionAccess.shared.allows("settings:write", on: $0) }.map(scope.state.label)
    if !denied.isEmpty {
      WebToasts.show(.error, failure, description: "This connection cannot change settings on \(denied.joined(separator: ", ")).")
      return false
    }
    busy = true
    var failed: [String] = []
    for (model, hosts) in changes where !(await model.updateSettings(SettingsPatch.set(key, .array(hosts)))) {
      failed.append("\(scope.state.label(model)): \(model.actionError ?? "Could not save settings")")
      model.actionError = nil
    }
    busy = false
    if !failed.isEmpty { WebToasts.show(.error, failure, description: failed.joined(separator: "\n")) }
    return failed.isEmpty
  }

  private func save(_ host: JSON, _ editing: Editing) {
    Task {
      let saved: Bool
      if host.hostKind == "eas" {
        // A saved token arrives redacted, and one environment's says nothing about another's.
        let keeps = !editing.isNew && host["accessToken"] == editing.host["accessToken"]
        saved = await write(
          "easDeviceHosts", "Expo host not saved everywhere",
          models.map { ($0, DeviceSources.upsert(hosts("easDeviceHosts", $0), host, keeping: keeps ? "accessToken" : nil)) })
      } else {
        saved = await writeSsh("Device host not saved everywhere", models.filter { editing.only?.contains($0.key) != false }) { hosts throws(DeviceSources.Problem) in
          try DeviceSources.update(hosts, host, edited: editing.isNew ? nil : editing.host)
        }
      }
      if saved { self.editing = nil }
    }
  }

  private func writeSsh(_ failure: String, _ models: [AppModel], _ change: ([JSON]) throws(DeviceSources.Problem) -> [JSON]) async -> Bool {
    do throws(DeviceSources.Problem) {
      var changes: [(AppModel, [JSON])] = []
      for model in models { changes.append((model, try change(hosts("deviceHosts", model)))) }
      return await write("deviceHosts", failure, changes)
    } catch {
      WebToasts.show(.error, "Device host not saved", description: error.message)
      return false
    }
  }

  /// Every environment's list, with its own token.
  private func saveSimlock(_ host: JSON, _ tokens: [String: JSON]) {
    Task {
      let changes = simlockModels.map { ($0, DeviceSources.upsert(hosts("simlockDeviceHosts", $0), host.setting("agentToken", tokens[$0.key] ?? ""))) }
      if await write("simlockDeviceHosts", "Simlock host not saved everywhere", changes) { editing = nil }
    }
  }

  private func remove(_ host: JSON) async {
    switch host.hostKind {
    case "eas":
      _ = await write("easDeviceHosts", "Expo host not removed everywhere", models.map { ($0, DeviceSources.remove(hosts("easDeviceHosts", $0), host)) })
    case "simlock":
      let holders = simlockModels.filter { hosts("simlockDeviceHosts", $0).contains { $0.hostId == host.hostId } }
      _ = await write("simlockDeviceHosts", "Simlock host not removed everywhere", holders.map { ($0, DeviceSources.remove(hosts("simlockDeviceHosts", $0), host)) })
    default:
      let holders = Set(rows.first { $0.host == host }?.places.filter(\.added).map(\.id) ?? [])
      let group = DeviceSources.group(models.map { ($0.key, hosts("deviceHosts", $0)) })?.first { $0.host == host }
      let keys = group.map { Set($0.members.map(\.environment)) } ?? holders
      _ = await writeSsh("Device host not removed everywhere", models.filter { keys.contains($0.key) }) { hosts throws(DeviceSources.Problem) in
        try DeviceSources.update(hosts, host, remove: true)
      }
    }
  }

  private func removed(_ editing: Editing) -> Bool {
    guard !editing.isNew else { return false }
    let models = models.filter { editing.only?.contains($0.key) != false }
    if editing.host.hostKind == "eas" { return !models.isEmpty && !models.contains { hosts("easDeviceHosts", $0).contains { $0.hostId == editing.host.hostId } } }
    return DeviceSources.isRemoved(editing.host, from: models.map { hosts("deviceHosts", $0) })
  }

  /// Where the Expo account is checked: an environment that holds the host.
  private func checkModel(_ editing: Editing) -> AppModel {
    let holders = editing.isNew ? [] : models.filter { hosts("easDeviceHosts", $0).contains { $0.hostId == editing.host.hostId } }
    return holders.first { $0 === scope.model } ?? holders.first ?? scope.model
  }

  private func test(_ host: JSON, _ row: String) {
    let ids = Set(models.flatMap { hosts("deviceHosts", $0) }.filter { DeviceSources.isSame($0, host) }.map(\.hostId))
    testing.formUnion(ids)
    Task {
      var failed: [String] = []
      for (label, check) in await DeviceHostCheck.run(host, on: models, label: scope.state.label, report: { _, _ in }) {
        if case .failed(let error) = check { failed.append("\(label): \(error)") }
      }
      testing.subtract(ids)
      let name = host["label"]?.string ?? ""
      if failed.isEmpty {
        WebToasts.show(.success, "\(name): connection checks passed", description: "Connected or already available locally on each selected environment.")
      } else {
        WebToasts.show(.error, "\(name): \(failed.count) of \(models.count) environments failed", description: failed.joined(separator: "\n"))
      }
    }
  }
}

private struct DeviceSourceProblem: View {
  let text: String
  let detail: String?
  let isError: Bool
  let action: (title: String, run: () -> Void)?
  @State private var open = false

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Text(text).textStyle(.xs)
      if let detail {
        Button("Details") { open.toggle() }.buttonStyle(.webInline())
          .webPopover(isPresented: $open, align: .start, width: 384, padding: .compact) {
            Text(detail).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
          }
      }
      if let action { Button(action.title, action: action.run).buttonStyle(.webInline()) }
    }
    .foregroundStyle(isError ? Theme.destructive : Theme.warning)
  }
}

/// `PlatformIcon`: solid where the source offers the platform, muted where not. Its card says where.
private struct DevicePlatformIcon: View {
  let platform: String
  let title: String
  let places: [DeviceSourcesSection.Place]
  let shared: Bool
  @State private var hovering = false

  private func answer(_ place: DeviceSourcesSection.Place) -> JSON? { place.platforms?.first { $0["platform"]?.string == platform } }
  private func has(_ place: DeviceSourcesSection.Place) -> Bool { answer(place)?["available"]?.bool == true }

  var body: some View {
    let known = places.filter { $0.added && $0.platforms != nil }
    if known.contains(where: { answer($0) != nil }) {
      let count = known.count(where: has)
      let label = platform == "ios" ? "iOS" : "Android"
      BrandIcon(platform == "ios" ? .apple : .android, size: 14).offset(y: platform == "ios" ? -Theme.borderWidth : 0)
        .foregroundStyle(count > 0 ? Theme.foreground : Theme.mutedForeground.opacity(0.45))
        .frame(width: Zoom.px(24), height: Zoom.px(24))
        .background(hovering ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
        .overlay(alignment: .topTrailing) {
          if count > 0, count < known.count {
            Circle().fill(Theme.warning).frame(width: Zoom.px(6), height: Zoom.px(6))
              .background { Circle().fill(Theme.background).padding(-Zoom.px(2)) }.padding(Zoom.px(2))
          }
        }
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .accessibilityElement().accessibilityLabel("\(title): \(label) \(count > 0 ? "available" : "not available")")
        .webHoverCard(side: .top, align: .end, offset: 4, delay: 0.15, closeDelay: 0.1) {
          card(known, label, count).frame(width: Zoom.px(256), alignment: .leading)
        }
    }
  }

  @ViewBuilder private func card(_ known: [DeviceSourcesSection.Place], _ label: String, _ count: Int) -> some View {
    let several = places.count > 1
    let uniform = Set(known.map { "\(has($0)) \(answer($0)?["reason"]?.string ?? "")" }).count == 1
    let reason = known.lazy.compactMap { answer($0)?["reason"]?.string }.first
    VStack(alignment: .leading, spacing: 0) {
      Text(count == 0 ? "\(label) not available" : count < known.count ? "\(label) available on some" : "\(label) available").textStyle(.sm, .medium)
      if shared {
        if uniform, count == 0, let reason { note(reason) }
        if several {
          VStack(alignment: .leading, spacing: Zoom.px(6)) {
            if uniform {
              list("Connected", places.filter(\.added))
            } else {
              list("Available", known.filter(has))
              list("Not available", known.filter { !has($0) }, reasons: true)
            }
            list("Not added", places.filter { !$0.added })
          }
          .padding(.top, Zoom.px(8))
        }
      } else if several {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Zoom.px(16), verticalSpacing: Zoom.px(4)) {
          ForEach(known) { place in
            GridRow {
              Text(place.label).foregroundStyle(Theme.mutedForeground)
              Text(has(place) ? "Available" : answer(place)?["reason"]?.string ?? "Not available")
                .foregroundStyle(has(place) ? Theme.popoverForeground : Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .textStyle(.xs).padding(.top, Zoom.px(8))
      } else if count == 0 {
        note(reason ?? "Not set up on this machine.")
      }
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(4))
  }

  @ViewBuilder private func list(_ heading: String, _ places: [DeviceSourcesSection.Place], reasons: Bool = false) -> some View {
    if !places.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        Text(heading).foregroundStyle(Theme.mutedForeground)
        ForEach(places) { place in
          Text(place.label).lineLimit(1)
          if reasons, let reason = answer(place)?["reason"]?.string { Text(reason).foregroundStyle(Theme.mutedForeground) }
        }
      }
      .textStyle(.xs)
    }
  }
}
