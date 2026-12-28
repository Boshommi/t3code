import SwiftUI
import T3Core
import T3Net

/// ThreadMachineLoad.tsx: the machine's CPU, memory and disk. Read when shown, when the app
/// comes forward, when the server's warnings change and on Refresh; never on a timer.
struct MachineLoadSection: View {
  let app: AppModel
  @Environment(\.rpcConnection) private var connection
  @State private var resources: HostResources?
  @State private var failure: String?
  @State private var showingDisks = false
  @State private var reads = 0

  private struct Trigger: Equatable {
    let connection: ObjectIdentifier?
    let levels: [HostPressure.Kind: HostPressure.Level]?
    let reads: Int
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        DetailsHeading("Machine load")
        Spacer()
        Button { reads += 1 } label: { Image(systemName: "arrow.clockwise").font(.scaled(11)) }
          .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(10))
          .help("Refresh").accessibilityLabel("Refresh machine load")
      }
      if let resources {
        if let cpu = resources.cpu {
          UsageMeter(
            title: "CPU", value: "\(Int((min(1, max(0, cpu)) * 100).rounded()))% of \(resources.cpuCount) cores", share: cpu,
            tint: tint(.cpu))
        }
        meter("Memory", resources.memory, .memory)
        if let storage = resources.storage {
          Button { showingDisks.toggle() } label: { meter("Disk", storage, .disk) }
            .buttonStyle(.plain).disabled(resources.disks.count < 2)
            .help(resources.disks.count < 2 ? "" : showingDisks ? "Hide the storage breakdown" : "Show every disk")
          if showingDisks {
            ForEach(resources.disks) { disk in
              UsageMeter(
                title: disk.name, value: "\(Bytes.format(disk.usage.free)) free", share: Double(disk.usage.percent) / 100,
                tint: Theme.mutedForeground, tag: disk.holdsT3 ? "T3" : nil)
              .padding(.leading, Zoom.px(12))
            }
          }
        }
        if let io = app.hostPressure?[.io], io != .none {
          HStack {
            Text("Disk I/O")
            Spacer()
            Text(io == .severe ? "Tasks are waiting" : "Busy").foregroundStyle(tint(.io))
          }
          .font(.scaled(12)).padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(4))
        }
      } else {
        Text(failure ?? "Reading…").font(.scaled(12)).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(10))
      }
    }
    .task(id: Trigger(connection: connection.map(ObjectIdentifier.init), levels: app.hostPressure?.levels, reads: reads)) {
      guard let connection else { return }
      do {
        resources = HostResources(try await connection.call("server.getHostResources", payload: [:]))
        failure = nil
      } catch {
        if resources == nil { failure = "Not reported by this server." }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reads += 1 }
  }

  private func meter(_ title: String, _ usage: HostResources.Usage, _ kind: HostPressure.Kind) -> some View {
    UsageMeter(
      title: title, value: "\(Bytes.format(usage.used)) / \(Bytes.format(usage.total))", share: Double(usage.percent) / 100,
      tint: tint(kind))
  }

  private func tint(_ kind: HostPressure.Kind) -> Color {
    switch app.hostPressure?[kind] ?? .none {
    case .severe: Theme.error
    case .elevated: Theme.warning
    case .none: Theme.primary
    }
  }
}

/// A label and value over a thin bar.
struct UsageMeter: View {
  let title: String
  let value: String
  let share: Double
  var tint: Color = Theme.primary
  var tag: String?

  var body: some View {
    VStack(spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(4)) {
        Text(title).lineLimit(1)
        if let tag {
          Text(tag).font(.scaled(10, weight: .semibold)).padding(.horizontal, Zoom.px(4))
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
            .help("T3 Code keeps its data here")
        }
        Spacer(minLength: Zoom.px(8))
        Text(value).foregroundStyle(Theme.mutedForeground).monospacedDigit().lineLimit(1)
      }
      .font(.scaled(12))
      Capsule().fill(Theme.muted).frame(height: Zoom.px(4))
        .overlay {
          GeometryReader { bar in Capsule().fill(tint).frame(width: bar.size.width * min(1, max(0, share))) }
        }
    }
    .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(5))
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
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
