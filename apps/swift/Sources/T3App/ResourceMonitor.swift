import SwiftUI
import T3Core

/// ResourceTelemetryDiagnostics.tsx: what the server, its agents and the monitor itself use.
struct ResourceMonitorSections: View {
  let diagnostics: DiagnosticsModel
  @State private var retrying = false

  private typealias Format = DiagnosticsFormat

  var body: some View {
    ResourceMonitorSection(diagnostics: diagnostics)
    hostSection
    ResourceTimelineSection(diagnostics: diagnostics)
    ResourceTreeSection(diagnostics: diagnostics)
    attributionSection
  }

  // MARK: Host and collection

  private var hostSection: some View {
    let snapshot = diagnostics.telemetry.data
    let status = snapshot?["health"]?["native"]?["status"]?.string
    let offersRetry = status == nil ? diagnostics.telemetry.error != nil : ["degraded", "unavailable", "stopped"].contains(status)
    return SettingsSection("Host & collection", icon: .gauge) {
      if offersRetry {
        Button {
          retrying = true
          Task {
            await diagnostics.retryMonitor()
            retrying = false
          }
        } label: {
          HStack(spacing: Zoom.px(4)) {
            WebRefreshIcon(refreshing: retrying, size: 12)
            Text("Retry monitor")
          }
        }
        .buttonStyle(.web(.outline, size: .xs)).webDisabled(retrying || !diagnostics.maintains)
      }
    } content: {
      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          heading("Host state", .battery).padding(.bottom, Zoom.px(12))
          power(snapshot)
        }
        .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16)).frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          heading("Collection health", .gauge).padding(.bottom, Zoom.px(12))
          if let health = snapshot?["health"] {
            collection(health)
          } else {
            Text("Waiting for collector health.").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(16))
          }
        }
        .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16)).frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .divider(.leading, Theme.border.opacity(0.6))
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func heading(_ title: String, _ icon: Lucide) -> some View {
    HStack(spacing: Zoom.px(8)) {
      Icon(icon, size: 14).frame(width: Zoom.px(24), height: Zoom.px(24)).background(Theme.muted.opacity(0.6), in: rounded(Theme.Radius.md))
      DiagnosticsLabel(title)
    }
    .foregroundStyle(Theme.mutedForeground.opacity(0.7))
  }

  @ViewBuilder private func power(_ snapshot: JSON?) -> some View {
    let power = snapshot?["power"] ?? .null
    let known = ["onBattery", "lowPowerMode", "idle", "locked", "thermalState"].contains { (power[$0]?.string ?? "unknown") != "unknown" }
    if known {
      let thermal = power["thermalState"]?.string ?? "unknown"
      detail("Power source", flag(power["onBattery"], "Battery", "External power"))
      detail("Low power mode", flag(power["lowPowerMode"], "Enabled", "Disabled"))
      detail("Idle", flag(power["idle"], "Idle", "Active") + (power["idleSeconds"]?.number.map { " · \(Int($0.rounded()))s" } ?? ""))
      detail("Session", power["suspended"]?.bool == true ? "Suspended" : flag(power["locked"], "Locked", "Unlocked"))
      detail("Thermal", thermal, color: ["serious", "critical"].contains(thermal) ? Theme.destructive : nil)
    } else {
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        Text("Desktop host signals not connected").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(
          "Power, idle, lock, and thermal state are supplied by the desktop host. Process telemetry remains fully active in this browser session."
        )
        .textStyle(.xs2.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground.opacity(0.7))
        .frame(maxWidth: Zoom.px(384), alignment: .leading)
      }
      .padding(.horizontal, Zoom.px(16) + Theme.borderWidth).padding(.vertical, Zoom.px(20) + Theme.borderWidth)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.muted.opacity(0.2), in: rounded(Theme.Radius.xl))
      .overlay { rounded(Theme.Radius.xl).strokeBorder(Theme.border.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
    }
  }

  private func flag(_ value: JSON?, _ yes: String, _ no: String) -> String {
    switch value?.string {
    case "true": yes
    case "false": no
    default: "Unknown"
    }
  }

  @ViewBuilder private func collection(_ health: JSON) -> some View {
    source("Native process monitor", health["native"] ?? .null)
    source("Electron main process", health["desktop"] ?? .null)
    detail("Collection time", Format.micros(health["collectionDurationMicros"]?.number ?? 0))
    detail("Process scan", "\(health["retainedProcessCount"]?.int ?? 0)/\(health["scannedProcessCount"]?.int ?? 0) retained")
    let hidden = health["inaccessibleProcessCount"]?.int ?? 0
    detail("Inaccessible", String(hidden), color: hidden > 0 ? Theme.warningForeground : nil)
    let pid = Format.some(health["sidecarPid"])?.int
    detail("Sidecar", Format.some(health["sidecarVersion"])?.string.map { $0 + (pid.map { " · PID \($0)" } ?? "") } ?? "Unavailable")
    detail("Restarts", String(health["restartCount"]?.int ?? 0))
  }

  private func source(_ title: String, _ health: JSON) -> some View {
    let (status, error) = (health["status"]?.string ?? "unavailable", Format.some(health["lastError"])?.string)
    let expected = status == "unavailable" && error?.contains("'web' mode") == true
    return HStack(alignment: .top, spacing: Zoom.px(16)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(expected ? "Available when this page runs inside the desktop app." : error ?? "No reported errors")
          .textStyle(.xs2.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground.opacity(0.65))
      }
      Spacer(minLength: 0)
      DiagnosticsStatus(expected ? "Desktop only" : status, status: expected ? nil : status)
    }
    .padding(.vertical, Zoom.px(12)).padding(.top, Theme.borderWidth).divider(.top, Theme.border.opacity(0.5))
  }

  private func detail(_ title: String, _ value: String, color: Color? = nil) -> some View {
    HStack(spacing: Zoom.px(16)) {
      Text(title).textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.75)).fixedSize()
      Spacer(minLength: 0)
      Text(value).textStyle(.xs2, mono: true).monospacedDigit().foregroundStyle(color ?? Theme.foreground.opacity(0.85)).lineLimit(1)
    }
    .padding(.vertical, Zoom.px(10)).padding(.top, Theme.borderWidth).divider(.top, Theme.border.opacity(0.5))
  }

  // MARK: Application I/O

  private var attributionSection: some View {
    let entries = diagnostics.telemetry.data?["attribution"]?["entries"]?.array
    return SettingsSection("Instrumented application I/O", icon: .database) {
      Text("Logical bytes by operation").textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.55))
    } content: {
      VStack(alignment: .leading, spacing: 0) {
        Text(
          "Native counters identify which process is reading or writing. These application-level counters identify known T3 operations so process spikes can be correlated with specific persistence and logging paths."
        )
        .textStyle(.xs2.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground).webLineBreaks()
        .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.muted.opacity(0.15))
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        DiagnosticsTable(
          columns: [
            .init("Component", 0.22), .init("Operation", 0.28), .init("Logical Read", 0.14, trailing: true),
            .init("Logical Write", 0.14, trailing: true), .init("Count", 0.1, trailing: true), .init("Time", 0.12, trailing: true),
          ], minWidth: 720, headStyle: .xs3, empty: entries?.isEmpty == true ? "No instrumented application I/O has been recorded yet." : nil,
          emptyPadding: 20
        ) {
          ForEach(entries ?? [], id: \.attributionKey) { entry in
            DiagnosticsRow {
              Text(entry["component"]?.string ?? "").textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
              Text(entry["operation"]?.string ?? "").foregroundStyle(Theme.mutedForeground).lineLimit(1)
              DiagnosticsValue(Format.bytes(entry["logicalReadBytes"]), Theme.infoForeground)
              DiagnosticsValue(Format.bytes(entry["logicalWriteBytes"]), Theme.warningForeground)
              DiagnosticsValue(String(entry["count"]?.int ?? 0))
              DiagnosticsValue(Format.seconds((entry["durationMs"]?.number ?? 0) / 1000) + "s", Theme.mutedForeground)
            }
          }
        }
      }
    }
  }
}

