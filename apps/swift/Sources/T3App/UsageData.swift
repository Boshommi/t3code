import Foundation
import SwiftUI
import T3Core

// Ports of packages/shared/src/usageMerge.ts, usageFormat.ts and usageLimits.ts,
// plus the provider presentation from apps/web/src/components/usage/usageProviders.ts.

enum UsageProvider {
  static let order = ["codex", "claude", "grok", "cursor", "opencode", "antigravity", "pi", "githubCopilot", "muse"]

  static func label(_ provider: String) -> String {
    [
      "codex": "Codex", "claude": "Claude Code", "grok": "Grok", "cursor": "Grok Build", "opencode": "OpenCode",
      "antigravity": "Antigravity", "pi": "Pi", "githubCopilot": "GitHub Copilot", "muse": "Muse Code",
    ][provider] ?? provider
  }

  static func driver(_ provider: String) -> String { provider == "claude" ? "claudeAgent" : provider }

  static func color(_ provider: String) -> Color {
    switch provider {
    case "codex": Theme.foreground
    case "claude": Color(hex: 0xD97757)
    case "grok": Theme.foreground.opacity(0.72)
    case "cursor": Color(hex: 0x8B8B8B)
    case "opencode": Color(hex: 0x5B9BBD)
    case "antigravity": Color(hex: 0x8C7BD1)
    case "pi": Color(hex: 0x4D9F8A)
    case "githubCopilot": Color(hex: 0xBE62BB)
    case "muse": Color(hex: 0x0866FF)
    default: Theme.foreground
    }
  }

  static func color(driver: String) -> Color { color(driver == "claudeAgent" ? "claude" : driver) }
}

enum UsageFormat {
  private static let currency: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .currency
    formatter.currencyCode = "USD"
    formatter.minimumFractionDigits = 2
    formatter.maximumFractionDigits = 2
    return formatter
  }()
  private static let integer: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .decimal
    formatter.maximumFractionDigits = 0
    return formatter
  }()

  static func usd(_ value: Double) -> String { currency.string(from: NSNumber(value: value)) ?? "$0.00" }
  static func count(_ value: Double) -> String { integer.string(from: NSNumber(value: value.rounded())) ?? "0" }

  static func tokens(_ value: Double) -> String {
    guard abs(value.rounded()) >= 1e3 else { return count(value) }
    // The unit is chosen after rounding, so 999,999 reads 1M rather than 1000K.
    var unit = 1
    while abs(value) / pow(1e3, Double(unit)) >= 999.5, unit < 4 { unit += 1 }
    let scaled = value / pow(1e3, Double(unit))
    let digits = abs(scaled) >= 100 ? 0 : abs(scaled) >= 10 ? 1 : 2
    let text = String(format: "%.\(digits)f", (scaled * pow(10, Double(digits))).rounded() / pow(10, Double(digits)))
    return text.replacing(/\.0+$/, with: "") + ["", "K", "M", "B", "T"][unit]
  }

  static func percent(_ share: Double, digits: Int = 1) -> String {
    let percent = share * 100
    let smallest = pow(10, -Double(digits))
    if percent > 0 && percent < smallest { return "<" + String(format: "%.\(digits)f", smallest) + "%" }
    if percent < 100 && percent > 100 - smallest { return ">" + String(format: "%.\(digits)f", 100 - smallest) + "%" }
    return String(format: "%.\(digits)f", percent) + "%"
  }

  static func duration(_ seconds: TimeInterval) -> String {
    // Time still left under a minute counts as a minute.
    let minutes = seconds > 0 ? max(1, Int(seconds / 60)) : 0
    let days = minutes / 1440
    let hours = minutes % 1440 / 60
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes % 60)m" }
    return "\(minutes % 60)m"
  }

  static func dayShort(_ day: String) -> String {
    guard let date = UsageWindow.dayFormatter.date(from: day) else { return day }
    return english("MMM d", date)
  }

  /// The hour a bucket starts in; one the clock repeats in autumn names its zone.
  static func hour(_ date: Date) -> String {
    let calendar = Calendar.current
    let repeated = [-3600.0, 3600].contains { offset in
      let other = date.addingTimeInterval(offset)
      return calendar.isDate(date, inSameDayAs: other) && calendar.component(.hour, from: date) == calendar.component(.hour, from: other)
    }
    return english((hour12 ? "h a" : "HH':00'") + (repeated ? " zzz" : ""), date)
  }

  static func dayAndHour(_ date: Date) -> String { english(hour12 ? "MMM d, h a" : "MMM d, HH':00'", date) }

  /// "3 PM today", as the chart's tooltip has it.
  static func relativeHour(_ date: Date, to reference: Date) -> String {
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: reference)).day
    return days == 0 ? "\(hour(date)) today" : days == 1 ? "\(hour(date)) yesterday" : dayAndHour(date)
  }

  /// timestampFormat.ts `formatUpcomingTimestamp`.
  static func upcoming(_ date: Date, now: Date) -> String {
    let calendar = Calendar.current
    let time = ClientSettings.formatTime(date)
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    if days == 0 { return time }
    if days == 1 { return "tomorrow at \(time)" }
    if days == -1 { return "yesterday at \(time)" }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return "\(date.formatted(sameYear ? .dateTime.month(.defaultDigits).day() : .dateTime.year().month(.defaultDigits).day())) \(time)"
  }

  /// `resolveHour12`: the system's clock unless the setting forces one.
  private static var hour12: Bool {
    switch ClientSettings.timestampFormat {
    case "12-hour": true
    case "24-hour": false
    default: DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true
    }
  }

  private static func english(_ format: String, _ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    return formatter.string(from: date)
  }

  static func date(_ iso: String?) -> Date? {
    guard let iso else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso))
      ?? (try? Date.ISO8601FormatStyle().parse(iso))
  }
}

