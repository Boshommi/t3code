import SwiftUI
import T3Core
import T3Net

/// ThreadDetailsMachineLoad.tsx: the machine's CPU, memory and disk. Read when shown, when the app
/// comes forward, when the server's warnings change and when pointed at; never on a timer.
struct MachineLoadSection: View {
  let app: AppModel
  @Environment(\.rpcConnection) private var connection
  @State private var resources: HostResources?
  @State private var reads = 0

  private typealias Tone = DetailsUsageRow<AnyView>.Tone

  private struct Trigger: Equatable {
    let connection: ObjectIdentifier?
    let levels: [HostPressure.Kind: HostPressure.Level]?
    let reads: Int
  }

  private struct Row {
    let label, value: String
    let fill: Double?
    let tone: Tone
    let tooltip: AnyView
  }

  var body: some View {
    Group {
      if let resources {
        let rows = rows(resources)
        let (labels, values) = (rows.map(\.label), rows.map(\.value))
        DetailsSection {
          ForEach(rows, id: \.label) { row in
            DetailsUsageRow(label: row.label, fill: row.fill, tone: row.tone, value: row.value, labels: labels, values: values) { row.tooltip }
          }
        }
        .onHover { if $0 { reads += 1 } }
      } else {
        Color.clear.frame(height: 0)
      }
    }
    .task(id: Trigger(connection: connection.map(ObjectIdentifier.init), levels: app.hostPressure?.levels, reads: reads)) {
      guard let connection else { return }
      if let next = try? await connection.call("server.getHostResources", payload: [:]) { resources = HostResources(next) }
    }
    .onChange(of: connection.map(ObjectIdentifier.init)) { resources = nil }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reads += 1 }
  }

  private func rows(_ resources: HostResources) -> [Row] {
    let note = { (text: String) in AnyView(Text(text).foregroundStyle(Theme.foreground)) }
    let percent = resources.cpu.map { (min(1, max(0, $0)) * 100).rounded() }
    let memory = resources.memory
    var rows = [
      Row(
        label: "CPU", value: percent.map { "\(Int($0))%" } ?? "Unavailable", fill: percent, tone: tone(.cpu),
        tooltip: note(
          tone(.cpu) == .normal ? "\(resources.cpuCount) CPU\(resources.cpuCount == 1 ? "" : "s")" : "Some tasks are waiting for a free CPU.")),
      Row(
        label: "Memory", value: Self.used(memory), fill: memory.total > 0 ? Double(memory.percent) : nil, tone: tone(.memory),
        tooltip: note(
          tone(.memory) == .normal ? "\(Bytes.format(memory.free)) available" : "Agents keep waiting while the system frees up memory.")),
    ]
    if let storage = resources.storage {
      rows.append(
        Row(
          label: "Disk", value: Self.used(storage), fill: Double(storage.percent), tone: tone(.disk),
          tooltip: AnyView(DiskTooltip(resources: resources, storage: storage, level: app.hostPressure?[.disk] ?? .none))))
    }
    if tone(.io) != .normal {
      rows.append(
        Row(
          label: "Disk I/O", value: tone(.io) == .error ? "High wait time" : "Elevated wait time", fill: nil, tone: tone(.io),
          tooltip: note("Some tasks are waiting for disk reads or writes.")))
    }
    return rows
  }

  static func used(_ usage: HostResources.Usage) -> String { "\(Bytes.format(usage.used)) / \(Bytes.format(usage.total))" }

  private func tone(_ kind: HostPressure.Kind) -> Tone {
    switch app.hostPressure?[kind] ?? .none {
    case .severe: .error
    case .elevated: .warning
    case .none: .normal
    }
  }
}

private struct DiskTooltip: View {
  let resources: HostResources
  let storage: HostResources.Usage
  let level: HostPressure.Level

