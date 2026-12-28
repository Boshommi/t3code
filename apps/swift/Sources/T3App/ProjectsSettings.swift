import SwiftUI
import T3Core

/// Settings → Projects (ProjectsSettings.tsx, ProjectSettingsPanel.tsx).
struct ProjectsSettingsView: View {
  let scope: SettingsScope
  /// The checkouts of the project picked, to follow them when regrouping changes its key.
  @State private var followed: [ProjectRef] = []

  var body: some View {
    let (state, settings) = (scope.state, SettingsModel.shared)
    Group {
      if let section = scope.project {
        let members = state.checkouts(of: section, on: settings.machine)
        if members.isEmpty {
          Text("This checkout is no longer available in the selected project and environment.").textStyle(.sm)
            .foregroundStyle(Theme.mutedForeground)
        } else {
          ProjectDetail(scope: scope, section: section, members: members).id("\(section.id)|\(settings.machine ?? "")")
        }
      } else {
        VStack(alignment: .leading, spacing: Zoom.px(16)) { chooser }
      }
    }
    .onChange(of: scope.project?.members, initial: true) { _, members in
      if let members { followed = members } else if settings.project != nil {
        settings.project = state.sidebar.first { section in section.members.contains(where: followed.contains) }?.id
      }
    }
  }

  @ViewBuilder private var chooser: some View {
    let machine = SettingsModel.shared.machine
    let sections = scope.state.sidebar.filter { section in
      !section.isScratch && (machine == nil || section.members.contains { $0.environment == machine })
    }
    WebPageEmpty("Choose a project", icon: .folderOpen, description: "Choose a project to manage its name, icon, checkouts and actions.") {
      WebButton("Add project", icon: .folderPlus, variant: .outline, size: .sm) {
        CommandPalettePresenter.shared.present(.addProject(environment: machine), state: scope.state)
      }
    }
    if !sections.isEmpty {
      VStack(alignment: .leading, spacing: Zoom.px(10)) {
        Text("Your projects").textStyle(.base, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
          .frame(minHeight: Zoom.px(28)).padding(.horizontal, Zoom.px(16))
        SettingsScopeChoices { ForEach(sections) { choice($0, machine) } }
      }
    }
    ProjectActionsSettings(scope: scope)
  }

  private func choice(_ section: ProjectSection, _ machine: String?) -> some View {
    let state = scope.state
    let members = state.checkouts(of: section, on: machine)
    let twin = state.sidebar.count { $0.title == section.title } > 1
    let detail =
      (section.isArchived ? ["Archived"] : [])
      + (twin ? Set(section.members.map(\.environment)).compactMap(state.environment).map(state.label).sorted() : [])
      + [state.project(section.representative)?["workspaceRoot"]?.string ?? ""]
    return SettingsScopeChoice(title: section.title, detail: detail.joined(separator: " · ")) {
      SettingsModel.shared.project = section.id
    } mark: {
      SettingsProjectIcon(state: state, section: section)
    } action: {
      if state.mayEdit(members) {
        WebButton(icon: .trash2, label: "Remove \(section.title)", variant: .ghostDestructive, size: .iconXs) {
          Task { _ = await state.remove(members, of: section) }
        }
        .webTooltip(members.count < section.members.count ? "Remove checkout" : "Remove project", describes: false)
      }
    }
  }
}

private struct ProjectDetail: View {
  let scope: SettingsScope
  let section: ProjectSection
  /// Those on the picked environment; pin and archive still belong to the whole project.
  let members: [ProjectRef]
  @State private var savingIcon = false
  @State private var organizing = false
  @State private var choosing: Picker?

  private enum Picker: String, Identifiable {
    case icon, file
    var id: String { rawValue }
  }

  private var state: AppState { scope.state }
  private var projects: [JSON] { members.compactMap(state.project) }
  private var first: JSON { projects.first ?? .null }
  private static func text(_ value: JSON?) -> String? { value?.string.flatMap { $0.isEmpty ? nil : $0 } }

