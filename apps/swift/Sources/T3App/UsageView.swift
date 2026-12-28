import AppKit
import SwiftUI
import T3Core
import T3Net

enum UsageMetric: String, CaseIterable {
  case cost, tokens, limits

  var label: String { rawValue.capitalized }
}

/// The Usage window (UsagePage.tsx): spend and tokens from `server.getUsageSummary` across
/// environments, and subscription limits from each server's provider snapshots.
struct UsageView: View {
  let state: AppState
  @AppStorage("usage.metric") private var metric = UsageMetric.limits
  @AppStorage("usage.days") private var days = 30
  /// Comma-separated `UsageProvider` kinds the provider filter hides.
  @AppStorage("usage.hiddenProviders") private var hiddenProviders = ""
  /// `nil` is every environment.
  @State private var selection: Set<String>?
  @State private var store = UsageStore()
  @State private var refreshing = false
  /// Limits advance `now` on refresh rather than ticking: a live clock would repaint for nothing.
  @State private var limitsNow = Date()
  @State private var openModel: String?
  @State private var prices: PriceTarget?

  struct PriceTarget: Identifiable {
    var model: String?
    var id: String { model ?? "" }
  }

  static let periods = [
    (days: 1, label: "Past 24h", command: "usage.period.day"), (days: 7, label: "7 days", command: "usage.period.week"),
    (days: 30, label: "30 days", command: "usage.period.month"), (days: 90, label: "90 days", command: "usage.period.quarter"),
  ]

  private var hidden: Set<String> { Set(hiddenProviders.split(separator: ",").map(String.init)) }
  private var limits: Bool { metric == .limits }

  var body: some View {
    let environments = store.statuses(state)
    let selected = environments.filter { selection?.contains($0.id) ?? true }
    let shown = store.shown(selected, window: days, hiding: hidden)
    let readable = selected.contains(where: \.readable)
    VStack(spacing: 0) {
      GeometryReader { box in
        header(environments, selected, shown: shown, readable: readable, width: box.size.width - Zoom.px(28))
      }
      .frame(height: Zoom.px(48))
      .divider(.bottom)
      WebPage(width: .wide) { page(environments, selected, shown: shown, readable: readable) }
    }
    .task(id: "\(days)|\(environments.map { "\($0.id)\($0.connected)\($0.readable)" })") { await store.load(environments, days: days) }
    .task(id: "\(limits)|\(selected.filter(\.connected).map(\.id))") {
      guard limits else { return }
      limitsNow = Date()
      await refreshLimits(selected, automatic: true)
    }
    .task(id: state.environments.map { "\($0.key)\($0.viewConnection != nil)" }) {
      for model in state.environments { await SessionAccess.shared.load(model) }
    }
    .webDialog(isPresented: $openModel.present(), width: 768) {
      if let shown, let model = shown.usage.models.first(where: { $0.id == openModel }) {
        UsageModelDialog(model: model, usage: shown.only(model), window: shown.window, tokens: metric == .tokens) {
          openModel = nil
          prices = PriceTarget(model: model.model)
        }
      }
    }
    .webDialog(item: $prices, width: 896) { target in
      UsagePriceDialog(state: state, usage: environments, selection: selection, model: target.model)
    }
    .shortcutHandlers(shortcuts)
  }