extension JSON {
  fileprivate var attributionKey: String { "\(self["component"]?.string ?? ""):\(self["operation"]?.string ?? "")" }
  fileprivate var processKey: String { "\(self["identity"]?["pid"]?.int ?? 0):\(self["identity"]?["startTimeMs"]?.int ?? 0)" }
}

/// `text-3xs font-semibold uppercase tracking-widest`.
private struct DiagnosticsLabel: View {
  let title: String

  init(_ title: String) { self.title = title }

  var body: some View { Text(title).textStyle(.xs3, .semibold).tracking(Zoom.px(1)).textCase(.uppercase).lineLimit(1) }
}

/// `SourceStatusBadge`. Without a status it is neutral.
private struct DiagnosticsStatus: View {
  let label: String
  let status: String?

  init(_ label: String, status: String?) { (self.label, self.status) = (label, status) }

  private var tone: (fill: Color, border: Color, text: Color, dot: Color) {
    switch status {
    case nil:
      (Theme.muted.opacity(0.45), Theme.border.opacity(0.7), Theme.mutedForeground, Theme.mutedForeground.opacity(0.55))
    case "healthy": (Theme.success.opacity(0.1), Theme.success.opacity(0.25), Theme.successForeground, Theme.success)
    case "starting", "degraded": (Theme.warning.opacity(0.1), Theme.warning.opacity(0.3), Theme.warningForeground, Theme.warning)
    default: (Theme.destructive.opacity(0.1), Theme.destructive.opacity(0.3), Theme.destructive, Theme.destructive)
    }
  }