  var body: some View {
    let editable = state.mayEdit(members)
    WebCallout(
      nil, icon: .info, description: "Can't find a setting? Keep this project picked above and hop to any other settings page.", variant: .info)
    SettingsCard { overview(editable) }
    SettingsSection("New threads") {
      DefaultModelRows(scope: scope)
      DefaultWorkspaceRow(scope: scope)
    }
    ProjectActionsSettings(scope: scope)
    ProjectRepositoriesSection(state: state, members: members)
    ForEach(members, id: \.self) { ProjectWorktreeLayoutSection(state: state, member: $0, named: members.count > 1) }
    checkouts
    SettingsSection("Danger") { danger(editable) }
  }

  // MARK: Project

  @ViewBuilder private func overview(_ editable: Bool) -> some View {
    if !editable {
      Text(
        members.count > 1
          ? "Shared settings require permission to change every checkout in this group." : "This connection cannot change this project."
      )
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
    }
    SettingsRow("Name", description: "The shared name for this project group in the sidebar and thread lists.") {
      WebDraftInput(value: section.title, size: .sm, commit: rename).frame(width: Zoom.px(256)).disabled(!editable)
        .accessibilityLabel("Project name")
    }
    icon(editable)
    if state.mayEdit(section.members), section.members.allSatisfy({ state.environment($0.environment)?.canOrganiseProjects == true }) {
      SettingsRow("Pin", description: "Pinned projects come first in project pickers.") {
        WebSwitch(
          isOn: Binding(get: { section.isPinned }, set: { organize(["pinned": .bool($0)], "Failed to \($0 ? "pin" : "unpin") project") }),
          label: "Pin project"
        )
        .disabled(organizing)
      }
      let archived = section.isArchived
      SettingsRow(
        "Archive",
        description: archived
          ? "Hidden from project pickers. Threads and files are kept." : "Hides the project from project pickers. Threads and files are kept."
      ) {
        WebButton(archived ? "Unarchive" : "Archive", variant: .outline, size: .sm) {
          organize(["archived": .bool(!archived)], "Failed to \(archived ? "unarchive" : "archive") project")
        }
        .disabled(organizing)
      }
    }
  }

  private func icon(_ editable: Bool) -> some View {
    let icon = first["projectIcon"].flatMap { $0.isNull ? nil : $0 }
    let color = icon?["color"]?.string ?? ""
    let description =
      switch icon?["kind"]?.string {
      case "lucide": "\(icon?["name"]?.string ?? "") · \(color)"
      case "monogram": "\(icon?["text"]?.string ?? "") · \(color)"
      case "emoji": icon?["emoji"]?.string ?? ""
      default: Self.text(first["faviconPath"]) ?? "Automatic"
      }
    let custom = projects.contains { !($0["projectIcon"] ?? .null).isNull || Self.text($0["faviconPath"]) != nil }
    let locked = savingIcon || !editable
    return SettingsRow("Project icon", description: description, reset: custom && !locked ? { set(icon: .null, file: .null) } : nil) {
      ProjectIconView(info: ProjectIconInfo(members[0].projectId, title: section.title, model: state.environment(members[0].environment)), size: 24)
      WebButton("Choose icon", variant: .outline, size: .sm) { choosing = .icon }.disabled(locked).accessibilityLabel("Choose a project icon")
      WebButton("Choose file", variant: .outline, size: .sm) { choosing = .file }.disabled(locked).accessibilityLabel("Choose a project icon file")
    }
    .literal()
    .webDialog(item: $choosing, width: choosing == .file ? 576 : 512) { picker in
      switch picker {
      case .icon: ProjectIconDialog(current: icon, name: section.title) { set(icon: $0, file: .null) }
      case .file:
        if let model = state.environment(members[0].environment) {
          ProjectImagePicker(model: model, root: first["workspaceRoot"]?.string ?? "", name: section.title) { set(icon: .null, file: .string($0)) }
        }
      }
    }
  }

  private func rename(_ name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else {
      WebToasts.show(.warning, "Project title cannot be empty")
      return
    }
    guard projects.contains(where: { $0["title"]?.string != title || $0["hasCustomTitle"]?.bool != true }) else { return }
    Task { await state.update(members, failure: "Failed to rename project") { _ in ["title": .string(title)] } }
  }

  private func set(icon: JSON, file: JSON) {
    guard !savingIcon else { return }
    savingIcon = true
    Task {
      await state.update(members, failure: "Failed to update project icon") { _ in ["faviconPath": file, "projectIcon": icon] }
      savingIcon = false
    }
  }