  @ViewBuilder private func page(
    _ environments: [UsageEnvironmentStatus], _ selected: [UsageEnvironmentStatus], shown: UsageShown?, readable: Bool
  ) -> some View {
    let prompts = selected.flatMap { UsageAccess.prompts($0.model, label: $0.label, summary: $0.summary) }
    if !prompts.isEmpty {
      UsageAccessQuestion(prompts: prompts) {
        Task {
          await store.load(environments, days: days, fresh: true)
          await refreshLimits(selected, automatic: false)
        }
      }
    } else if selected.isEmpty {
      note("\(environments.isEmpty ? "Connect" : "Select") an environment to see \(limits ? "limits" : "usage").")
    } else if limits {
      UsageLimitsSection(environments: selected, hiddenDrivers: Set(hidden.map(UsageProvider.driver)), now: limitsNow)
    } else if !readable {
      VStack(spacing: Zoom.px(8)) {
        ForEach(selected) { Text(selected.count > 1 ? "\($0.label): \($0.error ?? "")" : $0.error ?? "") }
      }
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(48))
    } else if let shown {
      UsageOverview(
        usage: shown.usage, window: shown.window, tokens: metric == .tokens, messages: store.messages(selected, hiding: hidden),
        loading: store.loading(selected, shown: shown, refreshing: refreshing, hiding: hidden),
        sharesChatGpt: !hidden.contains("codex") && selected.contains(where: \.sharesChatGpt)
      ) { openModel = $0 }
    } else {
      UsageSkeleton()
    }
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }

  // MARK: Header

  private func header(
    _ environments: [UsageEnvironmentStatus], _ selected: [UsageEnvironmentStatus], shown: UsageShown?, readable: Bool, width: CGFloat
  ) -> some View {
    HStack(spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(12)) {
        HStack(spacing: Zoom.px(12)) {
          Text("Usage").textStyle(.sm, .medium).foregroundStyle(Theme.mutedForeground).fixedSize().accessibilityAddTraits(.isHeader)
          slash
          UsageEnvironmentMenu(
            environments: environments, selected: selected, selection: $selection, usage: limits ? nil : shown?.usage,
            showsStatus: !limits, refreshing: refreshing && !limits
          ) { prices = PriceTarget() }
          slash
          UsageProviderMenu(hidden: hidden) { hiddenProviders = $0.joined(separator: ",") }
        }
        if !limits, width >= Zoom.px(1280) {
          Text((shown?.window ?? UsageWindow(days: days)).label).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: 0)
        if width >= Zoom.px(896) {
          HStack(spacing: Zoom.px(8)) {
            if !limits {
              WebToggleGroup(
                selection: $days, options: Self.periods.map { .init($0.days, $0.label, help: help($0.label, $0.command)) }
              )
              .accessibilityElement(children: .contain).accessibilityLabel("Usage period")
            }
            WebToggleGroup(
              selection: $metric, options: UsageMetric.allCases.map { .init($0, $0.label, help: help($0.label, "usage.\($0.rawValue)")) }
            )
            .accessibilityElement(children: .contain).accessibilityLabel("Usage metric")
            refreshButton(environments, selected, readable: readable)
          }
        } else {
          HStack(spacing: Zoom.px(4)) {
            if !limits {
              WebSelect(
                "Usage period", selection: $days, options: Self.periods.map { .init($0.days, $0.label) }, size: .compact, variant: .ghost,
                align: .end)
            }
            WebSelect(
              "Usage metric", selection: $metric, options: UsageMetric.allCases.map { .init($0, $0.label) }, size: .compact,
              variant: .ghost, align: .end)
            refreshButton(environments, selected, readable: readable)
          }
          .fixedSize()
        }
      }
      WebAppModalClose()
    }
    .padding(.leading, Zoom.px(20)).padding(.trailing, Zoom.px(8))
    .frame(maxHeight: .infinity)
  }

  private var slash: some View {
    Text("/").textStyle(.sm).foregroundStyle(Theme.iconMuted).fixedSize().accessibilityHidden(true)
  }

  private func help(_ label: String, _ command: String) -> String {
    Shortcuts.shared.label(command).map { "\(label) (\($0))" } ?? label
  }

  private func refreshButton(
    _ environments: [UsageEnvironmentStatus], _ selected: [UsageEnvironmentStatus], readable: Bool
  ) -> some View {
    Button {
      Task {
        refreshing = true
        if limits {
          await refreshLimits(selected, automatic: false)
        } else {
          await store.load(environments, days: days, fresh: true, only: Set(selected.map(\.id)))
        }
        refreshing = false
      }
    } label: {
      WebRefreshIcon(refreshing: refreshing, color: Theme.mutedForeground)
    }
    .buttonStyle(.web(.ghost, size: .iconSm))
    .disabled(refreshing || (!limits && !readable))
    .accessibilityLabel(limits ? "Refresh limits" : "Refresh usage")
  }

  private var shortcuts: [String: () -> Bool] {
    var handlers: [String: () -> Bool] = [:]
    for option in UsageMetric.allCases {
      handlers["usage.\(option.rawValue)"] = {
        metric = option
        return true
      }
    }
    for period in Self.periods {
      handlers[period.command] = {
        guard !limits else { return false }
        days = period.days
        return true
      }
    }
    return handlers
  }

  private func refreshLimits(_ selected: [UsageEnvironmentStatus], automatic: Bool) async {
    let reads = selected.compactMap { environment -> Task<Void, Never>? in
      if !environment.connected { return nil }
      if automatic, let after = UsageLimitsRefresh.after[environment.id], Date() < after { return nil }
      return Task {
        await environment.model.providerCall("server.refreshProviders", ["limitsOnly": true, "fresh": .bool(!automatic)])
        UsageLimitsRefresh.after[environment.id] = Date().addingTimeInterval(300)
      }
    }
    for read in reads { await read.value }
    limitsNow = Date()
  }
}

