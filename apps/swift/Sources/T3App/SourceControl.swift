import AppKit
import SwiftUI
import T3Core
import T3Net

/// Git state for one working directory (`subscribeVcsStatus`) and the stacked
/// commit / push / PR actions (`git.runStackedAction`).
@MainActor @Observable
final class SourceControlModel {
  typealias File = GitStatus.File

  struct Progress: Equatable {
    var label: String?
    var output: String?
    var startedAt: Date?
  }

  struct Success: Equatable {
    let title: String
    let detail: String?
  }

  struct Commit {
    let message: String
    /// Nil commits everything.
    let paths: [String]?
  }

  private(set) var status: GitStatus?
  private(set) var statusError: String?
  private(set) var progress: Progress?
  /// What the last action did, for ten seconds.
  private(set) var success: Success?
  /// Ends a running push, on the server too.
  private(set) var stop: (() -> Void)?
  private(set) var initializing = false
  /// The action waiting for the "default ref" question.
  var confirming: Pending?
  /// The refs the branch picker lists.
  private(set) var refs: [JSON] = []
  private(set) var refsCursor: Int?
  private(set) var refsTotal = 0
  private(set) var loadingRefs = false
  /// The action made a branch and switched to it.
  @ObservationIgnored var followed: (String) -> Void = { _ in }
  /// A commit that failed keeps its message and files for the retry.
  @ObservationIgnored var failedCommit: Commit?

  struct Pending: Identifiable {
    let id = UUID()
    let action, branch: String
    let commits: Bool
    var commit: Commit?
  }

  @ObservationIgnored let connection: RpcConnection
  @ObservationIgnored let cwd: String
  @ObservationIgnored private let threadId: String?
  @ObservationIgnored private let projectId: String?

  init(connection: RpcConnection, cwd: String, threadId: String?, projectId: String?) {
    (self.connection, self.cwd, self.threadId, self.projectId) = (connection, cwd, threadId, projectId)
  }

  var branch: String? { status?.refName }
  var running: Bool { progress != nil }
  var canWrite: Bool { SessionScopes.shared.allows("source-control:write", on: connection) }

  /// Follows `subscribeVcsStatus` until the calling task is cancelled.
  func run() async {
    do {
      for try await events in connection.stream("subscribeVcsStatus", payload: ["cwd": .string(cwd), "includeRemote": true]) {
        var next = status ?? GitStatus(.null)
        for event in events {
          if let local = event["local"] { next.applyLocal(local) }
          if let remote = event["remote"] { next.applyRemote(remote) }
        }
        if next != status { status = next }
        statusError = nil
      }
    } catch {
      if !Task.isCancelled { statusError = SendFailure.describe(error) }
    }
  }

  /// Terminal edits and commits publish no status of their own.
  func refresh() {
    Task { _ = try? await connection.call("vcs.refreshStatus", payload: ["cwd": .string(cwd), "omitResult": true]) }
  }

  // MARK: Refs

  func loadRefs(_ query: String, more: Bool = false) async {
    loadingRefs = true
    defer { loadingRefs = false }
    var input: [String: JSON] = ["cwd": .string(cwd), "limit": 100]
    if !query.isEmpty { input["query"] = .string(query) }
    if more, let refsCursor { input["cursor"] = .number(Double(refsCursor)) }
    guard let page = try? await connection.call("vcs.listRefs", payload: .object(input)), !Task.isCancelled else { return }
    refs = (more ? refs : []) + (page["refs"]?.array ?? [])
    refsCursor = page["nextCursor"]?.int
    refsTotal = page["totalCount"]?.int ?? refs.count
  }

  func switchRef(_ name: String, in checkout: String) async -> String? {
    await change("vcs.switchRef", ["cwd": .string(checkout), "refName": .string(name)], "Failed to switch ref.")
  }

  func createRef(_ name: String) async -> String? {
    await change("vcs.createRef", ["cwd": .string(cwd), "refName": .string(name), "switchRef": true], "Failed to create and switch ref.")
  }

  /// The branch it ended on, nil after a failure.
  private func change(_ method: String, _ payload: JSON, _ failure: String) async -> String? {
    do {
      return try await connection.call(method, payload: payload)["refName"]?.string
    } catch {
      WebToasts.show(.error, failure, description: SendFailure.describe(error), stacked: true)
      return nil
    }
  }

