import SwiftUI
import T3Core

/// ProviderUpdateLaunchNotification.logic.ts `getProviderUpdateSidebarPillView`: what the pill says about provider updates.
struct ProviderUpdatePill: Equatable {
  enum Tone { case loading, warning, error, success }

  let key: String
  let tone: Tone
  let title: String
  let description: String
  /// The finished updates it covers; none while one runs.
  var results: [String] = []

  /// `since`: updates that finished before the app connected stay quiet.
  static func current(_ providers: [JSON], since: String, dismissed: Set<String>) -> ProviderUpdatePill? {
    let status = { (p: JSON) in p["updateState"]?["status"]?.string }
    let finished = { (p: JSON) in p["updateState"]?["finishedAt"]?.string ?? "" }
    let key = { (p: JSON) in
      "\(status(p) ?? ""):\(p["driver"]?.string ?? ""):\(p["updateState"]?["finishedAt"]?.string ?? "pending"):\(p["updateState"]?["message"]?.string ?? "")"
    }
    let active = byDriver(providers.filter { ["queued", "running"].contains(status($0) ?? "") }) { _, _ in false }
    if let first = active.first {
      let one = active.count == 1
      return ProviderUpdatePill(
        key: "loading:\(active.map { "\($0["driver"]?.string ?? ""):\(status($0) ?? "")" }.sorted().joined(separator: "|"))", tone: .loading,
        title: one ? "Updating \(name(first))" : "Updating \(active.count) providers",
        description: one ? "\(names(active)) update in progress." : "\(names(active)) updates are in progress.")
    }
    let done = byDriver(providers.filter { ["failed", "unchanged", "succeeded"].contains(status($0) ?? "") && finished($0) >= since }) {
      finished($0) >= finished($1)
    }
    .filter { !dismissed.contains(key($0)) }
    let groups = ["failed", "unchanged", "succeeded"].map { kind in done.filter { status($0) == kind } }.filter { !$0.isEmpty }
    // The stable order breaks ties: failures first.
    var latest: [JSON]?
    for group in groups where latest.map({ $0.map(finished).max()! < group.map(finished).max()! }) ?? true { latest = group }
    guard let latest, let first = latest.first else { return nil }
    let (one, results) = (latest.count == 1, latest.map(key).sorted())
    let version = { (value: String?) in value.map { $0.hasPrefix("v") ? $0 : "v\($0)" } }
    let pill = { (tone: Tone, title: String, description: String) in
      ProviderUpdatePill(key: results.joined(separator: "|"), tone: tone, title: title, description: description, results: results)
    }
    switch status(first) {
    case "failed":
      let attempted = version(first["versionAdvisory"]?["latestVersion"]?.string).map { " \($0)" } ?? ""
      return pill(
        .error, one ? "\(name(first))\(attempted) update failed" : "\(latest.count) provider updates failed",
        (one ? first["updateState"]?["message"]?.string : nil).flatMap { $0.isEmpty ? nil : $0 }
          ?? "\(names(latest)) failed to update. Check provider settings for details.")
    case "unchanged":
      return pill(
        .warning, one ? "\(name(first)) still needs an update" : "\(latest.count) providers still need updates",
        "\(names(latest)) still \(one ? "appears" : "appear") outdated. Review provider settings for details.")
    default:
      let restarts = latest.compactMap { p -> String? in
        guard let installed = p["installedVersion"]?.string, let running = p["version"]?.string, installed != running else { return nil }
        return p["updateState"]?["message"]?.string
      }
      let updated = version(first["installedVersion"]?.string ?? first["version"]?.string)
      return pill(
        .success, one ? "\(name(first)) updated\(updated.map { ": \($0)" } ?? "")" : "\(latest.count) providers updated",
        restarts.isEmpty
          ? "New sessions will use the updated \(one ? "provider" : "providers")."
          : restarts.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "\n"))
    }
  }

  private static func byDriver(_ providers: [JSON], _ replaces: (JSON, JSON) -> Bool) -> [JSON] {
    var kept: [JSON] = []
    for provider in providers {
      if let index = kept.firstIndex(where: { $0["driver"] == provider["driver"] }) {
        if replaces(provider, kept[index]) { kept[index] = provider }
      } else {
        kept.append(provider)
      }
    }
    return kept
  }

  private static func name(_ provider: JSON) -> String {
    let driver = provider["driver"]?.string ?? ""
    return ProviderDefinition.find(driver)?.label ?? driver
  }

  private static func names(_ providers: [JSON]) -> String {
    let names = providers.map(name)
    return names.count < 3 ? names.joined(separator: " and ") : "\(names.dropLast().joined(separator: ", ")), and \(names.last!)"
  }
}

