import SwiftUI
import T3Core

/// What Diagnostics asks one environment for while the page is open.
@MainActor @Observable final class DiagnosticsModel {
  struct Query {
    var data: JSON?
    var error: String?
    var pending = false

    /// The first answer, or its failure, is in.
    var settled: Bool { data != nil || error != nil }
  }

  /// The history windows both timelines offer, in minutes.
  static let windows = [5, 15, 30, 60].map { WebOption($0, $0 < 60 ? "\($0)m" : "1h") }

  let app: AppModel
  private(set) var telemetry = Query(pending: true)
  private(set) var telemetryHistory = Query()
  private(set) var processes = Query()
  private(set) var resources = Query()
  private(set) var traces = Query()
  /// Processes a signal is on its way to: a pid, or the monitor's pid and start time.
  private(set) var signaling: Set<String> = []
  private(set) var subscription = 0
  private(set) var retries = 0

  init(_ app: AppModel) { self.app = app }

  var maintains: Bool { SessionAccess.shared.allows("environment:maintain", on: app) }

  func follow() async {
    guard let connection = app.viewConnection else { return }
    do {
      for try await values in connection.stream("subscribeResourceTelemetry", payload: [:]) {
        if let last = values.last { telemetry = Query(data: last) }
      }
    } catch is CancellationError {
    } catch {
      telemetry = Query(data: telemetry.data, error: SendFailure.describe(error))
    }
  }

  func restartTelemetry() {
    telemetry = Query(data: telemetry.data, pending: telemetry.data == nil)
    subscription += 1
  }

  func retryMonitor() async {
    guard let connection = app.viewConnection else { return }
    do {
      _ = try await connection.call("server.retryResourceTelemetry", payload: [:])
      restartTelemetry()
      retries += 1
    } catch {
      WebToasts.show(.error, "Could not restart resource monitor", description: SendFailure.describe(error))
    }
  }

  func loadTelemetryHistory(_ input: JSON) async { await load(\.telemetryHistory, "server.getResourceTelemetryHistory", input) }
  func loadProcesses() async { await load(\.processes, "server.getProcessDiagnostics") }
  func loadResources(_ input: JSON) async { await load(\.resources, "server.getProcessResourceHistory", input) }
  func loadTraces() async { await load(\.traces, "server.getTraceDiagnostics") }

  private func load(_ query: ReferenceWritableKeyPath<DiagnosticsModel, Query>, _ method: String, _ input: JSON = [:]) async {
    guard let connection = app.viewConnection else { return }
    self[keyPath: query].pending = true
    do {
      let data = try await connection.call(method, payload: input)
      guard !Task.isCancelled else { return }
      self[keyPath: query] = Query(data: data)
    } catch is CancellationError {
    } catch {
      guard !Task.isCancelled else { return }
      self[keyPath: query] = Query(data: self[keyPath: query].data, error: SendFailure.describe(error))
    }
  }

  /// `identity` has the process's pid and start time, by which the server knows it is still the same one.
  func signal(_ identity: JSON, key: String, _ signal: String) {
    guard maintains, let pid = identity["pid"], let start = identity["startTimeMs"], let connection = app.viewConnection,
      signaling.insert(key).inserted
    else { return }
    Task {
      defer { signaling.remove(key) }
      if signal == "SIGKILL" {
        let question = "Send SIGKILL to process \(pid.int ?? 0)? This cannot be handled by the process."
        guard await WebConfirm.ask(question, variant: .destructive) else { return }
      }
      do {
        let result = try await connection.call(
          "server.signalProcess", payload: ["pid": pid, "startTimeMs": start, "signal": .string(signal)])
        await loadProcesses()
        guard result["signaled"]?.bool != true else { return }
        let message = DiagnosticsFormat.some(result["message"])?.string
        if message?.contains("not a live descendant") == true {
          WebToasts.show(
            .info, "Process already exited", description: "The process is not a child of the T3 Server. It might already have exited.")
        } else {
          WebToasts.show(.error, "Could not send \(signal)", description: message ?? "Failed to send \(signal).")
        }
      } catch {
        WebToasts.show(.error, "Could not send \(signal)", description: SendFailure.describe(error))
      }
    }
  }
}

/// Settings → Diagnostics (DiagnosticsSettings.tsx).
struct DiagnosticsSettingsView: View {
  let scope: SettingsScope
  @State private var diagnostics: DiagnosticsModel

