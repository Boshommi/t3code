import SwiftUI
import T3Core

/// ProjectRepositoriesSettings.tsx: the folders a project works in; paths belong to one machine, so each checkout has its own list.
struct ProjectRepositoriesSection: View {
  let state: AppState
  let members: [ProjectRef]

  var body: some View {
    SettingsSection("Repositories") {
      ForEach(members, id: \.self) { member in
        if let model = state.environment(member.environment) { CheckoutRepositories(state: state, model: model, member: member) }
      }
    }
  }
}

private struct CheckoutRepositories: View {
  let state: AppState
  let model: AppModel
  let member: ProjectRef
  @State private var listed: [JSON]?
  @State private var suggested: [JSON] = []
  @State private var problem: String?
  @State private var loading = false
  @State private var saving = false
  @State private var adding = false

  private static let most = 128

  private var project: JSON { model.project(member.projectId) ?? .null }
  private var root: String { project["workspaceRoot"]?.string ?? "" }
  private var reads: Bool { SessionAccess.shared.allows("filesystem:read", on: model) }

  var body: some View {
    let folders = listed ?? project["trackedFolders"]?.array ?? []
    // A save builds on the listed folders, so it waits for the list that follows the last one.
    let disabled = !state.mayEdit([member]) || model.phase != .live || saving || loading
    SettingsRow(state.label(model), description: root) {
      WebButton("Add folder", icon: .plus, variant: .outline, size: .xs) { adding = true }.disabled(disabled || folders.count >= Self.most)
    }
    .literal()
    .task(id: member) { await load(scan: true) }
    .webDialog(isPresented: $adding) {
      AddTrackedFolderDialog(model: model, root: root, browses: reads, busy: disabled) { folder in
        Task { if await save(["trackFolders": [folder]], failure: "Failed to add folder") { adding = false } }
      }
    }
    if folders.isEmpty {
      Text(
        "Repositories inside this folder are part of the project as soon as they are there. Add a folder to bring in one from somewhere else."
      )
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
    }
    ForEach(folders, id: \.["path"]?.string) { folder in
      let (name, path) = (folder["name"]?.string ?? "", folder["path"]?.string ?? "")
      row(folder, badge: Self.states[folder["state"]?.string ?? ""], warns: folder["state"]?.string == "missing") {
        // A repository inside the project folder is there for as long as it is on disk.
        if folder["discovered"]?.bool != true {
          WebButton("Remove", variant: .ghost, size: .xs) {
            Task { await save(["untrackFolders": [.string(path)]], failure: "Failed to remove folder") }
          }
          .disabled(disabled).accessibilityLabel("Remove \(name) from the project")
        }
      }
    }
    ForEach(offered(given: folders), id: \.["path"]?.string) { folder in
      row(folder, badge: "In workspace file", warns: false) {
        WebButton("Add", variant: .ghost, size: .xs) { Task { await save(["trackFolders": [folder]], failure: "Failed to add folder") } }
          .disabled(disabled).accessibilityLabel("Add \(folder["name"]?.string ?? "") to the project")
      }
    }
    if let problem {
      Text(problem).textStyle(.xs).foregroundStyle(Theme.warningForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
    }
  }

  private static let states = ["git": "Git repository", "plain": "Folder", "missing": "Missing"]

  private func row(_ folder: JSON, badge: String?, warns: Bool, @ViewBuilder control: () -> some View) -> some View {
    SettingsRow(folder["name"]?.string ?? "", description: shown(folder["path"]?.string ?? ""), control: control)
      .titleAccessory(Group { if let badge { WebBadge(badge, variant: warns ? .warning : .outline, size: .sm).padding(.leading, Zoom.px(2)) } })
      .literal(mono: true).dense()
  }

  /// Relative to the project folder when inside it.
  private func shown(_ path: String) -> String {
    let base = ProjectPath.asDirectory(root)
    return path.hasPrefix(base) && path.count > base.count ? String(path.dropFirst(base.count)) : path
  }

  /// `suggestedTrackedFolders`: only what a workspace file lists is offered, the rest is found without asking.
  private func offered(given folders: [JSON]) -> [JSON] {
    var seen = Set(folders.compactMap { $0["path"]?.string })
    return suggested.compactMap { folder in
      guard folder["source"]?.string == "code-workspace", let path = folder["path"]?.string, seen.insert(path).inserted else { return nil }
      let name = String((folder["name"]?.string ?? "").prefix(128)).trimmingCharacters(in: .whitespaces)
      return ["path": .string(path), "name": .string(name.isEmpty ? path : name)]
    }
  }

  private func load(scan: Bool = false) async {
    guard reads, let connection = model.viewConnection else { return }
    loading = true
    defer { loading = false }
    do {
      listed = try await connection.call("workspace.listFolders", payload: ["projectId": .string(member.projectId)])["folders"]?.array
      problem = nil
    } catch {
      if !Task.isCancelled { problem = SendFailure.describe(error) }
    }
    guard scan else { return }
    suggested = (try? await connection.call("workspace.scanFolders", payload: ["workspaceRoot": .string(root)]))?["folders"]?.array ?? []
  }

  /// One folder in or out: the server applies it to its own list, which another client may have changed.
  @discardableResult private func save(_ change: [String: JSON], failure: String) async -> Bool {
    saving = true
    defer { saving = false }
    guard await state.update([member], failure: failure, { _ in change }) else { return false }
    await load()
    return true
  }
}

private struct AddTrackedFolderDialog: View {
  let model: AppModel
  let root: String
  let browses, busy: Bool
  let add: (JSON) -> Void
  @State private var query: String
  @State private var listing: (folder: String, parent: String, entries: [(name: String, path: String)])?
  @State private var problem: String?