/// SidebarProviderUpdatePill.tsx: an update that runs, then how it went.
struct SidebarProviderUpdatePill: View {
  let model: AppModel
  @State private var since: String?
  @State private var dismissed: Set<String> = []
  @State private var hovered = false

  var body: some View {
    let providers = model.config["providers"]?.array ?? []
    let pill = since.flatMap { ProviderUpdatePill.current(providers, since: $0, dismissed: dismissed) }
    ZStack {
      if let pill {
        row(pill).id(pill.key).transition(.offset(y: Zoom.px(6)).combined(with: .opacity))
          .task {
            guard pill.tone == .success, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            dismissed.formUnion(pill.results)
          }
      }
    }
    .animation(.easeOut(duration: 0.18), value: pill?.key)
    .onChange(of: providers.isEmpty, initial: true) {
      if since == nil { since = providers.compactMap { $0["checkedAt"]?.string }.max() }
    }
  }

  private func row(_ pill: ProviderUpdatePill) -> some View {
    let tint: Color? = switch pill.tone {
    case .loading, .success: nil
    case .warning: Theme.InSidebar.warning
    case .error: Theme.InSidebar.destructive
    }
    return HStack(spacing: 0) {
      Button { NotificationCenter.default.post(name: .showSettings, object: SettingsPage.providers) } label: {
        HStack(spacing: Zoom.px(8)) {
          switch pill.tone {
          case .loading: WebSpinner(size: 14)
          case .success: Icon(.circleCheck, size: 14)
          case .error: Icon(.triangleAlert, size: 14)
          case .warning: Icon(.download, size: 14)
          }
          Text(pill.title).textStyle(.xs2, .medium).multilineTextAlignment(.leading)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6)).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).onHover { hovered = $0 }
      .webTooltip(pill.description).accessibilityLabel(pill.description)
      if pill.tone == .warning || pill.tone == .error {
        Button { dismissed.formUnion(pill.results) } label: {
          Icon(.x, size: 14).frame(width: Zoom.px(20), height: Zoom.px(20)).contentShape(Rectangle())
        }
        .buttonStyle(.webBare).opacity(0.7).padding(.trailing, Zoom.px(4))
        .webTooltip("Dismiss until provider status changes").accessibilityLabel("Dismiss provider update notice")
      }
    }
    .foregroundStyle(tint ?? Theme.InSidebar.foreground)
    .frame(minHeight: Zoom.px(28))
    .background(alignment: .leading) { if pill.tone == .success { TimeLeft(color: Theme.InSidebar.foreground.opacity(0.08)) } }
    .background(
      tint.map { $0.opacity(hovered ? 0.18 : 0.12) } ?? (hovered ? Theme.InSidebar.sidebarRowHover : Theme.InSidebar.sidebarControlSurface))
    .clipShape(rounded(Theme.Radius.lg))
    .padding(.horizontal, Zoom.px(10))
  }

  /// Runs out as the pill's three seconds do.
  private struct TimeLeft: View {
    let color: Color
    @State private var full = true

    var body: some View {
      color.scaleEffect(x: full ? 1 : 0, anchor: .leading).onAppear { withAnimation(.linear(duration: 3)) { full = false } }
    }
  }
}
