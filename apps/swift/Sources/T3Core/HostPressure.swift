import Foundation

/// contracts resourceTelemetry.ts `HostPressure` with client-runtime
/// hostPressureDismissals.ts: which machine warnings show and how they hide.
public struct HostPressure: Equatable, Sendable {
  public enum Kind: String, CaseIterable, Codable, Sendable { case memory, disk, cpu, io }
  public enum Level: Sendable { case none, elevated, severe }

  public struct Agent: Equatable, Sendable {
    public let threadId: String?
    public let agent: String
    public let memoryBytes: Double
    public let cpuCores: Double?
  }

  public struct MacMemory: Equatable, Sendable {
    public let since: Double
    public let agentBytes: Double?
  }

  public var levels: [Kind: Level] = [:]
  public var diskFreeBytes: Double?
  public var agents: [Agent] = []
  public var macMemory: MacMemory?
  /// `macOSMemory: null`: macOS reports pressure that T3's share does not explain.
  var macMemoryBelowThreshold = false
  /// Nil from a server that does not send episode times.
  var severeSince: [Kind: Double]?

  public init?(_ json: JSON?) {
    guard let json, json.object != nil else { return nil }
    for kind in Kind.allCases {
      switch json[kind.rawValue]?.string {
      case "elevated": levels[kind] = .elevated
      case "severe": levels[kind] = .severe
      default: break
      }
    }
    diskFreeBytes = json["diskFreeBytes"]?.number
    agents = (json["heaviestAgents"]?.array ?? []).map {
      Agent(
        threadId: $0["threadId"]?.string, agent: $0["agent"]?.string ?? "Agent",
        memoryBytes: $0["memoryBytes"]?.number ?? 0, cpuCores: $0["cpuCores"]?.number)
    }
    if let memory = json["macOSMemory"] {
      if let since = memory["since"]?.number {
        macMemory = MacMemory(since: since, agentBytes: memory["agentBytes"]?.number)
      } else {
        macMemoryBelowThreshold = true
      }
    }
    if let since = json["severeSince"]?.object {
      severeSince = Dictionary(
        since.compactMap { key, value in Kind(rawValue: key).flatMap { kind in value.number.map { (kind, $0) } } },
        uniquingKeysWith: { first, _ in first })
    }
  }

  public subscript(kind: Kind) -> Level { levels[kind] ?? .none }

  /// `hostPressureWarningKinds`, most actionable first.
  public var warnings: [Kind] {
    let severe = Kind.allCases.filter { self[$0] == .severe }
    if macMemoryBelowThreshold { return severe.filter { $0 != .memory } }
    return macMemory != nil && self[.memory] == .elevated ? [.memory] + severe : severe
  }

  /// `hostPressureRanking`: whether agents are listed by CPU rather than memory.
  public var ranksByCPU: Bool {
    let rank = { (level: Level) in level == .severe ? 2 : level == .elevated ? 1 : 0 }
    return macMemory == nil && rank(self[.cpu]) > rank(self[.memory])
  }

  /// SidebarThreadHostPressureLine.tsx: what a thread's agent uses when it is among the heaviest during a warning.
  public func note(threadId: String) -> String? {
    guard macMemory != nil || self[.memory] == .severe || self[.cpu] == .severe,
      let agent = agents.first(where: { $0.threadId == threadId }) else { return nil }
    let cores = ranksByCPU ? agent.cpuCores : nil
    let usage = cores.map { "\($0.formatted()) \($0 == 1 ? "core" : "cores")" } ?? Bytes.format(agent.memoryBytes)
    return "Using \(usage) while this machine is \(ranksByCPU ? "overloaded" : "low on memory"). Stopping it helps the rest."
  }

  func episode(_ kind: Kind) -> Double? {
    if kind == .memory, let macMemory { return macMemory.since }
    return severeSince?[kind]
  }

