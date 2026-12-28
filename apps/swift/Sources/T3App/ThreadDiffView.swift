import SwiftUI
import T3Core
import T3Net

/// What the Diff pane compares (DiffPanel.tsx's scope menu).
enum DiffScope: Hashable {
  case branch, unstaged, latestTurn
  case turn(checkpointId: String)
  case commit(sha: String, subject: String)

  /// The scopes a new thread's diff may open in; a past turn or a commit belongs to its own thread.
  private var remembered: String? {
    switch self {
    case .branch: "branch"
    case .unstaged: "unstaged"
    case .latestTurn: "latest-turn"
    default: nil
    }
  }

  @MainActor private static var chosen: [String: DiffScope] = [:]

  /// This thread's last scope, else the last one picked anywhere.
  @MainActor static func last(threadId: String) -> DiffScope {
    if let chosen = chosen[threadId] { return chosen }
    switch UserDefaults.standard.string(forKey: "diffScope") {
    case "unstaged": return .unstaged
    case "latest-turn": return .latestTurn
    default: return .branch
    }
  }

  @MainActor func remember(threadId: String) {
    Self.chosen[threadId] = self
    if let remembered { UserDefaults.standard.set(remembered, forKey: "diffScope") }
  }
}

struct DiffTarget: Identifiable {
  /// nil opens the remembered scope.
  var scope: DiffScope?
  /// A file to bring into view.
  var path: String?
  let id = UUID()
}

/// A thread's changes: its branch, uncommitted work, one commit, or one of its turns (DiffPanel.tsx).
struct ThreadDiffView: View {
  private struct Commit: Identifiable {
    let id: String
    let subject: String
    let committedAt: String
  }

  /// What a loaded diff compared.
  private struct Source {
    let kind: String
    var cwd = ""
    var baseRef: String?
    var headRef: String?
    var subject: String?
  }

  private struct Load: Equatable {
    let scope: DiffScope
    let baseRef: String?
    let ignoreWhitespace: Bool
    let turns: Int
    let refresh: Int
  }

  /// One repository's part of a turn that changed several.
  private struct Repository: Identifiable, Hashable {
    let id: String
    let name: String
  }

  let thread: ThreadModel
  /// The thread's folder; without one only its turns can be read.
  let cwd: String?
  let target: DiffTarget
  let openFile: (String, ClosedRange<Int>?) -> Void
  @State private var picked: DiffScope?
  @State private var baseRef: String?
  @State private var files: [ReviewDiffFile]?
  @State private var loaded: Load?
  @State private var source: Source?
  @State private var truncated = false
  @State private var loading = false
  @State private var error: String?
  @State private var commits: (list: [Commit], truncated: Bool)?
  @State private var commitsError: String?
  @State private var repositories: [Repository] = []
  @State private var repository: String?
  @State private var folds = DiffFolds()
  @State private var reveal: DiffReveal?
  @State private var refresh = 0
  /// The room for the scope and the refs.
  @State private var refsWidth: CGFloat = 0
  @AppStorage("diffIgnoreWhitespace") private var ignoreWhitespace = true
  @AppStorage("diffFileTreeOpen") private var showsTree = false
  @AppStorage("diffFileTreeWidth") private var treeWidth: Double = 256
  @AppStorage("diffHideTestFiles") private var hidesTests = false
  @AppStorage("diffLayout") private var layout = "stacked"
  @AppStorage("wordWrap") private var savedWrap = true
  /// Set here it lasts until the panel closes; the setting stays.
  @State private var wrap: Bool?

  private var wraps: Bool { wrap ?? savedWrap }

  private var turns: [(id: String, count: Int, date: String?)] {
    thread.checkpoints.filter { $0.value.status != "stale" }.map { ($0.key, $0.value.turnCount, $0.value.capturedAt) }.sorted { $0.1 > $1.1 }
  }

