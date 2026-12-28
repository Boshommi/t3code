import AppKit
import SwiftUI
import T3Core
import T3Net

/// Where a thread runs, or where a draft will: what the card's first rows show and change.
@MainActor struct ThreadRunContext {
  let app: AppModel
  /// Nil while the thread is still a draft.
  let thread: ThreadModel?
  let projectId: String?
  let cwd: String?

  private var project: JSON? { projectId.flatMap(app.project) }
  var root: String? { project?["workspaceRoot"]?.string }
  var isScratch: Bool { app.isScratch(project) }
  /// Once an agent ran, the server decides where the thread works.
  var locked: Bool { thread.map { !$0.rows.isEmpty || $0.running } ?? false }
  var worktreePath: String? { thread == nil ? app.draftWorktreePath : thread?.worktreePath }
  var startsWorktree: Bool { thread == nil && app.draftUsesWorktree }

  /// The machines that have this project.
  var machines: [ProjectRef] {
    guard thread == nil, let state = AppState.shown else { return [] }
    let own = ProjectRef(environment: app.key, projectId: projectId ?? "")
    return state.sidebar.first { $0.members.contains(own) }?.members ?? []
  }

  var workspaceLabel: String {
    if thread == nil { return startsWorktree ? "New worktree" : currentLabel }
    if let worktreePath { return URL(fileURLWithPath: worktreePath).lastPathComponent }
    return locked ? "Local checkout" : "Current checkout"
  }

  /// `resolveCurrentWorkspaceLabel`.
  var currentLabel: String { worktreePath == nil ? "Current checkout" : "Current worktree" }

  var workspaceIcon: Lucide { worktreePath != nil ? .folderGit : startsWorktree ? .folderGit2 : .folder }

  /// `resolveBranchTriggerLabel`.
  func branchLabel(_ current: String?) -> String {
    if startsWorktree {
      let local = app.draftBranches.first { $0.name == app.draftBaseRef }?.isRemote == false
      return app.draftBaseRef.map { "From \($0)\(local && app.draftStartsFromOrigin ? " (remote)" : "")" } ?? "Select ref"
    }
    return current ?? thread?.branch ?? "Select ref"
  }
}

/// RunContextSelector, `mode="machine"`.
struct MachineRow: View {
  let run: ThreadRunContext
  let label: String
  /// The workspace's icon at the machine's corner, while its own row is hidden.
  let badged: Bool

  var body: some View {
    let machines = run.machines
    Group {
      if run.thread != nil || machines.count < 2 {
        DetailsLockedRow(title: label) { icon }
      } else {
        WebMenu(row: {
          WebMenuSection("Run on") {
            for machine in machines {
              if let app = AppState.shown?.environment(machine.environment) {
                WebMenuCheck(app.label, checked: app === run.app) { move(to: machine) }.image { MachineIcon(kind: kind(app), size: 12) }
              }
            }
          }
        }) {
          DetailsSelectLabel(title: label) { icon }
        }
        .buttonStyle(DetailsSelectStyle())
      }
    }
    .accessibilityLabel(badged ? "\(label) · \(run.workspaceLabel)" : label)
  }

  private var icon: some View {
    MachineIcon(kind: kind(run.app), size: 18).padding(.horizontal, Zoom.px(-1))
      .overlay(alignment: .bottomTrailing) {
        if badged {
          Icon(run.workspaceIcon, size: 10).background(Theme.popover, in: rounded(Theme.Radius.xs))
            .offset(x: Zoom.px(4), y: Zoom.px(4))
        }
      }
      .webTooltip(badged ? "\(label) · \(run.workspaceLabel)" : label, describes: false)
  }

  private func kind(_ app: AppModel) -> String { app.machineKind }

  private func move(to machine: ProjectRef) {
    guard let state = AppState.shown, let app = state.environment(machine.environment), app !== run.app else { return }
    state.selectedKey = app.key
    app.startDraft(projectId: machine.projectId)
  }
}

/// RunContextSelector, `mode="workspace"`.
struct WorkspaceRow: View {
  let run: ThreadRunContext
  let offersModes: Bool

  var body: some View {
    Group {
      if run.thread != nil || !offersModes {
        DetailsLockedRow(title: run.workspaceLabel) { icon }
      } else {
        WebMenu(row: {
          WebMenuSection("Workspace") {
            WebMenuCheck(run.currentLabel, checked: !run.app.draftUsesWorktree) { run.app.chooseDraftWorkspace(worktree: false) }
              .image { Icon(run.worktreePath == nil ? .folder : .folderGit, size: 12) }
            WebMenuCheck("New worktree", checked: run.app.draftUsesWorktree) { run.app.chooseDraftWorkspace(worktree: true) }
              .image { Icon(.folderGit2, size: 12) }
          }
        }) {
          DetailsSelectLabel(title: run.workspaceLabel) { icon }
        }
        .buttonStyle(DetailsSelectStyle())
        .shortcutAnchor("composer.workspace")
      }
    }
    .webContextMenu {
      if let path = run.worktreePath ?? run.root {
        WebMenuItem("Copy full path", icon: .copy) { NSPasteboard.general.copy(path) }
      }
    }
  }

  private var icon: some View {
    Icon(run.workspaceIcon, size: 16).webTooltip(run.worktreePath ?? run.root ?? run.workspaceLabel, describes: false)
  }
}

extension WebMenu {
  /// As wide as the card's row it opens under.
  init(@WebMenuBuilder row content: @escaping @MainActor () -> [WebMenuEntry], @ViewBuilder label: () -> Label) {
    self.init(
      placement: WebPopupPlacement(align: .start), options: WebMenuOptions(width: ThreadDetailsPanel.rowWidth), content: content, label: label)
  }
}

