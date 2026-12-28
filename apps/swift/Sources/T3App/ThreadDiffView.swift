import SwiftUI
import T3Core

/// What the Diff pane compares (DiffPanel.tsx's scope menu).
enum DiffScope: Hashable {
  case branch, unstaged, latestTurn, thread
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

/// A thread's changes: its branch, uncommitted work, one commit, or what its turns did.
struct ThreadDiffView: View {
  private struct Commit: Identifiable {
    let id: String
    let subject: String
  }

  private struct Load: Equatable {
    let scope: DiffScope
    let ignoreWhitespace: Bool
    let turns: Int
    let refresh: Int
  }

  let thread: ThreadModel
  /// The thread's folder; without one only its turns can be read.
  let cwd: String?
  let target: DiffTarget
  let close: () -> Void
  @State private var picked: DiffScope?
  @State private var files: [ReviewDiffFile]?
  @State private var loaded: DiffScope?
  @State private var truncated = false
  @State private var loading = false
  @State private var error: String?
  @State private var commits: [Commit] = []
  @State private var folds = DiffFolds()
  @State private var reveal: DiffReveal?
  @State private var refresh = 0
  @AppStorage("diffIgnoreWhitespace") private var ignoreWhitespace = true
  @AppStorage("diffFileTree") private var showsTree = true

  private var turns: [(id: String, count: Int)] {
    thread.checkpoints.filter { $0.value.status != "stale" }.map { ($0.key, $0.value.turnCount) }.sorted { $0.count > $1.count }
  }

  /// The chosen scope, or the nearest one this thread can show.
  private var scope: DiffScope {
    let wanted = picked ?? target.scope ?? DiffScope.last(threadId: thread.threadId)
    switch wanted {
    case .branch, .unstaged, .commit: return cwd == nil ? .thread : wanted
    case .latestTurn, .thread: return turns.isEmpty && cwd != nil ? .branch : wanted
    case .turn: return wanted
    }
  }

  private func title(_ scope: DiffScope) -> String {
    switch scope {
    case .branch: "Branch changes"
    case .unstaged: "Uncommitted changes"
    case .latestTurn: "Latest turn"
    case .thread: "All changes in this thread"
    case .turn(let id): thread.checkpoints[id].map { "Turn \($0.turnCount) changes" } ?? "Turn changes"
    case .commit(let sha, let subject): subject.isEmpty ? String(sha.prefix(7)) : subject
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if truncated {
        Label("This diff is too large to show in full.", systemImage: "exclamationmark.triangle")
          .font(.ui(.caption)).foregroundStyle(.secondary).padding(Zoom.px(6))
      }
      content
    }
    .frame(minWidth: Zoom.px(860), minHeight: Zoom.px(560))
    .shortcutHandlers([
      "diff.toggle": {
        close()
        return true
      }
    ])
    .task(id: Load(scope: scope, ignoreWhitespace: ignoreWhitespace, turns: turns.first?.count ?? 0, refresh: refresh)) { await load() }
    .task(id: refresh) { await loadCommits() }
  }

  private var toolbar: some View {
    HStack(spacing: Zoom.px(10)) {
      scopeMenu
      if let files {
        Text("\(files.count) file\(files.count == 1 ? "" : "s")").foregroundStyle(.secondary)
        DiffCounts(additions: files.reduce(0) { $0 + $1.additions }, deletions: files.reduce(0) { $0 + $1.deletions })
      }
      if loading { ProgressView().controlSize(.small) }
      Spacer()
      Toggle("Files", systemImage: "sidebar.left", isOn: $showsTree).help("Show the file tree")
      Toggle("Hide whitespace", systemImage: "space", isOn: $ignoreWhitespace).help("Hide whitespace changes")
      Button(folds.all == true ? "Expand all" : "Collapse all", systemImage: folds.all == true ? "arrow.up.and.down" : "arrow.down.and.line.horizontal.and.arrow.up") {
        folds.setAll(folded: folds.all != true)
      }
      .help(folds.all == true ? "Expand all files" : "Collapse all files")
      Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }.help("Refresh").disabled(loading)
      Button("Done", action: close).keyboardShortcut(.cancelAction).labelStyle(.titleOnly)
    }
    .toggleStyle(.button).labelStyle(.iconOnly)
    .padding(Zoom.px(12))
  }