  // MARK: Actions

  /// `vcs.init` for a project folder that is not a repository yet.
  func initialize() async {
    initializing = true
    defer { initializing = false }
    do {
      _ = try await connection.call("vcs.init", payload: ["cwd": .string(cwd)])
    } catch {
      WebToasts.show(.error, "Git initialization failed", description: SendFailure.describe(error), stacked: true)
    }
  }

  func pull() async {
    guard !running else { return }
    (progress, success) = (Progress(label: "Pulling latest changes...", startedAt: .now), nil)
    defer { progress = nil }
    do {
      let result = try await connection.call("vcs.pull", payload: ["cwd": .string(cwd)])
      let ref = result["refName"]?.string ?? ""
      let pulled = result["status"]?.string == "pulled"
      show(
        pulled ? "Pulled" : "Already up to date",
        pulled ? "Updated \(ref) from \(result["upstreamRef"]?.string ?? "upstream")" : "\(ref) is already synchronized.")
    } catch {
      WebToasts.show(.error, "Pull failed", description: SendFailure.describe(error), stacked: true, timeout: nil)
    }
  }

  /// Runs an action, or asks first where it would touch the default branch.
  func start(_ action: String, commit: Commit? = nil, onNewBranch: Bool = false, confirmed: Bool = false, expecting: String? = nil) {
    guard canWrite, !running else { return }
    let commits = action == "commit" || (action.hasPrefix("commit") && status?.hasWorkingTreeChanges == true)
    if !confirmed, !onNewBranch, let branch, GitActionLogic.confirmsDefaultBranch(action, isDefault: status?.isDefaultRef == true) {
      confirming = Pending(action: action, branch: branch, commits: commits, commit: commit)
      return
    }
    let task = Task { await perform(action, commit: commit, onNewBranch: onNewBranch, expecting: expecting) }
    if GitPayload.canStop(action) { stop = { task.cancel() } }
    Task {
      let done = await task.value
      stop = nil
      failedCommit = done ? nil : commit
    }
  }

  func proceed(_ pending: Pending, onNewBranch: Bool) {
    confirming = nil
    start(pending.action, commit: pending.commit, onNewBranch: onNewBranch, confirmed: true, expecting: pending.branch)
  }

  private func perform(_ action: String, commit: Commit?, onNewBranch: Bool, expecting: String?) async -> Bool {
    (progress, success) = (Progress(label: "Starting source control action...", startedAt: .now), nil)
    defer { progress = nil }
    var failure: String?
    let input = GitPayload.stackedAction(
      action, id: UUID().uuidString.lowercased(), cwd: cwd, message: commit?.message, threadId: threadId, projectId: projectId,
      paths: commit?.paths, onNewBranch: onNewBranch, expecting: expecting)
    do {
      for try await events in connection.stream("git.runStackedAction", payload: input) {
        for event in events {
          switch event["kind"]?.string {
          case "phase_started": progress = Progress(label: event["label"]?.string, startedAt: .now)
          case "hook_started": progress = Progress(label: "Running \(event["hookName"]?.string ?? "hook")...", startedAt: .now)
          case "hook_output": progress?.output = event["text"]?.string
          case "action_finished":
            finished(event["result"] ?? .null)
            return true
          case "action_failed": failure = event["message"]?.string ?? "An error occurred."
          default: break
          }
        }
      }
    } catch {
      if !Task.isCancelled { failure = failure ?? SendFailure.describe(error) }
    }
    if let failure { WebToasts.show(.error, "Action failed", description: failure, stacked: true, timeout: nil) }
    return false
  }

  private func finished(_ result: JSON) {
    if result["branch"]?["status"]?.string == "created", let name = result["branch"]?["name"]?.string { followed(name) }
    if result["pr"]?["status"]?.string == "created" {
      show("Created \(GitActionLogic.Term(provider: status?.provider).short)", nil)
    } else {
      show(result["toast"]?["title"]?.string ?? "Done", result["toast"]?["description"]?.string)
    }
  }

  private func show(_ title: String, _ detail: String?) {
    let shown = Success(title: title, detail: detail)
    success = shown
    Task {
      try? await Task.sleep(for: .seconds(10))
      if success == shown { success = nil }
    }
  }
}

