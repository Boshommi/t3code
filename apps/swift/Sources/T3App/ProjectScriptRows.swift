import AppKit
import SwiftUI
import T3Core
import T3Net

struct ScriptIcon: View {
  let icon: String
  var size: CGFloat = 16

  static let all: [(id: String, label: String, icon: Lucide)] = [
    ("play", "Play", .play), ("test", "Test", .flaskConical), ("lint", "Lint", .listChecks), ("configure", "Configure", .wrench),
    ("build", "Build", .hammer), ("debug", "Debug", .bug),
  ]

  var body: some View { Icon(Self.all.first { $0.id == icon }?.icon ?? .play, size: size) }
}

/// useProjectScriptEditing.ts: the actions of a project's checkouts, or an environment's default ones, saved in the
/// server's settings and keybindings.
@MainActor struct ProjectScriptStore {
  /// At least one; the first is the one whose actions show.
  let targets: [SettingsScope.Target]

  init(app: AppModel, projectId: String) { targets = [.init(model: app, projectId: projectId)] }
  init(targets: [SettingsScope.Target]) { self.targets = targets }

  var app: AppModel { targets[0].model }
  var scripts: [ProjectScript] { Self.scripts(targets[0]) }

  static func scripts(_ target: SettingsScope.Target) -> [ProjectScript] {
    let project = target.projectId.flatMap(target.model.project)
    return ProjectScripts.resolve(settings: target.model.serverSettings, projectId: target.projectId ?? "", project: project)
  }

  private var environments: [AppModel] {
    targets.reduce(into: []) { list, target in if !list.contains(where: { $0 === target.model }) { list.append(target.model) } }
  }

  func keybinding(_ script: ProjectScript, on app: AppModel? = nil) -> KeybindingRule? {
    (app ?? self.app).rules.last { $0.command == script.keyCommand && $0.when == nil }
  }

  /// The saved script, or the reason it was not saved. `keybinding` nil leaves the shortcut alone.
  func save(_ draft: ProjectScript, keybinding: String?) async -> Result<ProjectScript, ScriptFailure> {
    var script = draft
    if script.id.isEmpty {
      let taken = environments.map { app in
        let projects = app.sections.flatMap(\.members).filter { $0.environment == app.key }.compactMap { app.project($0.projectId) }
        return ProjectScripts.ids(settings: app.serverSettings, projects: projects)
      }
      script.id = ProjectScripts.nextId(script.name, taken: taken.reduce(Set(targets.flatMap(Self.scripts).map(\.id))) { $0.union($1) })
    }
    if let error = await write({ ProjectScripts.saving(script, in: $0) }) { return .failure(error) }
    if let keybinding {
      for app in environments { if let error = await bind(script, to: keybinding, on: app) { return .failure(error) } }
    }
    return .success(script)
  }

  func delete(_ script: ProjectScript) async {
    var error = await write { $0.filter { $0.id != script.id } }
    for app in environments where error == nil && !ProjectScripts.ids(settings: app.serverSettings, projects: []).contains(script.id) {
      error = await bind(script, to: "", on: app)
    }
    if let error {
      WebToasts.show(.error, "Could not delete action", description: error.message, stacked: true)
    } else {
      WebToasts.show(.success, "Deleted action \"\(script.name)\"")
    }
  }

  private func write(_ change: ([ProjectScript]) -> [ProjectScript]) async -> ScriptFailure? {
    for target in targets {
      let app = target.model
      let scripts = change(Self.scripts(target))
      let patch =
        target.projectId.map { id in
          ProjectScripts.patch(
            scripts, projectId: id, settings: app.serverSettings, supportsOverrides: app.supports("projectSettingsOverrides"))
        } ?? SettingsPatch.set("defaultProjectScripts", .array(scripts.map(\.json)))
      if await app.updateSettings(patch) { continue }
      defer { app.actionError = nil }
      return ScriptFailure(message: app.actionError ?? "Failed to save action.")
    }
    return nil
  }

  private static func target(_ rule: KeybindingRule) -> JSON { ["command": .string(rule.command), "key": .string(rule.shortcut.input)] }