  init(scope: SettingsScope) {
    self.scope = scope
    _diagnostics = State(initialValue: DiagnosticsModel(scope.model))
  }

  var body: some View {
    if scope.targets.isEmpty {
      notice("Connect an environment to see diagnostics.")
    } else if !SessionAccess.shared.allows("diagnostics:read", on: scope.model) {
      notice("This connection does not have access to diagnostics and usage.")
    } else {
      ResourceMonitorSections(diagnostics: diagnostics)
        .task(id: diagnostics.subscription) { await diagnostics.follow() }
      LiveProcessesSection(diagnostics: diagnostics)
      ResourceHistorySection(diagnostics: diagnostics)
      TraceSections(diagnostics: diagnostics)
      // Its form waits for the tables, so that a search result scrolls to the right place.
      if diagnostics.traces.settled, diagnostics.processes.settled, diagnostics.resources.settled { TelemetryExportSection(scope: scope) }
    }
  }

  private func notice(_ text: String) -> some View { Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
}

// MARK: - Shared parts

/// "Updated just now", "Checked 5m ago": the time in the code font.
struct DiagnosticsAge: View {
  let prefix: String
  let at: JSON

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { _ in
      let label = DiagnosticsFormat.ago(at)
      let value = label.hasSuffix(" ago") ? String(label.dropLast(4)) : label
      HStack(spacing: 0) {
        Text(prefix).textStyle(.xs2)
        Text(value).textStyle(.xs2, mono: prefix != "Checked " || value != label).monospacedDigit()
        if value != label { Text(" ago").textStyle(.xs2) }
      }
      .foregroundStyle(Theme.mutedForeground.opacity(0.6)).fixedSize()
    }
  }
}

struct DiagnosticsRefresh: View {
  let label: String
  let tooltip: String?
  let refreshing: Bool
  var small = false
  let action: () -> Void

  var body: some View {
    Button(action: action) { WebRefreshIcon(refreshing: refreshing, size: small ? 12 : 14) }
      .buttonStyle(.web(small ? .ghost : .ghostMuted, size: small ? .iconMicro : .iconXs))
      .webDisabled(refreshing).accessibilityLabel(label).webTooltip(tooltip, describes: false)
  }
}

/// `StatsGrid`: four numbers in a row, or two by two in a narrow window.
private struct DiagnosticsStats: View {
  struct Stat {
    let title, value: String
    var tooltip: String?
    var color = Theme.foreground
  }

  let stats: [Stat]

  var body: some View {
    HStack(spacing: 0) {
      ForEach(stats.indices, id: \.self) { index in
        let stat = stats[index]
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(6)) {
            Text(stat.title).textStyle(.xs2, .medium).tracking(Zoom.px(1.1)).textCase(.uppercase).lineLimit(1)
              .foregroundStyle(Theme.mutedForeground.opacity(0.7))
            if let tooltip = stat.tooltip { DiagnosticsInfo(text: tooltip, title: stat.title) }
          }
          Text(stat.value).textStyle(.lg, .semibold, mono: true).monospacedDigit().foregroundStyle(stat.color).lineLimit(1)
        }
        .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { if index > 0 { Theme.border.opacity(0.6).frame(width: Theme.borderWidth) } }
      }
    }
  }
}

private struct DiagnosticsInfo: View {
  let text, title: String
  @State private var hovering = false

  var body: some View {
    Icon(.info, size: 12).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground.opacity(0.6))
      .frame(width: Zoom.px(14), height: Zoom.px(14)).contentShape(Rectangle()).onHover { hovering = $0 }
      .webTooltip(text).accessibilityLabel("\(title) information")
  }
}

/// A table without rows says why.
private struct DiagnosticsEmpty: View {
  let text: String

  var body: some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16))
  }
}

/// The failures of one card's requests.
private struct DiagnosticsErrors: View {
  let errors: [(text: String, warning: Bool)]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      ForEach(errors.indices, id: \.self) { index in
        DiagnosticsError(errors[index].text, color: errors[index].warning ? Theme.warningForeground : Theme.destructive)
      }
    }
    .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12))
  }
}

private func reported(_ query: DiagnosticsModel.Query) -> [(text: String, warning: Bool)] {
  let message = DiagnosticsFormat.some(query.data?["error"])?["message"]?.string
  return [message, query.error].compactMap { $0 }.map { ($0, false) }
}

// MARK: - Processes

private struct LiveProcessesSection: View {
  let diagnostics: DiagnosticsModel
  @State private var collapsed: Set<Int> = []