  var body: some View {
    let disks = resources.disks
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      switch level {
      case .severe:
        Text("Almost out of disk space · \(Bytes.format(storage.free)) free").foregroundStyle(Theme.errorForeground)
        Text("Agents fail once the disk is full. Free space or remove unused worktrees.").foregroundStyle(Theme.mutedForeground)
      case .elevated:
        Text("Running low on disk space · \(Bytes.format(storage.free)) free").foregroundStyle(Theme.warningForeground)
      case .none: EmptyView()
      }
      if level != .none { line }
      if disks.count > 1, let all = resources.combined {
        Text("\(Bytes.format(all.free)) free across \(disks.count) disks").foregroundStyle(Theme.foreground)
        Text("\(MachineLoadSection.used(all)) used (\(all.percent)%)").foregroundStyle(Theme.mutedForeground)
      } else {
        Text("\(Bytes.format(storage.free)) free of \(Bytes.format(storage.total))").foregroundStyle(Theme.foreground)
        Text("\(storage.percent)% used" + (disks.count == 1 ? " · 1 disk · \(disks[0].name)" : "")).foregroundStyle(Theme.mutedForeground)
      }
      if disks.count > 1 {
        line
        Grid(alignment: .trailingFirstTextBaseline, horizontalSpacing: Zoom.px(12), verticalSpacing: Zoom.px(2)) {
          ForEach(disks) { disk in
            GridRow {
              HStack(alignment: .firstTextBaseline, spacing: Zoom.px(6)) {
                Text(disk.name).lineLimit(1)
                if disk.holdsT3 { Text("T3").textStyle(.xs3).foregroundStyle(Theme.mutedForeground) }
              }
              .gridColumnAlignment(.leading)
              Text(MachineLoadSection.used(disk.usage)).foregroundStyle(Theme.foreground.opacity(0.8))
              Text("\(disk.usage.percent)%").foregroundStyle(Theme.mutedForeground)
            }
          }
        }
        .monospacedDigit()
      }
    }
  }

  private var line: some View {
    Rectangle().fill(Theme.border.opacity(0.6)).frame(height: Theme.borderWidth).padding(.vertical, Zoom.px(4))
  }
}

/// hostPressureDismissals.ts, kept on this Mac.
@MainActor @Observable final class HostPressureDismissals {
  static let shared = HostPressureDismissals()
  private static let key = "hostPressureDismissals"

  private(set) var all: [HostPressure.Dismissal] =
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([HostPressure.Dismissal].self, from: $0) } ?? []

  func hide(_ kinds: [HostPressure.Kind], of pressure: HostPressure, environmentId: String, _ hide: HostPressure.Hide) {
    all = pressure.hiding(kinds, environmentId: environmentId, hide, dismissals: all, now: Date())
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key)
  }
}

/// SidebarHostPressureWarning.tsx: one triangle in the footer while a connected machine is short on something.
struct HostPressureButton: View {
  let state: AppState
  @State private var showing = false
  @State private var hovered = false

  private struct Warning: Identifiable {
    let app: AppModel
    let name: String
    let environmentId: String
    let pressure: HostPressure
    let kinds: [HostPressure.Kind]
    let id: String
  }

  /// A dismissal with an end shows again at the server's next report.
  private var warnings: [Warning] {
    state.environments.filter { $0.phase == .live }.compactMap { app in
      guard let pressure = app.hostPressure else { return nil }
      let id = app.environmentId ?? app.key
      let kinds = pressure.shown(environmentId: id, dismissals: HostPressureDismissals.shared.all, now: Date())
      return kinds.isEmpty ? nil : Warning(app: app, name: state.label(app), environmentId: id, pressure: pressure, kinds: kinds, id: app.key)
    }
  }

  var body: some View {
    let warnings = warnings
    if let first = warnings.first {
      let title =
        warnings.count == 1 ? HostPressure.title(first.kinds[0], name: first.name) : HostPressure.summary(warnings.map { $0.kinds[0] })
      Button { showing.toggle() } label: {
        Icon(.triangleAlert, size: 16).foregroundStyle(Theme.warningForeground)
          .frame(width: Zoom.px(32), height: Zoom.px(32))
          .background(hovered || showing ? Theme.sidebarRowHover : .clear, in: rounded(Theme.Radius.md))
          .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
      .onHover { hovered = $0 }
      .webTooltip(title, describes: false).accessibilityLabel(title)
      .webPopover(isPresented: $showing, side: .top, align: .end, width: 320, padding: .compact) { details(warnings) }
    }
  }

  private func details(_ warnings: [Warning]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if warnings.count == 1 {
        explanations(warnings[0].kinds, warnings[0].pressure, name: warnings[0].name)
        agents(warnings[0])
      } else {
        let kinds = HostPressure.Kind.allCases.filter { kind in warnings.contains { $0.kinds.contains(kind) } }
        explanations(kinds, nil, name: nil)
        ForEach(warnings) { warning in
          VStack(alignment: .leading, spacing: 0) {
            Text(warning.name).textStyle(.xs, .medium).lineLimit(1)
            if kinds.count > 1 {
              note(warning.kinds.map { HostPressure.title($0, name: nil) }.joined(separator: " · ")).padding(.top, Zoom.px(2))
            }
            if warning.kinds.contains(.memory), let message = warning.pressure.macMemoryMessage { note(message).padding(.top, Zoom.px(4)) }
            agents(warning)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, Zoom.px(8)).overlay(alignment: .top) { hairline }.padding(.top, Zoom.px(12))
        }
      }
      dismissals(warnings)
    }
  }