/// `makeWindow`: calendar days in the viewer's zone, or the rolling past 24 hours by hour.
struct UsageWindow: Equatable {
  let sinceDay: String
  let untilDay: String
  let timeZone: String
  /// Set for the hourly window.
  let since: Date?
  let until: Date?

  /// A wire format: fixed digits and calendar whatever the user's locale.
  static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  init(days: Int, now: Date = Date()) {
    let format = Self.dayFormatter
    timeZone = TimeZone.current.identifier
    untilDay = format.string(from: now)
    if days == 1 {
      let until = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
      let since = until.addingTimeInterval(-86_400)
      self.since = since
      self.until = until
      sinceDay = format.string(from: since)
    } else {
      since = nil
      until = nil
      // Calendar arithmetic, not fixed seconds, so a DST change lands on the right day.
      let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: now) ?? now
      sinceDay = format.string(from: start)
    }
  }

  var hourly: Bool { since != nil }

  var label: String {
    if let since, let until { return "\(UsageFormat.dayAndHour(since)) to \(UsageFormat.dayAndHour(until))" }
    return "\(UsageFormat.dayShort(sinceDay)) to \(UsageFormat.dayShort(untilDay))"
  }

  var payload: JSON {
    var fields: [String: JSON] = [
      "sinceDay": .string(sinceDay), "untilDay": .string(untilDay), "timeZone": .string(timeZone),
      "resolution": .string(hourly ? "hour" : "day"),
    ]
    if let since, let until {
      fields["sinceTime"] = .string(since.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
      fields["untilTime"] = .string(until.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
    }
    return .object(fields)
  }

  /// Every period in the window, so the chart draws empty days as zero.
  var periods: [Date] {
    if let since, let until {
      return stride(from: since.timeIntervalSince1970, to: until.timeIntervalSince1970, by: 3600)
        .map { Date(timeIntervalSince1970: $0) }
    }
    guard var day = Self.dayFormatter.date(from: sinceDay), let last = Self.dayFormatter.date(from: untilDay) else { return [] }
    var days: [Date] = []
    while day <= last {
      days.append(day)
      day = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? last.addingTimeInterval(1)
    }
    return days
  }
}

struct UsageSplit: Equatable {
  var cost = 0.0
  var tokens = 0.0
}

struct UsageProviderTotals: Equatable, Identifiable {
  let id: String
  var cost = 0.0
  var tokens = 0.0
  var sessions = 0.0
  var costShare = 0.0
  var tokenShare = 0.0
}

struct UsageTokenSplit: Equatable {
  var uncachedInput = 0.0, cachedInput = 0.0, cacheCreation = 0.0, output = 0.0
  /// Part of `output`.
  var reasoning = 0.0

  mutating func add(_ totals: JSON) {
    uncachedInput += totals["uncachedInputTokens"]?.number ?? 0
    cachedInput += totals["cachedInputTokens"]?.number ?? 0
    cacheCreation += totals["cacheCreationTokens"]?.number ?? 0
    output += totals["outputTokens"]?.number ?? 0
    reasoning += totals["reasoningTokens"]?.number ?? 0
  }

  var input: Double { uncachedInput + cachedInput + cacheCreation }
}

struct UsageModelTotals: Equatable, Identifiable {
  let model: String
  let provider: String
  var cost = 0.0
  var tokens = 0.0
  var split = UsageTokenSplit()
  var unpricedTokens = 0.0
  var records = 0.0
  var unpricedRecords = 0.0
  var costShare = 0.0
  var tokenShare = 0.0
  var id: String { "\(provider):\(model)" }
  /// Every record lacked rates: the cost is unknown, not zero.
  var costUnknown: Bool { records > 0 && unpricedRecords >= records }
  /// Cache writes count as misses: that input was processed in full.
  var cacheHitRate: Double? { split.input == 0 ? nil : split.cachedInput / split.input }
  var costPerMillion: Double? {
    let priced = tokens - unpricedTokens
    return priced <= 0 || costUnknown ? nil : cost / priced * 1_000_000
  }
}

/// Whether every cached token had a price to save against.
struct UsageCacheSavings: Equatable {
  var amount = 0.0
  private var hasRecords = false, hasPriced = false, hasUnknown = false

  mutating func add(_ bucket: JSON) {
    let number = { (key: String) in bucket[key]?.number ?? 0 }
    if number("records") > 0 { hasRecords = true }
    let cached = bucket["totals"]?["cachedInputTokens"]?.number ?? 0
    guard cached != 0 else { return }
    amount += number("cacheSavingsUsd")
    if let priced = bucket["pricedCachedInputTokens"]?.number {
      if priced > 0 { hasPriced = true }
      if priced < cached { hasUnknown = true }
      return
    }
    // Older summaries only price records split by category, so any unsplit cost is unknown.
    let split = bucket["categoryCostUsd"].map { category in
      ["input", "cacheRead", "cacheWrite", "output"].map { category[$0]?.number ?? 0 }.reduce(0, +)
    }
    let known = number("unpricedRecords") == 0
      && (split.map { number("costUsd") - $0 < 1e-5 } ?? (bucket["costSource"]?.string == "modelPriced"))
    if known || number("cacheSavingsUsd") != 0 { hasPriced = true }
    if !known { hasUnknown = true }
  }

  var text: String {
    guard hasRecords, hasPriced || !hasUnknown else { return "Unavailable" }
    return UsageFormat.usd(amount) + (hasUnknown ? " (partial)" : "")
  }
}

struct UsagePeriod: Equatable, Identifiable {
  let id: String
  let date: Date
  var cost = 0.0
  var tokens = 0.0
  var byProvider: [String: UsageSplit] = [:]
}

struct UsageCategoryCost: Equatable {
  var input = 0.0, cacheRead = 0.0, cacheWrite = 0.0, output = 0.0, unsplit = 0.0
}

struct UsageSpeedCost: Equatable {
  var standard = 0.0, fast = 0.0, ultrafast = 0.0, premium = 0.0
}

struct MergedUsage: Equatable {
  var cost = 0.0
  var split = UsageTokenSplit()
  var totalTokens = 0.0
  var records = 0.0
  var unpricedRecords = 0.0
  var sessions = 0.0
  var cacheSavings = UsageCacheSavings()
  var providers: [UsageProviderTotals] = []
  var models: [UsageModelTotals] = []
  /// Oldest first.
  var periods: [UsagePeriod] = []
  var categoryCost = UsageCategoryCost()
  var speedCost = UsageSpeedCost()
  var duplicateSources: [String] = []
  /// Environments whose server speaks another version of the summary; `behind` is the older one.
  var excluded: [(id: String, label: String, behind: Bool)] = []

  static func == (left: Self, right: Self) -> Bool {
    left.cost == right.cost && left.split == right.split && left.sessions == right.sessions && left.providers == right.providers
      && left.models == right.models && left.periods == right.periods && left.categoryCost == right.categoryCost
      && left.speedCost == right.speedCost
  }

  var unpricedShare: Double { records == 0 ? 0 : unpricedRecords / records }

  /// Providers with tokens or cost, in presentation order.
  var activeProviders: [String] {
    let active = Set(providers.filter { $0.tokens > 0 || $0.cost > 0 }.map(\.id))
    return UsageProvider.order.filter(active.contains)
  }
}

struct UsageEnvironment {
  let id: String
  let label: String
  let summary: JSON
}

extension MergedUsage {
  /// `mergeUsage`: each transcript directory counts once even when several
  /// environments read it; the newest complete scan owns it.
  init(_ environments: [UsageEnvironment], hiding hidden: Set<String>, only: UsageModelTotals? = nil) {
    let current = environments.filter { Self.reads($0.summary) }
    excluded = environments.filter { !Self.reads($0.summary) }
      .map { ($0.id, $0.label, ($0.summary["contractVersion"]?.int ?? 0) < 6) }
    let readAt = { (env: UsageEnvironment) in UsageFormat.date(env.summary["readAt"]?.string) ?? .distantPast }
    let ordered = current.sorted { readAt($0) != readAt($1) ? readAt($0) > readAt($1) : $0.id < $1.id }
    let sources = { (env: UsageEnvironment) in
      (env.summary["sources"]?.array ?? []).filter { !hidden.contains($0["fingerprint"]?["provider"]?.string ?? "") }
    }
    let buckets = { (env: UsageEnvironment) in env.summary["buckets"]?.array ?? [] }

    var owner: [String: String] = [:]
    var ownerScan: [String: (env: UsageEnvironment, source: JSON)] = [:]
    var sessionsByKey: [String: Double] = [:]
    for status in ["ok", "partial", "failed"] {
      for env in ordered {
        for source in sources(env) where source["status"]?.string == status {
          let key = Self.fingerprintKey(source)
          if owner[key] != nil {
            duplicateSources.append("\(env.label): \(source["fingerprint"]?["resolvedHomePath"]?.string ?? "")")
            continue
          }
          owner[key] = env.id
          ownerScan[key] = (env, source)
          sessionsByKey[key] = source["distinctSessions"]?.number ?? 0
        }
      }
    }

    // A newer partial scan may hold usage recorded after an older complete one:
    // keep only the cells the complete scan lacks, since aggregated cells cannot
    // be reconciled without double counting.
    var supplemental: [String: Set<Int>] = [:]
    var seenByKey: [String: Set<String>] = [:]
    for env in ordered {
      for source in sources(env) where source["status"]?.string == "partial" {
        let key = Self.fingerprintKey(source)
        guard let scan = ownerScan[key], scan.source["status"]?.string == "ok", readAt(env) > readAt(scan.env) else { continue }
        var seen = seenByKey[key]
          ?? Set(Self.bucketIndices(scan.env.summary, scan.source).map { Self.cellKey(buckets(scan.env)[$0]) })
        var added = false
        for index in Self.bucketIndices(env.summary, source) where seen.insert(Self.cellKey(buckets(env)[index])).inserted {
          supplemental[env.id, default: []].insert(index)
          added = true
        }
        seenByKey[key] = seen
        if added { sessionsByKey[key] = max(sessionsByKey[key] ?? 0, source["distinctSessions"]?.number ?? 0) }
      }
    }

    var providerTotals: [String: UsageProviderTotals] = [:]
    var modelTotals: [String: UsageModelTotals] = [:]
    var periodTotals: [String: UsagePeriod] = [:]
    for env in current {
      var ownedProviders = Set<String>()
      var ownedSources = Set<String>()
      for source in sources(env) where source["status"]?.string != "missing" {
        let key = Self.fingerprintKey(source)
        guard owner[key] == env.id, let provider = source["fingerprint"]?["provider"]?.string else { continue }
        ownedProviders.insert(provider)
        ownedSources.insert(provider + "\u{0}" + (source["fingerprint"]?["resolvedHomePath"]?.string ?? ""))
        // Distinct within a directory; per-bucket counts would count a session once per day and model.
        let count = sessionsByKey[key] ?? 0
        sessions += count
        if count > 0 { providerTotals[provider, default: UsageProviderTotals(id: provider)].sessions += count }
      }
      for (index, bucket) in buckets(env).enumerated() {
        let provider = bucket["provider"]?.string ?? ""
        guard !hidden.contains(provider) else { continue }
        let owned = supplemental[env.id]?.contains(index) == true
          || (bucket["sourcePath"]?.string.map { ownedSources.contains(provider + "\u{0}" + $0) } ?? ownedProviders.contains(provider))
        guard owned else { continue }
        let model = bucket["model"]?.string ?? ""
        if let only, only.provider != provider || only.model != model { continue }
        let totals = bucket["totals"] ?? .null
        let number = { (key: String) in totals[key]?.number ?? 0 }
        // reasoningTokens is a subset of outputTokens and is not added again.
        let tokens = number("uncachedInputTokens") + number("cachedInputTokens") + number("cacheCreationTokens") + number("outputTokens")
        let cost = bucket["costUsd"]?.number ?? 0
        let records = bucket["records"]?.number ?? 0
        let unpriced = bucket["unpricedRecords"]?.number ?? 0

        self.cost += cost
        cacheSavings.add(bucket)
        split.add(totals)
        self.records += records
        unpricedRecords += unpriced
        if let category = bucket["categoryCostUsd"] {
          categoryCost.input += category["input"]?.number ?? 0
          categoryCost.cacheRead += category["cacheRead"]?.number ?? 0
          categoryCost.cacheWrite += category["cacheWrite"]?.number ?? 0
          categoryCost.output += category["output"]?.number ?? 0
        }
        speedCost.fast += bucket["fastCostUsd"]?.number ?? 0
        speedCost.ultrafast += bucket["ultrafastCostUsd"]?.number ?? 0
        speedCost.premium += bucket["speedPremiumUsd"]?.number ?? 0

        providerTotals[provider, default: UsageProviderTotals(id: provider)].cost += cost
        providerTotals[provider, default: UsageProviderTotals(id: provider)].tokens += tokens

        var modelEntry = modelTotals["\(provider) \(model)"] ?? UsageModelTotals(model: model, provider: provider)
        modelEntry.cost += cost
        modelEntry.tokens += tokens
        modelEntry.records += records
        modelEntry.unpricedRecords += unpriced
        modelEntry.split.add(totals)
        modelEntry.unpricedTokens += bucket["unpricedTokens"]?.number ?? (records > 0 ? tokens * unpriced / records : 0)
        modelTotals["\(provider) \(model)"] = modelEntry

        let hourStart = bucket["hourStart"]?.string
        let day = bucket["day"]?.string ?? ""
        guard let date = hourStart.flatMap(UsageFormat.date) ?? UsageWindow.dayFormatter.date(from: day) else { continue }
        let periodKey = hourStart.map { _ in "\(Int(date.timeIntervalSince1970))" } ?? day
        var period = periodTotals[periodKey] ?? UsagePeriod(id: periodKey, date: date)
        period.cost += cost
        period.tokens += tokens
        period.byProvider[provider, default: UsageSplit()].cost += cost
        period.byProvider[provider, default: UsageSplit()].tokens += tokens
        periodTotals[periodKey] = period
      }
    }

    totalTokens = split.input + split.output
    let total = (cost: cost, tokens: totalTokens)
    providers = providerTotals.values.map { entry in
      var entry = entry
      entry.costShare = total.cost == 0 ? 0 : entry.cost / total.cost
      entry.tokenShare = total.tokens == 0 ? 0 : entry.tokens / total.tokens
      return entry
    }
    .sorted { $0.cost > $1.cost }
    models = modelTotals.values.map { entry in
      var entry = entry
      entry.costShare = total.cost == 0 ? 0 : entry.cost / total.cost
      entry.tokenShare = total.tokens == 0 ? 0 : entry.tokens / total.tokens
      return entry
    }
    .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.tokens > $1.tokens }
    periods = periodTotals.values.sorted { $0.date < $1.date }
    categoryCost.unsplit = max(
      0, cost - categoryCost.input - categoryCost.cacheRead - categoryCost.cacheWrite - categoryCost.output)
    speedCost.standard = max(0, cost - speedCost.fast - speedCost.ultrafast)
  }

  /// USAGE_MERGE_COMPATIBLE_SINCE ... USAGE_CONTRACT_VERSION.
  static func reads(_ summary: JSON) -> Bool { (4...6).contains(summary["contractVersion"]?.int ?? 0) }

  /// `volumeId` keeps two Macs that share a hostname and home path from collapsing into one source.
  private static func fingerprintKey(_ source: JSON) -> String {
    let fingerprint = source["fingerprint"] ?? .null
    return ["hostId", "provider", "resolvedHomePath", "volumeId"].map { fingerprint[$0]?.string ?? "" }.joined(separator: " ")
  }

  private static func cellKey(_ bucket: JSON) -> String {
    [bucket["day"]?.string ?? "", bucket["hourStart"]?.string ?? "", bucket["provider"]?.string ?? "", bucket["model"]?.string ?? ""]
      .joined(separator: "\u{0}")
  }

  private static func bucketIndices(_ summary: JSON, _ source: JSON) -> [Int] {
    let provider = source["fingerprint"]?["provider"]?.string
    let path = source["fingerprint"]?["resolvedHomePath"]?.string
    let single = (summary["sources"]?.array ?? []).filter { $0["fingerprint"]?["provider"]?.string == provider }.count == 1
    return (summary["buckets"]?.array ?? []).enumerated().compactMap { index, bucket in
      guard bucket["provider"]?.string == provider else { return nil }
      let sourcePath = bucket["sourcePath"]?.string
      return sourcePath == path || (sourcePath == nil && single) ? index : nil
    }
  }
}