  private typealias Format = DiagnosticsFormat

  var body: some View {
    let query = diagnostics.processes
    let data = query.data
    let processes = visible(data?["processes"]?.array ?? [])
    let errors = reported(query)
    SettingsSection("Live Processes") {
      if let at = data?["readAt"] { DiagnosticsAge(prefix: "Checked ", at: at) } else { DiagnosticsChecking() }
      DiagnosticsRefresh(label: "Refresh process diagnostics", tooltip: "Refresh process diagnostics", refreshing: query.pending) {
        Task { await diagnostics.loadProcesses() }
      }
    } content: {
      DiagnosticsStats(stats: [
        .init(title: "Child Processes", value: data.map { Format.count($0["processCount"]) } ?? "..."),
        .init(
          title: "CPU", value: data.map { Format.percent($0["totalCpuPercent"]?.number) } ?? "...",
          tooltip:
            "Total CPU across live child processes of the current server process. The desktop shell and other parent processes are not included."),
        .init(
          title: "Memory", value: data.map { Format.bytes($0["totalRssBytes"]) } ?? "...",
          tooltip:
            "Total resident memory across live child processes of the current server process. The desktop shell and other parent processes are not included."),
        .init(title: "Server PID", value: data.map { String($0["serverPid"]?.int ?? 0) } ?? "..."),
      ])
      if !errors.isEmpty { DiagnosticsErrors(errors: errors) }
      DiagnosticsTable(
        columns: [
          .init("Name", 0.24), .init("CPU", 0.08, trailing: true), .init("Memory", 0.1, trailing: true), .init("Command", 0.33),
          .init("PID", 0.08, trailing: true), .init("Type", 0.11), .init("Kill", 0.06, trailing: true),
        ], minWidth: 1040, end: 16, limit: 576,
        empty: processes.isEmpty ? query.settled ? "No live descendant processes found." : "Loading live processes..." : nil
      ) {
        ForEach(processes, id: \.["pid"]?.int) { row($0) }
      }
    }
    .task { await diagnostics.loadProcesses() }
  }

  private func row(_ process: JSON) -> some View {
    let (pid, depth, command) = (process["pid"]?.int ?? 0, process["depth"]?.int ?? 0, process["command"]?.string ?? "")
    let folds = process["childPids"]?.array?.isEmpty == false
    let agent = command.range(of: #"\b(codex|claude|opencode|cursor)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    return DiagnosticsRow {
      DiagnosticsProcessName(
        name: Format.name(process), command: command, depth: min(depth, 6), dot: Theme.success.opacity(0.8),
        collapsed: folds ? collapsed.contains(pid) : nil
      ) { collapsed.formSymmetricDifference([pid]) }
      DiagnosticsValue(Format.percent(process["cpuPercent"]?.number))
      DiagnosticsValue(Format.bytes(process["rssBytes"]))
      Text(command).foregroundStyle(Theme.mutedForeground).lineLimit(1).webTooltip(command, variant: .code, describes: false)
      DiagnosticsValue(String(pid), Theme.mutedForeground)
      Text(depth > 0 ? "Subprocess" : agent ? "Agent" : "Process").foregroundStyle(Theme.mutedForeground).lineLimit(1)
      DiagnosticsSignals(disabled: !diagnostics.maintains || !diagnostics.signaling.isEmpty) { diagnostics.signal(process, key: String(pid), $0) }
    }
  }

  /// `visibleProcessTree`: the list is in tree order, so a closed row hides the deeper ones after it.
  private func visible(_ processes: [JSON]) -> [JSON] {
    var closed: Int?
    return processes.filter { process in
      let depth = process["depth"]?.int ?? 0
      if let level = closed, depth > level { return false }
      closed = collapsed.contains(process["pid"]?.int ?? 0) ? depth : nil
      return true
    }
  }
}

private struct DiagnosticsChecking: View {
  var body: some View { Text("Checking").textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.5)) }
}

// MARK: - Resource history

private struct ResourceHistorySection: View {
  let diagnostics: DiagnosticsModel
  @State private var minutes = 15

  private typealias Format = DiagnosticsFormat
  private static let buckets = [5: 30_000.0, 15: 60_000, 30: 120_000, 60: 300_000]