  private func organize(_ fields: [String: JSON], _ failure: String) {
    organizing = true
    Task {
      await state.update(section.members, failure: failure) { _ in fields }
      organizing = false
    }
  }

  // MARK: Checkouts

  private var checkouts: some View {
    let environments = members.map(\.environment).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    return SettingsSection("Checkouts") {
      Text(
        "Grouping rule decides how each checkout joins project groups in the sidebar. Changing it can move a checkout to a different project."
      )
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
      ForEach(environments, id: \.self) { key in
        let here = members.filter { $0.environment == key }
        let name = state.environment(key).map(state.label) ?? "Environment"
        if environments.count == 1 || here.count == 1 {
          ForEach(here, id: \.self) { member in
            SettingsRow(name, description: root(member)) { controls(member) }.literal()
          }
        } else {
          SettingsRow(name).below(
            VStack(alignment: .leading, spacing: Zoom.px(12)) {
              ForEach(here, id: \.self) { member in
                HStack(spacing: Zoom.px(16)) {
                  Text(root(member)).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.8)).lineLimit(1)
                    .webTooltip(root(member), variant: .code, describes: false).frame(maxWidth: .infinity, alignment: .leading)
                  controls(member)
                }
              }
            }
            .padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(8)))
        }
      }
    }
  }

  private func root(_ member: ProjectRef) -> String { state.project(member)?["workspaceRoot"]?.string ?? "" }

  @ViewBuilder private func controls(_ member: ProjectRef) -> some View {
    CheckoutGroupingSelect(state: state, member: member)
    if members.count > 1 {
      WebButton("Remove", variant: .outline, size: .sm) { remove([member]) }.disabled(!state.mayEdit([member]))
        .accessibilityLabel("Remove checkout \(root(member))")
    }
  }

  // MARK: Danger

  private func danger(_ editable: Bool) -> some View {
    let part = members.count < section.members.count
    let several = members.count > 1
    return SettingsRow(
      part ? "Remove checkout" : several ? "Remove this project everywhere" : "Remove project",
      description: part
        ? "Deletes the selected machine's checkout entries and their threads. Other machines and files on disk are not touched."
        : several
          ? "Deletes all \(members.count) checkout entries and their threads on every machine. Files on disk are not touched."
          : "Deletes the project entry and its threads. Files on disk are not touched."
    ) {
      WebButton(
        part ? "Remove checkout" : several ? "Remove all entries" : "Remove project", icon: .trash2, variant: .destructiveOutline, size: .sm
      ) { remove(members) }
      .disabled(!editable)
    }
  }

  private func remove(_ members: [ProjectRef]) {
    Task { if await state.remove(members, of: section), SettingsModel.shared.project == section.id { SettingsModel.shared.project = nil } }
  }
}

/// `CheckoutGroupingSelect`: a setting of this Mac, so it needs no access to the project.
private struct CheckoutGroupingSelect: View {
  let state: AppState
  let member: ProjectRef

  private static let setting = "sidebarProjectGroupingOverrides"
  private static let modes = [
    ("repository", "Group by repository"), ("repository_path", "Group by repository path"), ("separate", "Keep separate"),
  ]

  var body: some View {
    let prefs = ClientPrefs.shared
    let project = state.project(member) ?? .null
    let key = ProjectGrouping.physicalKey(member.environment, project)
    let global = prefs["sidebarProjectGroupingMode"].string ?? ""
    let selection = prefs[Self.setting][key]?.string ?? "inherit"
    let standard = Self.modes.first { $0.0 == global }?.1 ?? global
    SettingsSelect(
      "Grouping rule for \(project["workspaceRoot"]?.string ?? "")",
      selection: Binding(
        get: { selection },
        set: { mode in
          var overrides = prefs[Self.setting].object ?? [:]
          overrides[key] = mode == "inherit" ? nil : .string(mode)
          prefs[Self.setting] = .object(overrides)
          state.environment(member.environment)?.refreshSidebar()
        }),
      options: [.init("inherit", selection == "inherit" ? "Default (\(standard))" : "Use global default")] + Self.modes.map { .init($0.0, $0.1) },
      width: 288)
  }
}
