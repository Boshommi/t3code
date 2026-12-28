import SwiftUI
import T3Core

/// A branch as `vcs.listRefs` lists it.
struct BranchRef: Identifiable, Equatable {
  let name: String
  let current: Bool
  let isDefault: Bool
  let isRemote: Bool
  let worktreePath: String?

  var id: String { name }

  init?(_ json: JSON) {
    guard let name = json["name"]?.string else { return nil }
    self.name = name
    current = json["current"]?.bool == true
    isDefault = json["isDefault"]?.bool == true
    isRemote = json["isRemote"]?.bool == true
    worktreePath = json["worktreePath"]?.string
  }

  func badge(root: String?) -> String? {
    current ? "current" : heldElsewhere(root: root) ? "worktree" : isRemote ? "remote" : isDefault ? "default" : nil
  }

  func heldElsewhere(root: String?) -> Bool { worktreePath != nil && worktreePath != root }
}

/// BranchToolbar.tsx, the strip under a new thread's composer: the machine, the workspace, the branch and permissions.
struct DraftToolbar: View {
  @Bindable var model: AppModel
  let serverLabel: String?
  @Binding var choosingBranch: Bool
  @State private var choosingWorkspace = false
  @State private var choosingPermissions = false
  @State private var query = ""

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      if let serverLabel {
        HStack(spacing: Zoom.px(6)) {
          Icon(.laptop, size: 12)
          Text(serverLabel).lineLimit(1)
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(24))
      }
      if !model.draftBranches.isEmpty { workspace }
      Spacer(minLength: Zoom.px(4))
      if !model.draftBranches.isEmpty { branch.layoutPriority(1) }
      RuntimeModeControl(mode: model.draftSettings.runtimeMode, place: .strip, isOpen: $choosingPermissions) {
        model.draftSettings.runtimeMode = $0
      }
    }
    .padding([.horizontal, .top], Zoom.px(8))
  }

  private var workspace: some View {
    let current = model.draftWorktreePath == nil ? "Current checkout" : "Current worktree"
    let icon: Lucide = model.draftUsesWorktree ? .folderGit2 : .folder
    return WebMenu(side: .bottom, align: .start, minWidth: 0, isOpen: $choosingWorkspace) {
      WebMenuSection("Workspace") {
        workspaceItem(current, .folder, worktree: false)
        workspaceItem("New worktree", .folderGit2, worktree: true)
      }
    } label: {
      label(model.draftUsesWorktree ? "New worktree" : current, icon)
    }
    .buttonStyle(ComposerControlStyle(small: true, open: choosingWorkspace))
    .accessibilityLabel("Workspace: \(model.draftUsesWorktree ? "New worktree" : current)")
  }

  private func workspaceItem(_ title: String, _ icon: Lucide, worktree: Bool) -> WebMenuItem {
    WebMenuItem(title, selected: model.draftUsesWorktree == worktree) { model.chooseDraftWorkspace(worktree: worktree) }
      .image { Icon(icon, size: 12).foregroundStyle(Theme.mutedForeground).padding(.trailing, -Zoom.px(2)) }
  }

  private var branch: some View {
    let root = model.draftProjectId.flatMap { model.project($0)?["workspaceRoot"]?.string }
    let name = triggerLabel
    return WebCombobox(
      search: "Search refs...", empty: "No refs found.", query: $query, width: 320, side: .top, align: .end,
      isOpen: $choosingBranch, inset: CGSize(width: 8, height: 12),
      footer: model.draftUsesWorktree ? AnyView(StartFromRemote(isOn: $model.draftStartsFromOrigin)) : nil
    ) {
      let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
      for ref in model.draftBranches where query.isEmpty || ref.name.localizedCaseInsensitiveContains(query) {
        WebMenuItem(ref.name, badge: ref.badge(root: root), selected: ref.name == model.draftBaseRef) { model.chooseDraftBranch(ref) }
      }
      if !model.draftUsesWorktree, !query.isEmpty, !model.draftBranches.contains(where: { $0.name == newName(query) }) {
        WebMenuItem("Create new ref \"\(newName(query))\"") { model.createDraftBranch(newName(query)) }
      }
    } label: {
      label(name, .gitBranch, truncation: .middle)
    }
    .buttonStyle(ComposerControlStyle(small: true, open: choosingBranch))
    .disabled(model.draftBranchBusy)
    .accessibilityLabel("Branch: \(name)")
    .onChange(of: choosingBranch) { if !choosingBranch { query = "" } }
  }

  private func newName(_ query: String) -> String {
    query.split(whereSeparator: \.isWhitespace).joined(separator: "-")
  }

  private var triggerLabel: String {
    guard let name = model.draftBaseRef else { return "Select ref" }
    guard model.draftUsesWorktree else { return name }
    let isLocal = model.draftBranches.first { $0.name == name }?.isRemote == false
    return model.draftStartsFromOrigin && isLocal ? "From \(name) (remote)" : "From \(name)"
  }

  private func label(_ title: String, _ icon: Lucide, truncation: Text.TruncationMode = .tail) -> some View {
    HStack(spacing: Zoom.px(6)) {
      Icon(icon, size: 12).foregroundStyle(Theme.mutedForeground)
      Text(title).truncationMode(truncation)
    }
  }
}