  private static let limit = 100

  init(model: AppModel, root: String, browses: Bool, busy: Bool, add: @escaping (JSON) -> Void) {
    (self.model, self.root, self.browses, self.busy, self.add) = (model, root, browses, busy, add)
    // Repositories next to the project folder are the common case, so the listing starts there.
    _query = State(initialValue: ProjectPath.parent(ProjectPath.asDirectory(root)) ?? ProjectPath.asDirectory(root))
  }

  private var directory: String { ProjectPath.directory(query) }
  private var current: (folder: String, parent: String, entries: [(name: String, path: String)])? { listing?.folder == directory ? listing : nil }

  /// `resolveTrackedFolderInput`: a listing resolves `~/` and names the folder exactly; without one only an absolute path is safe.
  private var folder: JSON? {
    let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let leaf = ProjectPath.leaf(typed)
    let exact = leaf.isEmpty ? nil : current?.entries.first { $0.name == leaf }?.path
    let absolute = typed.hasPrefix("/") || ProjectPath.isBrowsable(typed, windows: true) && !ProjectPath.isRelative(typed) && !typed.hasPrefix("~")
    guard !typed.isEmpty, let raw = exact ?? (ProjectPath.isDirectory(typed) ? current?.parent : nil) ?? (absolute ? typed : nil) else { return nil }
    let path = ProjectPath.resolve(raw)
    let name = String(ProjectPath.title(path).prefix(128)).trimmingCharacters(in: .whitespaces)
    return path.isEmpty || name.isEmpty ? nil : ["path": .string(path), "name": .string(name)]
  }

  var body: some View {
    WebDialog("Add folder", description: "Track a repository or folder anywhere on this project's machine.") {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          WebLabel("Folder path")
          WebInput("/path/to/repository", text: $query, mono: true).webAutoFocus().accessibilityLabel("Folder path")
        }
        list
      }
    } footer: {
      WebDialogClose()
      WebDialogAction("Add folder") { if let folder { add(folder) } }.disabled(folder == nil || busy)
    }
    .task(id: directory) { await load() }
  }

  private var list: some View {
    let names = ProjectPath.matches(listing?.entries.map(\.name) ?? [], typed: ProjectPath.leaf(query))
    let hidden = names.count - Self.limit
    return VStack(alignment: .leading, spacing: 0) {
      if browses, let parent = ProjectPath.parent(directory) { FolderRow(name: "..") { query = parent } }
      ForEach(names.prefix(Self.limit), id: \.self) { name in FolderRow(name: name) { query = ProjectPath.appending(name, to: directory) } }
      Group {
        if let problem {
          Text(problem).textStyle(.sm)
        } else if !browses {
          Text("This connection cannot browse folders. Enter an absolute path.").textStyle(.sm)
        } else if listing == nil {
          Text("Loading folders…").textStyle(.sm)
        } else if hidden > 0 {
          Text("\(hidden) more. Keep typing to narrow the list.").textStyle(.xs)
        }
      }
      .foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
    }
    .frame(maxWidth: .infinity, minHeight: Zoom.px(160), alignment: .topLeading)
    .padding(.horizontal, -Zoom.px(8))
  }

  private func load() async {
    guard browses, !directory.isEmpty, let connection = model.viewConnection else { return }
    let folder = directory
    do {
      let result = try await connection.call("filesystem.browse", payload: ["partialPath": .string(folder), "cwd": .string(root)])
      guard !Task.isCancelled else { return }
      let entries = (result["entries"]?.array ?? []).compactMap { entry in
        entry["name"]?.string.flatMap { name in entry["fullPath"]?.string.map { (name: name, path: $0) } }
      }
      (listing, problem) = ((folder, result["parentPath"]?.string ?? folder, entries), nil)
    } catch {
      if !Task.isCancelled { (listing, problem) = (nil, SendFailure.describe(error)) }
    }
  }
}

