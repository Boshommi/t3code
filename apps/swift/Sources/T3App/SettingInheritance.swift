import SwiftUI
import T3Core

/// The layers icon beside a setting: where its value comes from (SettingInheritance.tsx).
struct SettingInheritance: View {
  private enum Source { case standard, environment, inherited, overridden, mixed }

  let scope: SettingsScope
  let key: String
  let field: String?
  /// Values set right here explain nothing new, so their icon waits for the pointer.
  let hovering: Bool
  @State private var open = false

  var body: some View {
    let source = source
    let summary = summary(source)
    let quiet = (source == .standard || source == .environment) && overriding.isEmpty
    if !scope.targets.isEmpty {
      Button { open.toggle() } label: {
        Icon(.layers, size: 12)
          .foregroundStyle(source == .overridden ? Theme.primary : source == .mixed ? Theme.warning : Theme.mutedForeground)
      }
      .buttonStyle(.web(.ghostMuted, size: .iconMicro))
      .webTooltip(summary, describes: false)
      .accessibilityLabel("\(summary). Show where this value comes from")
      .webPopover(isPresented: $open, align: .start, width: 320, padding: .none) { chains }
      .opacity(quiet && !hovering && !open ? 0 : 1)
    }
  }

  // MARK: Where from

  private var source: Source {
    if scope.isMixed(key, field) { return .mixed }
    if scope.project != nil, SettingsCatalog.isProjectScoped(key) { return scope.isOverridden(key, field) ? .overridden : .inherited }
    return scope.isDefault(key, field) ? .standard : .environment
  }

  /// Projects with a value of their own, while the page shows the environment's.
  private var overriding: [(model: AppModel, projectId: String)] {
    guard scope.project == nil, SettingsCatalog.isProjectScoped(key) else { return [] }
    return scope.models.flatMap { model in
      (model.serverSettings["projectSettingsOverrides"]?.object ?? [:]).keys.sorted()
        .filter { model.project($0) != nil && SettingsCatalog.overrides(model.serverSettings, projectId: $0, key: key, field: field) }
        .map { (model, $0) }
    }
  }

  private func summary(_ source: Source) -> String {
    let text =
      switch source {
      case .mixed: "Mixed across selected environments"
      case .overridden: "Overridden for this project"
      case .inherited: scope.models.count == 1 ? "Inherited from \(scope.state.label(scope.model))" : "Inherited from environment"
      case .environment: "Set on the environment"
      case .standard: "Built-in default"
      }
    let count = overriding.count
    return count == 0 ? text : "\(text) · \(count) project override\(count == 1 ? "" : "s")"
  }

  // MARK: Popover

  private struct Layer: Identifiable {
    let id: String
    let value: String
    let effective: Bool
    let set: Bool
  }

  private func layers(_ target: SettingsScope.Target) -> [Layer] {
    let settings = target.model.serverSettings
    let environment = SettingsCatalog.pick(settings[key], field)
    let standard = SettingsCatalog.pick(SettingsCatalog.server[key], field)
    let isSet = environment != standard
    let own = target.projectId.map { SettingsCatalog.overrides(settings, projectId: $0, key: key, field: field) } ?? false
    let project = target.projectId != nil && SettingsCatalog.isProjectScoped(key)
      ? [Layer(id: "Project", value: own ? text(scope.value(key, field, of: target)) : "Inherits", effective: own, set: own)] : []
    return project + [
      Layer(id: "Environment", value: isSet ? text(environment) : "Inherits", effective: !own && isSet, set: isSet),
      Layer(id: "Default", value: text(standard), effective: !own && !isSet, set: true),
    ]
  }