private struct StartFromRemote: View {
  @Binding var isOn: Bool

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(6)) {
        Icon(.refreshCw, size: 12)
        Text("Start from remote").textStyle(.xs, .medium).lineLimit(1)
      }
      .foregroundStyle(Theme.mutedForeground)
      Spacer(minLength: 0)
      WebSwitch(isOn: $isOn, label: "Start worktree from remote", size: .sm)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .divider(.top, Theme.border.opacity(0.6))
    .contentShape(Rectangle())
    .onTapGesture { isOn.toggle() }
    .webTooltip(
      "Uses the latest commit of the base branch’s tracked remote branch, even if its name differs. Otherwise uses the same-named branch on origin. Uses your local branch if that remote branch is missing.")
  }
}

extension AppModel {
  func chooseDraftWorkspace(worktree: Bool) {
    guard worktree != draftUsesWorktree else { return }
    draftUsesWorktree = worktree
    if worktree { draftWorktreePath = nil }
    if !worktree, draftWorktreePath == nil, let current = draftBranches.first(where: \.current) { draftBaseRef = current.name }
  }

  /// The branch a worktree starts from; in the current checkout, the branch to check out there.
  func chooseDraftBranch(_ ref: BranchRef) {
    guard !draftUsesWorktree else { return draftBaseRef = ref.name }
    guard let projectId = draftProjectId, let root = project(projectId)?["workspaceRoot"]?.string else { return }
    if ref.heldElsewhere(root: root) {
      (draftWorktreePath, draftBaseRef) = (ref.worktreePath, ref.name)
      return
    }
    guard !ref.current else {
      (draftWorktreePath, draftBaseRef) = (nil, ref.name)
      return
    }
    changeDraftBranch("vcs.switchRef", ["cwd": .string(root), "refName": .string(ref.name)], failure: "Failed to switch ref.")
  }

  func createDraftBranch(_ name: String) {
    guard let projectId = draftProjectId, let root = project(projectId)?["workspaceRoot"]?.string else { return }
    changeDraftBranch(
      "vcs.createRef", ["cwd": .string(draftWorktreePath ?? root), "refName": .string(name), "switchRef": true],
      failure: "Failed to create and switch ref.")
  }

  private func changeDraftBranch(_ method: String, _ payload: JSON, failure: String) {
    guard let connection, let projectId = draftProjectId, !draftBranchBusy else { return }
    draftBranchBusy = true
    Task {
      do {
        let result = try await connection.call(method, payload: payload)
        draftBranchBusy = false
        guard draftProjectId == projectId else { return }
        if method == "vcs.switchRef" { draftWorktreePath = nil }
        await loadDraftBranches(projectId: projectId)
        if let name = result["refName"]?.string { draftBaseRef = name }
      } catch {
        draftBranchBusy = false
        WebToasts.show(.error, failure, description: SendFailure.describe(error))
      }
    }
  }
}

/// Whether the composer has a tab on its top edge, which a new thread's headline then sits on.
struct ComposerShoulderTab: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// ChatView.tsx's draft hero: the composer hangs from a fixed line and the headline stands on it.
struct DraftHeroLayout: Layout {
  let gap: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let width = ProposedViewSize(width: bounds.width, height: nil)
    // `max-height: 34rem` is the window's, whose header takes 52 of it.
    let short = bounds.height <= Zoom.px(544 - 52)
    let top = max(0, short ? bounds.height - Zoom.px(192) : bounds.height / 2 - Zoom.px(80))
    subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY + top - gap), anchor: .bottom, proposal: width)
    subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.minY + top), anchor: .top, proposal: width)
  }
}