/// GitActionsControl.tsx: the next git action with the others in its menu, then the Changes row.
struct GitActionRows: View {
  let git: SourceControlModel
  let name: String
  let showActions, showChanges, compact: Bool
  /// Hides both rows of a thread without work until there is something to commit or review.
  var quiet = false
  /// Nil shows the counts alone.
  let openChanges: (() -> Void)?
  @State private var menuOpen = false
  @State private var committing = false
  @State private var publishing = false

  var body: some View {
    let status = git.status
    let quick = GitActionLogic.quick(status, busy: git.running)
    let hidden = quiet && git.progress == nil && git.statusError == nil && quick.disabled && status?.changes.isEmpty != false
    Group {
      if showActions {
        if status?.isRepo == false {
          DetailsRow(icon: .gitBranchPlus, title: git.initializing ? "Initializing..." : "Initialize Git", iconSize: 14) {
            Task { await git.initialize() }
          }
          .disabled(!git.canWrite || git.initializing)
        } else if !hidden, !compact || git.progress != nil || git.success != nil {
          actions(quick)
        }
      }
      if showChanges, status?.isRepo != false, !hidden { changes(status) }
    }
    .webDialog(isPresented: $committing) { CommitDialog(git: git, folder: name) }
    .webDialog(isPresented: $publishing, width: 576) { PublishDialog(git: git) }
    .webDialog(item: Binding(get: { git.confirming }, set: { git.confirming = $0 }), width: 576) { DefaultBranchDialog(git: git, pending: $0) }
  }