/// Opening Limits refreshes providers at most every five minutes per environment, as the web does.
@MainActor private enum UsageLimitsRefresh {
  static var after: [String: Date] = [:]
}

// MARK: - Data

@MainActor struct UsageEnvironmentStatus: Identifiable {
  let model: AppModel
  let label: String
  let connected: Bool
  let readable: Bool
  let error: String?
  /// Waiting for a scan, or for the rest of one.
  let pending: Bool
  let summary: JSON?

  nonisolated var id: String { key }
  let key: String

  enum Progress: Equatable { case inactive, loading, stale, partway([String]), ready }

  func progress(refreshing: Bool) -> Progress {
    guard connected, error == nil else { return .inactive }
    guard let summary else { return .loading }
    if refreshing { return .stale }
    guard pending else { return .ready }
    let updating = (summary["sources"]?.array ?? []).filter { $0["refreshing"]?.bool == true }
      .compactMap { $0["fingerprint"]?["provider"]?.string }
    let providers = UsageProvider.order.filter(updating.contains)
    return providers.isEmpty ? .stale : .partway(providers)
  }

  func status(refreshing: Bool) -> String {
    if error != nil { return "Unavailable" }
    if let summary, !MergedUsage.reads(summary) { return "Update required" }
    guard connected else { return "Connecting…" }
    return switch progress(refreshing: refreshing) {
    case .loading: "Scanning…"
    case .stale: "Refreshing…"
    case .partway(let providers):
      providers.count == 1 ? "Updating \(UsageProvider.label(providers[0]))…" : "Updating \(providers.count) providers…"
    case .ready, .inactive: "Ready"
    }
  }

  var sharesChatGpt: Bool {
    (model.config["providers"]?.array ?? []).contains {
      $0["auth"]?["status"]?.string == "authenticated" && $0["auth"]?["subscriptionSharing"]?.bool == true
    }
  }
}

struct UsageShown {
  let window: UsageWindow
  let usage: MergedUsage
  let environments: [UsageEnvironment]
  /// Figures of the last period, on screen while the new one is read.
  let kept: Bool

  func only(_ model: UsageModelTotals) -> MergedUsage { MergedUsage(environments, hiding: [], only: model) }
}

struct UsageLoading: Equatable {
  var everyProvider = false
  var providers: Set<String> = []

  var partial: Bool { everyProvider || !providers.isEmpty }
  func covers(_ provider: String) -> Bool { everyProvider || providers.contains(provider) }
}