  /// The chosen scope, or the nearest one this thread can show.
  private var scope: DiffScope {
    let wanted = picked ?? target.scope ?? DiffScope.last(threadId: thread.threadId)
    switch wanted {
    case .branch, .unstaged, .commit: return cwd == nil ? .latestTurn : wanted
    case .latestTurn: return turns.isEmpty && cwd != nil ? .branch : wanted
    case .turn: return wanted
    }
  }

  private var isGit: Bool {
    switch scope {
    case .branch, .unstaged, .commit: true
    default: false
    }
  }

  private var title: String {
    switch scope {
    case .branch: "Changes"
    case .unstaged: "Uncommitted"
    case .latestTurn: "Latest turn"
    case .turn(let id): id == turns.first?.id ? "Latest turn" : "Turn \(thread.checkpoints[id].map { "\($0.turnCount)" } ?? "?")"
    case .commit(let sha, let subject): !subject.isEmpty ? subject : source?.subject ?? "Commit \(sha.prefix(7))"
    }
  }

  /// The files of the picked repository.
  private var inScope: [ReviewDiffFile] {
    guard let files else { return [] }
    guard let repository, repositories.contains(where: { $0.id == repository }) else { return files }
    return files.filter { repository.isEmpty ? !belongsToNested($0.path) : $0.path.hasPrefix(repository) }
  }

  private func belongsToNested(_ path: String) -> Bool { repositories.contains { !$0.id.isEmpty && path.hasPrefix($0.id) } }