  var body: some View {
    let tone = tone
    HStack(spacing: Zoom.px(6)) {
      Circle().fill(tone.dot).frame(width: Zoom.px(6), height: Zoom.px(6))
      DiagnosticsLabel(label).foregroundStyle(tone.text)
    }
    .padding(.horizontal, Zoom.px(10) + Theme.borderWidth).padding(.vertical, Zoom.px(4) + Theme.borderWidth)
    .box(tone.fill, border: tone.border, radius: 999)
    .fixedSize()
  }
}

// MARK: - Monitor

private struct ResourceMonitorSection: View {
  let diagnostics: DiagnosticsModel
  @State private var width: CGFloat = 0

  private typealias Format = DiagnosticsFormat

  private struct Stat {
    let icon: Lucide
    let title, value: String
    let detail: String?
    var color = Theme.foreground
  }

  var body: some View {
    let snapshot = diagnostics.telemetry.data
    let interval = snapshot?["sampleIntervalMs"]?.number
    SettingsSection("Resource monitor", icon: .activity) {
      if let status = snapshot?["health"]?["native"]?["status"]?.string { DiagnosticsStatus("Native \(status)", status: status) }
      if let at = snapshot?["readAt"] {
        DiagnosticsAge(prefix: "Updated ", at: at)
      } else {
        Text("Waiting for sample").textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.55))
      }
      DiagnosticsRefresh(
        label: "Refresh resource telemetry", tooltip: "Refresh telemetry snapshot", refreshing: diagnostics.telemetry.pending, small: true
      ) { diagnostics.restartTelemetry() }
    } content: {
      VStack(spacing: 0) {
        HStack(spacing: Zoom.px(12)) {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            DiagnosticsLabel("T3 system footprint").foregroundStyle(Theme.mutedForeground.opacity(0.7))
            Text("Live native counters for the server, providers, terminals, desktop processes, and the monitor itself.")
              .textStyle(.xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground)
              .frame(maxWidth: Zoom.px(576), alignment: .leading)
          }
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(8)) {
            Circle().fill((interval ?? 0) > 0 ? Theme.success : Theme.mutedForeground.opacity(0.55)).frame(width: Zoom.px(6), height: Zoom.px(6))
            Text(interval.map(Format.sampling) ?? "Sampling every ...").textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.65))
              .fixedSize()
          }
        }
        .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16))
        .background(
          LinearGradient(colors: [Theme.muted.opacity(0.45), Theme.muted.opacity(0.2), Theme.muted.opacity(0)], startPoint: .leading, endPoint: .trailing))
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        grid(stats(snapshot))
        if let error = diagnostics.telemetry.error {
          DiagnosticsError(error).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.destructive.opacity(0.05)).divider(.top, Theme.destructive.opacity(0.2))
        }
        if let groups = snapshot?["groups"] {
          Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
          HStack(spacing: 0) {
            group("Backend + agents", Theme.success, groups["backend"] ?? .null)
            group("Desktop", Theme.info, groups["electron"] ?? .null).divider(.leading, Theme.border.opacity(0.6))
            group("Monitor overhead", Theme.warning, groups["monitor"] ?? .null).divider(.leading, Theme.border.opacity(0.6))
          }
          .background(Theme.muted.opacity(0.1))
        }
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }

  /// Three columns in a wide window, else two.
  private func grid(_ stats: [Stat]) -> some View {
    let columns = width >= Zoom.px(700) || width == 0 ? 3 : 2
    return VStack(spacing: 0) {
      ForEach(Array(stride(from: 0, to: stats.count, by: columns)), id: \.self) { start in
        if start > 0 { Theme.border.opacity(0.55).frame(height: Theme.borderWidth) }
        HStack(spacing: 0) {
          ForEach(start..<start + columns, id: \.self) { index in
            cell(stats[index]).overlay(alignment: .leading) {
              if index > start { Theme.border.opacity(0.55).frame(width: Theme.borderWidth) }
            }
          }
        }
      }
    }
  }

  private func cell(_ stat: Stat) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Icon(stat.icon, size: 14).foregroundStyle(Theme.mutedForeground.opacity(0.55))
        DiagnosticsLabel(stat.title).foregroundStyle(Theme.mutedForeground.opacity(0.7))
      }
      Text(stat.value).textStyle(.xl2, .semibold, mono: true).monospacedDigit().tracking(Zoom.px(-1.2)).lineLimit(1).foregroundStyle(stat.color)
        .padding(.top, Zoom.px(10))
      if let detail = stat.detail {
        Text(detail).textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.6)).lineLimit(1).padding(.top, Zoom.px(6))
      }
    }
    .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16)).frame(maxWidth: .infinity, alignment: .leading)
  }

  private func stats(_ snapshot: JSON?) -> [Stat] {
    let all = snapshot?["groups"]?["allT3"]
    let writes = all?["ioWriteBytesPerSecond"]?.number ?? 0
    let limit = Format.some(snapshot?["speedLimitPercent"])?.number
    let counted = { (value: JSON?, one: String) in "\(value?.int ?? 0) \(one)\(value?.int == 1 ? "" : "s")" }
    return [
      Stat(
        icon: .cpu, title: "Current CPU", value: all.map { Format.percent($0["currentCpuPercent"]?.number) } ?? "...",
        detail: all.map { "\(Format.cpuTime(($0["cpuTimeMs"]?.number ?? 0) / 1000)) observed CPU time" }),
      Stat(
        icon: Lucide("memory-stick"), title: "Resident memory", value: all.map { Format.bytes($0["currentRssBytes"]) } ?? "...",
        detail: all.map { "\(Format.bytes($0["peakRssBytes"])) combined process peaks" }),
      Stat(
        icon: .activity, title: "Process count", value: all.map { String($0["processCount"]?.int ?? 0) } ?? "...",
        detail: all.map { "\(counted($0["processStarts"], "start")) · \(counted($0["processExits"], "exit"))" }),
      Stat(
        icon: .hardDrive, title: "Read throughput", value: all.map { Format.rate($0["ioReadBytesPerSecond"]) } ?? "...",
        detail: all.map { "\(Format.bytes($0["ioReadBytes"])) observed" }),
      Stat(
        icon: .database, title: "Write throughput", value: all.map { Format.rate($0["ioWriteBytesPerSecond"]) } ?? "...",
        detail: all.map { "\(Format.bytes($0["ioWriteBytes"])) observed" },
        color: writes >= 10 * 1024 * 1024 ? Theme.destructive : writes >= 1024 * 1024 ? Theme.warningForeground : Theme.foreground),
      Stat(
        icon: .gauge, title: "CPU speed limit", value: snapshot == nil ? "..." : limit.map { "\(Int($0.rounded()))%" } ?? "Unknown",
        detail: snapshot.map { "\($0["power"]?["thermalState"]?.string ?? "unknown") thermal state" },
        color: limit.map { $0 < 80 } == true ? Theme.warningForeground : Theme.foreground),
    ]
  }

  private func group(_ title: String, _ accent: Color, _ values: JSON) -> some View {
    let count = values["processCount"]?.int ?? 0
    return VStack(alignment: .leading, spacing: Zoom.px(14)) {
      HStack(spacing: Zoom.px(12)) {
        DiagnosticsLabel(title).foregroundStyle(Theme.mutedForeground.opacity(0.75))
        Spacer(minLength: 0)
        Text("\(count) \(count == 1 ? "process" : "processes")").textStyle(.xs3, mono: true).monospacedDigit()
          .foregroundStyle(Theme.mutedForeground.opacity(0.7)).fixedSize()
          .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2)).background(Theme.muted.opacity(0.55), in: rounded(Theme.Radius.md))
      }
      VStack(spacing: Zoom.px(10)) {
        HStack(spacing: Zoom.px(16)) {
          metric("CPU", Format.percent(values["currentCpuPercent"]?.number))
          metric("Memory", Format.bytes(values["currentRssBytes"]))
        }
        HStack(spacing: Zoom.px(16)) {
          metric("Read", Format.rate(values["ioReadBytesPerSecond"]))
          metric("Write", Format.rate(values["ioWriteBytesPerSecond"]))
        }
      }
    }
    .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16)).frame(maxWidth: .infinity)
    .overlay(alignment: .top) { Capsule().fill(accent.opacity(0.8 * 0.75)).frame(height: Zoom.px(2)).padding(.horizontal, Zoom.px(20)) }
  }

  private func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      DiagnosticsLabel(title).foregroundStyle(Theme.mutedForeground.opacity(0.45))
      Text(value).textStyle(.xs, .medium, mono: true).monospacedDigit().foregroundStyle(Theme.foreground.opacity(0.9)).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Timeline