@MainActor @Observable final class UsageStore {
  private var window: UsageWindow?
  private var windowDays = 0
  private var answers: [String: JSON] = [:]
  private var errors: [String: String] = [:]
  private var pending: Set<String> = []
  /// Merging reads every bucket, so it happens once per change of what it depends on.
  @ObservationIgnored private var cache: (key: String, shown: UsageShown)?
  private var revision = 0

  func statuses(_ state: AppState) -> [UsageEnvironmentStatus] {
    state.environments.map { model in
      let connected = model.viewConnection != nil && model.phase == .live
      let readable = connected && SessionAccess.shared.allows("diagnostics:read", on: model)
      let access: String? = connected
        ? readable ? nil : "This connection does not have access to diagnostics and usage."
        : model.phase == .connecting ? nil : "This environment is not connected."
      return UsageEnvironmentStatus(
        model: model, label: state.label(model), connected: connected, readable: readable, error: access ?? errors[model.key],
        pending: pending.contains(model.key), summary: readable ? answers[model.key] : nil, key: model.key)
    }
  }

  /// Nil until an environment answered; then what fits, or the last period's figures while the new ones load.
  func shown(_ selected: [UsageEnvironmentStatus], window days: Int, hiding hidden: Set<String>) -> UsageShown? {
    let scope = "\(selected.map(\.id)) \(hidden.sorted())"
    let answered = selected.filter { $0.summary != nil }
    let waiting = selected.contains { $0.summary == nil && $0.error == nil }
    guard let window, windowDays == days, !answered.isEmpty || !waiting else {
      return cache.flatMap { cached in
        cached.key.hasPrefix(scope + "|")
          ? UsageShown(window: cached.shown.window, usage: cached.shown.usage, environments: cached.shown.environments, kept: true) : nil
      }
    }
    let key = "\(scope)|\(revision)"
    if let cache, cache.key == key { return cache.shown }
    let environments = answered.map { UsageEnvironment(id: $0.id, label: $0.label, summary: $0.summary ?? .null) }
    let shown = UsageShown(window: window, usage: MergedUsage(environments, hiding: hidden), environments: environments, kept: false)
    if !answered.isEmpty { cache = (key, shown) }
    return shown
  }

  func loading(_ selected: [UsageEnvironmentStatus], shown: UsageShown, refreshing: Bool, hiding hidden: Set<String>) -> UsageLoading {
    if shown.kept { return UsageLoading(everyProvider: true) }
    var loading = UsageLoading()
    for environment in selected {
      switch environment.progress(refreshing: refreshing) {
      case .loading, .stale: loading.everyProvider = true
      case .partway(let providers): loading.providers.formUnion(providers)
      case .inactive, .ready: break
      }
    }
    loading.providers.subtract(hidden)
    return loading
  }

  /// `usageSourceMessages`: scan warnings, with the skipped records counted once.
  func messages(_ selected: [UsageEnvironmentStatus], hiding hidden: Set<String>) -> [String] {
    var messages: [String] = []
    var malformed: [String: Int] = [:]
    for source in selected.flatMap({ $0.summary?["sources"]?.array ?? [] }) {
      let fingerprint = source["fingerprint"]
      let provider = fingerprint?["provider"]?.string ?? ""
      let status = source["status"]?.string
      let skipped = source["malformedRecords"]?.int ?? 0
      guard !hidden.contains(provider),
        status == "partial" || status == "failed" || provider == "cursor" || (status == "missing" && skipped > 0)
      else { continue }
      var message = source["message"]?.string ?? ""
      if skipped > 0 {
        let key = "\(fingerprint ?? .null)"
        malformed[key] = max(malformed[key] ?? 0, skipped)
        let warning = "\(skipped) malformed or inconsistent usage record(s) were skipped; usage may be incomplete."
        if message.hasSuffix(warning) { message = message.dropLast(warning.count).trimmingCharacters(in: .whitespaces) }
      }
      if !message.isEmpty, !messages.contains(message) { messages.append(message) }
    }
    let skipped = malformed.values.reduce(0, +)
    if skipped > 0 {
      messages.append(
        "\(skipped) malformed or inconsistent usage \(skipped == 1 ? "record was" : "records were") skipped; usage may be incomplete.")
    }
    return messages
  }