  var body: some View {
    let all = inScope
    let tests = all.count { ChangedFileKind.isTest($0.path) }
    let shown = hidesTests && tests > 0 ? all.filter { $0.path == target.path || !ChangedFileKind.isTest($0.path) } : all
    VStack(spacing: 0) {
      PanelSubheader {
        HStack(spacing: Zoom.px(12)) { references }
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { refsWidth = $0 }
        controls(all, shown, tests: tests)
      }
      if truncated {
        Text("This preview exceeds the size limit. Changes shown are incomplete.")
          .textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
          .background(Theme.muted.opacity(0.4)).divider(.bottom, Theme.border.opacity(0.7))
      }
      if let error {
        Text(error).textStyle(.xs2).foregroundStyle(Theme.error.opacity(0.8)).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(8))
      }
      content(all, shown, tests: tests).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: load) { await read(load) }
    .task(id: cwd) { await loadCommits() }
  }

  private var load: Load {
    Load(scope: scope, baseRef: scope == .branch ? baseRef : nil, ignoreWhitespace: ignoreWhitespace, turns: isGit ? 0 : turns.first?.count ?? 0, refresh: refresh)
  }

  // MARK: Toolbar

  @ViewBuilder private var references: some View {
    let commit: String? = if case .commit(let sha, _) = scope { sha } else { nil }
    WebMenu(align: .start) { scopes } label: { picker(title, .medium) }
      .buttonStyle(.web(.secondary, size: .xs))
      .accessibilityLabel("Diff scope: \(title)")
      .fixedSize(horizontal: commit == nil && repositories.isEmpty, vertical: true)
    if let commit {
      if let url = commitURL(commit) {
        Link(destination: url) { Text(commit.prefix(7)).textStyle(.xs, mono: true).underline() }
          .foregroundStyle(Theme.mutedForeground).webTooltip(url.absoluteString)
      } else {
        Text(commit.prefix(7)).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground)
      }
    }
    if !repositories.isEmpty {
      let name = repositories.first { $0.id == repository }?.name ?? "All repositories"
      WebMenu(align: .start) {
        WebMenuPicker(
          selection: $repository,
          options: [WebOption(String?.none, "All repositories")] + repositories.map { WebOption(Optional($0.id), $0.name) })
      } label: { picker(name) }
        .buttonStyle(.web(.ghostMuted, size: .xs)).accessibilityLabel("Repository: \(name)")
    }
    if scope == .branch, cwd != nil {
      let (head, base) = (source?.headRef ?? "HEAD", source?.baseRef ?? baseRef ?? "Automatic")
      HStack(spacing: Zoom.px(8)) {
        if refsWidth >= Zoom.px(320) {
          HStack(spacing: Zoom.px(8)) {
            Text(head).textStyle(.xs).lineLimit(1).truncationMode(.tail)
            Icon(.arrowRight, size: 14).opacity(0.7)
          }
          .webTooltip("\(head) → \(base)")
        } else {
          Text("vs").textStyle(.xs).webTooltip("\(head) → \(base)")
        }
        DiffBasePicker(connection: thread.connection, cwd: cwd ?? "", current: base, selection: $baseRef)
      }
      .foregroundStyle(Theme.mutedForeground)
      .accessibilityElement(children: .contain).accessibilityLabel("Comparing \(head) against \(base)")
    }
  }

  private func picker(_ title: String, _ weight: Font.Weight = .medium) -> some View {
    HStack(spacing: Zoom.px(4)) {
      Text(title).lineLimit(1).truncationMode(.tail)
      Icon(.chevronDown, size: 14).opacity(0.7)
    }
  }

  @WebMenuBuilder private var scopes: [WebMenuEntry] {
    if cwd != nil {
      choice("Changes", .branch)
      choice("Uncommitted", .unstaged)
    }
    if let latest = turns.first {
      WebMenuEntry(title: "Latest turn", mark: .selected(scope == .latestTurn || scope == .turn(checkpointId: latest.id))) { pick(.latestTurn) }.asList
      WebMenuSub("Turn") {
        for turn in turns {
          choice("Turn \(turn.count)", .turn(checkpointId: turn.id), detail: turn.date.flatMap(Self.date).map(ClientSettings.formatTime))
        }
      }
    }
    if cwd != nil {
      WebMenuSub("Commits") {
        if let commits {
          for commit in commits.list {
            choice(
              commit.subject, .commit(sha: commit.id, subject: commit.subject),
              detail: "\(ProviderStatus.relative(commit.committedAt, now: .now) ?? "")   \(commit.id.prefix(7))")
          }
          if commits.list.isEmpty { WebMenuItem("No commits on this branch.", disabled: true) {} }
          if commits.truncated { WebMenuItem("Showing latest \(commits.list.count) commits", disabled: true) {} }
        } else {
          WebMenuItem(commitsError ?? "Loading commits...", disabled: true) {}
        }
      }
    }
  }

  private func choice(_ title: String, _ value: DiffScope, detail: String? = nil) -> [WebMenuEntry] {
    [WebMenuEntry(title: title, detail: detail, mark: .selected(scope == value)) { pick(value) }]
  }

  private func pick(_ value: DiffScope) {
    picked = value
    repository = nil
    value.remember(threadId: thread.threadId)
  }

  private static func date(_ iso: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso)) ?? (try? Date.ISO8601FormatStyle().parse(iso))
  }

  @ViewBuilder private func controls(_ all: [ReviewDiffFile], _ shown: [ReviewDiffFile], tests: Int) -> some View {
    if !all.isEmpty {
      DiffCounts(additions: all.reduce(0) { $0 + $1.additions }, deletions: all.reduce(0) { $0 + $1.deletions }).padding(.trailing, Zoom.px(4))
    }
    if isGit {
      let label = loading ? "Refreshing diff" : "Refresh diff"
      Button { refresh += 1 } label: { WebRefreshIcon(refreshing: loading, size: 14) }
        .buttonStyle(.web(.ghost, size: .iconSm)).accessibilityLabel(label)
        .webTooltip(loading ? "Refreshing diff…" : label, describes: false)
    }
    if !shown.isEmpty {
      let folded = shown.allSatisfy { folds.isFolded($0.path) }
      SurfaceAction(icon: folded ? .chevronsUpDown : .chevronsDownUp, label: folded ? "Expand all files" : "Collapse all files") {
        folds.setAll(folded: !folded)
      }
    }
    WebToggleGroup(
      selection: $layout,
      options: [WebOption("stacked", "Stacked diff view", icon: .rows3), WebOption("split", "Split diff view", icon: .columns2)], iconsOnly: true)
    SurfaceAction(icon: .textWrap, label: wraps ? "Disable line wrapping" : "Enable line wrapping", pressed: wraps) { wrap = !wraps }
    SurfaceAction(icon: .pilcrow, label: ignoreWhitespace ? "Show whitespace changes" : "Hide whitespace changes", pressed: ignoreWhitespace) {
      ignoreWhitespace.toggle()
    }
    if tests > 0 {
      SurfaceAction(
        icon: .flaskConicalOff, label: hidesTests ? "Show \(tests) hidden test file\(tests == 1 ? "" : "s")" : "Hide test files", pressed: hidesTests
      ) { hidesTests.toggle() }
    }
    if !shown.isEmpty {
      SurfaceAction(icon: .folderTree, label: showsTree ? "Hide file tree" : "Show file tree", pressed: showsTree) { showsTree.toggle() }
    }
  }

  // MARK: Diff

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7)).multilineTextAlignment(.center).padding(.horizontal, Zoom.px(20))
  }

  @ViewBuilder private func content(_ all: [ReviewDiffFile], _ shown: [ReviewDiffFile], tests: Int) -> some View {
    if !isGit, turns.isEmpty {
      note(cwd == nil ? "Turn diffs are unavailable because this project is not a git repository." : "No completed turns yet.")
    } else if files == nil {
      if error == nil {
        HStack(spacing: Zoom.px(8)) {
          WebSpinner(size: 14, color: Theme.mutedForeground)
          note(loadingLabel).padding(.horizontal, -Zoom.px(20))
        }
      } else {
        note("No patch available for this selection.")
      }
    } else if all.isEmpty {
      note("No net changes in this selection.")
    } else if shown.isEmpty {
      HStack(spacing: Zoom.px(8)) {
        Text("\(tests) test file\(tests == 1 ? "" : "s") hidden").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7))
        Button("Show test files") { hidesTests = false }.buttonStyle(.webInline())
      }
    } else {
      HStack(spacing: 0) {
        DiffCanvas(files: shown, folds: folds, split: layout == "split", wraps: wraps, reveal: reveal, actions: actions)
          .background(Theme.background)
        if showsTree {
          SidePaneSplit(width: $treeWidth, limits: 160...560) {
            DiffFileTree(files: shown) { reveal = DiffReveal(path: $0, request: (reveal?.request ?? 0) + 1) }
          }
        }
      }
    }
  }

  private var loadingLabel: String {
    switch scope {
    case .branch: "Loading changes..."
    case .unstaged: "Loading uncommitted changes..."
    case .commit: "Loading commit..."
    default: "Loading checkpoint diff..."
    }
  }

  private var actions: DiffActions {
    var actions = DiffActions()
    actions.open = { openFile($0.path, $1) }
    actions.menu = { file in
      WebMenuItem("Open file") { openFile(file.path, nil) }.entries
        + WebMenuItem("Copy path") { copyToPasteboard(file.path) }.entries
        + (file.oldPath.map { old in WebMenuItem("Copy previous path") { copyToPasteboard(old) }.entries } ?? [])
    }
    actions.comment = { file, lines, left, code, text in
      let place = left ? "\(text)\n\nOn the previous version:\n" : "\(text)\n\n"
      ComposerInbox.insert(place + FileReference.quote(path: file.path, lines: lines, code: code))
    }
    if let source, let loaded, loaded.scope == scope {
      let connection = thread.connection
      actions.contents = { file in
        let payload = ReviewDiffPayload.fileContents(cwd: source.cwd, source: source.kind, file: file, baseRef: source.baseRef, headRef: source.headRef)
        return try await connection.call("review.getDiffFileContents", payload: payload)["newContents"]?.string ?? ""
      }
    }
    return actions
  }

  private func commitURL(_ sha: String) -> URL? {
    let identity = thread.projectId.flatMap { thread.app?.project($0)?["repositoryIdentity"] }
    guard let key = identity?["canonicalKey"]?.string, key.contains(".") else { return nil }
    return URL(string: "https://\(key)/\(key.hasPrefix("gitlab") ? "-/commit" : "commit")/\(sha)")
  }

  // MARK: Loading

  private func read(_ next: Load) async {
    // A refresh keeps the old diff up; another scope must not be read under the new title.
    if loaded?.scope != next.scope || loaded?.baseRef != next.baseRef { (files, source, repositories) = (nil, nil, []) }
    guard isGit || !turns.isEmpty else { return }
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    do {
      let result = try await diff(next)
      guard !Task.isCancelled else { return }
      (files, source, repositories, truncated, error) = (result.files, result.source, result.repositories, result.truncated, nil)
      if loaded == nil, let path = target.path { reveal = DiffReveal(path: path) }
      loaded = next
    } catch {
      guard !Task.isCancelled else { return }
      self.error = FilesModel.describe(error)
    }
  }

  private struct Result {
    var files: [ReviewDiffFile] = []
    var source: Source?
    var repositories: [Repository] = []
    var truncated = false
  }

  private func diff(_ load: Load) async throws -> Result {
    switch load.scope {
    case .latestTurn: try await turn(turns.first?.id)
    case .turn(let id): try await turn(id)
    case .branch: try await preview("branch-range", baseRef: load.baseRef)
    case .unstaged: try await preview("working-tree")
    case .commit(let sha, _): try await preview("commit", commit: sha)
    }
  }

  private func turn(_ checkpointId: String?) async throws -> Result {
    let answer = try await thread.diff(checkpointId: checkpointId, ignoreWhitespace: ignoreWhitespace)
    let own = answer["diff"]?.string ?? ""
    var result = Result(files: await ReviewDiffFile.parsed(own), truncated: own.hasSuffix("\n\n[truncated]"))
    var nested: [Repository] = []
    for repository in answer["repositories"]?.array ?? [] {
      let folder = repository["relativePath"]?.string ?? ""
      let prefix = folder.isEmpty || folder == "." ? "" : folder + "/"
      let files = await ReviewDiffFile.parsed(repository["diff"]?.string ?? "").map { file in
        var file = file
        file.path = prefix + file.path
        file.oldPath = file.oldPath.map { prefix + $0 }
        return file
      }
      if !files.isEmpty { nested.append(Repository(id: prefix, name: repository["name"]?.string ?? (folder as NSString).lastPathComponent)) }
      result.files += files
    }
    if nested.contains(where: { !$0.id.isEmpty }) {
      let own = result.files.contains { file in !nested.contains { !$0.id.isEmpty && file.path.hasPrefix($0.id) } }
      if own, !nested.contains(where: \.id.isEmpty) {
        nested.insert(Repository(id: "", name: cwd.map { ($0 as NSString).lastPathComponent } ?? "Project"), at: 0)
      }
      result.repositories = nested
    }
    return result
  }

  private func preview(_ kind: String, commit: String? = nil, baseRef: String? = nil) async throws -> Result {
    guard let cwd else { return Result() }
    let answer = try await thread.connection.call(
      "review.getDiffPreview",
      payload: ReviewDiffPayload.preview(
        cwd: cwd, source: commit == nil ? kind : nil, commit: commit, baseRef: baseRef, ignoreWhitespace: ignoreWhitespace))
    let source = answer["sources"]?.array?.first { $0["kind"]?.string == kind }
    return Result(
      files: await ReviewDiffFile.parsed(source?["diff"]?.string ?? ""),
      source: Source(
        kind: kind, cwd: answer["cwd"]?.string ?? cwd, baseRef: source?["baseRef"]?.string, headRef: source?["headRef"]?.string,
        subject: source?["commitSubject"]?.string),
      truncated: source?["truncated"]?.bool == true)
  }

  private func loadCommits() async {
    guard let cwd else { return }
    do {
      let result = try await thread.connection.call("review.getBranchCommits", payload: ReviewDiffPayload.branchCommits(cwd: cwd))
      let list = (result["commits"]?.array ?? []).compactMap { commit in
        commit["sha"]?.string.map { Commit(id: $0, subject: commit["subject"]?.string ?? "", committedAt: commit["committedAt"]?.string ?? "") }
      }
      commits = (list, result["truncated"]?.bool == true)
    } catch {
      if !Task.isCancelled { commitsError = FilesModel.describe(error) }
    }
  }
}

