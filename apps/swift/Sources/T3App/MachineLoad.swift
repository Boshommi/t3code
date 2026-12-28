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
      let title = HostPressure.title(first.kinds[0], name: first.name)
      Button { showing.toggle() } label: {
        Icon(.triangleAlert, size: 16).foregroundStyle(ThreadBadge.Tone.warningText)
          .frame(width: Zoom.px(32), height: Zoom.px(32))
          .background(hovered || showing ? Theme.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovered = $0 }
      .help(title).accessibilityLabel(title)
      .popover(isPresented: $showing, arrowEdge: .top) {
        VStack(alignment: .leading, spacing: Zoom.px(16)) {
          ForEach(warnings) { warning in
            HostPressureDetails(
              app: warning.app, name: warning.name, environmentId: warning.environmentId, pressure: warning.pressure, kinds: warning.kinds,
              showing: $showing)
          }
        }
        .padding(Zoom.px(14))
        .frame(width: Zoom.px(340), alignment: .leading)
      }
    }
  }
}

private struct HostPressureDetails: View {
  let app: AppModel
  let name: String
  let environmentId: String
  let pressure: HostPressure
  let kinds: [HostPressure.Kind]
  @Binding var showing: Bool
  @State private var stopping: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      ForEach(kinds, id: \.self) { kind in
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text(HostPressure.title(kind, name: name)).font(.scaled(13, weight: .semibold))
          Text(pressure.explanation(kind)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        }
      }
      if kinds != [.disk], !pressure.agents.isEmpty {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text("Heaviest agents").font(.scaled(11, weight: .medium)).foregroundStyle(Theme.mutedForeground)
          ForEach(pressure.agents.indices, id: \.self) { agentRow(pressure.agents[$0]) }
        }
      }
      Menu("Dismiss notice") {
        if pressure.canHideUntilClear { Button("Until it clears") { hide(.untilClear) } }
        Button("For 1 hour") { hide(.hour) }
        Button("Until tomorrow") { hide(.tomorrow) }
      }
      .fixedSize()
    }
    .font(.scaled(12))
  }

  private func agentRow(_ agent: HostPressure.Agent) -> some View {
    HStack(spacing: Zoom.px(8)) {
      if let id = agent.threadId {
        Button(app.threadShell(id)?["title"]?.string ?? agent.agent) {
          showing = false
          app.open(threadId: id)
        }
        .buttonStyle(.link).lineLimit(1)
      } else {
        Text("\(agent.agent) (shared)").lineLimit(1)
      }
      Spacer(minLength: 0)
      Text(
        pressure.ranksByCPU
          ? agent.cpuCores.map { String(format: "%.1f cores", $0) } ?? Bytes.format(agent.memoryBytes)
          : Bytes.format(agent.memoryBytes)
      )
      .foregroundStyle(Theme.mutedForeground).monospacedDigit()
      if let id = agent.threadId, app.capabilities["threadForceStop"]?.bool == true {
        Button("Force stop") {
          stopping = id
          Task {
            await app.forceStop(threadId: id, runId: nil)
            stopping = nil
          }
        }
        .controlSize(.small).disabled(stopping == id)
      }
    }
  }

  private func hide(_ hide: HostPressure.Hide) {
    showing = false
    HostPressureDismissals.shared.hide(kinds, of: pressure, environmentId: environmentId, hide)
  }
}