  var body: some View {
    let query = diagnostics.resources
    let data = query.data
    let errors = reported(query)
    SettingsSection("Resource History") {
      WebToggleGroup(selection: $minutes, options: DiagnosticsModel.windows).accessibilityLabel("Resource history period")
      if let at = data?["readAt"] { DiagnosticsAge(prefix: "Checked ", at: at) } else { DiagnosticsChecking() }
      DiagnosticsRefresh(label: "Refresh resource history", tooltip: "Refresh resource history", refreshing: query.pending) {
        Task { await load() }
      }
    } content: {
      DiagnosticsStats(stats: [
        .init(
          title: "CPU Time", value: data.map { Format.cpuTime($0["totalCpuSecondsApprox"]?.number ?? 0) } ?? "...",
          tooltip:
            "Approximate active CPU time for the T3 server root process and its descendants during the selected window. It grows only while sampled processes use CPU and older samples leave as the window moves."
        ),
        .init(
          title: "Samples", value: data.map { Format.count($0["retainedSampleCount"]) } ?? "...",
          tooltip:
            "In-memory process samples retained by the server. The server samples only while diagnostics is open, and this resets when the server restarts."
        ),
        .init(
          title: "Interval",
          value: data.map { $0["sampleIntervalMs"]?.number == 0 ? "On demand" : Format.duration($0["sampleIntervalMs"]?.number) } ?? "..."),
        .init(title: "Processes", value: data.map { ($0["topProcesses"]?.array?.count ?? 0).formatted() } ?? "..."),
      ])
      if !errors.isEmpty { DiagnosticsErrors(errors: errors) }
      chart(data?["buckets"]?.array ?? []).padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(12))
      table(data?["topProcesses"]?.array ?? [], settled: query.settled)
    }
    .task(id: minutes) {
      while !Task.isCancelled {
        await load()
        try? await Task.sleep(for: .seconds(5))
      }
    }
  }

  private func load() async {
    await diagnostics.loadResources(["windowMs": .number(Double(minutes) * 60_000), "bucketMs": .number(Self.buckets[minutes] ?? 60_000)])
  }

  private func chart(_ buckets: [JSON]) -> some View {
    let most = max(1, buckets.compactMap { $0["maxCpuPercent"]?.number }.max() ?? 0)
    return HStack(spacing: Zoom.px(4)) {
      ForEach(buckets, id: \.["startedAt"]?.string) { bucket in
        let (average, peak) = (bucket["avgCpuPercent"]?.number ?? 0, bucket["maxCpuPercent"]?.number ?? 0)
        ZStack {
          DiagnosticsBar(share: max(0.02, peak / most), color: Theme.foreground.opacity(0.15))
          DiagnosticsBar(share: max(0.02, average / most), color: Theme.foreground.opacity(0.6))
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
        .webTooltip("Avg \(Format.percent(average)), peak \(Format.percent(peak))")
        .accessibilityElement().accessibilityLabel("Average CPU \(Format.percent(average)), peak CPU \(Format.percent(peak))")
      }
    }
    .padding(Zoom.px(8)).frame(maxWidth: .infinity).frame(height: Zoom.px(112))
    .background(Theme.muted.opacity(0.1), in: rounded(Theme.Radius.sm))
  }

  private func table(_ processes: [JSON], settled: Bool) -> some View {
    let shallowest = processes.filter { $0["isServerRoot"]?.bool != true }.compactMap { $0["depth"]?.int }.min()
    return DiagnosticsTable(
      columns: [
        .init("Process", 0.24), .init("CPU Time", 0.1, trailing: true), .init("Current", 0.1, trailing: true),
        .init("Average", 0.1, trailing: true), .init("Peak", 0.1, trailing: true), .init("Max Mem", 0.1, trailing: true),
        .init("Command", 0.16), .init("PID", 0.1, trailing: true),
      ], minWidth: 980, limit: 576,
      empty: processes.isEmpty
        ? settled ? "No process resource samples found for this window." : "Collecting process resource samples..." : nil
    ) {
      ForEach(processes, id: \.["processKey"]?.string) { process in
        let (root, command, name) = (process["isServerRoot"]?.bool == true, process["command"]?.string ?? "", Format.name(process))
        DiagnosticsRow {
          DiagnosticsProcessName(
            name: name.count <= 42 ? name : "\(name.prefix(39))...", command: command,
            depth: root ? 0 : shallowest.map { min(6, max(1, (process["depth"]?.int ?? 0) - $0 + 1)) } ?? 0,
            dot: root ? Theme.warning.opacity(0.9) : Theme.success.opacity(0.8)
          )
          .accessibilityLabel("\(root ? "Root" : "Child") process \(name)")
          DiagnosticsValue(Format.cpuTime(process["cpuSecondsApprox"]?.number ?? 0))
          DiagnosticsValue(Format.percent(process["currentCpuPercent"]?.number))
          DiagnosticsValue(Format.percent(process["avgCpuPercent"]?.number))
          DiagnosticsValue(Format.percent(process["maxCpuPercent"]?.number))
          DiagnosticsValue(Format.bytes(process["maxRssBytes"]))
          Text(command).foregroundStyle(Theme.mutedForeground).lineLimit(1).webTooltip(command, variant: .code, describes: false)
          DiagnosticsValue(String(process["pid"]?.int ?? 0), Theme.mutedForeground)
        }
      }
    }
  }
}