  @ViewBuilder private func actions(_ quick: GitActionLogic.Quick) -> some View {
    if let progress = git.progress {
      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          HStack(spacing: Zoom.px(10)) {
            WebSpinner(size: 16, color: Theme.mutedForeground)
            Text(progress.label ?? "Starting source control action...").textStyle(.px(13), .medium).lineLimit(1)
              .foregroundStyle(Theme.foreground.opacity(0.8)).frame(maxWidth: .infinity, alignment: .leading)
            if git.stop == nil, let started = progress.startedAt {
              TimelineView(.periodic(from: started, by: 1)) { now in
                Text(GitActionLogic.elapsed(Int(now.date.timeIntervalSince(started)))).textStyle(.xs2).monospacedDigit()
                  .foregroundStyle(Theme.mutedForeground)
              }
            }
          }
          .frame(height: Zoom.px(18))
          if let output = progress.output { detail(output) }
        }
        .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(7))
        if let stop = git.stop {
          WebButton("Cancel", variant: .ghostDestructive, size: .xs, action: stop).frame(height: Zoom.px(32)).padding(.trailing, Zoom.px(8))
        }
      }
      .detailsHover(true)
    } else if let success = git.success {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(spacing: Zoom.px(12)) {
          Icon(.check, size: 14).foregroundStyle(Theme.success)
          Text(success.title).textStyle(.px(13), .medium).foregroundStyle(Theme.foreground.opacity(0.8)).lineLimit(1)
        }
        .frame(height: Zoom.px(18))
        if let text = success.detail { detail(text) }
      }
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(7))
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      let reason = !git.canWrite ? "This connection cannot change source control." : quick.hint
      let entries = menu
      DetailsSplit(secondaryOpen: menuOpen) {
        Button { if reason == nil { run(quick) } } label: {
          DetailsRowLabel(title: quick.label) { icon(quick) } trailing: { EmptyView() }
        }
        .buttonStyle(.details(.primary)).opacity(reason == nil ? 1 : 0.64)
        .webTooltip(reason ?? quick.label, side: .bottom, align: reason == nil ? .center : .start)
      } secondary: {
        DetailsMenuButton(label: "Git action options", open: $menuOpen) { entries }
          .disabled(!entries.contains { $0.kind == .custom || !$0.disabled })
          .webTooltip("Git action options", describes: false)
      }
      .onChange(of: menuOpen) { if menuOpen { git.refresh() } }
      .onHover { if $0, !entries.contains(where: { !$0.disabled }) { git.refresh() } }
    }
  }

  private func detail(_ text: String) -> some View {
    Text(text).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).lineLimit(1).padding(.leading, Zoom.px(26))
      .webTooltip(text, side: .bottom)
  }

  @ViewBuilder private func icon(_ quick: GitActionLogic.Quick) -> some View {
    switch (quick.kind, quick.action ?? quick.label) {
    case (.publish, _), (.run, "push"), (.run, "commit_push"), (.hint, "Push"): Icon(.cloudUpload, size: 16)
    case (.pull, _): Icon(.cloudDownload, size: 16)
    case (.run, "commit"), (.hint, "Commit"): Icon(.gitCommitHorizontal, size: 16)
    case (.run, _): GitHostIcon(provider: git.status?.provider, size: 16)
    default: Icon(.info, size: 16)
    }
  }

  private func run(_ quick: GitActionLogic.Quick) {
    switch quick.kind {
    case .run: git.start(quick.action ?? "commit")
    case .pull: Task { await git.pull() }
    case .publish: publishing = true
    case .hint: break
    }
  }

  @WebMenuBuilder private var menu: [WebMenuEntry] {
    let status = git.status
    for item in GitActionLogic.menu(status, busy: git.running) {
      WebMenuItem(item.label, description: item.reason, disabled: item.reason != nil || !git.canWrite) {
        if item.id == "commit" { committing = true } else { git.start(item.id) }
      }
      .image {
        switch item.id {
        case "commit": Icon(.gitCommitHorizontal, size: 16)
        case "push": Icon(.cloudUpload, size: 16)
        default: GitHostIcon(provider: status?.provider, size: 16)
        }
      }
    }
    if let status {
      if git.canWrite, status.isRepo, !status.hasPrimaryRemote {
        WebMenuItem("Publish repository...", icon: .cloudUpload, disabled: git.running) { publishing = true }
      }
      if status.refName == nil {
        note(
          "Detached HEAD: create and check out a branch to enable push and \(GitActionLogic.Term(provider: status.provider).long) actions.",
          Theme.warning)
      } else if !status.hasWorkingTreeChanges, status.behind > 0, status.ahead == 0 {
        note("Behind upstream. Pull/rebase first.", Theme.warning)
      }
    }
    if let error = git.statusError { note(error, Theme.destructive) }
  }

  private func note(_ text: String, _ color: Color) -> WebMenuCustom {
    WebMenuCustom {
      Text(text).textStyle(.xs).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6)).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func changes(_ status: GitStatus?) -> some View {
    let totals = status?.changes
    return DetailsRowButton(action: { openChanges?() }) {
      Icon(.fileDiff, size: 16).foregroundStyle(Theme.mutedForeground)
      HStack(spacing: Zoom.px(6)) {
        Text("Changes").textStyle(.px(13), .medium).fixedSize()
        if let totals {
          Text(totals.baseRef.map { "vs \($0)" } ?? "Uncommitted").textStyle(.px(13)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: Zoom.px(2))
        if let totals {
          HStack(spacing: Zoom.px(8)) {
            Text("+\(DiffCount.compact(totals.insertions))")
              .foregroundStyle(totals.insertions > 0 ? Theme.diffAdditionForeground : Theme.mutedForeground)
            Text("-\(DiffCount.compact(totals.deletions))")
              .foregroundStyle(totals.deletions > 0 ? Theme.diffDeletionForeground : Theme.mutedForeground)
          }
          .textStyle(.px(13), FontSettings.shared.monoMedium, mono: true).fixedSize()
          .accessibilityLabel("\(totals.insertions) additions, \(totals.deletions) deletions")
        } else if git.statusError == nil {
          HStack(spacing: Zoom.px(8)) {
            ForEach(0..<2, id: \.self) { _ in WebSkeleton().frame(width: Zoom.px(20), height: Zoom.px(12)).clipShape(Capsule()) }
          }
          .accessibilityLabel("Loading totals")
        }
      }
    }
    .allowsHitTesting(openChanges != nil)
  }
}

extension GitStatus.Totals {
  var isEmpty: Bool { insertions == 0 && deletions == 0 }
}

extension FontSettings {
  /// `font-medium` in the code font: Menlo has no medium, and a browser then takes the regular weight.
  var monoMedium: Font.Weight { family(mono: true) == "Menlo" ? .regular : .medium }
}

/// diffTotals.ts: whole up to 99,999, then "123.4K".
enum DiffCount {
  static func compact(_ count: Int) -> String {
    count < 100_000 ? count.formatted() : count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
  }
}