  /// `fresh` asks for new rates first and rescans; otherwise a scan of the last minute will do.
  func load(_ environments: [UsageEnvironmentStatus], days: Int, fresh: Bool = false, only: Set<String>? = nil) async {
    let window = UsageWindow(days: days)
    if windowDays != days {
      (answers, errors) = ([:], [:])
      revision += 1
    }
    (self.window, windowDays) = (window, days)
    let targets = environments.filter { $0.readable && only?.contains($0.id) ?? true && (fresh || answers[$0.id] == nil) }
    pending.formUnion(targets.map(\.id))
    await withTaskGroup(of: Void.self) { group in
      for target in targets { group.addTask { await self.read(target, window, fresh: fresh) } }
    }
  }

  private func read(_ target: UsageEnvironmentStatus, _ window: UsageWindow, fresh: Bool) async {
    guard let connection = target.model.viewConnection else { return }
    var payload = window.payload
    if let filter = target.model.serverSettings["usageModelFilter"], !filter.isNull { payload = payload.setting("modelFilter", filter) }
    let call = { (extra: [String: JSON]) in
      var input = payload
      for (key, value) in extra { input = input.setting(key, value) }
      return try await connection.call("server.getUsageSummary", payload: input)
    }
    let settled = { (summary: JSON) in summary["sources"]?.array?.contains { $0["refreshing"]?.bool == true } != true }
    // Read at the end: another period may have been chosen meanwhile.
    func keep(_ summary: JSON) -> Bool {
      guard self.window == window, !Task.isCancelled else { return false }
      answers[target.id] = summary
      errors[target.id] = nil
      revision += 1
      return true
    }
    defer { if self.window == window { pending.remove(target.id) } }
    do {
      if fresh {
        _ = try? await connection.call("server.refreshUsageRates", payload: [:])
      } else if let last = try? await call(["provisional": true]) {
        guard keep(last), !settled(last) else { return }
      }
      let stale: [String: JSON] = fresh ? [:] : ["maxStaleMs": 60_000]
      let summary = try await call(stale)
      guard keep(summary), !settled(summary) else { return }
      if let complete = try? await call(stale.merging(["awaitRefresh": true]) { $1 }) { _ = keep(complete) }
    } catch {
      guard self.window == window, !Task.isCancelled else { return }
      answers[target.id] = nil
      errors[target.id] = "This environment could not report usage."
      revision += 1
    }
  }
}

// MARK: - Filters

private struct UsageFilterLabel<Mark: View>: View {
  let text: String
  @ViewBuilder let mark: (Bool) -> Mark
  @State private var hovering = false
  @Environment(\.webPopupOpen) private var open

  var body: some View {
    HStack(spacing: Zoom.px(2)) {
      Text(text).textStyle(.sm, .medium).lineLimit(1)
      mark(hovering || open == true)
    }
    .onHover { hovering = $0 }
  }
}

@MainActor private func chevron(_ bright: Bool) -> some View {
  Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).opacity(bright ? 1 : 0.6)
}

private struct UsageEnvironmentMenu: View {
  let environments: [UsageEnvironmentStatus]
  let selected: [UsageEnvironmentStatus]
  @Binding var selection: Set<String>?
  let usage: MergedUsage?
  let showsStatus: Bool
  let refreshing: Bool
  let openPrices: @MainActor () -> Void

