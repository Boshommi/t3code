import SwiftUI
import T3Core

/// Settings → Worktrees (WorktreesSettings.tsx).
struct WorktreesSettingsView: View {
  let scope: SettingsScope

  var body: some View {
    let project = scope.project != nil
    SettingsSection("Creation") {
      if !project, scope.supports("worktreesDirectory") {
        ServerTextRow(
          title: "Worktree location",
          description:
            "Folder where new worktrees are created, on any drive, such as D:\\\\worktrees or ~/worktrees. Existing worktrees stay where they are. Leave empty to create them inside each project, in .t3/worktrees.",
          key: "worktreesDirectory", placeholder: "Default")
      }
      SettingsToggleRow(
        "Start from remote",
        description:
          "Uses the latest commit of the base branch’s tracked remote branch, even if its name differs. Otherwise uses the same-named branch on origin. Uses your local branch if that remote branch is missing.",
        setting: "newWorktreesStartFromOrigin")
      SettingsAdvanced("Submodules") {
        ServerChoiceRow(
          title: "Submodules",
          description: project
            ? "How new worktrees in this project populate git submodules."
            : "How new worktrees populate git submodules. Projects and their t3.json can override it.",
          key: "worktreeSubmodules", fallback: "recursive",
          options: [.init("recursive", "Recursive"), .init("top-level", "Top level only"), .init("none", "Skip")])
      }
    }
    branches
    WorktreeCleanupSection(scope: scope)
  }

  private var branches: some View {
    let mode = scope.isMixed("branchNamingMode") ? nil : scope.value("branchNamingMode").string
    return SettingsSection("Branches") {
      ServerChoiceRow(
        title: "Worktree branch naming",
        description: "Choose how new worktree branches are named from your first message."
          + (mode == "semantic"
            ? " The model chooses a prefix that describes the work, such as feat/add-search, fix/login-timeout, or refactor/auth." : ""),
        key: "branchNamingMode",
        options: [.init("static", "Static prefix"), .init("semantic", "Semantic prefix"), .init("custom", "Custom instructions")])
      if mode == "static" {
        ServerTextRow(
          title: "Branch prefix", description: "For example, t3 or t3/ produces t3/add-search. Leave empty for no prefix.",
          key: "branchNamePrefix", placeholder: "No prefix")
      }
      if mode == "custom" {
        ServerTextRow(
          title: "Branch naming instructions",
          description: "Appended to the naming prompt. The model returns the complete branch name; no prefix or suffix is added.",
          key: "branchNameInstructions", placeholder: "Use julius/ followed by the issue ID and a short description.", multiline: true)
      }
    }
  }
}

/// `WorktreeCleanupSection`: which worktrees go by themselves, for the machines or for one project.
private struct WorktreeCleanupSection: View {
  let scope: SettingsScope

  private static let keepWhen: [String: String] = [
    "any-local-files": "Includes ignored files, except node_modules. Kept worktrees lose only node_modules.",
    "uncommitted-changes":
      "Keeps edits and untracked files. Deletes ignored files, including .env. Kept worktrees lose only installed packages and build caches.",
    "tracked-changes":
      "Deletes untracked and ignored files, including .env. Kept worktrees lose only installed packages and build caches.",
  ]

  var body: some View {
    let project = scope.project != nil
    let modes = Set(scope.targets.map(mode))
    let mode = modes.count == 1 ? modes.first : nil
    SettingsSection("Cleanup") {
      if project, !scope.supports("projectWorktreeCleanup") {
        notice("Update the selected machines to configure project worktree cleanup.")
      } else if !scope.supports("storageCleanup") {
        notice("Update the selected environments to use storage cleanup, or choose a machine that supports it.")
      } else {
        if project {
          SettingsRow(
            "Automatic worktree cleanup",
            description: mode == "off"
              ? "Keep this project's worktrees until you delete them manually."
              : mode == "custom" ? "Use these rules for this project." : "Use each machine's worktree cleanup settings."
          ) {
            SettingsSelect(
              "Automatic worktree cleanup",
              selection: Binding(
                get: { mode ?? "" },
                set: { next in
                  switch next {
                  case "inherit": scope.reset("worktreeCleanup")
                  case "off": scope.set("worktreeCleanup", ["mode": "off"])
                  default: write([:])
                  }
                }),
              options: [.init("inherit", "Inherit"), .init("off", "Off"), .init("custom", "Custom")], placeholder: "Mixed")
          }
          .setting("worktreeCleanup")
        }
        if !project || mode == "custom" { rules }
      }
    }
  }