  public enum Hide: Sendable { case untilClear, hour, tomorrow }
  public var canHideUntilClear: Bool { severeSince != nil }

  public struct Dismissal: Codable, Equatable, Sendable {
    public let environmentId: String
    public let kind: Kind
    /// The episode's start (server epoch ms); a later episode shows again.
    public let since: Double?
    /// When it may show again (epoch ms); nil hides it until the episode ends.
    public let until: Double?
  }

  /// `shownHostPressureKinds`.
  public func shown(environmentId: String, dismissals: [Dismissal], now: Date) -> [Kind] {
    let now = now.timeIntervalSince1970 * 1000
    return warnings.filter { kind in
      !dismissals.contains {
        $0.environmentId == environmentId && $0.kind == kind
          && ($0.until.map { now < $0 } ?? ($0.since == episode(kind)))
      }
    }
  }

  /// `hideHostPressure` for the kinds the notice displayed.
  public func hiding(
    _ kinds: [Kind], environmentId: String, _ hide: Hide, dismissals: [Dismissal], now: Date, calendar: Calendar = .current
  ) -> [Dismissal] {
    let ms = now.timeIntervalSince1970 * 1000
    let added = kinds.map { kind in
      let since = episode(kind)
      let until: Double? =
        switch hide {
        case .tomorrow: Self.tomorrow(now, calendar).timeIntervalSince1970 * 1000
        case .untilClear where since != nil: nil
        default: ms + 3_600_000
        }
      return Dismissal(environmentId: environmentId, kind: kind, since: since, until: until)
    }
    return dismissals.filter { old in
      !(old.environmentId == environmentId && kinds.contains(old.kind)) && (old.until.map { ms < $0 } ?? true)
    } + added
  }

  /// 9:00 the next local day.
  private static func tomorrow(_ now: Date, _ calendar: Calendar) -> Date {
    let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
    return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
  }

  /// `hostPressureTitle`.
  public static func title(_ kind: Kind, name: String?) -> String {
    switch kind {
    case .memory: name.map { "\($0) is low on memory" } ?? "Low on memory"
    case .disk: name.map { "\($0) is almost out of disk space" } ?? "Almost out of disk space"
    case .io: name.map { "Disk I/O waits on \($0)" } ?? "Disk I/O waits"
    case .cpu: name.map { "\($0) is overloaded" } ?? "Machine overloaded"
    }
  }

  /// `hostPressureSummary`, for several machines' first warnings.
  public static func summary(_ kinds: [Kind]) -> String {
    let count = kinds.count
    guard let kind = kinds.first, kinds.allSatisfy({ $0 == kind }) else { return "\(count) machines need attention" }
    switch kind {
    case .memory: return "\(count) machines are low on memory"
    case .disk: return "\(count) machines are almost out of disk space"
    case .io: return "\(count) machines have disk I/O waits"
    case .cpu: return "\(count) machines are overloaded"
    }
  }

  /// `hostPressureExplanation`; without one machine's reading it leaves out the numbers.
  public static func explanation(_ kind: Kind, _ pressure: HostPressure?) -> String {
    switch kind {
    case .memory:
      return pressure?.macMemoryMessage
        ?? "Agents keep waiting while the system frees up memory, so they may stop responding. Stopping the largest agent helps the rest."
    case .disk:
      let advice = "Remove worktrees you no longer need."
      guard let free = pressure?.diskFreeBytes else { return "Agents fail once the disk is full. \(advice)" }
      return "\(Bytes.format(free)) left where T3 Code keeps its data and worktrees. Agents fail once it is full. \(advice)"
    case .cpu: return "Some tasks are waiting for a free CPU."
    case .io: return "Some tasks are waiting for disk reads or writes."
    }
  }

  public var macMemoryMessage: String? {
    guard let macMemory else { return nil }
    guard let bytes = macMemory.agentBytes else {
      return "macOS can include local agents and their tools in T3 Code’s memory total."
    }
    return "Local agents and their tools use about \(Bytes.format(bytes)). macOS can include this in T3 Code’s memory total."
  }
}

