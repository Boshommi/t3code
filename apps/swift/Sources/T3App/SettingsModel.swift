import SwiftUI
import T3Core

/// The pages of Settings under the web's route names (settingsSearch.ts `SETTINGS_SECTION_LABELS`).
/// Voice is missing: this app has no dictation.
enum SettingsPage: String, CaseIterable, Identifiable {
  case general, appearance, chat, diffs, keybindings
  case snapShot = "snap-shot"
  case providers, tools, threads, browser, devices
  case scheduledTasks = "scheduled-tasks"
  case projects
  case sourceControl = "source-control"
  case worktrees, connections, access, secrets, maintenance, labs, about, archived
  case diagnostics
  case licenses = "open-source-licenses"
  /// The web's /usage, in the same kind of window but without the navigation.
  case usage

  var id: String { rawValue }

  /// Also takes the names pages had before they moved (`_chat.settings.storage.tsx` and others).
  init?(named name: String) {
    let moved = ["storage": "maintenance", "archive": "archived", "integrations": "browser", "beta": "labs"]
    self.init(rawValue: moved[name] ?? name)
  }

  var title: String {
    switch self {
    case .general: "General"
    case .appearance: "Appearance"
    case .chat: "Chat"
    case .diffs: "Diffs & pull requests"
    case .keybindings: "Keybindings"
    case .snapShot: "SnapShots"
    case .providers: "Providers"
    case .tools: "Tools"
    case .threads: "Threads"
    case .browser: "Browser"
    case .devices: "Devices"
    case .scheduledTasks: "Scheduled tasks"
    case .projects: "Projects"
    case .sourceControl: "Source control & issues"
    case .worktrees: "Worktrees"
    case .connections: "Environments"
    case .access: "Sharing & access"
    case .secrets: "Secrets"
    case .maintenance: "Maintenance"
    case .labs: "Labs"
    case .about: "About"
    case .archived: "Archive"
    case .diagnostics: "Diagnostics"
    case .licenses: "Open source licenses"
    case .usage: "Usage"
    }
  }

  var icon: Lucide {
    switch self {
    case .general: .settings2
    case .appearance: .palette
    case .chat: .messageSquareText
    case .diffs: .fileDiff
    case .keybindings: .keyboard
    case .snapShot: .snapShot
    case .providers: .bot
    case .tools: .plug
    case .threads: .messagesSquare
    case .browser: .globe
    case .devices: .smartphone
    case .scheduledTasks: .calendarClock
    case .projects: .panelsTopLeft
    case .sourceControl: .gitBranch
    case .worktrees: .folderTree
    case .connections: .server
    case .access: .shieldCheck
    case .secrets: .keyRound
    case .maintenance, .diagnostics: .wrench
    case .labs: .flaskConical
    case .about, .licenses: .info
    case .archived: .archive
    case .usage: .chartNoAxesColumn
    }
  }

  /// A page without an entry of its own marks the one that links to it (`SETTINGS_DETAIL_PAGE_PARENTS`).
  var section: SettingsPage {
    switch self {
    case .diagnostics: .maintenance
    case .licenses: .about
    default: self
    }
  }

  /// `SETTINGS_DEVICE_ONLY_PATHS`: nothing on it belongs to a server or a project.
  var deviceOnly: Bool {
    [.general, .appearance, .chat, .diffs, .snapShot, .connections, .access, .about, .licenses, .usage].contains(self)
  }

  /// Edits one environment at a time.
  var singleEnvironment: Bool { [.providers, .secrets, .tools].contains(self) }

  /// `ALL_SETTINGS_NAV_GROUPS`. A group without a heading is set apart by space alone.
  static let groups: [(heading: String?, pages: [SettingsPage])] = [
    (nil, [.general, .appearance, .chat, .diffs, .keybindings, .snapShot]),
    ("Agents", [.providers, .tools, .threads, .browser, .devices, .scheduledTasks]),
    ("Code", [.projects, .sourceControl, .worktrees]),
    ("Connections", [.connections, .access, .secrets]),
    (nil, [.maintenance, .labs, .about, .archived]),
  ]
}

