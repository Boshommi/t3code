import Foundation

/// `VcsStatusResult`, as far as the git controls read it. Local and remote parts arrive separately.
public struct GitStatus: Equatable, Sendable {
  public struct File: Equatable, Sendable, Identifiable {
    public let path: String
    public let insertions, deletions: Int
    public var id: String { path }
    public init(path: String, insertions: Int, deletions: Int) { (self.path, self.insertions, self.deletions) = (path, insertions, deletions) }
  }

  public struct Totals: Equatable, Sendable {
    public let insertions, deletions: Int
    /// The ref the counts compare against; nil for uncommitted changes.
    public var baseRef: String?
    var isZero: Bool { insertions == 0 && deletions == 0 }
  }

  public var isRepo = true
  public var hasPrimaryRemote = false
  public var isDefaultRef = false
  public var refName: String?
  public var hasWorkingTreeChanges = false
  public var files: [File] = []
  public var filesOmitted = false
  public var rootPath: String?
  public var tree = Totals(insertions: 0, deletions: 0)
  public var branchChanges: Totals?
  public var provider: String?
  public var hasUpstream = false
  public var ahead = 0
  public var behind = 0
  public var aheadOfDefault: Int?
  public var openPullRequest = false
  /// The branch's own pull request, as the host reports it.
  public var pullRequest: JSON?

  public init(_ status: JSON) {
    applyLocal(status)
    applyRemote(status)
  }

  public mutating func applyLocal(_ local: JSON) {
    isRepo = local["isRepo"]?.bool ?? false
    hasPrimaryRemote = local["hasPrimaryRemote"]?.bool ?? false
    isDefaultRef = local["isDefaultRef"]?.bool ?? false
    refName = local["refName"]?.string
    hasWorkingTreeChanges = local["hasWorkingTreeChanges"]?.bool ?? false
    provider = local["sourceControlProvider"]?["kind"]?.string
    let working = local["workingTree"]
    files = (working?["files"]?.array ?? []).compactMap { file in
      file["path"]?.string.map { File(path: $0, insertions: file["insertions"]?.int ?? 0, deletions: file["deletions"]?.int ?? 0) }
    }
    filesOmitted = working?["filesOmitted"]?.bool == true
    rootPath = working?["rootPath"]?.string
    tree = Self.totals(working) ?? Totals(insertions: 0, deletions: 0)
    branchChanges = Self.totals(local["branchChanges"])
  }

  public mutating func applyRemote(_ remote: JSON) {
    hasUpstream = remote["hasUpstream"]?.bool ?? false
    ahead = remote["aheadCount"]?.int ?? 0
    behind = remote["behindCount"]?.int ?? 0
    aheadOfDefault = remote["aheadOfDefaultCount"]?.int
    pullRequest = remote["pr"].flatMap { $0.isNull ? nil : $0 }
    openPullRequest = pullRequest?["state"]?.string == "open"
  }

  private static func totals(_ json: JSON?) -> Totals? {
    guard let json, !json.isNull else { return nil }
    return Totals(insertions: json["insertions"]?.int ?? 0, deletions: json["deletions"]?.int ?? 0, baseRef: json["baseRef"]?.string)
  }

  /// `resolveChangesTotals`: an empty branch comparison does not hide a dirty working tree.
  public var changes: Totals {
    if let branchChanges, !branchChanges.isZero { return branchChanges }
    return tree.isZero ? branchChanges ?? tree : tree
  }

  var aheadOfBase: Int { aheadOfDefault ?? ahead }
}

/// GitActionsControl.logic.ts: which git action comes next, and why the others are off.
public enum GitActionLogic {
  public struct Quick: Equatable, Sendable {
    public enum Kind: String, Sendable { case run = "run_action", pull = "run_pull", publish = "open_publish", hint = "show_hint" }
    public let label: String
    public let kind: Kind
    public var action: String?
    public var hint: String?
    public var disabled: Bool { kind == .hint }
  }

  public struct Item: Equatable, Sendable {
    public let id, label: String
    /// Set while the item is off.
    public let reason: String?
  }

  /// What the host calls a pull request.
  public struct Term: Sendable {
    public let short, long: String

    public init(provider: String?) {
      (short, long) =
        switch provider {
        case "gitlab": ("MR", "merge request")
        case "unknown": ("change request", "change request")
        default: ("PR", "pull request")
        }
    }
  }