/// `getSourceControlPresentation(…).Icon`.
struct GitHostIcon: View {
  let provider: String?
  var size: CGFloat = 16

  var body: some View {
    switch provider {
    case "gitlab": BrandIcon(.hostGitlab, size: size)
    case "bitbucket": BrandIcon(.hostBitbucket, size: size)
    case "azure-devops": BrandIcon(.hostAzureDevops, size: size)
    case "forgejo": BrandIcon(.hostForgejo, size: size)
    case "bitbucket-data-center": BrandIcon(.hostBitbucketDataCenter, size: size)
    case "gitcafe": BrandIcon(.hostGitcafe, size: size)
    case "tanstack-source": BrandIcon(.hostTanstackSource, size: size)
    case "cursor-origin": BrandIcon(.hostCursorOrigin, size: size)
    case "unknown": Icon(.gitPullRequestArrow, size: size)
    default: BrandIcon(.hostGithub, size: size)
    }
  }
}

// MARK: - Dialogs

private struct CommitDialog: View {
  let git: SourceControlModel
  let folder: String
  @State private var message = ""
  @State private var excluded: Set<String> = []
  @State private var editing = false
  @Environment(\.webDismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme

  private var files: [GitStatus.File] { git.status?.files ?? [] }
  private var selected: [GitStatus.File] { files.filter { !excluded.contains($0.path) } }

  var body: some View {
    WebDialog(
      "Commit changes", description: "Review and confirm your commit. Leave the message blank to auto-generate one.", footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        summary
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text("Commit message (optional)").textStyle(.sm, .medium)
          WebTextArea("Leave empty to auto-generate", text: $message, size: .sm).accessibilityLabel("Commit message (optional)")
        }
      }
    } footer: {
      WebButton("Cancel", variant: .outline, size: .sm) { dismiss() }
      WebButton("Commit on new branch", variant: .outline, size: .sm) { commit(onNewBranch: true) }.disabled(selected.isEmpty || !git.canWrite)
      WebButton("Commit", size: .sm) { commit(onNewBranch: false) }.disabled(selected.isEmpty || !git.canWrite)
        .keyboardShortcut(.return, modifiers: .command)
    }
    .onAppear {
      guard let failed = git.failedCommit else { return }
      message = failed.message
      if let paths = failed.paths { excluded = Set(files.map(\.path)).subtracting(paths) }
    }
  }

  private var summary: some View {
    let ring = scheme == .dark ? Color.white.opacity(0.05) : .black.opacity(0.05)
    return VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Grid(alignment: .leading, horizontalSpacing: Zoom.px(8), verticalSpacing: Zoom.px(4)) {
        GridRow {
          Text("Folder").foregroundStyle(Theme.mutedForeground)
          Text(folder).fontWeight(.medium).lineLimit(1)
        }
        GridRow {
          Text("Branch").foregroundStyle(Theme.mutedForeground)
          HStack(spacing: Zoom.px(8)) {
            Text(git.branch ?? "(detached HEAD)").fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
            if git.status?.isDefaultRef == true { Text("Default branch").foregroundStyle(Theme.warning) }
          }
        }
      }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(8)) {
          if editing, !files.isEmpty {
            WebCheckbox(
              isOn: Binding(get: { selected.count == files.count }, set: { excluded = $0 ? [] : Set(files.map(\.path)) }),
              indeterminate: !selected.isEmpty && selected.count < files.count
            )
            .accessibilityLabel("Include all files")
          }
          Text("Files").foregroundStyle(Theme.mutedForeground)
          if !editing, selected.count < files.count {
            Text("(\(selected.count) of \(files.count))").foregroundStyle(Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          if !files.isEmpty { WebButton(editing ? "Done" : "Edit", variant: .ghost, size: .xs) { editing.toggle() } }
        }
        if git.status == nil {
          WebSpinner(size: 16).padding(.vertical, Zoom.px(8))
        } else if files.isEmpty {
          Text("none").fontWeight(.medium)
        } else {
          WebScrollArea {
            LazyVStack(spacing: Zoom.px(4)) { ForEach(files) { row($0) } }.padding(Zoom.px(4))
          }
          .frame(height: Zoom.px(176))
          .background(scheme == .dark ? Color.white.opacity(0.025) : Theme.card, in: rounded(Theme.Radius.lg))
          .overlay { rounded(Theme.Radius.lg).strokeBorder(ring, lineWidth: Theme.borderWidth) }
          HStack(spacing: 0) {
            Spacer()
            Text("+\(selected.reduce(0) { $0 + $1.insertions })").foregroundStyle(Theme.diffAdditionForeground)
            Text(" / ").foregroundStyle(Theme.mutedForeground)
            Text("-\(selected.reduce(0) { $0 + $1.deletions })").foregroundStyle(Theme.diffDeletionForeground)
          }
          .textStyle(.sm, mono: true).padding(.top, Zoom.px(4))
        }
      }
    }
    .textStyle(.sm).padding(Zoom.px(12))
    .background(scheme == .dark ? Color.white.opacity(0.035) : .tw("zinc-25"), in: rounded(Theme.Radius.xl))
    .overlay { rounded(Theme.Radius.xl).strokeBorder(ring, lineWidth: Theme.borderWidth) }
  }

  private func row(_ file: GitStatus.File) -> some View {
    let out = excluded.contains(file.path)
    let toggle = { if excluded.remove(file.path) == nil { excluded.insert(file.path) } }
    return CommitFileRow {
      if editing {
        WebCheckbox(isOn: Binding(get: { !out }, set: { _ in toggle() })).accessibilityLabel("Include \(file.path)")
      }
      Button {
        if editing { toggle() } else { open(file) }
      } label: {
        HStack(spacing: Zoom.px(12)) {
          Text(file.path).lineLimit(1).truncationMode(.head).foregroundStyle(out ? Theme.mutedForeground : Theme.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
          if out {
            Text("Excluded").foregroundStyle(Theme.mutedForeground)
          } else {
            HStack(spacing: 0) {
              Text("+\(file.insertions)").foregroundStyle(Theme.diffAdditionForeground)
              Text(" / ").foregroundStyle(Theme.mutedForeground)
              Text("-\(file.deletions)").foregroundStyle(Theme.diffDeletionForeground)
            }
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
    }
  }

  private func open(_ file: GitStatus.File) {
    guard let root = git.status?.rootPath, let editor = Editors.preferred(AppState.shown?.current?.config["availableEditors"]?.array?.compactMap(\.string) ?? [])
    else {
      WebToasts.show(.error, "Editor opening is unavailable.")
      return
    }
    Task {
      do {
        _ = try await git.connection.call(
          "shell.openInEditor", payload: ["cwd": .string("\(root)/\(file.path)"), "editor": .string(editor)])
      } catch {
        WebToasts.show(.error, "Unable to open file", description: SendFailure.describe(error), stacked: true)
      }
    }
  }

  private func commit(onNewBranch: Bool) {
    let paths = selected.count == files.count ? nil : selected.map(\.path)
    git.start(
      "commit", commit: .init(message: message.trimmingCharacters(in: .whitespacesAndNewlines), paths: paths), onNewBranch: onNewBranch,
      expecting: git.branch)
    dismiss()
  }
}

private struct CommitFileRow<Content: View>: View {
  @ViewBuilder let content: Content
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Zoom.px(8)) { content }
      .textStyle(.sm, mono: true).padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
      .background(hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.md))
      .onHover { hovering = $0 }
  }
}

private struct DefaultBranchDialog: View {
  let git: SourceControlModel
  let pending: SourceControlModel.Pending
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let copy = GitActionLogic.defaultBranchCopy(
      pending.action, branch: pending.branch, commits: pending.commits, provider: git.status?.provider)
    let blocked = GitActionLogic.featureBranchBlocked(
      pending.action, branch: pending.branch, dirty: git.status?.hasWorkingTreeChanges ?? true)
    WebDialog(copy.title, description: copy.description, footerStyle: .bare) {
      if let blocked { Text(blocked).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    } footer: {
      WebButton("Abort", variant: .outline, size: .sm) { dismiss() }
      Spacer(minLength: 0)
      WebButton(copy.proceed, variant: .outline, size: .sm) { git.proceed(pending, onNewBranch: false) }
      WebButton("Check out feature branch & continue", size: .sm) { git.proceed(pending, onNewBranch: true) }.disabled(blocked != nil)
    }
  }
}