  private var scopeMenu: some View {
    Menu {
      if cwd != nil {
        option(.branch)
        option(.unstaged)
        if !commits.isEmpty {
          Menu("Commits") {
            ForEach(commits) { commit in option(.commit(sha: commit.id, subject: commit.subject)) }
          }
        }
      }
      if !turns.isEmpty {
        Divider()
        option(.latestTurn)
        option(.thread)
        Menu("Turns") {
          ForEach(turns, id: \.id) { turn in option(.turn(checkpointId: turn.id)) }
        }
      }
    } label: {
      Text(title(scope)).font(.ui(.headline)).lineLimit(1)
    }
    .menuStyle(.borderlessButton).fixedSize()
    .accessibilityLabel("Changes to show")
  }

  private func option(_ value: DiffScope) -> some View {
    Toggle(title(value), isOn: Binding(get: { scope == value }, set: { _ in
      picked = value
      value.remember(threadId: thread.threadId)
    }))
  }

  @ViewBuilder private var content: some View {
    if let error {
      ContentUnavailableView {
        Label("Could not load the diff", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error).textSelection(.enabled)
      } actions: {
        Button("Try again") { refresh += 1 }
      }
    } else if let files {
      if files.isEmpty {
        ContentUnavailableView("No changes", systemImage: "checkmark.circle", description: Text(title(scope)))
      } else {
        HStack(spacing: 0) {
          if showsTree, files.count > 1 {
            DiffFileTree(files: files) { path in reveal = DiffReveal(path: path, request: (reveal?.request ?? 0) + 1) }
              .frame(width: Zoom.px(240))
            Divider()
          }
          ReviewDiffList(files: files, folds: folds, reveal: reveal) {
            EmptyView()
          } headerEnd: { _ in
            EmptyView()
          } row: { _, row in
            ReviewDiffLine(row: row)
          }
        }
      }
    } else {
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func load() async {
    let scope = scope
    // A refresh keeps the old diff up; another scope must not be read under the new title.
    if loaded != scope { files = nil }
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    do {
      let next = try await read(scope)
      guard !Task.isCancelled else { return }
      files = next.files
      truncated = next.truncated
      error = nil
      if loaded == nil, let path = target.path { reveal = DiffReveal(path: path) }
      loaded = scope
    } catch {
      guard !Task.isCancelled else { return }
      self.error = "\(error)"
    }
  }

  private func read(_ scope: DiffScope) async throws -> (files: [ReviewDiffFile], truncated: Bool) {
    switch scope {
    case .latestTurn: return (try await turnFiles(turns.first?.id), false)
    case .thread: return (try await turnFiles(nil), false)
    case .turn(let id): return (try await turnFiles(id), false)
    case .branch: return try await preview("branch-range")
    case .unstaged: return try await preview("working-tree")
    case .commit(let sha, _): return try await preview("commit", commit: sha)
    }
  }

  private func turnFiles(_ checkpointId: String?) async throws -> [ReviewDiffFile] {
    let result = try await thread.diff(checkpointId: checkpointId, ignoreWhitespace: ignoreWhitespace)
    var files = await ReviewDiffFile.parsed(result["diff"]?.string ?? "")
    for repository in result["repositories"]?.array ?? [] {
      let folder = repository["relativePath"]?.string ?? ""
      let prefix = folder.isEmpty || folder == "." ? "" : folder + "/"
      files += await ReviewDiffFile.parsed(repository["diff"]?.string ?? "").map { file in
        var file = file
        file.path = prefix + file.path
        file.oldPath = file.oldPath.map { prefix + $0 }
        return file
      }
    }
    return files
  }

  private func preview(_ kind: String, commit: String? = nil) async throws -> (files: [ReviewDiffFile], truncated: Bool) {
    guard let cwd else { return ([], false) }
    let result = try await thread.connection.call(
      "review.getDiffPreview",
      payload: ReviewDiffPayload.preview(cwd: cwd, source: commit == nil ? kind : nil, commit: commit, ignoreWhitespace: ignoreWhitespace))
    let source = result["sources"]?.array?.first { $0["kind"]?.string == kind }
    return (await ReviewDiffFile.parsed(source?["diff"]?.string ?? ""), source?["truncated"]?.bool == true)
  }

  /// Servers without `review.getBranchCommits` leave the submenu out.
  private func loadCommits() async {
    guard let cwd,
      let result = try? await thread.connection.call("review.getBranchCommits", payload: ReviewDiffPayload.branchCommits(cwd: cwd))
    else { return }
    commits = (result["commits"]?.array ?? []).compactMap { commit in
      commit["sha"]?.string.map { Commit(id: $0, subject: commit["subject"]?.string ?? "") }
    }
  }
}