  private func notice(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(16))
  }

  @ViewBuilder private var rules: some View {
    toggle(
      "worktreeOnDelete", "Delete worktrees with deleted threads",
      "Remove unused worktrees when active or archived threads are deleted. Worktrees with local changes are kept.")
    toggle(
      "worktreeOnMerge", "Delete merged worktrees",
      "Remove worktrees whose pull request is merged and whose commits are included in the default branch.")
    age(
      "worktreeAfterDays", "Delete inactive worktrees",
      "Remove worktrees after their threads have been inactive for this many days. Branches and thread history are kept.")
    SettingsAdvanced("Keep worktrees with local changes") {
      if scope.supports("settledWorktreeCleanup") {
        age(
          "worktreeSettledAfterDays", "Delete settled worktrees",
          "Remove worktrees this many days after their thread settles. Set 0 days to remove them at the next cleanup. Branches and thread history are kept.",
          minimum: 0)
      }
      toggle("worktreeUnchanged", "Delete unchanged worktrees", "Remove worktrees with no commits beyond the default branch.")
      if scope.supports("storageCleanupRun") {
        let keep = rule("worktreeKeepWhen").string ?? "uncommitted-changes"
        SettingsRow("Keep worktrees with local changes", description: Self.keepWhen[keep]) {
          status("worktreeKeepWhen")
        } control: {
          SettingsSelect(
            "Keep worktrees with local changes",
            selection: Binding(get: { keep }, set: { write(["worktreeKeepWhen": .string($0)]) }),
            options: [
              .init("any-local-files", "Any local files"), .init("uncommitted-changes", "Uncommitted changes"),
              .init("tracked-changes", "Edited tracked files"),
            ], width: 192
          )
          .settingsLock(lock)
        }
      }
    }
  }

  private func toggle(_ key: String, _ title: String, _ detail: String) -> some View {
    SettingsRow(title, description: detail) {
      status(key)
    } control: {
      WebSwitch(isOn: Binding(get: { rule(key).bool ?? false }, set: { write([key: .bool($0)]) }), label: title).settingsLock(lock)
    }
  }

  private func age(_ key: String, _ title: String, _ detail: String, minimum: Int = 1) -> some View {
    SettingsRow(title, description: detail) {
      status(key)
    } control: {
      RetentionControl(label: title, days: rule(key).int, minimum: minimum) { write([key: $0.map { .number(Double($0)) } ?? .null]) }
        .settingsLock(lock)
    }
  }

  @ViewBuilder private func status(_ key: String) -> some View {
    if scope.targets.contains(where: { rules(of: $0)[key] != rule(key) }) { Text("Mixed across selected machines") }
  }

  private var lock: String? { scope.project == nil ? scope.lock("storageCleanup") : scope.lock("worktreeCleanup") }

  // MARK: Rules in effect (`resolveWorktreeCleanup`)

  private func mode(_ target: SettingsScope.Target) -> String {
    guard let id = target.projectId, SettingsCatalog.overrides(target.model.serverSettings, projectId: id, key: "worktreeCleanup") else {
      return "inherit"
    }
    return scope.value("worktreeCleanup", of: target)["mode"]?.string ?? "inherit"
  }

  private func rules(of target: SettingsScope.Target) -> [String: JSON] {
    let base = target.model.serverSettings["storageCleanup"]?.object ?? [:]
    return base.merging(scope.value("worktreeCleanup", of: target)["rules"]?.object ?? [:]) { $1 }
  }

  private func rule(_ key: String) -> JSON {
    let target = scope.targets.first { $0.model === scope.model } ?? scope.targets.first
    return target.map(rules(of:))?[key] ?? .null
  }

  private func write(_ rules: [String: JSON]) {
    if scope.project == nil { return scope.set("storageCleanup", .object(rules)) }
    // An override replaces the whole value, so each project's rules travel with the one changed.
    for target in scope.targets {
      guard let id = target.projectId else { continue }
      let kept = self.rules(of: target).filter { $0.key.hasPrefix("worktree") }
      let patch = SettingsCatalog.projectPatch(
        target.model.serverSettings, projectIds: [id],
        fields: ["worktreeCleanup": ["mode": "custom", "rules": .object(kept.merging(rules) { $1 })]])
      Task { await target.model.updateSettings(patch) }
    }
  }
}