  private func bind(_ script: ProjectScript, to value: String, on app: AppModel) async -> ScriptFailure? {
    let old = keybinding(script, on: app)
    guard value != (old?.shortcut.input ?? ""), let connection = app.viewConnection else { return nil }
    do {
      if value.isEmpty {
        guard let old else { return nil }
        _ = try await connection.call("server.removeKeybinding", payload: Self.target(old))
      } else {
        var input: [String: JSON] = ["key": .string(value), "command": .string(script.keyCommand)]
        if let old { input["replace"] = Self.target(old) }
        _ = try await connection.call("server.upsertKeybinding", payload: .object(input))
      }
      await app.reloadConfig()
      return nil
    } catch {
      return ScriptFailure(message: SendFailure.describe(error))
    }
  }
}

struct ScriptFailure: Error { let message: String }

/// ProjectScriptsControl.tsx in the details card.
struct ProjectScriptRows: View {
  let store: ProjectScriptStore
  /// Where `t3.json` is looked for.
  let cwd: String?
  let run: (ProjectScript) -> Void
  @State private var file: [ProjectScript] = []
  @State private var menuOpen = false
  @State private var editing: Request?
  @AppStorage("lastProjectScript") private var last = ""

  struct Request: Identifiable {
    let id = UUID()
    let script: ProjectScript
    var error: String?
  }

  var body: some View {
    let scripts = store.scripts
    let importable = ProjectScripts.importable(file, given: scripts)
    let entries = menu(scripts, importable)
    Group {
      if let primary = scripts.first(where: { $0.id == last }) ?? ProjectScripts.primary(scripts) {
        split(primary.name, menuLabel: "Script actions", tooltip: "Run \(primary.name)", entries: entries) {
          start(primary)
        } leading: {
          ScriptIcon(icon: primary.icon)
        }
      } else if !scripts.isEmpty || !importable.isEmpty {
        split("Actions", menuLabel: "Choose project action", tooltip: nil, entries: entries) { menuOpen = true } leading: { Icon(.wrench, size: 16) }
      } else {
        DetailsRow(icon: .plus, title: "Add project script", iconSize: 14) { add() }.webTooltip("Add project script", describes: false)
      }
    }
    .task(id: cwd) { await readFile() }
    .onChange(of: menuOpen) { if menuOpen { Task { await readFile() } } }
    .webDialog(item: $editing, closable: false) { ProjectScriptDialog(store: store, request: $0) }
  }

  private func split(
    _ title: String, menuLabel: String, tooltip: String?, entries: [WebMenuEntry], action: @escaping () -> Void,
    @ViewBuilder leading: () -> some View
  ) -> some View {
    let leading = leading()
    return DetailsSplit(secondaryOpen: menuOpen) {
      Button(action: action) { DetailsRowLabel(title: title) { leading } trailing: { EmptyView() } }
        .buttonStyle(.details(.primary)).webTooltip(tooltip)
    } secondary: {
      DetailsMenuButton(label: menuLabel, open: $menuOpen) { entries }.webTooltip(menuLabel, describes: false)
    }
  }

  private func add() { editing = Request(script: ProjectScript()) }

  private func start(_ script: ProjectScript) {
    last = script.id
    run(script)
  }

  private func readFile() async {
    guard let cwd, let connection = store.app.viewConnection else { return file = [] }
    let result = try? await connection.call("projects.readFile", payload: FilePayloads.read(cwd: cwd, path: "t3.json"))
    let next = ProjectScripts.file(result?["contents"]?.string ?? "")
    if next != file { file = next }
  }

  private func importScript(_ script: ProjectScript) {
    Task {
      if case .failure(let error) = await store.save(script, keybinding: nil) { editing = Request(script: script, error: error.message) }
    }
  }

  @WebMenuBuilder private func menu(_ scripts: [ProjectScript], _ importable: [ProjectScript]) -> [WebMenuEntry] {
    for script in scripts {
      WebMenuCustom {
        ScriptMenuRow(script: script, shortcut: Shortcuts.shared.label(script.keyCommand)) {
          menuOpen = false
          start(script)
        } edit: {
          menuOpen = false
          editing = Request(script: script)
        }
      }
    }
    if !importable.isEmpty {
      if !scripts.isEmpty { WebMenuDivider() }
      WebMenuSection("From t3.json") {
        for script in importable {
          WebMenuItem(script.name) { importScript(script) }.image { ScriptIcon(icon: script.icon) }
        }
      }
    }
    if !scripts.isEmpty || !importable.isEmpty { WebMenuDivider() }
    WebMenuItem("Add project script", icon: .plus) { add() }
  }
}