private struct ResourceTimelineSection: View {
  let diagnostics: DiagnosticsModel
  @State private var minutes = 15

  private typealias Format = DiagnosticsFormat
  private static let buckets = [5: 15_000.0, 15: 30_000, 30: 60_000, 60: 120_000]

  var body: some View {
    let history = diagnostics.telemetryHistory
    let processes = history.data?["topProcesses"]?.array
    SettingsSection("Resource timeline", icon: .hardDrive) {
      WebToggleGroup(selection: $minutes, options: DiagnosticsModel.windows).accessibilityLabel("Resource history period")
      DiagnosticsRefresh(label: "Refresh resource history", tooltip: nil, refreshing: history.pending, small: true) {
        Task { await load() }
      }
    } content: {
      VStack(spacing: 0) {
        if let error = history.error {
          DiagnosticsError(error).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.destructive.opacity(0.05)).divider(.bottom, Theme.destructive.opacity(0.2))
        }
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        chart(history.data?["buckets"]?.array ?? []).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16))
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        table(processes)
      }
    }
    .task(id: "\(minutes) \(diagnostics.retries)") {
      // `refreshIntervalMs` of the web's query, only while the page is open.
      while !Task.isCancelled {
        await load()
        try? await Task.sleep(for: .seconds(5))
      }
    }
  }

  private func load() async {
    await diagnostics.loadTelemetryHistory(["windowMs": .number(Double(minutes) * 60_000), "bucketMs": .number(Self.buckets[minutes] ?? 30_000)])
  }

  private func chart(_ buckets: [JSON]) -> some View {
    let cpu = max(1, buckets.compactMap { $0["avgCpuPercent"]?.number }.max() ?? 0)
    let io = max(1, buckets.map { ($0["ioReadBytes"]?.number ?? 0) + ($0["ioWriteBytes"]?.number ?? 0) }.max() ?? 0)
    return VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(16)) {
        legend("CPU average", Theme.foreground.opacity(0.7))
        legend("I/O reads", Theme.info.opacity(0.7))
        legend("I/O writes", Theme.warning.opacity(0.8))
      }
      HStack(alignment: .bottom, spacing: Zoom.px(4)) {
        ForEach(buckets, id: \.["startedAt"]?.string) { bucket in
          HStack(alignment: .bottom, spacing: 1) {
            bar(bucket["avgCpuPercent"]?.number ?? 0, of: cpu, least: 0.02, Theme.foreground.opacity(0.65))
            bar(bucket["ioReadBytes"]?.number ?? 0, of: io, least: 0.01, Theme.info.opacity(0.7))
            bar(bucket["ioWriteBytes"]?.number ?? 0, of: io, least: 0.01, Theme.warning.opacity(0.8))
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
          .webTooltip(
            """
            CPU avg \(Format.percent(bucket["avgCpuPercent"]?.number))
            CPU peak \(Format.percent(bucket["maxCpuPercent"]?.number))
            Read \(Format.bytes(bucket["ioReadBytes"]))
            Write \(Format.bytes(bucket["ioWriteBytes"]))
            """)
        }
      }
      .padding(.horizontal, Zoom.px(8) + Theme.borderWidth).padding(.top, Zoom.px(12) + Theme.borderWidth)
      .padding(.bottom, Zoom.px(8) + Theme.borderWidth)
      .frame(maxWidth: .infinity).frame(height: Zoom.px(128))
      .box(Theme.muted.opacity(0.08), border: Theme.border.opacity(0.4), radius: Theme.Radius.lg)
    }
  }

  private func legend(_ title: String, _ color: Color) -> some View {
    HStack(spacing: Zoom.px(6)) {
      Capsule().fill(color).frame(width: Zoom.px(12), height: Zoom.px(6))
      Text(title).textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.65))
    }
  }

  private func bar(_ value: Double, of most: Double, least: Double, _ color: Color) -> some View {
    DiagnosticsBar(share: value <= 0 ? 0 : max(least, value / most), color: color)
  }

  private func table(_ processes: [JSON]?) -> some View {
    DiagnosticsTable(
      columns: [
        .init("Process", 0.24), .init("Category", 0.11), .init("CPU Time", 0.1, trailing: true), .init("Peak CPU", 0.1, trailing: true),
        .init("Peak Mem", 0.11, trailing: true), .init("Read", 0.11, trailing: true), .init("Write", 0.11, trailing: true),
        .init("Samples", 0.07, trailing: true), .init("PID", 0.05, trailing: true),
      ], minWidth: 1020, headStyle: .xs3, limit: 448,
      empty: processes?.isEmpty == true ? "No retained process samples in this window." : nil, emptyPadding: 20
    ) {
      ForEach(processes ?? [], id: \.processKey) { process in
        let (name, command) = (process["name"]?.string ?? "", process["command"]?.string ?? "")
        DiagnosticsRow {
          Text(name.isEmpty ? command : name).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
            .webTooltip(command.isEmpty ? name : command, variant: .code, describes: false)
          ResourceCategory.label(process)
          DiagnosticsValue(Format.cpuTime((process["cpuTimeMs"]?.number ?? 0) / 1000))
          DiagnosticsValue(Format.percent(process["maxCpuPercent"]?.number))
          DiagnosticsValue(Format.bytes(process["peakRssBytes"]))
          DiagnosticsValue(Format.bytes(process["ioReadBytes"]), Theme.infoForeground)
          DiagnosticsValue(Format.bytes(process["ioWriteBytes"]), Theme.warningForeground)
          DiagnosticsValue(String(process["sampleCount"]?.int ?? 0), Theme.mutedForeground)
          DiagnosticsValue(String(process["identity"]?["pid"]?.int ?? 0), Theme.mutedForeground)
        }
      }
    }
  }
}