/// The ref a branch is compared with: "Automatic", or a branch on this Mac or a remote.
private struct DiffBasePicker: View {
  private struct Choice {
    let label: String
    var local: String?
    var remote: String?
  }

  let connection: RpcConnection
  let cwd: String
  let current: String
  @Binding var selection: String?
  @State private var open = false
  @State private var query = ""
  @State private var choices: [Choice] = []
  @State private var loading = false

  var body: some View {
    WebCombobox(
      search: "Search refs...", empty: loading ? "Loading refs..." : "No matching refs.", query: $query, busy: loading, width: 288, isOpen: $open
    ) {
      if query.isEmpty { WebMenuEntry(title: "Automatic", mark: .selected(selection == nil)) { selection = nil }.asList }
      for choice in choices {
        // The web puts both versions of a branch on one row, with a switch the keyboard cannot reach here.
        if let local = choice.local {
          WebMenuEntry(title: local, mark: .selected(selection == local)) { selection = local }.asList
        }
        if let remote = choice.remote {
          WebMenuEntry(title: remote, detail: "Remote", mark: .selected(selection == remote)) { selection = remote }.asList
        }
      }
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(current).lineLimit(1).truncationMode(.tail)
        Icon(.chevronDown, size: 14).opacity(0.7)
      }
    }
    .buttonStyle(.web(.ghostMuted, size: .xs))
    .accessibilityLabel("Change comparison target. Currently \(current)")
    .task(id: open ? query : nil) { if open { await load() } }
    .onChange(of: open) { if !open { query = "" } }
  }

  private func load() async {
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
    guard !Task.isCancelled else { return }
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "-")
    let (connection, cwd) = (connection, cwd)
    async let locals = try? connection.call("vcs.listRefs", payload: ReviewDiffPayload.refs(cwd: cwd, kind: "local", query: text))
    async let remotes = try? connection.call("vcs.listRefs", payload: ReviewDiffPayload.refs(cwd: cwd, kind: "remote", query: text))
    let (local, remote) = await (locals, remotes)
    guard !Task.isCancelled else { return }
    var pairs: [String: String] = [:]
    var rest: [String] = []
    for ref in remote?["refs"]?.array ?? [] {
      guard let name = ref["name"]?.string else { continue }
      let prefix = (ref["remoteName"]?.string ?? "origin") + "/"
      let branch = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
      if pairs[branch] == nil || prefix == "origin/" { pairs[branch] = name }
      rest.append(name)
    }
    let mine = (local?["refs"]?.array ?? []).compactMap { (ref: JSON) in ref["name"]?.string }.map { Choice(label: $0, local: $0, remote: pairs[$0]) }
    let paired = Set(mine.compactMap(\.remote))
    choices = mine + rest.filter { !paired.contains($0) }.map { Choice(label: $0, remote: $0) }
  }
}

extension WebMenuEntry {
  fileprivate var asList: [WebMenuEntry] { [self] }
}