  @ViewBuilder private var chains: some View {
    let several = scope.models.count > 1
    let mixed = scope.isMixed(key, field)
    let shown = mixed ? scope.targets : Array(scope.targets.prefix(1))
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(shown.enumerated()), id: \.offset) { index, target in
        VStack(alignment: .leading, spacing: 0) {
          if !several || mixed {
            HStack(spacing: Zoom.px(6)) {
              MachineIcon(kind: target.model.machineKind, size: 14)
              Text(scope.state.label(target.model)).textStyle(.xs, .medium).lineLimit(1)
            }
            .foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(6))
          }
          ForEach(layers(target)) { layer in row(layer) }
          if several, !mixed {
            Text("Same on all machines").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(8)).padding(.top, Zoom.px(6))
          }
          if mixed, scope.lock(key) == nil {
            WebButton("Apply to all", variant: .outline, size: .xs) { scope.write(key, field, scope.value(key, field, of: target)) }
              .padding(.horizontal, Zoom.px(10)).padding(.top, Zoom.px(6))
          }
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
        .overlay(alignment: .top) { if index > 0 { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) } }
      }
      if !overriding.isEmpty { overridden }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func row(_ layer: Layer) -> some View {
    HStack(spacing: Zoom.px(12)) {
      Text(layer.id).textStyle(.sm, layer.effective ? .medium : .regular)
        .foregroundStyle(layer.effective ? Theme.foreground : Theme.mutedForeground)
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(6)) {
        Text(layer.value).textStyle(.sm).lineLimit(1).frame(maxWidth: Zoom.px(128), alignment: .trailing).fixedSize(horizontal: false, vertical: true)
          .foregroundStyle(layer.effective ? Theme.foreground : layer.set ? Theme.mutedForeground : Theme.mutedForeground.opacity(0.6))
        Icon(.check, size: 14).foregroundStyle(Theme.primary).opacity(layer.effective ? 1 : 0)
      }
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
    .background(layer.effective ? Theme.foreground.opacity(0.06) : .clear, in: rounded(Theme.Radius.md))
    .accessibilityElement(children: .combine)
  }

  private var overridden: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Overridden by").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        Spacer()
        if scope.lock(key) == nil {
          Button("Clear all") {
            for (model, projectId) in overriding {
              let patch = SettingsCatalog.clearPatch(model.serverSettings, projectIds: [projectId], keys: [key], field: field)
              Task { await model.updateSettings(patch) }
            }
          }
          .buttonStyle(.webInline(.muted))
        }
      }
      .padding(.horizontal, Zoom.px(8))
      ForEach(overriding, id: \.projectId) { model, projectId in
        Button {
          SettingsModel.shared.project = scope.state.sidebar.first { $0.members.contains { $0.projectId == projectId } }?.id
          open = false
        } label: {
          HStack(spacing: Zoom.px(8)) {
            Text(model.project(projectId)?["title"]?.string ?? projectId).textStyle(.sm).lineLimit(1)
            Spacer(minLength: 0)
            Text(text(SettingsCatalog.pick(SettingsCatalog.value(model.serverSettings, projectId: projectId, key: key), field)))
              .textStyle(.sm).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          }
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4)).contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
      }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
    .overlay(alignment: .top) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
  }

  /// `formatValue`.
  private func text(_ value: JSON) -> String {
    if value.isNull {
      return switch key {
      case "pullRequestMergeMethod": "Last selected"
      case "sidebarAutoSettleAfterDays": "Never"
      case "defaultModelSelection": "Automatic"
      case "sourceControlWriterModelSelection": "Text generation model"
      case "reviewGuideModelSelection": "Source control writer model"
      case "defaultThreadEnvMode", "worktreeSubmodules": "Inherit"
      default: "Not set"
      }
    }
    if let on = value.bool { return on ? "On" : "Off" }
    if let number = value.int { return key == "sidebarAutoSettleAfterDays" ? "\(number) day\(number == 1 ? "" : "s")" : "\(number)" }
    if let string = value.string { return string.isEmpty ? "Empty" : Self.names[key]?[string] ?? string }
    if let items = value.array { return "\(items.count) item\(items.count == 1 ? "" : "s")" }
    if let model = value["model"]?.string { return model }
    if let choice = value["profile"]?.string ?? value["mode"]?.string { return Self.names[key]?[choice] ?? choice }
    return "Custom"
  }

  private static let names: [String: [String: String]] = [
    "defaultThreadEnvMode": ["local": "Current checkout", "worktree": "New worktree"],
    "worktreeSubmodules": ["none": "Skip", "top-level": "Top level only", "recursive": "Recursive"],
    "pullRequestMergeMethod": ["merge": "Merge", "squash": "Squash and merge", "rebase": "Rebase and merge", "fast-forward": "Fast-forward merge"],
    "backgroundActivity": ["balanced": "Balanced", "performance": "Performance", "battery-saver": "Battery saver", "custom": "Advanced"],
    "worktreeCleanup": ["off": "Off", "custom": "Custom"],
    "sourceControlWritingStyle": ["repo_conventions": "Repository conventions", "conventional_commits": "Conventional Commits", "custom": "Custom instructions"],
    "agentFeedback": ["on-request": "When I ask", "auto": "Automatic", "off": "Off"],
  ]
}