  var body: some View {
    let hasIssue = selected.contains { $0.error != nil } || usage?.excluded.isEmpty == false
    WebMenu(align: .start) {
      WebMenuToggle("All environments", isOn: Binding { selection == nil } set: { selection = $0 ? nil : [] })
      WebMenuDivider()
      for environment in environments { row(environment) }
      if environments.isEmpty { note("No environments connected.") }
      if showsStatus {
        if selected.contains(where: { $0.summary != nil }), selected.contains(where: { $0.summary == nil && $0.error == nil }) {
          note("Totals are partial while selected environments scan.")
        }
        if !notices.isEmpty {
          WebMenuCustom {
            VStack(alignment: .leading, spacing: Zoom.px(4)) { ForEach(notices, id: \.self) { Text($0) } }
              .textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(maxWidth: Zoom.px(320), alignment: .leading)
              .padding(Zoom.px(8)).padding(.top, Theme.borderWidth)
              .frame(maxWidth: .infinity, alignment: .leading)
              .divider(.top)
          }
        }
      }
      WebMenuDivider()
      WebMenuItem("Model prices", icon: .slidersHorizontal, action: openPrices)
    } label: {
      UsageFilterLabel(text: title) { bright in
        if showsStatus && hasIssue {
          Icon(.circleAlert, size: 14).foregroundStyle(Theme.warningForeground)
            .accessibilityLabel("Some environments could not report usage")
        } else {
          chevron(bright)
        }
      }
    }
    .buttonStyle(.webInline())
  }

  private var title: String {
    selection == nil ? "All environments" : selected.count == 1 ? selected[0].label : "\(selected.count) environments"
  }

  private func row(_ environment: UsageEnvironmentStatus) -> [WebMenuEntry] {
    let on = selection?.contains(environment.id) ?? true
    var entry = WebMenuEntry(title: environment.label, mark: .check(on), staysOpen: true) {
      var next = Set(selected.map(\.id))
      if on { next.remove(environment.id) } else { next.insert(environment.id) }
      selection = next.count == environments.count ? nil : next
    }
    if showsStatus {
      entry.detail = environment.status(refreshing: refreshing && selected.contains { $0.id == environment.id })
      entry.smallDetail = true
      entry.detailColor = environment.error == nil ? nil : Theme.destructive
    }
    return [entry]
  }

  private func note(_ text: String) -> WebMenuCustom {
    WebMenuCustom { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(8)) }
  }

  private var notices: [String] {
    var notices = selected.compactMap { environment in environment.error.map { "\(environment.label): \($0)" } }
    for environment in usage?.excluded ?? [] {
      notices.append(
        environment.behind
          ? "\(environment.label) runs an older server version and is excluded from totals."
          : "This client is older than the server on \(environment.label); its usage is excluded from totals.")
    }
    if let duplicates = usage?.duplicateSources, !duplicates.isEmpty {
      notices.append("Counted once across environments sharing a transcript directory: \(duplicates.joined(separator: ", "))")
    }
    return notices
  }
}

private struct UsageProviderMenu: View {
  let hidden: Set<String>
  let change: ([String]) -> Void

  var body: some View {
    let visible = UsageProvider.order.filter { !hidden.contains($0) }
    WebMenu(align: .start) {
      WebMenuToggle("All providers", isOn: Binding { hidden.isEmpty } set: { change($0 ? [] : UsageProvider.order) })
      WebMenuDivider()
      for provider in UsageProvider.order { row(provider) }
    } label: {
      UsageFilterLabel(
        text: hidden.isEmpty
          ? "All providers"
          : visible.isEmpty ? "No providers" : visible.count == 1 ? UsageProvider.label(visible[0]) : "\(visible.count) providers",
        mark: chevron)
    }
    .buttonStyle(.webInline())
  }

  private func row(_ provider: String) -> [WebMenuEntry] {
    let on = !hidden.contains(provider)
    return [
      WebMenuEntry(
        title: UsageProvider.label(provider), image: AnyView(UsageProviderMark(provider: provider, size: 14)), mark: .check(on),
        staysOpen: true
      ) { change(UsageProvider.order.filter { $0 == provider ? on : hidden.contains($0) }) }
    ]
  }
}

struct UsageProviderMark: View {
  let provider: String
  let size: CGFloat

  var body: some View {
    ProviderMarkView(driver: UsageProvider.driver(provider)).frame(width: Zoom.px(size), height: Zoom.px(size)).accessibilityHidden(true)
  }
}
