import SwiftUI
import T3Core

/// "Applying settings for [project] across [environments]" (SettingsScopeSentence.tsx).
struct SettingsScopeSentence: View {
  let scope: SettingsScope
  private let settings = SettingsModel.shared

  init(scope: SettingsScope) { self.scope = scope }

  var body: some View {
    let single = scope.page.singleEnvironment
    HStack(spacing: Zoom.px(6)) {
      Text("Applying settings for").textStyle(.sm).fixedSize()
      projects
      Text(single || settings.machine != nil ? "on" : "across").textStyle(.sm).fixedSize()
      environments(single: single)
    }
    .foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(16))
  }

  private var projects: some View {
    let machine = settings.machine
    let listed = scope.state.sidebar.filter { section in
      !section.isScratch && (machine == nil || section.members.contains { $0.environment == machine })
    }
    return ScopeMenu(
      label: scope.project?.title ?? "All projects", icon: scope.project.map { AnyView(favicon($0)) }, name: "Project scope",
      search: "Search projects", selection: scope.project?.id ?? "", all: .init(id: "", title: "All projects")
    ) {
      listed.map { section in
        .init(
          id: section.id, title: section.title,
          detail: [section.isArchived ? "Archived" : nil, scope.state.environments.count > 1 ? root(section) : nil].compactMap { $0 }
            .joined(separator: " · "),
          icon: AnyView(favicon(section)))
      }
    } pick: { id in settings.project = id.isEmpty ? nil : id }
  }

  private func environments(single: Bool) -> some View {
    let picked = settings.machine.flatMap(scope.state.environment) ?? (single ? scope.model : nil)
    let listed = scope.state.environments.filter { model in
      scope.project?.members.contains { $0.environment == model.key } ?? true
    }
    return SettingsEnvironmentMenu(state: scope.state, environments: listed, picked: picked, all: !single)
  }

  private func root(_ section: ProjectSection) -> String? {
    scope.state.environment(section.representative.environment)?.project(section.representative.projectId)?["workspaceRoot"]?.string
  }

  private func favicon(_ section: ProjectSection) -> some View { SettingsProjectIcon(state: scope.state, section: section, size: 14) }
}

/// Picks the environment a page is about (`EnvironmentScopeMenu`).
struct SettingsEnvironmentMenu: View {
  let state: AppState
  let environments: [AppModel]
  let picked: AppModel?
  let all: Bool

  var body: some View {
    ScopeMenu(
      label: picked.map(state.label) ?? "All environments", icon: picked.map { AnyView(machine($0)) }, name: "Environment scope",
      search: "Search environments", selection: picked?.key ?? "",
      all: all ? .init(id: "", title: "All environments", icon: AnyView(Icon(.layers, size: 14).foregroundStyle(Theme.mutedForeground))) : nil
    ) {
      environments.map { model in
        .init(
          id: model.key, title: model.label, detail: state.environments.count > 1 ? state.address(model) : "",
          icon: AnyView(machine(model)), offline: model.phase != .live)
      }
    } pick: { id in SettingsModel.shared.machine = id.isEmpty ? nil : id }
  }

  private func machine(_ model: AppModel) -> some View {
    MachineIcon(kind: model.machineKind, size: 14).foregroundStyle(Theme.mutedForeground)
  }
}

/// A project's icon from its server.
struct SettingsProjectIcon: View {
  let state: AppState
  let section: ProjectSection
  var size: CGFloat = 16

  var body: some View {
    let model = state.environment(section.representative.environment)
    let project = model?.project(section.representative.projectId) ?? .null
    ProjectFavicon(
      title: section.title, icon: project["projectIcon"],
      source: model?.viewConnection.flatMap { connection in
        project["workspaceRoot"]?.string.map { .init(connection: connection, root: $0, path: project["faviconPath"]?.string) }
      }, size: size)
  }
}

private struct ScopeMenu: View {
  struct Choice {
    let id: String
    let title: String
    var detail = ""
    var icon: AnyView?
    var offline = false
  }

  let label: String
  let icon: AnyView?
  let name: String
  let search: String
  let selection: String
  let all: Choice?
  let choices: () -> [Choice]
  let pick: (String) -> Void

  init(
    label: String, icon: AnyView?, name: String, search: String, selection: String, all: Choice?,
    choices: @escaping () -> [Choice], pick: @escaping (String) -> Void
  ) {
    (self.label, self.icon, self.name, self.search, self.selection) = (label, icon, name, search, selection)
    (self.all, self.choices, self.pick) = (all, choices, pick)
  }

  var body: some View {
    let long = choices().count > 6
    WebMenu(
      placement: WebPopupPlacement(align: .start),
      options: long
        ? WebMenuOptions(width: 320, style: .combobox, search: WebMenuSearch(placeholder: search, empty: "No matches found."), maxHeight: 368)
        : WebMenuOptions(width: 298),
      content: {
        let rows = choices().map(row)
        return (all.map { [row($0)] + (long ? [] : WebMenuDivider().entries) } ?? []) + rows
      }
    ) {
      HStack(spacing: Zoom.px(6)) {
        if let icon { icon }
        Text(label).lineLimit(1).padding(.trailing, -Zoom.px(2))
        Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).opacity(0.7)
      }
    }
    .buttonStyle(.web(.outline, size: .sm))
    .frame(maxWidth: Zoom.px(288)).fixedSize(horizontal: true, vertical: false)
    .accessibilityLabel("\(name): \(label)")
  }

  private func row(_ choice: Choice) -> WebMenuEntry {
    var entry = WebMenuEntry(title: choice.title, detail: choice.offline ? "Offline" : nil)
    entry.image = choice.icon
    if !choice.detail.isEmpty { entry.description = choice.detail }
    entry.mark = .trailingCheck(choice.id == selection)
    entry.action = { pick(choice.id) }
    return entry
  }
}