// MARK: - Traces

private struct TraceSections: View {
  let diagnostics: DiagnosticsModel
  @State private var opening = false
  @State private var openFailure: String?

  private typealias Format = DiagnosticsFormat

  var body: some View {
    let query = diagnostics.traces
    summary(query).task { await diagnostics.loadTraces() }
    failures(query)
    common(query)
    slowest(query)
    logs(query)
    names(query)
  }

  private func empty(_ query: DiagnosticsModel.Query, _ loading: String, _ none: String) -> DiagnosticsEmpty {
    DiagnosticsEmpty(text: query.settled ? none : loading)
  }

  private func list(_ query: DiagnosticsModel.Query, _ key: String) -> [JSON] { query.data?[key]?.array ?? [] }

  private func summary(_ query: DiagnosticsModel.Query) -> some View {
    let data = query.data
    let folder = diagnostics.app.config["observability"]?["logsDirectoryPath"]?.string
    let partial = Format.some(data?["partialFailure"])?.bool == true
    let failure = Format.some(data?["error"])?["message"]?.string.map { message in
      (
        partial ? "Some trace files could not be read, so diagnostics may be incomplete. \(message)" : message, partial
      )
    }
    let errors: [(text: String, warning: Bool)] = [openFailure.map { ($0, false) }, failure, query.error.map { ($0, false) }].compactMap { $0 }
    let marked = { (key: String, color: Color) in (data?[key]?.int ?? 0) > 0 ? color : Theme.foreground }
    let count = { (key: String) in data.map { Format.count($0[key]) } ?? "..." }
    return SettingsSection("Trace Diagnostics") {
      if let at = data?["readAt"] { DiagnosticsAge(prefix: "Checked ", at: at) } else { DiagnosticsChecking() }
      WebButton(icon: .folderOpen, label: "Open logs folder", variant: .ghostMuted, size: .iconXs, iconSize: 14) {
        if let folder { open(folder) }
      }
      .webDisabled(folder == nil || opening || !SessionAccess.shared.allows("orchestration:operate", on: diagnostics.app))
      .webTooltip("Open logs folder", describes: false)
      DiagnosticsRefresh(label: "Refresh trace diagnostics", tooltip: "Refresh trace diagnostics", refreshing: query.pending) {
        Task { await diagnostics.loadTraces() }
      }
    } content: {
      DiagnosticsStats(stats: [
        .init(title: "Spans", value: count("recordCount")),
        .init(title: "Failures", value: count("failureCount"), color: marked("failureCount", Theme.destructive)),
        .init(
          title: "Slow Spans", value: count("slowSpanCount"),
          tooltip: data.map { "Spans with a duration of \(Format.duration($0["slowSpanThresholdMs"]?.number)) or longer." }
            ?? "Spans at or above the configured slow-span threshold.",
          color: marked("slowSpanCount", Theme.warningForeground)),
        .init(title: "Parse Errors", value: count("parseErrorCount"), color: marked("parseErrorCount", Theme.warningForeground)),
      ])
      if !errors.isEmpty { DiagnosticsErrors(errors: errors) }
    }
  }

  private func open(_ folder: String) {
    (opening, openFailure) = (true, nil)
    Task {
      do { try await diagnostics.app.openInPreferredEditor(folder) } catch { openFailure = "\(error)" }
      opening = false
    }
  }

