import AppKit
import SwiftUI
import T3Core

/// Settings → Source control & issues (SourceControlSettings.tsx).
struct SourceControlSettingsView: View {
  let scope: SettingsScope
  @State private var discovery: JSON = .null
  @State private var failure: String?
  @State private var scanning = false

  private var model: AppModel { scope.model }

  var body: some View {
    let systems = discovery["versionControlSystems"]?.array ?? []
    let providers = discovery["sourceControlProviders"]?.array ?? []
    let suffix = scope.models.count > 1 ? " · \(scope.state.label(model))" : ""
    RepositoriesSection(scope: scope, discovery: discovery)
    Group {
      if model.phase != .live {
        SettingsSection("Server environment") {
          Text("Connect an environment to inspect its version control tools and hosting integrations.")
            .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        }
      } else if discovery.isNull, failure == nil {
        SettingsSection("Version Control\(suffix)") { rescan } content: { skeletons }
        SettingsSection("Source control providers") { skeletons }
      } else if systems.isEmpty, providers.isEmpty {
        SettingsSection("Server environment") {
          WebEmpty(
            failure == nil ? "Nothing detected yet" : "Could not scan the server environment", icon: .gitPullRequestArrow,
            description: failure
              ?? "Install Git on the server, add optional hosting integrations or credentials your workspace needs, then rescan."
          ) {
            Button { Task { await scan() } } label: {
              WebRefreshIcon(refreshing: scanning)
              Text("Scan")
            }
            .buttonStyle(.web(.outline, size: .sm)).disabled(scanning)
          }
        }
      } else {
        if !systems.isEmpty {
          SettingsSection("Version Control\(suffix)") { rescan } content: {
            ForEach(systems, id: \.kind) { DiscoveredTool(item: $0) }
          }
        }
        if !providers.isEmpty {
          SettingsSection("Source control providers\(systems.isEmpty ? suffix : "")") { if systems.isEmpty { rescan } } content: {
            ForEach(providers, id: \.kind) { item in DiscoveredProvider(model: model, item: item) { Task { await scan() } } }
          }
        }
      }
    }
    .settingsTarget("Source control")
    .task(id: "\(model.key) \(model.phase == .live)") { await scan() }
    // A CLI login on the server host changes nothing this app reads, and a scan runs every hosting CLI: no timer.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      if !scanning { Task { await scan() } }
    }
    IssueTrackerSettingsSection(model: model)
    SourceControlWritingSection(scope: scope)
  }

  private var rescan: some View {
    Button { Task { await scan() } } label: { WebRefreshIcon(refreshing: scanning) }
      .buttonStyle(.web(.ghostMuted, size: .iconXs)).disabled(scanning)
      .accessibilityLabel("Rescan server environment")
      .webTooltip("Rescan Git and hosting integrations", describes: false)
  }

  private var skeletons: some View {
    ForEach(0..<2, id: \.self) { _ in
      HStack(spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          HStack(spacing: Zoom.px(8)) {
            WebSkeleton().frame(width: Zoom.px(18), height: Zoom.px(18)).frame(width: Zoom.px(20), height: Zoom.px(20))
              .overlay(alignment: .topLeading) {
                WebSkeleton(.pill).frame(width: Zoom.px(8), height: Zoom.px(8)).offset(x: -Zoom.px(2), y: -Zoom.px(2))
              }
            WebSkeleton(.pill).frame(width: Zoom.px(112), height: Zoom.px(16))
            WebSkeleton(.pill).frame(width: Zoom.px(56), height: Zoom.px(20))
          }
          WebSkeleton(.pill).frame(height: Zoom.px(12)).frame(maxWidth: Zoom.px(320))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        WebSkeleton().frame(width: Zoom.px(28), height: Zoom.px(28))
        WebSkeleton(.pill).frame(width: Zoom.px(36), height: Zoom.px(20))
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    }
  }

  private func scan() async {
    guard model.phase == .live else { return }
    scanning = true
    defer { scanning = false }
    do {
      discovery = try await model.setupCall("server.discoverSourceControl", [:])
      failure = nil
    } catch {
      if !(error is CancellationError) { failure = setupErrorMessage(error, fallback: "The scan failed.") }
    }
  }
}

