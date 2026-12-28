import SwiftUI
import T3Core

/// Toasts about a connected server itself: KeybindingsUpdateToast.tsx, HostFreezeToastCoordinator.ts, PermissionUpdateNotice.ts.
@MainActor enum AppNotices {
  private static var freezes: Set<String> = []
  private static var invalidKeybindings: [String: String] = [:]
  private static var permissions: [String: UUID] = [:]

  /// Once per stall, when a host reports one on reconnect.
  static func hostFreeze(_ model: AppModel) {
    guard let stall = model.config["lastEventLoopStall"], let at = stall["detectedAt"]?.string,
      freezes.insert("\(model.key):\(at)").inserted
    else { return }
    let (host, cores) = (label(model), stall["cpuCount"]?.int ?? 1)
    let load = stall["loadAverage"]?.number ?? 0
    WebToasts.show(
      .warning, "\(host) froze for \(Int(((stall["durationMs"]?.number ?? 0) / 1000).rounded()))s",
      description: load > Double(cores)
        ? "Its CPU is overloaded (load \(Int(load.rounded())) on \(cores) \(cores == 1 ? "core" : "cores"))."
        : "T3 Code on \(host) was too busy to answer.")
  }

  /// `reloaded`: the file was just saved. A reconnect repeats what is wrong, which then stays quiet.
  static func keybindings(_ model: AppModel, issues: JSON?, reloaded: Bool) {
    guard model === AppState.shown?.current else { return }
    let message = issues?.array?.first { $0["kind"]?.string?.hasPrefix("keybindings.") == true }?["message"]?.string
    let known = invalidKeybindings[model.key]
    invalidKeybindings[model.key] = message
    guard let message, reloaded || message != known else { return }
    let editors = model.config["availableEditors"]?.array?.compactMap(\.string) ?? []
    let preferred = UserDefaults.standard.string(forKey: "preferredEditor") ?? ""
    let actions: [WebToast.Action]
    if let path = model.config["keybindingsConfigPath"]?.string, let editor = editors.contains(preferred) ? preferred : editors.first {
      actions = [.init("Open keybindings.json", variant: .outline) { model.openInEditor(cwd: path, editor: editor) }]
    } else {
      actions = []
    }
    WebToasts.show(.warning, "Invalid keybindings configuration", description: message, actions: actions, stacked: true)
  }

  private static let legacyScopes: Set = [
    "orchestration:read", "orchestration:operate", "terminal:operate", "review:write", "access:read", "access:write", "relay:read",
    "relay:write",
  ]

  /// Asks once per environment, until dismissed, to pair again a connection older than scoped permissions.
  static func permissions(_ model: AppModel, session: JSON) {
    let granted = session["permissions"]?.array?.compactMap(\.string)
    let legacy = granted.map {
      legacyScopes.isSuperset(of: $0) && !Set($0).isDisjoint(with: ["orchestration:read", "orchestration:operate", "terminal:operate"])
    }
    guard legacy == true else {
      if let shown = permissions.removeValue(forKey: model.key) { WebToasts.close(shown) }
      return
    }
    let dismissed = "permissionUpdateDismissed:\(model.environmentId ?? model.key)"
    guard permissions[model.key] == nil, !UserDefaults.standard.bool(forKey: dismissed) else { return }
    let close: @MainActor () -> Void = {
      UserDefaults.standard.set(true, forKey: dismissed)
      if let shown = permissions[model.key] { WebToasts.close(shown) }
    }
    permissions[model.key] = WebToasts.show(
      .plain, "Permissions have changed for \(label(model))",
      description:
        "This connection still uses the old permissions, so some actions may no longer be available. Pair again using a new link with the permissions you need.",
      actions: [
        .init("Open Sharing & access") {
          close()
          NotificationCenter.default.post(name: .showSettings, object: SettingsPage.connections)
        },
        .init("Dismiss", variant: .ghost, run: close),
      ],
      stacked: true, timeout: nil,
      // Withdrawn for a new pairing, it was removed from `permissions` first.
      onClose: { if permissions[model.key] != nil { UserDefaults.standard.set(true, forKey: dismissed) } })
  }

  private static func label(_ model: AppModel) -> String { AppState.shown?.label(model) ?? model.key }
}

/// WorktreeLayoutApprovalDialogHost.tsx: asks before a project's own worktree commands run for the first time, or after they change.
struct WorktreeLayoutApproval: View {
  let project: String
  let commands: [JSON]
  let approve: () -> Void

  enum Outcome {
    case proceed, cancelled
    case blocked(String)
  }

  /// The server refuses unapproved commands either way, so a read that fails lets the send go on to that answer.
  @MainActor static func ensure(_ model: AppModel, projectId: String) async -> Outcome {
    guard model.allows("filesystem:read"), let connection = model.viewConnection,
      let read = try? await connection.call("workspace.layoutCommands", payload: ["projectId": .string(projectId)])
    else { return .proceed }
    let commands = (read["commands"]?.array ?? []).filter { $0["approved"]?.bool == false }
    guard !commands.isEmpty, model.config["managedPolicy"]?["limits"]?["worktreeLayoutCommands"]?.bool != false else { return .proceed }
    guard model.allows("terminal:operate") else {
      return .blocked(
        "This project sets up worktrees with its own command, which nobody has approved as it is written now. This connection cannot approve it: approve it from a client that can use the terminal.")
    }
    let title = model.project(projectId)?["title"]?.string ?? "Project"
    let approved = await WebOverlay.ask(role: .alert, width: 672) { answer in
      WorktreeLayoutApproval(project: title, commands: commands) { answer(true) }
    }
    guard approved == true else { return .cancelled }
    do {
      _ = try await connection.call(
        "workspace.approveLayoutCommands",
        payload: [
          "projectId": .string(projectId),
          "approvals": .array(commands.map { ["kind": $0["kind"] ?? .null, "command": $0["command"] ?? .null] }),
        ])
      return .proceed
    } catch {
      return .blocked(SendFailure.describe(error))
    }
  }

  var body: some View {
    WebDialog(
      "Let this project run its worktree commands?",
      description: Text("\(project) sets up worktree threads with its own commands from \(Text("t3.json").monospaced()). ")
        + Text(
          "They run on this environment's machine with your permissions, outside any agent sandbox. You are asked again whenever their text changes."
        )
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        ForEach(commands.indices, id: \.self) { index in
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            Text(
              commands[index]["kind"]?.string == "remove"
                ? "Runs when a thread's worktree is removed" : "Runs when a worktree thread starts, and when its folder is restored"
            )
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            WebHugHeight(limit: Zoom.px(192)) {
              WebScrollArea {
                Text(commands[index]["command"]?.string ?? "").textStyle(.xs, mono: true).textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
              }
            }
            .background(Theme.muted.opacity(0.4), in: rounded(Theme.Radius.md)).outline(Theme.border, radius: Theme.Radius.md)
          }
        }
      }
    } footer: {
      WebDialogClose()
      WebDialogAction("Approve and continue", action: approve)
    }
  }
}