  private func failures(_ query: DiagnosticsModel.Query) -> some View {
    let rows = list(query, "latestFailures")
    return SettingsSection("Latest Failures") {
      if rows.isEmpty {
        empty(query, "Loading failures...", "No failed spans found.")
      } else {
        DiagnosticsTable(
          columns: [.init("Span", 0.37), .init("Cause", 0.418), .init("Duration", 0.116), .init("Ended", 0.096)], minWidth: 640, gutter: 16, head: 10
        ) {
          ForEach(rows.indices, id: \.self) { index in
            DiagnosticsRow(padding: 12, top: true) {
              span(rows[index]["name"])
              DiagnosticsText(text: rows[index]["cause"]?.string ?? "")
              DiagnosticsValue(Format.duration(rows[index]["durationMs"]?.number))
              age(rows[index]["endedAt"])
            }
          }
        }
      }
    }
  }

  private func common(_ query: DiagnosticsModel.Query) -> some View {
    let rows = list(query, "commonFailures")
    return SettingsSection("Most Common Failures") {
      if rows.isEmpty {
        empty(query, "Loading failure groups...", "No repeated failures found.")
      } else {
        DiagnosticsTable(
          columns: [.init("Span", 0.38), .init("Count", 0.091), .init("Cause", 0.419), .init("Last Seen", 0.11)], minWidth: 760, gutter: 16, head: 10
        ) {
          ForEach(rows.indices, id: \.self) { index in
            DiagnosticsRow(padding: 12, top: true) {
              span(rows[index]["name"])
              DiagnosticsValue(Format.count(rows[index]["count"]))
              DiagnosticsText(text: rows[index]["cause"]?.string ?? "")
              age(rows[index]["lastSeenAt"])
            }
          }
        }
      }
    }
  }

  private func slowest(_ query: DiagnosticsModel.Query) -> some View {
    let rows = list(query, "slowestSpans")
    return SettingsSection("Slowest Spans") {
      if rows.isEmpty {
        empty(query, "Loading slow spans...", "No spans found.")
      } else {
        DiagnosticsTable(
          columns: [.init("Span", 0.44), .init("Duration", 0.14), .init("Ended", 0.12), .init("Trace", 0.3)], minWidth: 900, gutter: 16, head: 10
        ) {
          ForEach(rows.indices, id: \.self) { index in
            DiagnosticsRow(padding: 12, top: true) {
              span(rows[index]["name"])
              DiagnosticsValue(Format.duration(rows[index]["durationMs"]?.number))
              age(rows[index]["endedAt"])
              TraceIdCell(id: rows[index]["traceId"]?.string ?? "")
            }
          }
        }
      }
    }
  }

  private func logs(_ query: DiagnosticsModel.Query) -> some View {
    let rows = list(query, "latestWarningAndErrorLogs")
    return SettingsSection("Span Logs") {
      if rows.isEmpty {
        empty(query, "Loading recent logs...", "No warnings or errors found.")
      } else {
        DiagnosticsTable(
          columns: [.init("Time", 0.11), .init("Level", 0.09), .init("Span", 0.24), .init("Message", 0.26), .init("Trace", 0.3)],
          minWidth: 920, gutter: 16, head: 10
        ) {
          ForEach(rows.indices, id: \.self) { index in
            DiagnosticsRow(padding: 12, top: true) {
              age(rows[index]["seenAt"])
              Text(rows[index]["level"]?.string ?? "").textStyle(.xs2, .medium, mono: true).textCase(.uppercase).lineLimit(1)
                .foregroundStyle(Theme.foreground.opacity(0.8)).padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2))
                .background(Theme.muted, in: rounded(Theme.Radius.sm))
              span(rows[index]["spanName"], lines: 1)
              DiagnosticsText(text: rows[index]["message"]?.string ?? "", lines: 2, expand: "Show full message")
              TraceIdCell(id: rows[index]["traceId"]?.string ?? "")
            }
          }
        }
      }
    }
  }

  private func names(_ query: DiagnosticsModel.Query) -> some View {
    let rows = list(query, "topSpansByCount")
    return SettingsSection("Top Span Names") {
      if rows.isEmpty {
        empty(query, "Loading span names...", "No spans found.")
      } else {
        DiagnosticsTable(
          columns: [.init("Span", 0.48), .init("Count", 0.13), .init("Failures", 0.13), .init("Average", 0.13), .init("Max", 0.13)],
          minWidth: 760, gutter: 16, head: 10
        ) {
          ForEach(rows.indices, id: \.self) { index in
            DiagnosticsRow(padding: 12, top: true) {
              span(rows[index]["name"])
              DiagnosticsValue(Format.count(rows[index]["count"]))
              DiagnosticsValue(Format.count(rows[index]["failureCount"]))
              DiagnosticsValue(Format.duration(rows[index]["averageDurationMs"]?.number))
              DiagnosticsValue(Format.duration(rows[index]["maxDurationMs"]?.number))
            }
          }
        }
      }
    }
  }

  private func span(_ name: JSON?, lines: Int? = nil) -> some View {
    Text(name?.string ?? "").textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(lines).webLineBreaks()
  }

  private func age(_ at: JSON?) -> some View { DiagnosticsValue(Format.ago(at), Theme.mutedForeground) }
}