/// A menu row with a gear that edits the action, shown over its shortcut on hover.
private struct ScriptMenuRow: View {
  let script: ProjectScript
  let shortcut: String?
  let run, edit: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      ScriptIcon(icon: script.icon).foregroundStyle(Theme.mutedForeground)
      Text(script.menuLabel).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      ZStack(alignment: .trailing) {
        if let shortcut { WebKbd(shortcut).opacity(hovering ? 0 : 1) }
        Button(action: edit) { Icon(.settings, size: 14) }
          .buttonStyle(.web(.ghost, size: .iconXs)).opacity(hovering ? 1 : 0)
          .accessibilityLabel("Edit \(script.name)")
      }
    }
    .textStyle(.sm).foregroundStyle(Theme.foreground)
    .padding(.horizontal, Zoom.px(8)).frame(minHeight: Zoom.px(28))
    .background(hovering ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
    .contentShape(Rectangle())
    .onTapGesture(perform: run)
    .onHover { hovering = $0 }
    .webPointer()
    .accessibilityAddTraits(.isButton)
  }
}

/// projectScriptEditor.tsx.
struct ProjectScriptDialog: View {
  let store: ProjectScriptStore
  let request: ProjectScriptRows.Request
  @State private var script: ProjectScript
  @State private var keybinding: String
  @State private var error: String?
  @State private var saving = false
  @State private var choosingIcon = false
  @State private var deleting = false
  @FocusState private var focus: Field?
  @Environment(\.webDismiss) private var dismiss

  private enum Field { case name, keybinding }

  init(store: ProjectScriptStore, request: ProjectScriptRows.Request) {
    (self.store, self.request) = (store, request)
    _script = State(initialValue: request.script)
    _error = State(initialValue: request.error)
    _keybinding = State(initialValue: request.script.id.isEmpty ? "" : store.keybinding(request.script)?.shortcut.input ?? "")
  }

  private var isEditing: Bool { !request.script.id.isEmpty }