/// `MenuRadioItem`: the chosen row is filled.
struct WebMenuCheck: WebMenuContent {
  private var entry: WebMenuEntry

  init(_ title: String, checked: Bool, action: @escaping @MainActor () -> Void) {
    entry = WebMenuEntry(title: title, mark: .selected(checked), action: action)
  }

  func image(@ViewBuilder _ image: () -> some View) -> WebMenuCheck {
    var item = self
    item.entry.image = AnyView(image())
    return item
  }

  var entries: [WebMenuEntry] { [entry] }
}

struct DetailsLockedRow<Leading: View>: View {
  let title: String
  @ViewBuilder let leading: Leading
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    DetailsRowLabel(title: title) { leading } trailing: { EmptyView() }
      .offset(y: 0.5)
      .textStyle(.px(13), .medium)
      .foregroundStyle(scheme == .dark ? Theme.mutedForeground : Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(11)).frame(height: Zoom.px(32))
  }
}

/// BranchToolbarBranchSelector.tsx with BranchPicker.tsx.
struct BranchRow: View {
  let run: ThreadRunContext
  let git: SourceControlModel
  @Binding var open: Bool
  @State private var query = ""
  @State private var switching: String?

  var body: some View {
    let current = switching ?? git.branch
    let title = run.branchLabel(current)
    WebCombobox(
      search: "Search refs...", empty: git.loadingRefs ? "Loading refs..." : "No refs found.", query: $query, busy: git.loadingRefs,
      width: ThreadDetailsPanel.rowWidth, isOpen: $open,
      footer: run.startsWorktree ? AnyView(StartFromRemote(isOn: Bindable(run.app).draftStartsFromOrigin)) : nil
    ) {
      entries(current)
    } label: {
      DetailsSelectLabel(title: title, truncation: .middle) { Icon(.gitBranch, size: 16) }
    }
    .buttonStyle(DetailsSelectStyle())
    .disabled(switching != nil || (run.thread == nil && run.app.draftBranchBusy))
    .accessibilityLabel("Branch: \(title)")
    .webContextMenu {
      if let name = run.startsWorktree ? run.app.draftBaseRef : current ?? run.thread?.branch {
        WebMenuItem("Copy branch name", icon: .copy) { NSPasteboard.general.copy(name) }
      }
    }
    .task(id: open ? sanitized : nil) {
      guard open else { return }
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
      if !Task.isCancelled { await git.loadRefs(sanitized) }
    }
    .onChange(of: open) { if open { git.refresh() } else { query = "" } }
  }

  /// `sanitizeNewRefName`: refs cannot contain spaces.
  private var sanitized: String { query.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/\s+/, with: "-") }

  @WebMenuBuilder private func entries(_ current: String?) -> [WebMenuEntry] {
    let name = sanitized
    for ref in git.refs {
      let title = ref["name"]?.string ?? ""
      WebMenuItem(title, detail: badge(ref), disabled: blocked(ref)) { choose(ref) }
    }
    if !name.isEmpty, git.canWrite, !run.startsWorktree, !git.loadingRefs, !git.refs.contains(where: { $0["name"]?.string == name }) {
      WebMenuItem("Create new ref \"\(name)\"") { create(name) }
    }
    if git.refsCursor != nil {
      WebMenuItem(
        git.loadingRefs ? "Loading more refs..." : "Showing \(git.refs.count) of \(git.refsTotal) refs", disabled: git.loadingRefs, staysOpen: true
      ) { Task { await git.loadRefs(name, more: true) } }
    }
  }

  private func badge(_ ref: JSON) -> String? {
    if ref["current"]?.bool == true { return "current" }
    if let path = ref["worktreePath"]?.string, path != run.root { return "worktree" }
    if ref["isRemote"]?.bool == true { return "remote" }
    return ref["isDefault"]?.bool == true ? "default" : nil
  }

  private func target(_ ref: JSON) -> BranchTarget {
    BranchTarget(root: run.root ?? git.cwd, worktree: run.worktreePath, isDefault: ref["isDefault"]?.bool == true, refWorktree: ref["worktreePath"]?.string)
  }

  /// A running thread stays in its checkout.
  private func blocked(_ ref: JSON) -> Bool {
    if run.startsWorktree { return false }
    let target = target(ref)
    return (run.thread?.running == true && target.worktree != run.worktreePath) || (!git.canWrite && !target.reuses)
  }

  private func choose(_ ref: JSON) {
    guard let name = ref["name"]?.string else { return }
    if run.thread == nil { return BranchRef(ref).map(run.app.chooseDraftBranch) ?? () }
    let target = target(ref)
    Task {
      switching = name
      defer { switching = nil }
      if target.reuses, target.worktree != run.worktreePath {
        await save(name, target.worktree)
      } else if let landed = await git.switchRef(name, in: target.cwd) {
        await save(landed, target.worktree)
      }
    }
  }

  private func create(_ name: String) {
    if run.thread == nil { return run.app.createDraftBranch(name) }
    Task {
      switching = name
      defer { switching = nil }
      if let landed = await git.createRef(name) { await save(landed, run.worktreePath) }
    }
  }

  private func save(_ branch: String, _ worktree: String?) async {
    guard let thread = run.thread, branch != thread.branch || worktree != thread.worktreePath else { return }
    if await !thread.dispatch(ThreadCommands.move(threadId: thread.threadId, branch: branch, worktreePath: worktree)) {
      WebToasts.show(.error, "Failed to switch ref.", description: thread.error, stacked: true)
    }
  }
}