extension JSON {
  fileprivate var kind: String { self["kind"]?.string ?? "" }
}

// MARK: - What the server host has

/// `SourceControlItemMark`: an icon with whether it is ready at its corner.
struct SettingsStatusMark<Mark: View>: View {
  let tone: Color
  @ViewBuilder let mark: Mark

  var body: some View {
    mark.foregroundStyle(Theme.foreground.opacity(0.8))
      .frame(width: Zoom.px(20), height: Zoom.px(20))
      .overlay(alignment: .topLeading) {
        Circle().fill(tone).frame(width: Zoom.px(8), height: Zoom.px(8))
          .background { Circle().fill(Theme.background).padding(-Zoom.px(2)) }
          .offset(x: -Zoom.px(2), y: -Zoom.px(2))
      }
      .accessibilityHidden(true)
  }
}

/// The host's own mark (`sourceControlIcon`), filling its frame.
struct SourceControlMark: View {
  let kind: String
  @MainActor private static var decoded: [String: NSImage] = [:]

  var body: some View {
    if let image = Self.image(kind) { Image(nsImage: image).resizable().scaledToFit() }
  }

  private static func image(_ kind: String) -> NSImage? {
    if let image = decoded[kind] { return image }
    guard let definition = SourceControlDefinition.find(kind), let image = NSImage(data: Data(definition.mark.utf8)) else { return nil }
    image.isTemplate = definition.mark.contains("currentColor")
    decoded[kind] = image
    return image
  }
}

/// `DiscoveryItemRow`: what was found, how it is signed in, and its details below.
private struct DiscoveryRow<Mark: View, Summary: View, Trailing: View, Details: View>: View {
  let item: JSON
  let tone: Color
  var badge: (title: String, variant: WebBadge.Variant)?
  /// The search result that leads to the details.
  var detailsTitle: String?
  @ViewBuilder let mark: Mark
  @ViewBuilder let summary: Summary
  @ViewBuilder let trailing: Trailing
  @ViewBuilder let details: Details
  @State private var hovering = false
  @State private var expanded = false

  var body: some View {
    let label = item["label"]?.string ?? item.kind
    let hasDetails = Details.self != EmptyView.self
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(8)) {
            SettingsStatusMark(tone: tone) { mark.frame(width: Zoom.px(18), height: Zoom.px(18)) }
            Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
            if let version = someValue(item["version"])?.string {
              Text(version).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            }
            if let badge { WebBadge(badge.title, variant: badge.variant, size: .sm) }
          }
          summary.textStyle(.xs.leading(times: 1.5)).foregroundStyle(Theme.mutedForeground.opacity(0.8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(8)) {
          if hasDetails { SettingsDisclosureButton(label: "Toggle \(label) details", expanded: $expanded) }
          trailing
        }
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      if hasDetails, expanded {
        details.padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(16))
          .settingsTarget(detailsTitle ?? "")
      }
    }
    .background(Theme.muted.opacity(hovering ? 0.2 : 0))
    .onHover { hovering = $0 }
    .onAppear { if Debug.environment["T3_SETTINGS_EXPAND"] == item.kind { expanded = true } }
    .onChange(of: SettingsModel.shared.target, initial: true) { _, target in if let target, target == detailsTitle { expanded = true } }
  }
}

/// The chevron that opens a row's details.
struct SettingsDisclosureButton: View {
  let label: String
  @Binding var expanded: Bool

  var body: some View {
    let open = expanded
    Button { expanded.toggle() } label: { Icon(.chevronDown, size: 14).rotationEffect(.degrees(open ? 180 : 0)) }
      .buttonStyle(.web(.ghostMuted, size: .iconXs))
      .accessibilityLabel(label).accessibilityValue(open ? "Expanded" : "Collapsed")
  }
}