public enum Bytes {
  /// formatBytes.ts: binary units, three significant digits.
  public static func format(_ bytes: Double) -> String {
    if bytes.rounded() < 1024 { return "\(Int(max(0, bytes).rounded())) B" }
    let units = ["KB", "MB", "GB", "TB"]
    var (value, unit) = (bytes / 1024, 0)
    while digits(value).rounded >= 1024, unit < units.count - 1 { (value, unit) = (value / 1024, unit + 1) }
    return String(format: "%.\(digits(value).count)f %@", value, units[unit])
  }

  private static func digits(_ value: Double) -> (rounded: Double, count: Int) {
    let two = (value * 100).rounded() / 100
    if two < 10 { return (two, 2) }
    let one = (value * 10).rounded() / 10
    return one < 100 ? (one, 1) : (value.rounded(), 0)
  }
}

/// contracts `HostResourcesSnapshot` with hostStorage.ts `summarizeHostStorage`.
public struct HostResources: Equatable, Sendable {
  public struct Usage: Equatable, Sendable {
    public let free: Double
    public let total: Double
    public var used: Double { total - free }
    public var percent: Int { total > 0 ? Int((min(1, max(0, used / total)) * 100).rounded()) : 0 }

    init(free: Double, total: Double) {
      self.free = min(total, max(0, free))
      self.total = total
    }
  }

  public struct Disk: Equatable, Sendable, Identifiable {
    public let mount: String
    public let name: String
    public let usage: Usage
    public let holdsT3: Bool
    public var id: String { mount }
  }

  public let sampledAt: Double
  /// 0–1; nil when the host cannot measure it.
  public let cpu: Double?
  public let cpuCount: Int
  public let memory: Usage
  /// The volume T3 stores its data on, else every disk together.
  public let storage: Usage?
  public let disks: [Disk]
  /// Nil when mounts overlap (a WSL disk inside a Windows drive).
  public let combined: Usage?
  /// Whether `storage` is the volume T3 stores its data on.
  public let storageHoldsT3: Bool

  public init(_ json: JSON) {
    sampledAt = json["sampledAt"]?.number ?? 0
    cpu = json["cpuUtilization"]?.number
    cpuCount = json["cpuCount"]?.int ?? 0
    memory = Usage(free: json["availableMemoryBytes"]?.number ?? 0, total: json["totalMemoryBytes"]?.number ?? 0)
    let mounted = (json["disks"]?.array ?? []).filter { ($0["totalBytes"]?.number ?? 0) > 0 }
    disks = mounted.map { disk in
      let mount = disk["mount"]?.string ?? ""
      let label = disk["label"]?.string
      let drive = mount.range(of: #"^[A-Za-z]:\\?$"#, options: .regularExpression) != nil ? "\(mount.prefix(1).uppercased()):" : nil
      return Disk(
        mount: mount, name: drive.map { drive in label.map { "\($0) (\(drive))" } ?? drive } ?? label ?? mount,
        usage: Usage(free: disk["freeBytes"]?.number ?? 0, total: disk["totalBytes"]?.number ?? 0),
        holdsT3: disk["isT3Storage"]?.bool == true)
    }
    let wsl = mounted.filter { $0["isWslDrive"]?.bool == true }.count
    combined = disks.isEmpty || (wsl > 0 && wsl < mounted.count)
      ? nil : Usage(free: disks.reduce(0) { $0 + $1.usage.free }, total: disks.reduce(0) { $0 + $1.usage.total })
    if let free = json["diskFreeBytes"]?.number, let total = json["diskTotalBytes"]?.number, total > 0 {
      (storage, storageHoldsT3) = (Usage(free: free, total: total), true)
    } else {
      (storage, storageHoldsT3) = (combined ?? disks.first?.usage, false)
    }
  }
}
