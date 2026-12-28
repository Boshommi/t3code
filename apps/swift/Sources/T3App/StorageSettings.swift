import SwiftUI
import T3Core
import T3Net

/// Settings → Storage (StorageSettings.tsx, DatabaseStorageNotice.tsx): the
/// database, cleanup rules and the last run, and how long usage history stays.
struct StorageSettingsView: View {
  let model: AppModel
  @State private var database: JSON = .null
  @State private var report: JSON = .null
  @State private var running = false
  @State private var error: String?
  @State private var confirmingReclaim = false
  @State private var restarting = false

  private var canWrite: Bool { SessionAccess.shared.allows("settings:write", on: model) }

  var body: some View {
    let cleanup = model.capabilities["storageCleanup"]?.bool == true ? model.serverSettings["storageCleanup"] : nil
    databaseSection
      .task(id: model.key) { await follow("server.getDatabaseStorage") { database = $0 } }
      .task(id: model.key) { await follow("server.getStorageCleanupReport") { report = $0 } }
    if let cleanup {
      Group {
        worktrees(cleanup)
        SettingsSection("Artifacts and logs") {
          days(
            cleanup, "browserArtifactsAfterDays", "Delete old browser artifacts",
            "Delete saved browser captures after this many days. Older capture links will no longer open.", initial: 30)
          days(
            cleanup, "logsAfterDays", "Delete old rotated logs",
            "Delete inactive rotated log files after this many days. Current logs are kept.", initial: 30)
        }
      }
      .disabled(!canWrite)
    }
    runSection(cleanup)
    if let retention = model.serverSettings["usageHistoryRetentionDays"] { usageHistory(retention) }
    if let error { Text(error).foregroundStyle(Theme.error).font(Theme.Text.xs).padding(.horizontal, 16) }
    SettingsErrorRow(model: model)
  }

  // MARK: Database

  private var databaseSection: some View {
    let size = database["databaseBytes"]?.number ?? 0
    let free = database["reclaimableBytes"]?.number ?? 0
    let incremental = database["incrementalVacuumEnabled"]?.bool == true
    let canReclaim = database[incremental ? "canReclaimIncremental" : "canReclaim"]?.bool == true
    let failure = database["reclaimFailure"]?.string
    let minutes = max(1, Int(((size - free) / 1_073_741_824 / 2).rounded(.up)))
    let offline = "It will be offline for about \(minutes) min."
    return SettingsSection("Database") {
      SettingsRow("Size") { value(Self.bytes(database["databaseBytes"]?.number)) }
      SettingsRow(
        "Reclaim freed database space",
        description: failure.map { "The last attempt failed: \($0)" }
          ?? (free < 1_048_576 ? nil
            : !canReclaim ? nil
            : incremental ? "Shrinks on its own over time. Reclaiming it now restarts T3 Code there. \(offline)" : "Restarts T3 Code there. \(offline)")
      ) {
        value(Self.bytes(database["reclaimableBytes"]?.number))
        if canReclaim, free >= 1_048_576 {
          Button(restarting && failure == nil ? "Restarting…" : "Reclaim") { confirmingReclaim = true }
            .controlSize(.small).disabled((restarting && failure == nil) || !canWrite)
        }
      }
      if !canReclaim, free >= 1_073_741_824, let command = database["compactCommand"]?.string {
        SettingsRow(
          "Run this on the machine",
          description: "\(command)\nIt restarts the background service. Quit the desktop app first if it hosts the environment."
        ) { Button("Copy command") { copyToPasteboard(command) }.controlSize(.small) }
      }
    }
    .alert("Reclaim \(Self.bytes(free)) on \(model.label)?", isPresented: $confirmingReclaim) {
      Button("Cancel", role: .cancel) {}
      Button("Restart and reclaim") { Task { await reclaim() } }
    } message: {
      Text(
        "T3 Code on \(model.label) stops, rebuilds its database, and starts again. \(offline) Running agents stop when it restarts.")
    }
  }