/// A version control system; its switch only reports.
private struct DiscoveredTool: View {
  let item: JSON

  var body: some View {
    let label = item["label"]?.string ?? item.kind
    let soon = item["implemented"]?.bool == false
    let available = item["status"]?.string == "available"
    DiscoveryRow(
      item: item, tone: soon ? Theme.mutedForeground.opacity(0.35) : available ? Theme.success : Theme.warning,
      badge: soon ? ("Coming Soon", .warning) : nil
    ) {
      switch item.kind {
      case "git": BrandIcon(.git, size: 18)
      case "jj": BrandIcon(.jujutsu, size: 18)
      default: EmptyView()
      }
    } summary: {
      Text(soon ? "Support for \(label) is coming soon." : available ? "Available" : "Not available on this server: \(item["installHint"]?.string ?? "")")
    } trailing: {
      if !soon { WebSwitch(isOn: .constant(available), label: "\(label) availability").disabled(true) }
    } details: {
      EmptyView()
    }
    .opacity(soon ? 0.8 : 1)
  }
}

private struct DiscoveredProvider: View {
  let model: AppModel
  let item: JSON
  let rescan: () -> Void

  var body: some View {
    let definition = SourceControlDefinition.find(item.kind)
    if let definition, definition.hasSettings {
      row {
        if let credentials = definition.credentials {
          SourceControlCredentials(model: model, item: item, definition: definition, credentials: credentials, changed: rescan)
        } else {
          SourceControlHostFields(model: model, definition: definition, changed: rescan)
        }
      }
    } else {
      row { EmptyView() }
    }
  }

  private func row(@ViewBuilder details: () -> some View) -> some View {
    let auth = item["auth"]?["status"]?.string
    let ready = item["status"]?.string == "available" && auth == "authenticated"
    let label = item["label"]?.string ?? item.kind
    let offered = model.serverSettings["offeredSourceControlProviders"]?[item.kind]?.bool ?? (item.kind == "github")
    return DiscoveryRow(
      item: item, tone: ready ? Theme.success : Theme.mutedForeground.opacity(0.35),
      badge: auth == "unauthenticated" ? ("Not authenticated", .secondary) : nil,
      detailsTitle: "\(label) \(SourceControlDefinition.find(item.kind)?.credentials == nil ? "credentials" : "accounts and token")"
    ) {
      SourceControlMark(kind: item.kind)
    } summary: {
      summary(label)
    } trailing: {
      WebSwitch(
        isOn: Binding(
          get: { offered },
          set: { on in Task { await model.saveSettings(SettingsPatch.set("offeredSourceControlProviders", [item.kind: .bool(on)])) } }),
        label: "Offer \(label) when adding or publishing a project"
      )
      .disabled(!SessionAccess.shared.allows("settings:write", on: model))
      .webTooltip("Offer when adding or publishing a project", describes: false)
    } details: {
      details()
    }
  }

  @ViewBuilder private func summary(_ label: String) -> some View {
    let auth = item["auth"]
    let detail = someValue(auth?["detail"])?.string
    let hint = item["installHint"]?.string ?? ""
    let executable = item["executable"]?.string
    if item["status"]?.string != "available" {
      Text("Not available on this server: \(hint)")
    } else if auth?["status"]?.string == "authenticated" {
      HStack(spacing: Zoom.px(4)) {
        if let account = someValue(auth?["account"])?.string {
          Text("Authenticated as")
          RedactedText(account, noun: "account")
        } else {
          Text("Authenticated")
        }
        if let detail { Text("· \(detail)").lineLimit(1) }
      }
    } else if auth?["status"]?.string != "unauthenticated" {
      Text("Could not verify \(label). \(detail ?? hint)")
    } else if executable == nil {
      Text("Available. \(hint)")
    } else if auth?["accounts"]?.array?.contains(where: { $0["authenticated"]?.bool == true }) == true {
      Text(detail ?? "Every \(label) host is turned off.")
    } else {
      Text(
        inlineCode:
          "\(label) is not authenticated on this server. Sign in or configure credentials using the `\(executable ?? "")` tool on the server host to enable change request features.",
        style: .xs)
    }
  }
}