private struct TraceIdCell: View {
  let id: String
  @State private var copied = false

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Text(id.count <= 32 ? id : "\(id.prefix(18))...\(id.suffix(10))").textStyle(.xs2, mono: true).foregroundStyle(Theme.mutedForeground)
        .lineLimit(1).webTooltip(id, variant: .code, describes: false)
      Spacer(minLength: 0)
      WebButton(icon: .copy, label: "Copy full trace ID", variant: .ghostMuted, size: .iconMicro, iconSize: 12) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
        copied = true
      }
      .webTooltip(copied ? "Copied" : "Copy full trace ID", describes: false)
      .task(id: copied) {
        guard copied else { return }
        try? await Task.sleep(for: .milliseconds(1200))
        copied = false
      }
    }
  }
}

// MARK: - OpenTelemetry export

/// TelemetryExportSettings.tsx.
private struct TelemetryExportSection: View {
  let scope: SettingsScope

  var body: some View {
    SettingsSection("OpenTelemetry export") {
      if scope.project == nil, let machine = SettingsModel.shared.machine, let model = scope.models.first(where: { $0.key == machine }) {
        TelemetryExportForm(model: model, label: scope.state.label(model)).id(machine)
      } else {
        VStack(alignment: .leading, spacing: Zoom.px(32)) {
          SettingsScopeSentence(scope: scope)
          SettingsScopeChoices(environments: scope.state, notice: "Choose one environment to configure its telemetry exports.")
        }
        .padding(.horizontal, Zoom.px(24)).padding(.top, Zoom.px(24)).padding(.bottom, Zoom.px(48))
        .frame(maxWidth: Zoom.px(896)).frame(maxWidth: .infinity)
      }
    }
    .settingsTarget("OpenTelemetry export", "Traces endpoint", "Metrics endpoint", "Logs endpoint")
  }
}

private struct TelemetryExportForm: View {
  let model: AppModel
  let label: String
  @State private var draft: [String: String] = [:]
  @State private var checks: [String: Check] = [:]
  @State private var saving = false
  @State private var message: String?

  private struct Check: Equatable {
    let url: String
    var result: JSON?
  }

  private static let signals = ["traces", "metrics", "logs"]

  private func key(_ signal: String, _ part: String = "Url") -> String { "otlp\(signal.capitalized)\(part)" }
  private func saved(_ signal: String) -> String { model.serverSettings["observability"]?[key(signal)]?.string ?? "" }
  private func value(_ signal: String) -> String { draft[signal] ?? saved(signal) }
  private func trimmed(_ signal: String) -> String { value(signal).trimmingCharacters(in: .whitespaces) }

  private var running: JSON { model.config["observability"] ?? .null }

  /// The address in use when the server was started with one.
  private func override(_ signal: String) -> (url: String, label: String, variable: String?)? {
    guard let url = running[key(signal)]?.string, let source = running[key(signal, "Source")]?.string,
      let label = ["environment": "Set by environment", "bootstrap": "Set by desktop"][source]
    else { return nil }
    return (url, label, running[key(signal, "Variable")]?.string)
  }

  private static func isHttp(_ url: String) -> Bool { url.range(of: "^https?://.", options: [.regularExpression, .caseInsensitive]) != nil }