/// A bar standing on the chart's floor, `share` of its height.
struct DiagnosticsBar: View {
  let share: Double
  let color: Color

  var body: some View {
    GeometryReader { area in
      UnevenRoundedRectangle(topLeadingRadius: Zoom.px(2), topTrailingRadius: Zoom.px(2)).fill(color)
        .frame(height: area.size.height * share).frame(maxHeight: .infinity, alignment: .bottom)
    }
  }
}

@MainActor private enum ResourceCategory {
  static func label(_ process: JSON) -> some View {
    let title =
      switch process["category"]?.string {
      case "server": "Server"
      case "server-child": "Backend child"
      case "provider-root": "Provider"
      case "terminal-root": "Terminal"
      case "electron-main": "Electron main"
      case "electron-renderer": "Renderer"
      case "electron-gpu": "GPU"
      case "electron-utility": "Electron utility"
      case "resource-monitor": "Monitor"
      default: "T3 process"
      }
    return Text(title).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).lineLimit(1)
  }

  static func color(_ category: String) -> Color {
    category == "resource-monitor" ? Theme.warning
      : category.hasPrefix("electron-") ? Theme.info : category == "server" ? .tw("violet-500") : Theme.success
  }
}

// MARK: - Process tree

private struct ResourceTreeSection: View {
  let diagnostics: DiagnosticsModel
  @State private var collapsed: Set<String> = []