  private func reclaim() async {
    restarting = true
    do {
      _ = try await model.setupCall("server.reclaimDatabaseSpace", [:])
      error = nil
    } catch {
      restarting = false
      self.error = setupErrorMessage(error, fallback: "Could not reclaim space on \(model.label).")
    }
  }

  // MARK: Cleanup rules

  private func worktrees(_ cleanup: JSON) -> some View {
    let keep = cleanup["worktreeKeepWhen"]?.string ?? "uncommitted-changes"
    return SettingsSection("Cleanup") {
      toggle(
        cleanup, "worktreeOnDelete", "Delete worktrees with deleted threads",
        "Remove unused worktrees when active or archived threads are deleted. Worktrees with local changes are kept.")
      toggle(
        cleanup, "worktreeOnMerge", "Delete merged worktrees",
        "Remove worktrees whose pull request is merged and whose commits are included in the default branch.")
      days(
        cleanup, "worktreeAfterDays", "Delete inactive worktrees",
        "Remove worktrees after their threads have been inactive for this many days. Branches and thread history are kept.", initial: 30)
      if model.capabilities["settledWorktreeCleanup"]?.bool == true {
        days(
          cleanup, "worktreeSettledAfterDays", "Delete settled worktrees",
          "Remove worktrees this many days after their thread settles. Set 0 days to remove them at the next cleanup. Branches and thread history are kept.",
          initial: 7, minimum: 0)
      }
      toggle(cleanup, "worktreeUnchanged", "Delete unchanged worktrees", "Remove worktrees with no commits beyond the default branch.")
      SettingsRow("Keep worktrees with local changes", description: Self.keepDetail(keep)) {
        Picker("Keep worktrees with local changes", selection: Binding(
          get: { keep }, set: { value in save("worktreeKeepWhen", .string(value)) })
        ) {
          Text("Any local files").tag("any-local-files")
          Text("Uncommitted changes").tag("uncommitted-changes")
          Text("Edited tracked files").tag("tracked-changes")
        }
        .settingsPicker()
      }
    }
  }

  private static func keepDetail(_ keep: String) -> String {
    switch keep {
    case "any-local-files": "Includes ignored files, except node_modules. Kept worktrees lose only node_modules."
    case "tracked-changes":
      "Deletes untracked and ignored files, including .env. Kept worktrees lose only installed packages and build caches."
    default:
      "Keeps edits and untracked files. Deletes ignored files, including .env. Kept worktrees lose only installed packages and build caches."
    }
  }

  private func toggle(_ cleanup: JSON, _ key: String, _ title: String, _ detail: String) -> some View {
    SettingsToggleRow(
      title, description: detail, isOn: Binding(get: { cleanup[key]?.bool ?? false }, set: { save(key, .bool($0)) }))
  }

  private func days(_ cleanup: JSON, _ key: String, _ title: String, _ detail: String, initial: Int, minimum: Int = 1) -> some View {
    let current = cleanup[key]?.int
    return SettingsRow(title, description: detail) {
      if let current {
        DaysField(days: current, range: minimum...3650) { await model.updateSettings(SettingsPatch.storageCleanup(key, .number(Double($0)))) }
      }
      SettingsSwitch(isOn: Binding(get: { current != nil }, set: { save(key, $0 ? .number(Double(initial)) : .null) }))
        .accessibilityLabel(title)
    }
  }

  private func save(_ key: String, _ value: JSON) { Task { await model.updateSettings(SettingsPatch.storageCleanup(key, value)) } }

  // MARK: Last run