  var body: some View {
    let edits = SessionAccess.shared.allows("settings:write", on: model)
    let canCheck = edits && model.capabilities["otlpEndpointCheck"]?.bool == true
    let changed = Self.signals.filter { trimmed($0) != saved($0) }
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      Text(
        "Send traces, metrics, and logs to an OTLP HTTP receiver. Restart the server to apply. Environment variables override these settings."
      )
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      if !edits {
        Text("This connection lacks permission to change settings on \(label).").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      ForEach(Self.signals, id: \.self) { field($0, edits: edits, canCheck: canCheck) }
      HStack(spacing: Zoom.px(12)) {
        Text(message ?? "").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        Spacer(minLength: 0)
        HStack(spacing: Zoom.px(8)) {
          WebButton("Discard", variant: .outline, size: .xs) {
            (draft, message) = ([:], nil)
            guard canCheck else { return }
            for signal in Self.signals where override(signal) == nil && checks[signal]?.url != saved(signal) { check(signal, saved(signal)) }
          }
          WebButton(saving ? "Saving…" : "Save", size: .xs) { save(changed) }
        }
        .webDisabled(changed.isEmpty || saving || !edits)
      }
    }
    .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(16))
    .task(id: canCheck) {
      guard canCheck else { return }
      for signal in Self.signals { check(signal, override(signal)?.url ?? saved(signal)) }
    }
  }

  private func field(_ signal: String, edits: Bool, canCheck: Bool) -> some View {
    let override = override(signal)
    let url = override?.url ?? trimmed(signal)
    let state = canCheck ? status(url, checks[signal]) : nil
    let shown = override.map { [$0.label, state?.label].compactMap { $0 }.joined(separator: " · ") } ?? state?.label
    let used = running[key(signal)]?.string ?? ""
    let title = "\(signal.capitalized) endpoint"
    return VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack(spacing: Zoom.px(12)) {
        HStack(spacing: Zoom.px(6)) {
          if shown != nil {
            Circle().fill(state?.dot ?? Theme.mutedForeground.opacity(0.4)).frame(width: Zoom.px(8), height: Zoom.px(8))
              .frame(width: Zoom.px(12), height: Zoom.px(12))
          }
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        }
        Spacer(minLength: 0)
        if let shown { Text(shown).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      }
      HStack(spacing: Zoom.px(8)) {
        WebInput(
          "http://localhost:4318/v1/\(signal)",
          text: Binding { value(signal) } set: { text in
            draft[signal] = text.trimmingCharacters(in: .whitespaces) == saved(signal) ? nil : text
            message = nil
          }, size: .sm, invalid: !trimmed(signal).isEmpty && !Self.isHttp(trimmed(signal))
        )
        .webDisabled(saving || !edits).accessibilityLabel(title)
        .webTooltip("Enter an HTTP or HTTPS endpoint, or leave empty to disable export.")
        if canCheck {
          WebButton("Test", variant: .outline, size: .sm) { check(signal, url) }
            .webDisabled(!Self.isHttp(url) || checks[signal].map { $0.url == url && $0.result == nil } == true)
        }
      }
      if saved(signal) != used || override?.variable != nil {
        Text(LocalizedStringKey("Running: \(used.isEmpty ? "Disabled" : used)" + (override?.variable.map { " from `\($0)`" } ?? "")))
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).tint(Theme.mutedForeground)
      }
    }
  }

  private func status(_ url: String, _ check: Check?) -> (label: String, dot: Color) {
    if url.isEmpty { return ("Off", Theme.mutedForeground.opacity(0.4)) }
    guard let check, check.url == url else { return ("Not checked", Theme.mutedForeground.opacity(0.4)) }
    guard let result = check.result else { return ("Checking…", Theme.warning) }
    switch result["_tag"]?.string {
    case "Accepted": return ("Connected · \(Int((result["latencyMs"]?.number ?? 0).rounded())) ms", Theme.success)
    case "Rejected": return ("Rejected · HTTP \(result["status"]?.int ?? 0)", Theme.destructive)
    default: return (result["timedOut"]?.bool == true ? "Timed out" : "Unreachable", Theme.destructive)
    }
  }

  private func check(_ signal: String, _ url: String) {
    guard Self.isHttp(url), let connection = model.viewConnection else { return }
    let attempt = Check(url: url)
    checks[signal] = attempt
    Task {
      let result = try? await connection.call("server.checkOtlpEndpoint", payload: ["signal": .string(signal), "url": .string(url)])
      guard checks[signal] == attempt else { return }
      checks[signal] = result.map { Check(url: url, result: $0) }
    }
  }

  private func save(_ changed: [String]) {
    guard changed.allSatisfy({ trimmed($0).isEmpty || Self.isHttp(trimmed($0)) }) else { return }
    let values = Dictionary(uniqueKeysWithValues: changed.map { (key($0), JSON.string(value($0))) })
    (saving, message) = (true, nil)
    Task {
      if await model.updateSettings(SettingsPatch.set("observability", .object(values))) {
        (draft, message) = ([:], "Saved. Restart the server to apply.")
      }
      saving = false
    }
  }
}