extension Notification.Name {
  /// The object, if any, is the `SettingsPage` to open.
  static let showSettings = Notification.Name("T3ShowSettings")
}

/// Which page is open and what it applies to; kept while Settings is closed, as the web keeps its scope.
@MainActor @Observable final class SettingsModel {
  static let shared = SettingsModel()
  /// `T3_OPEN_SETTINGS=<page>` opens Settings at launch, for scripted checks.
  var page = Debug.environment["T3_OPEN_SETTINGS"].flatMap(SettingsPage.init(named:))
  /// The title of the row a search result leads to, until the page has shown it.
  var target = Debug.environment["T3_SETTINGS_TARGET"]
  /// The environment picked, by `AppModel.key`; nil is all of them.
  var machine: String?
  /// The project picked, by `ProjectSection.id`.
  var project: String?
  /// The page last shown, for the shortcut that opens Settings again.
  @ObservationIgnored private var last = SettingsPage.general

  func open(_ page: SettingsPage? = nil, target: String? = nil) {
    self.page = page ?? self.page ?? last
    if let page = self.page, page != .usage { last = page }
    self.target = target
  }

  func close() { (page, target) = (nil, nil) }
}

/// What the open page's settings apply to: the environments, or a project's checkouts on them.
@MainActor struct SettingsScope {
  struct Target {
    let model: AppModel
    var projectId: String?
  }

  let state: AppState
  let page: SettingsPage
  let project: ProjectSection?
  /// Connected ones only: a setting cannot be read or written on the rest.
  let targets: [Target]
  /// The environment for what only one can answer.
  let model: AppModel

  init?(_ state: AppState, page: SettingsPage, settings: SettingsModel) {
    guard let current = state.current else { return nil }
    (self.state, self.page) = (state, page)
    let project = page.deviceOnly ? nil : state.sidebar.first { $0.id == settings.project }
    self.project = project
    let picked = settings.machine.flatMap(state.environment)
    let member = project?.members.lazy.compactMap { state.environment($0.environment) }.first
    let one = picked ?? (page.singleEnvironment ? project?.members.contains { $0.environment == current.key } != false ? current : member : nil)
    let models = (one.map { [$0] } ?? state.environments).filter { $0.phase == .live && !$0.serverSettings.isNull }
    targets = project.map { project in
      models.flatMap { model in project.members.filter { $0.environment == model.key }.map { Target(model: model, projectId: $0.projectId) } }
    } ?? models.map { Target(model: $0) }
    model = one ?? targets.first { $0.model === current }?.model ?? targets.first?.model ?? current
  }

  var projectIds: [String] { targets.filter { $0.model === model }.compactMap(\.projectId) }
  var models: [AppModel] { targets.map(\.model).reduce(into: []) { list, model in if !list.contains(where: { $0 === model }) { list.append(model) } } }

  /// The target whose values the page shows.
  private var first: Target? { targets.first { $0.model === model } ?? targets.first }

  func value(_ key: String, _ field: String? = nil) -> JSON {
    guard let first else { return SettingsCatalog.pick(SettingsCatalog.server[key], field) }
    return value(key, field, of: first)
  }

  func value(_ key: String, _ field: String? = nil, of target: Target) -> JSON {
    SettingsCatalog.pick(SettingsCatalog.value(target.model.serverSettings, projectId: target.projectId, key: key), field)
  }

  /// Older servers report no value for a setting they don't have.
  func has(_ key: String) -> Bool { targets.contains { $0.model.serverSettings.object?[key] != nil } }

  func supports(_ capability: String) -> Bool {
    let models = models
    return !models.isEmpty && models.allSatisfy { $0.capabilities[capability]?.bool == true }
  }

