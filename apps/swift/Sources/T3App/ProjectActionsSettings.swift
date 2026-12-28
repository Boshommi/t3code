import SwiftUI
import T3Core

/// ProjectActionsSettings.tsx: a project's actions, or those every project on an environment starts with.
struct ProjectActionsSettings: View {
  let scope: SettingsScope
  @State private var file: [ProjectScript] = []
  @State private var invalidFile = false
  @State private var editing: ProjectScriptRows.Request?
  @State private var importing = false

  private static let key = "defaultProjectScripts"

  /// The checkout whose `t3.json` offers actions.
  private var checkout: (model: AppModel, root: String)? {
    guard let target = scope.targets.first, let id = target.projectId, let root = target.model.project(id)?["workspaceRoot"]?.string else { return nil }
    return (target.model, root)
  }

  var body: some View {
    let project = scope.project != nil
    let store = scope.targets.isEmpty ? nil : ProjectScriptStore(targets: scope.targets)
    let scripts = store?.scripts ?? []
    let lock = scope.lock(Self.key)
    let mixed = scope.targets.contains { ProjectScriptStore.scripts($0) != scripts }
    let importable = ProjectScripts.importable(file, given: scripts)
    SettingsSection(
      project ? "Actions" : "Default actions", description: project ? nil : "Inherited by every project on this environment unless overridden."
    ) {
      if let store, !importable.isEmpty { importMenu(importable, store).settingsLock(lock) }
    } content: {
      if mixed {
        SettingsRow(
          "Different actions across checkouts",
          description:
            "Narrow the selection above to one checkout to edit its list. Adding an action here adds it to every selected checkout.")
      } else if scripts.isEmpty {
        Text("No actions configured.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
      } else {
        ForEach(scripts) { script in ProjectActionRow(script: script, locked: lock != nil) { editing = .init(script: script) } }
      }
      SettingsRow(
        "Add action",
        description: project
          ? "Runs in this checkout or its worktree, with an optional shortcut."
          : "Runs in each project's checkout or worktree, with an optional shortcut."
      ) {
        WebButton("Add", icon: .plus, variant: .outline, size: .sm) { editing = .init(script: ProjectScript()) }.disabled(store == nil)
      }
      .titleLeading(Icon(.plus, size: 14).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(2)))
      .setting(Self.key)
      if invalidFile {
        SettingsRow(
          "t3.json is invalid",
          description:
            "A t3.json exists in this checkout but fails to parse, so every action and icon it declares is ignored. Check the JSON syntax and icon values."
        )
        .titleLeading(Icon(.triangleAlert, size: 14).foregroundStyle(Theme.warning))
      }
    }
    .task(id: checkout?.root) { await readFile() }
    .webDialog(item: $editing, closable: false) { request in if let store { ProjectScriptDialog(store: store, request: request) } }
  }

  private func importMenu(_ scripts: [ProjectScript], _ store: ProjectScriptStore) -> some View {
    WebMenu(align: .end) {
      WebMenuCustom {
        VStack(alignment: .leading, spacing: 0) {
          Text("Import from t3.json").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(6))
          Text("Add actions declared by this checkout without editing them first.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, Zoom.px(8))
        }
        .padding(.horizontal, Zoom.px(8)).frame(maxWidth: Zoom.px(288), alignment: .leading)
      }
      WebMenuDivider()
      for script in scripts {
        WebMenuItem(script.name, description: script.command) {
          importing = true
          Task {
            if case .failure(let error) = await store.save(script, keybinding: nil) { editing = .init(script: script, error: error.message) }
            importing = false
          }
        }
        .image { ScriptIcon(icon: script.icon) }
      }
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Text("Import scripts")
        Icon(.chevronDown, size: 14)
      }
    }
    .buttonStyle(.web(.ghost, size: .xs)).disabled(importing)
  }

  private func readFile() async {
    (file, invalidFile) = ([], false)
    guard let checkout, let connection = checkout.model.viewConnection else { return }
    let result = try? await connection.call("projects.readFile", payload: FilePayloads.read(cwd: checkout.root, path: "t3.json"))
    guard let contents = result?["contents"]?.string, !Task.isCancelled else { return }
    file = ProjectScripts.file(contents)
    invalidFile = (try? JSON.parse(contents)) == nil
  }
}

/// ProjectActionsList.tsx.
private struct ProjectActionRow: View {
  let script: ProjectScript
  let locked: Bool
  let edit: () -> Void
  @State private var hovering = false

  var body: some View {
    SettingsRow(script.name, description: script.command) {
      if let shortcut = Shortcuts.shared.label(script.keyCommand) {
        Text(shortcut).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      WebButton(icon: .settings, label: "Edit \(script.name)", variant: .ghostMuted, size: .iconXs, iconSize: 14, action: edit)
        .disabled(locked).opacity(hovering ? 1 : 0)
    }
    .titleLeading(ScriptIcon(icon: script.icon).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(2)))
    .titleAccessory(
      HStack(spacing: Zoom.px(8)) {
        if script.runOnWorktreeCreate { tag("setup") }
        if script.runOnSettle { tag("on settle") }
        if !script.previewUrl.isEmpty { tag("preview · desktop only") }
      }
      .padding(.leading, Zoom.px(2)))
    .literal(mono: true).dense()
    .onHover { hovering = $0 }
  }

  private func tag(_ text: String) -> some View {
    Text(text).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize()
      .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(1)).outline(Theme.border.opacity(0.6), radius: Theme.Radius.sm)
  }
}