// MARK: - Repositories

/// `ProjectDefaultsSettings category="source-control"`.
private struct RepositoriesSection: View {
  let scope: SettingsScope
  let discovery: JSON
  /// What a project's other environments found.
  @State private var others: [String: JSON] = [:]

  var body: some View {
    let project = scope.project != nil
    SettingsSection("Repositories") {
      if project {
        ForEach(scope.targets.filter { $0.projectId != nil }, id: \.model.key) { target in
          if let repository = HostAccounts.Repository(target.model.project(target.projectId ?? ""), kind: "github") {
            RepositoryAccountRow(
              model: target.model, repository: repository,
              discovery: target.model === scope.model ? discovery : others[target.model.key] ?? .null,
              environment: scope.targets.count > 1 ? scope.state.label(target.model) : nil)
          }
        }
      }
      SettingsToggleRow(
        "Automatically pull",
        description: project
          ? "Keeps this project's default branch current when the checkout has no local changes or commits."
          : "Keeps the default branch current when the checkout has no local changes or commits. Projects can override it.",
        setting: "defaultAutoPull")
      SettingsToggleRow(
        "Remove agent credits when merging",
        description:
          "Remove recognized agent credit lines from merge and squash messages on hosts that support it, keeping human co-authors. Includes auto-merge. Excludes merge queues, stack merges, and existing commits.",
        setting: "removeAgentCreditsOnMerge")
      ServerChoiceRow(
        title: "Default merge method",
        description: project
          ? "Pull requests in this project start with this method."
          : "Pull requests start with this method. Last selected reuses whatever you chose most recently on this device.",
        key: "pullRequestMergeMethod",
        options: [.init("", "Last selected"), .init("merge", "Merge"), .init("squash", "Squash and merge"), .init("rebase", "Rebase and merge")])
    }
    .task(id: scope.targets.map(\.model.key)) {
      for target in scope.targets where target.projectId != nil && target.model !== scope.model {
        if let result = try? await target.model.setupCall("server.discoverSourceControl", [:]) { others[target.model.key] = result }
      }
    }
  }
}

// MARK: - Commits & pull requests

/// `SourceControlWritingSettingsSection`.
private struct SourceControlWritingSection: View {
  let scope: SettingsScope
  /// Instructions for every selected environment, while theirs differ.
  @State private var shared: String?

  private static let style = "sourceControlWritingStyle"