  private typealias Format = DiagnosticsFormat
  private static let io = ["storage": "Storage bytes", "logical": "Logical bytes", "all-io": "All I/O bytes"]

  var body: some View {
    let snapshot = diagnostics.telemetry.data
    let processes = visible(snapshot?["processes"]?.array ?? [])
    SettingsSection("Live process tree", icon: .cpu) {
      if snapshot != nil {
        HStack(spacing: 0) {
          Text("Identity: ").textStyle(.xs3)
          Text("PID + start time").textStyle(.xs3, mono: true)
        }
        .foregroundStyle(Theme.mutedForeground.opacity(0.55))
      }
    } content: {
      VStack(spacing: 0) {
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        DiagnosticsTable(
          columns: [
            .init("Process", 0.2), .init("Category", 0.1), .init("CPU", 0.07, trailing: true), .init("CPU Time", 0.08, trailing: true),
            .init("Memory", 0.09, trailing: true), .init("Read/s", 0.09, trailing: true), .init("Write/s", 0.09, trailing: true),
            .init("Read Total", 0.1, trailing: true), .init("Write Total", 0.08, trailing: true), .init("PID", 0.06, trailing: true),
            .init("Kill", 0.04, trailing: true),
          ], minWidth: 1320, end: 16, headStyle: .xs3, limit: 612, empty: processes.isEmpty ? "Waiting for the native process monitor." : nil,
          emptyPadding: 20
        ) {
          ForEach(processes, id: \.processKey) { row($0) }
        }
      }
    }
  }