  var body: some View {
    WebDialog(
      isEditing ? "Edit Action" : "Add Action",
      description: "Actions are project-scoped commands you can run from the top bar or keybindings.", footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        field("Name") {
          HStack(spacing: Zoom.px(8)) {
            Button { choosingIcon.toggle() } label: {
              ScriptIcon(icon: script.icon, size: 18).frame(width: Zoom.px(36), height: Zoom.px(36))
            }
            .buttonStyle(.web(.outline, size: .iconLg)).accessibilityLabel("Choose icon")
            .webPopover(isPresented: $choosingIcon, align: .start) { icons }
            WebInput("Test", text: $script.name).focused($focus, equals: .name)
          }
        }
        field("Keybinding", help: "Press a shortcut. Use `Backspace` to clear. Shortcuts are environment-wide. Projects using the same action share its shortcut.") {
          WebInput("Press shortcut", text: .constant(keybinding)).focused($focus, equals: .keybinding)
            .background { if focus == .keybinding { KeyRecorder(keepsFocus: true, done: capture) } }
        }
        field("Command") { WebTextArea("bun test", text: $script.command) }
        field("Preview URL (optional)", help: "Open this URL in the in-app preview when this action runs.") {
          WebInput("http://localhost:5173", text: $script.previewUrl)
        }
        ScriptSwitch("Run automatically on worktree creation", isOn: $script.runOnWorktreeCreate)
        ScriptSwitch("Wait for it to finish before the agent starts", isOn: $script.waitForSetup, enabled: script.runOnWorktreeCreate)
        ScriptSwitch("Run in the thread's worktree when the thread settles", isOn: $script.runOnSettle)
        ScriptSwitch("Stop this action when the thread settles", isOn: $script.stopOnSettle)
        ScriptSwitch(
          "Open preview automatically when this action runs", isOn: $script.autoOpenPreview,
          enabled: !script.previewUrl.trimmingCharacters(in: .whitespaces).isEmpty)
        if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
      }
      .disabled(saving)
    } footer: {
      if isEditing {
        WebButton("Delete", variant: .destructiveOutline) { deleting = true }.disabled(saving)
        Spacer(minLength: 0)
      }
      WebDialogClose()
      WebButton(saving ? "Saving…" : isEditing ? "Save changes" : "Save action") { save() }.disabled(saving)
        .keyboardShortcut(.return, modifiers: .command)
    }
    .onAppear { focus = .name }
    .webAlert("Delete action \"\(request.script.name)\"?", isPresented: $deleting, message: "This action cannot be undone.") {
      WebButton("Delete action", variant: .destructive) {
        deleting = false
        dismiss()
        Task { await store.delete(request.script) }
      }
    }
  }

  private func field(_ label: String, help: LocalizedStringKey? = nil, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      WebLabel(label)
      content()
      if let help { Text(help).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true) }
    }
  }

  private var icons: some View {
    Grid(horizontalSpacing: Zoom.px(8), verticalSpacing: Zoom.px(8)) {
      ForEach([0, 3], id: \.self) { start in
        GridRow {
          ForEach(ScriptIcon.all[start..<start + 3], id: \.id) { entry in
            ScriptIconTile(id: entry.id, label: entry.label, selected: entry.id == script.icon) {
              script.icon = entry.id
              choosingIcon = false
            }
          }
        }
      }
    }
  }

  private func capture(_ value: String?) {
    switch value {
    case nil, "", "tab", "shift+tab": focus = nil
    case "backspace", "delete": keybinding = ""
    case let value?: if KeyShortcut(parsing: value) != nil { keybinding = value }
    }
  }

  private func save() {
    var next = script
    next.name = script.name.trimmingCharacters(in: .whitespacesAndNewlines)
    next.command = script.command.trimmingCharacters(in: .whitespacesAndNewlines)
    next.previewUrl = script.previewUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    if next.previewUrl.isEmpty { next.autoOpenPreview = false }
    if next.name.isEmpty { return error = "Name is required." }
    if next.command.isEmpty { return error = "Command is required." }
    if isEditing, !store.scripts.contains(where: { $0.id == next.id }) { return error = "Script not found." }
    (error, saving) = (nil, true)
    Task {
      switch await store.save(next, keybinding: keybinding) {
      case .success: dismiss()
      case .failure(let failure): (error, saving) = (failure.message, false)
      }
    }
  }
}

private struct ScriptIconTile: View {
  let id, label: String
  let selected: Bool
  let choose: () -> Void
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Button(action: choose) {
      VStack(spacing: Zoom.px(8)) {
        ScriptIcon(icon: id)
        Text(label)
      }
      .textStyle(.xs).padding(Zoom.px(8)).frame(maxWidth: .infinity)
      .background(
        selected ? Theme.primary.opacity(0.1) : hovering ? Theme.accent.opacity(0.6) : scheme == .dark ? .white.opacity(0.035) : .clear,
        in: rounded(Theme.Radius.md))
      .overlay {
        rounded(Theme.Radius.md).strokeBorder(
          selected ? Theme.primary.opacity(scheme == .dark ? 0.3 : 0.7) : scheme == .dark ? .clear : Theme.border.opacity(0.7),
          lineWidth: Theme.borderWidth)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct ScriptSwitch: View {
  let title: String
  @Binding var isOn: Bool
  let enabled: Bool
  @Environment(\.colorScheme) private var scheme

  init(_ title: String, isOn: Binding<Bool>, enabled: Bool = true) { (self.title, _isOn, self.enabled) = (title, isOn, enabled) }

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      Text(title).textStyle(.sm)
      Spacer(minLength: 0)
      WebSwitch(isOn: $isOn, label: title)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .background(scheme == .dark ? .white.opacity(0.035) : .clear, in: rounded(Theme.Radius.md))
    .overlay { if scheme == .light { rounded(Theme.Radius.md).strokeBorder(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth) } }
    .contentShape(Rectangle())
    .onTapGesture { if enabled { isOn.toggle() } }
    .opacity(enabled ? 1 : 0.6).disabled(!enabled)
  }
}

extension TerminalModel {
  /// Runs an action in the open terminal when it is idle, else in a new one.
  func run(_ script: ProjectScript) {
    if let active, let session = sessions[active], session.status == "running", summaries[active]?.running == false {
      return session.send(script.terminalInput)
    }
    newTerminal()
    if let active { sessions[active]?.firstInput = script.terminalInput }
  }
}