  private func runSection(_ cleanup: JSON?) -> some View {
    let anyRule = cleanup.map { rules in
      ["worktreeAfterDays", "worktreeSettledAfterDays", "browserArtifactsAfterDays", "logsAfterDays"].contains { rules[$0]?.int != nil }
        || ["worktreeOnMerge", "worktreeOnDelete", "worktreeUnchanged"].contains { rules[$0]?.bool == true }
        || (model.serverSettings["projectSettingsOverrides"]?.object ?? [:]).values.contains { $0["worktreeCleanup"]?["mode"]?.string == "custom" }
    } ?? true
    let entries = report["entries"]?.array ?? []
    return SettingsSection("Last run") {
      SettingsRow("Delete now", description: anyRule ? lastCleanup : "Turn on a cleanup rule to use this.") {
        Button(running ? "Deleting…" : "Delete now") { Task { await run() } }.controlSize(.small).disabled(running || !anyRule || !canWrite)
      }
      if !entries.isEmpty {
        DisclosureGroup("What it did") {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(entries.prefix(100).enumerated()), id: \.offset) { _, entry in entryRow(entry) }
            if let omitted = report["omittedCount"]?.int, omitted > 0 || entries.count > 100 {
              Text("\(omitted + max(0, entries.count - 100)) more not shown").foregroundStyle(Theme.mutedForeground)
            }
          }
          .font(Theme.Text.xs)
          .padding(.top, 8)
        }
        .font(Theme.Text.sm)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
    }
  }

  private func entryRow(_ entry: JSON) -> some View {
    let outcome = entry["outcome"]?.string ?? ""
    let path = entry["path"]?.string
    let name = path.map { ($0 as NSString).lastPathComponent }
      ?? (entry["kind"]?.string == "logs" ? "Rotated logs" : entry["kind"]?.string == "worktree" ? "Worktrees" : "Browser artifacts")
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(outcome.capitalized).foregroundStyle(outcome == "failed" ? Theme.error : Theme.mutedForeground).frame(width: 60, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        Text(name).lineLimit(1).truncationMode(.middle).help(path ?? name)
        Text([entry["threadTitle"]?.string, entry["reason"]?.string].compactMap { $0 }.joined(separator: " · "))
          .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if let bytes = entry["bytes"]?.number ?? entry["bytesFreed"]?.number { value(Self.bytes(bytes)) }
    }
  }

  private var lastCleanup: String {
    guard !report.isNull else { return "Cleanup hasn't run yet." }
    let counts = report["counts"] ?? .null
    let failed = counts["failed"]?.int ?? 0
    let when = report["finishedAt"]?.string.flatMap(Sidebar.parse).map {
      Date(timeIntervalSince1970: $0 / 1000).formatted(.relative(presentation: .named))
    } ?? ""
    return "Last run \(when). \(Self.bytes(report["bytesFreed"]?.number)) recovered. \(counts["removed"]?.int ?? 0) removed, \(counts["kept"]?.int ?? 0) kept"
      + (failed > 0 ? ", \(failed) failed" : "")
  }

  // MARK: Usage history

  private func usageHistory(_ retention: JSON) -> some View {
    let days = retention.int
    let choices = [30, 92, 180, 365]
    return SettingsSection("Usage history") {
      SettingsRow(
        "Keep usage history",
        description: "How long the environment keeps the usage it read from your agents, such as Claude history that Claude itself deletes after 30 days."
      ) {
        Picker("Keep usage history", selection: Binding(
          get: { days ?? 0 },
          set: { value in Task { await model.updateSettings(SettingsPatch.usageHistoryRetention(days: value == 0 ? nil : value)) } })
        ) {
          ForEach((days.map { choices.contains($0) ? choices : ([$0] + choices).sorted() }) ?? choices, id: \.self) { Text("\($0) days").tag($0) }
          Text("Unlimited").tag(0)
        }
        .settingsPicker()
        .disabled(!canWrite)
      }
    }
  }

  private func value(_ text: String) -> some View {
    Text(text).font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground).monospacedDigit()
  }

  static func bytes(_ value: Double?) -> String {
    value.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—"
  }

  /// Both are streams in the contract: the latest value, then updates.
  private func follow(_ method: String, into apply: @escaping (JSON) -> Void) async {
    apply(.null)
    guard let connection = model.viewConnection else { return }
    do {
      for try await values in connection.stream(method, payload: [:]) {
        if let last = values.last { apply(last) }
      }
    } catch {}
  }

  private func run() async {
    running = true
    defer { running = false }
    do {
      report = try await model.setupCall("server.runStorageCleanup", [:])
      error = nil
    } catch {
      self.error = setupErrorMessage(error, fallback: "Could not run cleanup on \(model.label).")
    }
  }
}