  private var hairline: some View { Theme.border.opacity(0.6).frame(height: 1) }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
  }

  private func explanations(_ kinds: [HostPressure.Kind], _ pressure: HostPressure?, name: String?) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      ForEach(kinds, id: \.self) { kind in
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          WebPopoverTitle(HostPressure.title(kind, name: name))
          note(HostPressure.explanation(kind, pressure)).frame(maxWidth: Zoom.px(256), alignment: .leading)
        }
      }
    }
  }

  @ViewBuilder private func agents(_ warning: Warning) -> some View {
    if !warning.pressure.agents.isEmpty {
      VStack(spacing: Zoom.px(4)) {
        ForEach(warning.pressure.agents.indices, id: \.self) {
          HostPressureAgentRow(app: warning.app, agent: warning.pressure.agents[$0], byCPU: warning.pressure.ranksByCPU) { showing = false }
        }
      }
      .padding(.top, Zoom.px(8))
    }
  }

  private func dismissals(_ warnings: [Warning]) -> some View {
    let hide = { (hide: HostPressure.Hide) in
      showing = false
      for warning in warnings {
        HostPressureDismissals.shared.hide(warning.kinds, of: warning.pressure, environmentId: warning.environmentId, hide)
      }
    }
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Text("Dismiss notice").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      VStack(spacing: 0) {
        if warnings.allSatisfy(\.pressure.canHideUntilClear) { dismissal("Until it clears", .circleCheck) { hide(.untilClear) } }
        dismissal("For 1 hour", .clock) { hide(.hour) }
        dismissal("Until tomorrow", .calendarClock) { hide(.tomorrow) }
      }
      .padding(.horizontal, -Zoom.px(8))
    }
    .padding(.top, Zoom.px(8)).overlay(alignment: .top) { hairline }.padding(.top, Zoom.px(12))
    .accessibilityElement(children: .contain).accessibilityLabel("Dismiss notice")
  }

  private func dismissal(_ title: String, _ icon: Lucide, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(6)) {
        Icon(icon, size: 16)
        Text(title)
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(.web(.ghost, size: .compact, fill: true))
  }
}

private struct HostPressureAgentRow: View {
  let app: AppModel
  let agent: HostPressure.Agent
  let byCPU: Bool
  let close: () -> Void
  @State private var stopping = false

  var body: some View {
    let shell = agent.threadId.flatMap(app.threadShell)
    HStack(spacing: Zoom.px(8)) {
      Group {
        if let id = agent.threadId {
          Button {
            close()
            app.open(threadId: id)
          } label: { Text(shell?["title"]?.string ?? agent.agent).lineLimit(1) }
          .buttonStyle(.webInline())
        } else {
          Text("\(agent.agent) (shared)").lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(usage).foregroundStyle(Theme.mutedForeground).monospacedDigit().fixedSize()
      if let id = agent.threadId, let shell, canMove(shell) {
        Button("Move") {
          close()
          ThreadOrganiser.shared.handingOff = id
          app.open(threadId: id)
        }
        .buttonStyle(.webInline(.muted)).fixedSize()
      }
      if let id = agent.threadId, app.capabilities["threadForceStop"]?.bool == true {
        Button(stopping ? "Force stopping..." : "Force stop") {
          stopping = true
          Task {
            await app.forceStop(threadId: id, runId: nil)
            stopping = false
          }
        }
        .buttonStyle(.webInline(.muted)).fixedSize().disabled(stopping)
      }
    }
    .textStyle(.xs)
  }

  private var usage: String {
    guard byCPU, let cores = agent.cpuCores else { return Bytes.format(agent.memoryBytes) }
    return "\(cores.formatted()) \(cores == 1 ? "core" : "cores")"
  }

  private func canMove(_ shell: JSON) -> Bool {
    app.offersLinkedEnvironments && app.capabilities["threadHandoffBlocked"]?.bool == true
      && shell["source"]?["handoffBlocked"]?.bool != true && (shell["archivedAt"] ?? .null).isNull && !Sidebar.isRunning(shell)
      && !(shell["pendingBackgroundTasks"]?.array ?? []).contains { $0["kind"]?.string == "subagent" }
      && ((shell["handoff"] ?? .null).isNull || shell["handoff"]?["state"]?.string == "failed")
  }
}