  var body: some View {
    let mode = scope.value(Self.style, "mode").string ?? "repo_conventions"
    let mixed = scope.isMixed(Self.style, "mode") || scope.isMixed(Self.style, "customInstructions")
    SettingsSection("Commits & pull requests") {
      VStack(alignment: .leading, spacing: 0) {
        ServerChoiceRow(
          title: "Commit and pull request writing",
          description: Self.describe(mode),
          key: Self.style, field: "mode",
          options: [
            .init("repo_conventions", "Repository conventions"), .init("conventional_commits", "Conventional Commits"),
            .init("custom", "Custom instructions"),
          ], width: 224)
        if mixed {
          sharedInstructions.modifier(BelowRow())
        } else if mode == "custom" {
          SettingsTextField(
            value: scope.value(Self.style, "customInstructions").string ?? "",
            placeholder: "Keep commit subjects under 60 characters. Keep pull request descriptions short and plain.",
            width: nil, multiline: true, rows: 4
          ) { scope.write(Self.style, "customInstructions", .string(SettingsPatch.trimmed($0))) }
            .accessibilityLabel("Custom commit and pull request instructions")
            .settingsLock(scope.lock(Self.style)).modifier(BelowRow())
        }
      }
      SettingsToggleRow(
        "Review guides (beta)",
        description: "Add a Guide tab to pull requests. An agent explains the changes and points out decisions that need review.",
        setting: "reviewGuidesEnabled")
      if scope.value("reviewGuidesEnabled").bool == true || scope.isMixed("reviewGuidesEnabled") {
        SeparateModelRow(
          title: "Review guide model",
          description:
            "Must be a coding agent: it reads the pull request over many steps. Off uses the writer model, or Codex or Claude if that model is a text generator.",
          key: "reviewGuideModelSelection", seeds: ["sourceControlWriterModelSelection", "textGenerationModelSelection"],
          label: "Use a separate review guide model")
        ServerTextRow(
          title: "Review guide instructions",
          description: "Your preferences for review guides: what to show first, dwell on, or skip. The guide's format and coverage stay the same.",
          key: "reviewGuideInstructions",
          placeholder: "Show service interfaces before implementations. Skip test files unless they change behavior. Keep summaries to two sentences.",
          multiline: true)
      }
      SettingsAdvanced("Follow pull request templates", "Source control writer model") {
        SettingsToggleRow(
          "Follow pull request templates", description: "Use the repository's pull request template when it has one.",
          setting: Self.style, "followChangeRequestTemplates")
        SeparateModelRow(
          title: "Source control writer model",
          description:
            "Model for commit messages, pull request text, and branch or bookmark names. When disabled, use the text generation model configured for this environment.",
          key: "sourceControlWriterModelSelection", seeds: ["textGenerationModelSelection"],
          label: "Use a separate source control writer model")
      }
    }
  }

  private static func describe(_ mode: String) -> String {
    switch mode {
    case "conventional_commits": "Conventional Commit prefixes, with short pull request titles and descriptions."
    case "custom": "Your instructions shape commit messages and pull request titles and descriptions."
    default: "Commit messages and pull request titles and descriptions match each project's history."
    }
  }

  @ViewBuilder private var sharedInstructions: some View {
    if let text = shared {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebTextArea(
          "Write the instructions each selected environment should use.", text: Binding(get: { text }, set: { shared = $0 }), rows: 4)
        WebButton("Apply instructions to all", variant: .outline, size: .sm) {
          scope.set(Self.style, ["mode": "custom", "customInstructions": .string(SettingsPatch.trimmed(text))])
          shared = nil
        }
      }
    } else {
      WebButton("Write custom instructions for all", variant: .outline, size: .sm) { shared = "" }
    }
  }

  /// What a row has under its title and control.
  private struct BelowRow: ViewModifier {
    func body(content: Content) -> some View {
      content.frame(maxWidth: Zoom.px(672), alignment: .leading).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(26))
    }
  }
}

/// A model of its own for one job, or with the switch off the one the job falls back to.
private struct SeparateModelRow: View {
  let title: String
  let description: String
  let key: String
  /// The settings a model comes from when the switch goes on.
  let seeds: [String]
  let label: String
  @Environment(\.settingsScope) private var scope

  var body: some View {
    if let scope {
      let (value, mixed) = (scope.value(key), scope.isMixed(key))
      let seed = seeds.lazy.map { scope.value($0) }.first { !$0.isNull }
      SettingsRow(title, description: description) {
        if !value.isNull || mixed {
          if scope.model.providers.isEmpty {
            Text("No text generation providers available.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          } else {
            ModelSelectionPicker(title: title, model: scope.model, selection: value.isNull ? seed : value, traits: true, mixed: mixed) {
              if let selection = $0 { scope.set(key, selection) }
            }
          }
        }
        WebSwitch(
          isOn: Binding(get: { !value.isNull && !mixed }, set: { on in if !on { scope.set(key, .null) } else if let seed { scope.set(key, seed) } }),
          label: label, mixed: mixed
        )
        .disabled(value.isNull && !mixed && (seed == nil || scope.model.providers.isEmpty))
      }
      .setting(key)
    }
  }
}