private struct FolderRow: View {
  let name: String
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: Zoom.px(8)) {
        Icon(.folder).foregroundStyle(Theme.mutedForeground)
        Text(name).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .background(hovering ? Theme.muted.opacity(0.5) : .clear, in: rounded(Theme.Radius.md)).contentShape(Rectangle())
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
  }
}

/// ProjectWorktreeLayoutSettings.tsx: the commands a checkout's `t3.json` sets worktrees up with, and whether they may run.
struct ProjectWorktreeLayoutSection: View {
  let state: AppState
  let member: ProjectRef
  /// The project has more checkouts, so say which this is.
  let named: Bool
  @State private var commands: [JSON]?
  @State private var problem: String?
  @State private var busy = false

  private static let kinds = [
    "create": ("Create command", "Runs when a worktree thread starts, and when its folder is restored"),
    "remove": ("Remove command", "Runs when a thread's worktree is removed"),
  ]

  private var model: AppModel? { state.environment(member.environment) }
  private var denial: String? {
    guard let policy = model?.config["managedPolicy"], policy["limits"]?["worktreeLayoutCommands"]?.bool == false else { return nil }
    return "\(policy["organization"]?.string ?? "Your organization")'s policy does not allow project worktree layout commands."
  }

  var body: some View {
    let approves = model.map { SessionAccess.shared.allows("terminal:operate", on: $0) } == true
    Group {
      if commands == nil, let problem {
        SettingsSection("Worktree layout") {
          SettingsRow("Could not load the worktree layout commands", description: problem) {
            WebButton("Retry", variant: .outline, size: .xs) { Task { await load() } }.disabled(busy)
          }
        }
      } else if let commands, !commands.isEmpty {
        SettingsSection("Worktree layout") {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            Text(
              .init(
                denial
                  ?? "This project's `t3.json` sets up worktree threads with its own commands. They run on this environment's machine with your permissions, and only as approved here: a command whose text changes needs approval again."
              ))
            if named, let model { Text("\(state.label(model)) · \(state.project(member)?["workspaceRoot"]?.string ?? "")").lineLimit(1) }
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10))
          ForEach(commands, id: \.["kind"]?.string) { row($0, approves: approves) }
          if !approves { line("This connection cannot approve commands. Use a client that can use the terminal.", Theme.mutedForeground) }
          if let problem { line(problem, Theme.warningForeground) }
        }
      } else {
        // Most projects declare none, and then there is nothing to show; the task still needs a view.
        Color.clear.frame(height: 0).padding(.bottom, -Zoom.px(24))
      }
    }
    .task(id: member) { await load() }
  }

  private func line(_ text: String, _ color: Color) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(color).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
  }

  private func row(_ command: JSON, approves: Bool) -> some View {
    let kind = command["kind"]?.string ?? ""
    let approved = command["approved"]?.bool == true
    return SettingsRow(Self.kinds[kind]?.0 ?? kind, description: Self.kinds[kind]?.1) {
      WebButton(approved ? "Revoke" : "Approve", variant: approved ? .ghost : .outline, size: .xs) { save(command, approved: !approved) }
        .disabled(!approves || model?.phase != .live || busy || !approved && denial != nil)
        .accessibilityLabel(approved ? "Revoke approval of the \(kind) command" : "Approve the \(kind) command")
    }
    .titleAccessory(
      WebBadge(
        denial != nil ? "Off" : approved ? "Approved" : "Needs approval", variant: denial != nil ? .outline : approved ? .success : .warning, size: .sm
      )
      .padding(.leading, Zoom.px(2)))
    .below(
      Text(command["command"]?.string ?? "").textStyle(.xs, mono: true).foregroundStyle(Theme.foreground).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
        .box(Theme.muted.opacity(0.4), border: Theme.border, radius: Theme.Radius.md)
        .padding(.top, Zoom.px(12)).padding(.bottom, Zoom.px(8)))
  }

  private func load() async {
    guard let model, SessionAccess.shared.allows("filesystem:read", on: model), let connection = model.viewConnection else { return }
    busy = true
    defer { busy = false }
    do {
      let result = try await connection.call("workspace.layoutCommands", payload: ["projectId": .string(member.projectId)])
      (commands, problem) = (result["commands"]?.array ?? [], nil)
    } catch {
      if !Task.isCancelled { problem = SendFailure.describe(error) }
    }
  }

  /// Sends the text on screen, so a file that changed since is not approved unseen.
  private func save(_ command: JSON, approved: Bool) {
    guard let connection = model?.viewConnection, let kind = command["kind"] else { return }
    busy = true
    Task {
      do {
        _ = try await connection.call(
          "workspace.approveLayoutCommands",
          payload: [
            "projectId": .string(member.projectId), "approvals": [["kind": kind, "command": approved ? command["command"] ?? .null : .null]],
          ])
      } catch {
        WebToasts.show(
          .error, approved ? "Could not approve the command" : "Could not revoke the approval", description: SendFailure.describe(error))
      }
      await load()
    }
  }
}