  func isMixed(_ key: String, _ field: String? = nil) -> Bool {
    guard targets.count > 1 else { return false }
    let first = value(key, field, of: targets[0])
    return targets.dropFirst().contains { value(key, field, of: $0) != first }
  }

  /// A project sets the value itself.
  func isOverridden(_ key: String, _ field: String? = nil) -> Bool {
    targets.contains { target in
      target.projectId.map { SettingsCatalog.overrides(target.model.serverSettings, projectId: $0, key: key, field: field) } ?? false
    }
  }

  func isDefault(_ key: String, _ field: String? = nil) -> Bool {
    let value = SettingsCatalog.pick(SettingsCatalog.server[key], field)
    return targets.allSatisfy { self.value(key, field, of: $0) == value }
  }

  /// `useSettingsControlLock`: why the setting cannot change now.
  func lock(_ key: String) -> String? {
    if targets.isEmpty { return "Reconnect the selected environment to change this setting." }
    for model in models {
      if let reason = model.managedReason(key) { return reason }
    }
    let denied = models.filter { !SessionAccess.shared.allows("settings:write", on: $0) }.map(state.label)
    if !denied.isEmpty { return "This connection lacks permission to change settings on \(denied.joined(separator: ", "))." }
    if project != nil, !SettingsCatalog.isProjectScoped(key) { return "Environment-wide setting. Select All projects to change it." }
    return nil
  }

  // MARK: Writing

  func set(_ key: String, _ value: JSON) { set([key: value]) }

  /// One patch for each environment; a project's go into its overrides.
  func set(_ fields: [String: JSON]) {
    each { settings, projectIds in
      projectIds.isEmpty ? SettingsPatch.set(fields) : SettingsCatalog.projectPatch(settings, projectIds: projectIds, fields: fields)
    }
  }

  /// A payload of its own for each environment, from its settings and the projects picked there.
  func each(_ payload: (_ settings: JSON, _ projectIds: [String]) -> JSON) {
    for model in models {
      let ids = targets.filter { $0.model === model }.compactMap(\.projectId)
      let payload = payload(model.serverSettings, ids)
      Task { await model.updateSettings(payload) }
    }
  }

  /// Back to the default, or to what the project inherits.
  func reset(_ key: String, _ field: String? = nil) {
    if project != nil {
      each { SettingsCatalog.clearPatch($0, projectIds: $1, keys: [key], field: field) }
    } else {
      let value = SettingsCatalog.server[key] ?? .null
      set(key, field.map { [$0: value[$0] ?? .null] } ?? value)
    }
  }

  func toggle(_ key: String, _ field: String? = nil) -> Binding<Bool> {
    Binding(get: { value(key, field).bool ?? false }, set: { write(key, field, .bool($0)) })
  }

  /// A string setting; the empty tag stands for null when the default is null.
  func choice(_ key: String, _ field: String? = nil) -> Binding<String> {
    let null = SettingsCatalog.pick(SettingsCatalog.server[key], field).isNull
    return Binding(get: { value(key, field).string ?? "" }, set: { write(key, field, null && $0.isEmpty ? .null : .string($0)) })
  }

  func write(_ key: String, _ field: String?, _ value: JSON) { set(key, field.map { [$0: value] } ?? value) }
}

extension EnvironmentValues {
  @Entry var settingsScope: SettingsScope?
}

extension AppModel {
  /// `isManagedSettingPath`: why an administrator's policy keeps a setting, or a part of it, as it is.
  func managedReason(_ path: String) -> String? {
    guard let policy = config["managedPolicy"], !policy.isNull else { return nil }
    let locked = (policy["lockedSettings"]?.array ?? []).contains { entry in
      entry.string.map { $0 == path || $0.hasPrefix("\(path).") || path.hasPrefix("\($0).") } ?? false
    }
    return locked ? "Managed by \(policy["organization"]?.string ?? "your organization")." : nil
  }
}