  public static func quick(_ status: GitStatus?, busy: Bool) -> Quick {
    let hint = { (label: String, hint: String) in Quick(label: label, kind: .hint, hint: hint) }
    if busy { return hint("Commit", "Git action in progress.") }
    guard let status else { return hint("Commit", "Git status is unavailable.") }
    let term = Term(provider: status.provider)
    let run = { (label: String, action: String) in Quick(label: label, kind: .run, action: action) }
    let publish = Quick(label: "Publish repository", kind: .publish)
    let pushOnly = status.openPullRequest || status.isDefaultRef
    let push = pushOnly ? run("Push", "push") : run("Push & create \(term.short)", "create_pr")
    guard status.refName != nil else {
      return hint("Commit", "Create and checkout a ref before pushing or opening a \(term.long).")
    }
    if status.hasWorkingTreeChanges {
      if status.behind > 0 || !status.hasPrimaryRemote { return run("Commit", "commit") }
      return pushOnly ? run("Commit & push", "commit_push") : run("Commit, push & \(term.short)", "commit_push_pr")
    }
    let upToDate = hint("Commit", "Branch is up to date. No action needed.")
    if !status.hasUpstream {
      if !status.hasPrimaryRemote { return publish }
      if status.ahead == 0 { return status.openPullRequest ? upToDate : hint("Push", "No local commits to push.") }
      return push
    }
    if status.ahead > 0, status.behind > 0 { return hint("Sync ref", "Branch has diverged from upstream. Rebase/merge first.") }
    if status.behind > 0 { return Quick(label: "Pull", kind: .pull) }
    if status.ahead > 0 { return status.hasPrimaryRemote ? push : publish }
    if status.openPullRequest { return upToDate }
    if status.aheadOfBase > 0, !status.isDefaultRef {
      return status.hasPrimaryRemote ? run("Create \(term.short)", "create_pr") : publish
    }
    return upToDate
  }

  /// `buildMenuItems` with `getMenuActionDisabledReason`.
  public static func menu(_ status: GitStatus?, busy: Bool) -> [Item] {
    guard let status else { return [] }
    let term = Term(provider: status.provider)
    let busy = busy ? "Git action in progress." : nil
    let commit = Item(
      id: "commit", label: "Commit",
      reason: busy ?? (status.hasWorkingTreeChanges ? nil : "Worktree is clean. Make changes before committing."))
    guard status.hasPrimaryRemote else { return [commit] }
    let push = Item(
      id: "push", label: "Push",
      reason: busy
        ?? (status.refName == nil
          ? "Detached HEAD: check out a branch before pushing."
          : status.behind > 0
            ? "Branch is behind upstream. Pull/rebase before pushing." : status.ahead == 0 ? "No local commits to push." : nil))
    if status.openPullRequest { return [commit, push] }
    let create = Item(
      id: "create_pr", label: "Create \(term.short)",
      reason: busy
        ?? (status.refName == nil
          ? "Detached HEAD: check out a branch before creating a \(term.long)."
          : status.aheadOfBase <= 0
            ? "No local commits to include in a \(term.long)."
            : status.behind > 0 ? "Branch is behind upstream. Pull/rebase before creating a \(term.long)." : nil))
    return [commit, push, create]
  }

  public struct DefaultBranchCopy: Equatable, Sendable { public let title, description, proceed: String }

  /// `requiresDefaultBranchConfirmation`.
  public static func confirmsDefaultBranch(_ action: String, isDefault: Bool) -> Bool { isDefault && action != "commit" }

  /// `resolveDefaultBranchActionDialogCopy`.
  public static func defaultBranchCopy(_ action: String, branch: String, commits: Bool, provider: String?) -> DefaultBranchCopy {
    let term = Term(provider: provider)
    let rest = "on \"\(branch)\". You can continue on this ref or create a feature ref and run the same action there."
    if action == "push" || action == "commit_push" {
      let verb = commits ? "Commit & push" : "Push"
      return DefaultBranchCopy(
        title: "\(verb) to default ref?",
        description: "This action will \(commits ? "commit and push changes" : "push local commits") \(rest)", proceed: "\(verb) to \(branch)")
    }
    let verb = "\(commits ? "Commit, push" : "Push") & create \(term.short)"
    return DefaultBranchCopy(
      title: "\(verb) from default ref?",
      description: "This action will \(commits ? "commit, push, and" : "push local commits and") create a \(term.long) \(rest)", proceed: verb)
  }

  /// `resolveFeatureBranchUnavailableReason`: the server names a feature branch from the commit it makes.
  public static func featureBranchBlocked(_ action: String, branch: String, dirty: Bool) -> String? {
    let rest = "so a feature branch can't be named. Create a branch yourself or continue on \(branch)."
    if !dirty { return "There are no changes to commit, \(rest)" }
    return action == "push" || action == "create_pr" ? "This action doesn't commit your changes, \(rest)" : nil
  }

  /// `formatGitActionElapsed`.
  public static func elapsed(_ seconds: Int) -> String { seconds < 60 ? "\(max(0, seconds))s" : "\(seconds / 60)m \(seconds % 60)s" }
}

/// `resolveBranchSelectionTarget`: which checkout a picked ref lands in, and which one the thread uses after.
public struct BranchTarget: Equatable, Sendable {
  public let cwd: String
  /// Nil is the project's own checkout.
  public let worktree: String?
  /// The ref is already checked out there.
  public let reuses: Bool

  public init(root: String, worktree: String?, isDefault: Bool, refWorktree: String?) {
    if let refWorktree {
      // The project can be a folder inside its checkout.
      let own = root == refWorktree || root.hasPrefix(refWorktree.hasSuffix("/") ? refWorktree : refWorktree + "/")
      (cwd, self.worktree, reuses) = (refWorktree, own ? nil : refWorktree, true)
    } else {
      let next = isDefault ? nil : worktree
      (cwd, self.worktree, reuses) = (next ?? root, next, false)
    }
  }
}