  private func row(_ process: JSON) -> some View {
    let (key, category) = (process.processKey, process["category"]?.string ?? "")
    let folds = process["childPids"]?.array?.isEmpty == false
    return DiagnosticsRow {
      DiagnosticsProcessName(
        name: Format.name(process), command: process["command"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? process["name"]?.string ?? "",
        depth: process["depth"]?.int ?? 0, dot: ResourceCategory.color(category), collapsed: folds ? collapsed.contains(key) : nil
      ) { collapsed.formSymmetricDifference([key]) }
      ResourceCategory.label(process)
      DiagnosticsValue(Format.percent(process["cpuPercent"]?.number))
      DiagnosticsValue(Format.cpuTime((process["cpuTimeMs"]?.number ?? 0) / 1000))
      DiagnosticsValue(Format.bytes(process["residentBytes"]))
      DiagnosticsValue(Format.rate(process["ioReadBytesPerSecond"]), Theme.infoForeground)
      DiagnosticsValue(Format.rate(process["ioWriteBytesPerSecond"]), Theme.warningForeground)
      DiagnosticsValue(Format.bytes(process["ioReadBytes"]), Theme.mutedForeground)
      DiagnosticsValue(Format.bytes(process["ioWriteBytes"]), Theme.mutedForeground)
        .webTooltip(Self.io[process["ioSemantics"]?.string ?? ""] ?? "Unavailable", describes: false)
      DiagnosticsValue(String(process["identity"]?["pid"]?.int ?? 0), Theme.mutedForeground)
      Group {
        if ["server-child", "provider-root", "terminal-root"].contains(category) {
          DiagnosticsSignals(disabled: !diagnostics.maintains || diagnostics.signaling.contains(key)) { signal in
            diagnostics.signal(process["identity"] ?? .null, key: key, signal)
          }
        } else {
          Text("-").textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.35))
        }
      }
    }
  }

  /// `visibleResourceTelemetryProcesses`: rows at depth 0 are their own roots.
  private func visible(_ processes: [JSON]) -> [JSON] {
    guard !collapsed.isEmpty else { return processes }
    let children = Dictionary(grouping: processes) { $0["ppid"]?.int ?? 0 }
    var hidden: Set<String> = []
    func hide(_ pid: Int) {
      for child in children[pid] ?? [] where child["depth"]?.int != 0 && hidden.insert(child.processKey).inserted {
        hide(child["identity"]?["pid"]?.int ?? 0)
      }
    }
    for process in processes where collapsed.contains(process.processKey) { hide(process["identity"]?["pid"]?.int ?? 0) }
    return processes.filter { !hidden.contains($0.processKey) }
  }
}
