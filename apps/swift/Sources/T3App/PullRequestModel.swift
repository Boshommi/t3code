import SwiftUI
import T3Core
import T3Net

/// One pull request's detail, conversation, diff, viewed files, stack and
/// review guide (apps/web/src/components/pullRequest/usePullRequestDetail.ts).
@MainActor @Observable
final class PullRequestModel {
  let ref: PullRequestRef
  let connection: RpcConnection
  /// The environment's `capabilities`, for reads older servers lack.
  let environment: JSON
  private(set) var detail: JSON?
  private(set) var activity: JSON?
  private(set) var guide: JSON?
  /// The changed files in review order, with the unchanged lines asked for.
  private(set) var files: [ReviewDiffFile]?
  /// `files` as the host sent them.
  private var patch: [ReviewDiffFile] = []
  /// Leaves out changes in spacing alone (`diffIgnoreWhitespace`).
  var ignoresWhitespace = true { didSet { if ignoresWhitespace != oldValue, files != nil { files = shaped(patch) } } }
  private(set) var diffTruncated = false
  /// Files the host left out of the diff, readable one at a time when `withheldReadable`.
  private(set) var withheld: [String] = []
  private(set) var withheldReadable = false
  /// The commit whose diff shows; nil is the whole change.
  private(set) var commit: String?
  /// The head the reader was first shown. Merges and reviews are pinned to it.
  private(set) var shownHead: String?
  private(set) var viewedStates: [String: String] = [:]
  private(set) var viewedTruncated = false
  private(set) var viewedError: String?
  /// Marks not yet confirmed by a fresh read.
  private var viewedChoices: [String: Bool] = [:]
  private(set) var stack: PullRequestStack?
  private(set) var stackPending = false
  private(set) var stackError: String?
  /// Why the detail, the conversation or the diff could not be read.
  private(set) var error: String?
  private(set) var activityError: String?
  private(set) var diffError: String?
  private(set) var refreshing = false
  private(set) var linkedThreads: [JSON] = []
  /// The write in flight, by its RPC or action name.
  private(set) var pending: String?
  private var session: JSON?
  private(set) var defaultMergeMethod: String?
  /// The server's own switch for review guides.
  private(set) var offersGuides = false
  /// Every remark, in the order the host tells them.
  private(set) var items: [PullRequestConversationItem] = []
  /// The comment being edited, wherever it shows.
  var editing: (id: String, text: String)?
  var mergeMethodChoice: String?
  /// Line comments held back until the review is submitted.
  private(set) var drafts: [ReviewCommentDraft]
  /// Reads no more than the thread details card's row shows.
  @ObservationIgnored var detailOnly = false
  /// The review's own words, and a comment not sent yet.
  var summary: String { didSet { PullRequestDrafts.update(ref) { $0.summary = summary } } }
  var commentText: String { didSet { PullRequestDrafts.update(ref) { $0.comment = commentText } } }
  /// Added and removed lines by kind of file, read when the counts are pointed at.
  private(set) var breakdown: JSON?

  init(ref: PullRequestRef, connection: RpcConnection, environment: JSON) {
    self.ref = ref
    self.connection = connection
    self.environment = environment
    let kept = PullRequestDrafts.read(ref)
    (drafts, summary, commentText) = (kept.comments, kept.summary, kept.comment)
  }

  var busy: Bool { pending != nil }
  var writingGuide: Bool { pending == "guide" || guide?["run"]?["_tag"]?.string == "Running" }
  /// Something of a review is written but not sent.
  var reviewStarted: Bool { !drafts.isEmpty || !summary.isEmpty }

  // MARK: Reading

  func load() async {
    let payload = JSON.object(ref.payload)
    async let detail = connection.pullRequests("detail", payload)
    async let activity: Void = detailOnly ? () : loadActivity()
    async let linked = detailOnly ? nil : try? connection.pullRequests("linkedThreads", payload)
    async let guide = detailOnly ? nil : try? connection.pullRequests("reviewGuide", payload)
    if session == nil {
      session = try? await connection.get("/api/auth/session")
      if let settings = try? await connection.call("server.getSettings", payload: [:]) {
        offersGuides = PullRequestSamples.shared != nil || settings["reviewGuidesEnabled"]?.bool == true
        defaultMergeMethod =
          settings["projectSettingsOverrides"]?[ref.projectId]?["pullRequestMergeMethod"]?.string
          ?? settings["pullRequestMergeMethod"]?.string
      }
    }
    do {
      let detail = try await detail
      self.detail = detail
      if shownHead == nil { shownHead = detail["headSha"]?.string }
      error = nil
    } catch is CancellationError {
      return
    } catch {
      self.error = Self.message(error)
    }
    await activity
    if let threads = await linked?["threads"]?.array { linkedThreads = threads.filter { ($0["archivedAt"] ?? .null).isNull } }
    if let guide = await guide {
      self.guide = guide
      watchGuide()
    }
    if detailOnly { return }
    async let stack: Void = loadStack()
    async let viewed: Void = loadViewed()
    _ = await (stack, viewed)
  }

  func loadActivity() async {
    do {
      let activity = try await connection.pullRequests("activity", .object(ref.payload))
      items = PullRequestConversationItem.all(activity)
      self.activity = activity
      activityError = nil
    } catch {
      if !Task.isCancelled { activityError = Self.message(error) }
    }
  }

  /// Reads the host again instead of the server's cache.
  func refresh() async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    _ = try? await connection.pullRequests("invalidate", ref.invalidate)
    await load()
  }

  /// Reloads when the server says this pull request changed, while the calling task runs.
  func follow() async {
    guard PullRequestSamples.shared == nil else { return }
    var last: Double?
    do {
      for try await events in connection.stream("pullRequests.subscribeRefreshes", payload: ["scoped": true]) {
        var changed = false
        for event in events {
          let revision = event["revision"]?.number ?? event.number ?? 0
          // The first event only says where the count stands.
          if let last, revision != last, concerns(event["scope"]) { changed = true }
          last = revision
        }
        if changed, !busy { await load() }
      }
    } catch {}
  }

  private func concerns(_ scope: JSON?) -> Bool {
    guard let scope else { return true }
    let same = { (value: JSON) in value["repository"]?.string?.lowercased() == self.ref.repository.lowercased() }
    if let reference = scope["reference"], !reference.isNull { return same(reference) && reference["number"]?.int == ref.number }
    if let repositories = scope["repositories"]?.array { return repositories.contains(where: same) }
    let projects = (scope["projectIds"]?.array ?? []) + [scope["projectId"] ?? .null]
    return projects.contains(.string(ref.projectId))
  }

  func loadBreakdown() async {
    if breakdown == nil { breakdown = try? await connection.pullRequests("changeBreakdown", .object(ref.payload)) }
  }

  private func loadStack() async {
    guard detail?["capabilities"]?["stacks"]?.bool == true else {
      stack = nil
      return
    }
    stackPending = true
    defer { stackPending = false }
    do {
      stack = PullRequestStack(try await connection.pullRequests("stack", .object(ref.payload)))
      stackError = nil
    } catch {
      stackError = Self.message(error)
    }
  }

  private func loadViewed() async {
    guard tracksViewed else { return }
    let result: JSON
    do {
      result = try await connection.pullRequests("filesViewed", .object(ref.payload))
      viewedError = nil
    } catch {
      if !Task.isCancelled { viewedError = Self.message(error) }
      return
    }
    viewedStates = (result["files"]?.array ?? []).reduce(into: [:]) { states, file in
      if let path = file["path"]?.string { states[path] = file["state"]?.string }
    }
    viewedTruncated = result["truncated"]?.bool == true
    viewedChoices = [:]
  }

  /// The diff arrives in slices; a large change can take several.
  func loadDiff() async {
    let commit = commit
    var patch = ""
    var cursor: String?
    var truncated = false
    var missing: [String] = []
    var readable = false
    do {
      for _ in 0..<20 {
        let slice = try await connection.pullRequestDiff(ref.diff(cursor: cursor, commit: commit))
        let text = slice["patch"]?.string ?? ""
        patch += text.utf8.last == 0x0A || text.isEmpty ? text : text + "\n"
        truncated = truncated || slice["truncated"]?.bool == true
        missing += (slice["omittedFileStats"]?.array ?? []).compactMap { $0["path"]?.string }
        readable = readable || slice["withheldFilesReadable"]?.bool == true
        cursor = slice["nextCursor"]?.string
        if cursor == nil { break }
      }
      let files = await ReviewDiffFile.ordered(ReviewDiffFile.parsed(patch))
      guard commit == self.commit, !Task.isCancelled else { return }
      self.patch = files
      self.files = shaped(files)
      diffTruncated = truncated || cursor != nil
      withheld = missing.filter { path in !files.contains { $0.path == path && !$0.rows.isEmpty } }
      withheldReadable = readable && environment["withheldFileDiff"]?.bool == true
      diffError = nil
    } catch {
      if !Task.isCancelled { diffError = Self.message(error) }
    }
  }

  func show(commit: String?) {
    self.commit = commit
    files = nil
  }

  /// One file the host left out of the whole diff for its size.
  func loadWithheld(_ path: String) async -> Bool {
    do {
      let slice = try await connection.pullRequestDiff(ref.diff(commit: commit, path: path))
      let loaded = await ReviewDiffFile.parsed(slice["patch"]?.string ?? "")
      withheld.removeAll { $0 == path }
      patch = await ReviewDiffFile.ordered(patch.filter { file in !loaded.contains { $0.path == file.path } } + loaded)
      files = shaped(patch)
      return true
    } catch {
      return false
    }
  }

  private func shaped(_ files: [ReviewDiffFile]) -> [ReviewDiffFile] {
    ignoresWhitespace ? files.map { $0.ignoringWhitespace() } : files
  }

  /// Shows more unchanged lines above a hunk, or below the last one when `hunk` is nil.
  func expand(_ path: String, at hunk: Int?) async {
    guard let file = files?.first(where: { $0.path == path }) else { return }
    do {
      let result = try await connection.pullRequests("diffFileContents", ref.diffFileContents(file, commit: commit))
      var lines = (result["newContents"]?.string ?? "").components(separatedBy: "\n")
      if lines.last == "" { lines.removeLast() }
      guard let index = files?.firstIndex(where: { $0.path == path }), files?[index].rows == file.rows else { return }
      files?[index] = file.expanded(at: hunk, contents: lines)
    } catch {
      WebToasts.show(.error, "Could not load unchanged lines", description: Self.message(error))
    }
  }

  /// The host has commits the reader has not seen.
  var hasNewerCommits: Bool {
    guard let shownHead, let head = detail?["headSha"]?.string else { return false }
    return head != shownHead
  }

  func showNewerCommits() {
    shownHead = detail?["headSha"]?.string
    show(commit: nil)
  }

  // MARK: What the viewer may do

  var canWrite: Bool { SessionGrant.allows(session, SessionGrant.sourceControlWrite) }
  var canOperate: Bool { SessionGrant.allows(session, SessionGrant.orchestrationOperate) }

  private func allowed(_ rule: (JSON) -> Bool) -> Bool { canWrite && detail.map(rule) == true }
  func can(_ action: String) -> Bool { allowed { PullRequestRules.can(action, $0) } }
  var canComment: Bool { allowed(PullRequestRules.canComment) }
  /// Hosts anchor comments on the whole change, not on one commit of it.
  var canCommentInline: Bool { commit == nil && allowed(PullRequestRules.canCommentInline) }
  var canEditChangeRequest: Bool { allowed(PullRequestRules.canEditChangeRequest) }
  var canReply: Bool { allowed(PullRequestRules.canReply) }
  var canEditMaintainerEdits: Bool { allowed(PullRequestRules.canEditMaintainerEdits) }
  func canResolve(_ thread: JSON) -> Bool { allowed { PullRequestRules.canResolve(thread, $0) } }
  func canEdit(_ comment: JSON) -> Bool { allowed { PullRequestRules.canEdit(comment, $0) } }
  func canReact(_ kind: String?) -> Bool { allowed { PullRequestRules.canReact($0, commentKind: kind) } }
  /// The base branch has commits this one lacks, and merging them in would be clean.
  var isBehind: Bool {
    detail?["state"]?.string == "open" && detail?["baseComparison"]?.string == "behind" && detail?["mergeability"]?.string == "mergeable"
  }
  var takesRanges: Bool { detail?["capabilities"]?["review"]?["rangeComment"]?.bool == true }
  var verdicts: [String] { canWrite ? detail.map(PullRequestRules.verdicts) ?? [] : [] }
  var canReview: Bool { !verdicts.isEmpty && detail?["state"]?.string == "open" }
  var canChangeLabels: Bool {
    allowed { $0["capabilities"]?["labels"]?.bool == true && $0["viewerPermissions"]?["labels"]?.bool == true }
  }
  var canRequestReviewers: Bool {
    allowed {
      $0["capabilities"]?["reviewers"]?["request"]?.bool == true
        && $0["capabilities"]?["reviewers"]?["listCandidates"]?.bool == true
        && $0["viewerPermissions"]?["requestReviewers"]?.bool == true
    }
  }
  /// The sigils this host completes in a comment.
  var completionSigils: Set<String> {
    let capabilities = detail?["capabilities"]
    return Set((capabilities?["referenceSigils"]?.array ?? []).compactMap(\.string))
      .union(capabilities?["mentions"]?.bool == true ? ["@"] : [])
  }

  var actsOnStacks: Bool {
    environment["pullRequestStackActions"]?.bool == true && detail?["capabilities"]?["stackActions"]?.bool == true
      && detail?["capabilities"]?["stacks"]?.bool == true
  }
  /// One layer of a stack never merges on its own, nor while its membership is unknown.
  var mergesAlone: Bool { !actsOnStacks || (stack == nil && !stackPending && stackError == nil) }
  var mergesStack: Bool { actsOnStacks && stack != nil }

  var mergeMethods: [String] { detail.map(PullRequestRules.mergeMethods) ?? [] }
  var mergeMethod: String {
    PullRequestRules.mergeMethod(
      mergeMethods, preferring: [mergeMethodChoice, defaultMergeMethod, UserDefaults.standard.string(forKey: "pullRequestMergeMethod")])
  }

  /// Hosts that require resolved conversations refuse the merge until they are.
  var blockedByThreads: Bool {
    detail?["unresolvedThreadsBlockMerge"]?.bool == true && threads.contains { $0["isResolved"]?.bool == false }
  }

  var commentCount: Int {
    max(activity?["commentCount"]?.int ?? 0, items.reduce(0) { $0 + $1.comments.count + $1.moreReplies })
  }

  var threads: [JSON] {
    (activity?["reviewThreads"]?.array ?? []) + (activity?["overviewThreads"]?.array ?? [])
  }

  // MARK: Viewed files

  var tracksViewed: Bool { detail?["capabilities"]?["viewedFiles"]?.string != nil }

  func isViewed(_ path: String) -> Bool { viewedChoices[path] ?? (viewedStates[path] == "viewed") }
  /// Viewed once, then changed by a later commit.
  func changedSinceViewed(_ path: String) -> Bool { viewedChoices[path] == nil && viewedStates[path] == "dismissed" }

  func setViewed(_ files: [ReviewDiffFile], _ viewed: Bool) {
    guard canWrite else { return }
    let previous = files.map { ($0.path, viewedChoices[$0.path]) }
    for file in files { viewedChoices[file.path] = viewed }
    let marks = files.map { (path: $0.path, revision: commit == nil ? $0.newObjectId : nil) }
    Task {
      do {
        _ = try await connection.pullRequests("setFilesViewed", ref.setFilesViewed(marks, viewed: viewed))
      } catch {
        for (path, choice) in previous where viewedChoices[path] == viewed { viewedChoices[path] = choice }
        WebToasts.show(.error, "Could not update viewed files")
      }
    }
  }

  // MARK: Writing

  /// Sends one write, then reads the pull request again. False when the host refused, after a toast titled `failure`;
  /// it says why when `hint` stands in for a missing reason.
  @discardableResult func mutate(
    _ method: String, _ payload: JSON, as name: String? = nil, reload: Bool = true, failure: String, hint: String? = nil
  ) async -> Bool {
    guard canWrite, pending == nil else { return false }
    pending = name ?? method
    do {
      _ = try await connection.pullRequests(method, payload)
      pending = nil
      if reload { await load() }
      return true
    } catch {
      WebToasts.show(.error, failure, description: hint.map { Self.message(error, hint: $0) })
      pending = nil
      return false
    }
  }

  func comment(_ body: String) async -> Bool { await mutate("comment", ref.comment(body), failure: "Could not post the comment") }

  /// A review with every held line comment. A comment added while it was sent stays a draft.
  func review(verdict: String, body: String) async -> Bool {
    let sent = drafts
    let done = await mutate(
      "submitReview", ref.review(verdict: verdict, body: body, comments: sent, head: shownHead),
      failure: "The review could not be submitted", hint: "The host refused the review. Your draft is still here to try again.")
    if done {
      setDrafts(drafts.filter { draft in !sent.contains { $0.id == draft.id } })
      WebToasts.show(.success, verdict == "request-changes" ? "Changes requested" : "Review submitted")
    }
    return done
  }

  /// What the toasts say of each action, done and refused, and when the host gives no reason.
  private static let words: [String: (done: String, failed: String, hint: String)] = {
    let access = "The host refused it. Check that you have write access"
    return [
      "merge": ("Merge requested", "Could not merge this pull request", refusedMerge),
      "ready": ("Marked ready for review", "Could not mark this ready for review", "\(access) to this repository."),
      "draft": ("Converted to draft", "Could not convert this to a draft", "\(access) to this repository."),
      "close": ("Pull request closed", "Could not close this pull request", "\(access), or that you opened it."),
      "reopen": ("Pull request reopened", "Could not reopen this pull request", "\(access), and that the branch still exists."),
      "update-branch": (
        "Branch updated with the base branch", "Could not update this branch",
        "\(access) to the branch (a fork branch also needs its author to allow edits from maintainers), and that it does not conflict with the base."
      ),
      "enable-auto-merge": (
        "Auto-merge enabled", "Could not turn on auto-merge",
        "The host refused it. Check that this repository allows auto-merge, that you have write access, and that there is something left for it to wait on."
      ),
      "disable-auto-merge": (
        "Auto-merge disabled", "Could not turn off auto-merge", "\(access), and that the merge has not already happened."
      ),
      "revert": (
        "Revert pull request opened", "Could not open a revert pull request",
        "\(access) and that this pull request was merged on the host."
      ),
      "delete-branch": (
        "Branch deleted", "Could not delete this branch",
        "\(access) to the source repository and that the branch has not moved since this page loaded."
      ),
      "approve-workflows": (
        "Workflows approved", "Could not approve workflows",
        "The host refused it. Check that you have Actions write access and that these workflow runs are still awaiting approval."
      ),
    ]
  }()
  private static let refusedMerge =
    "The host refused the merge. Check that you have write access, that the checks it requires have passed, and that the branch is not conflicting."

  @discardableResult func run(_ action: String, updateMethod: String? = nil) async -> Bool {
    let merging = action == "merge" || action == "enable-auto-merge"
    let method = merging ? mergeMethod : nil
    guard let words = Self.words[action] else { return false }
    let done = await mutate(
      "runAction", ref.action(action, mergeMethod: method, updateMethod: updateMethod, head: merging ? shownHead : nil), as: action,
      failure: words.failed,
      hint: updateMethod == "rebase"
        ? "The host refused it. A rebase stops at the first commit that does not apply cleanly; updating with a merge commit may still work."
        : words.hint)
    if done {
      WebToasts.show(.success, words.done)
      if let method { UserDefaults.standard.set(method, forKey: "pullRequestMergeMethod") }
    }
    return done
  }

  enum StackAction: String { case merge, autoMerge = "enable-auto-merge", rebase = "update-branch" }

  /// Acts on this layer and the open ones below it, or rebases every layer.
  func run(stack action: StackAction) async {
    guard let stack, pending == nil, canWrite else { return }
    let payload: JSON
    switch action {
    case .merge, .autoMerge:
      payload = ref.action(
        action.rawValue, mergeMethod: mergeMethod, head: shownHead, stack: (stack.number, stack.mergeScope(ref.number).heads))
    case .rebase:
      guard let rebase = stack.rebase else { return }
      payload = ref.layer(rebase.target).action("update-branch", updateMethod: "rebase", stack: (stack.number, rebase.heads))
    }
    pending = action.rawValue
    let host = PullRequestLook.hostName(detail?["provider"]?.string) ?? "The host"
    let (busy, done, failed, note): (String, String, String, String?) =
      switch action {
      case .merge:
        ("Merging stack...", "Stack merge request completed", "Could not merge the stack", "\(host) merged the stack or added it to its merge queue.")
      case .autoMerge:
        ("Enabling stack auto-merge...", "Stack auto-merge enabled", "Could not enable stack auto-merge",
          "\(host) merges the stack through #\(ref.number) once its requirements are met.")
      case .rebase: ("Rebasing stack...", "Stack rebased", "Could not rebase the stack", nil)
      }
    let toast = WebToasts.show(.loading, busy, timeout: nil)
    do {
      _ = try await connection.pullRequests("runAction", payload)
      WebToasts.update(toast, .success, done, description: note)
    } catch {
      WebToasts.update(toast, .error, failed,
        description: Self.message(
          error,
          hint: action == .rebase
            ? "The host refused the rebase. A rebase stops at the first commit that does not apply cleanly." : Self.refusedMerge))
    }
    pending = nil
    await load()
  }

  func cancelStackAutoMerge() async {
    guard let stack else { return }
    await mutate(
      "runAction", ref.action("disable-auto-merge", stack: (stack.number, [])), as: "disable-auto-merge",
      failure: "Could not cancel stack auto-merge", hint: "The host refused to cancel auto-merge. Refresh and try again.")
  }

  func react(_ content: String, subject: String?, reacted: Bool) async -> Bool {
    do {
      _ = try await connection.pullRequests("setReaction", ref.reaction(content, subject: subject, reacted: reacted))
      await loadActivity()
      return true
    } catch {
      WebToasts.show(.error, "The reaction could not be saved")
      return false
    }
  }

  /// Spends a model turn on the server's account, so only on request.
  func generateGuide() async {
    guard pending == nil else { return }
    pending = "guide"
    defer { pending = nil }
    do {
      guide = try await connection.pullRequests("generateReviewGuide", .object(ref.payload))
      watchGuide()
    } catch {
      WebToasts.show(.error, "Could not start a review guide",
        description: Self.message(error, hint: "Check the review guide model in Settings → Source control & issues."))
    }
  }

  /// Set while the Guide tab is on screen, where a finished run shows by itself.
  @ObservationIgnored var showsGuide = false
  private static var guideWatches: [PullRequestRef: Task<Void, Never>] = [:]

  /// Reads a running guide until it is done and says so, also after its tab was left (PullRequestGuideRunCoordinator.tsx).
  private func watchGuide() {
    guard guide?["run"]?["_tag"]?.string == "Running" else { return }
    Self.guideWatches[ref]?.cancel()
    Self.guideWatches[ref] = Task {
      for _ in 0..<720 {
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled else { return }
        guard let next = try? await connection.pullRequests("reviewGuide", .object(ref.payload)), !Task.isCancelled else { continue }
        if guide != next { guide = next }
        if next["run"]?["_tag"]?.string == "Running" { continue }
        announceGuide()
        break
      }
      Self.guideWatches[ref] = nil
    }
  }

  private func announceGuide() {
    guard !(showsGuide && NSApp.isActive) else { return }
    let failure = guide?["run"]?["_tag"]?.string == "Failed" ? guide?["run"]?["detail"]?.string ?? "" : nil
    let title = detail?["title"]?.string ?? "\(ref.repository) #\(ref.number)"
    let ref = ref
    WebToasts.show(
      failure == nil ? .success : .error, failure == nil ? "Review guide ready" : "Review guide failed",
      description: failure.map { "\(title): \($0)" } ?? title,
      actions: [
        .init("Open guide") {
          PullRequestsPresenter.shared.start = .guide
          NotificationCenter.default.post(name: .showPullRequests, object: ref)
        }
      ])
  }

  func setDrafts(_ drafts: [ReviewCommentDraft]) {
    self.drafts = drafts
    PullRequestDrafts.update(ref) { $0.comments = drafts }
  }

  static func message(_ error: Error, hint: String = "Try again.") -> String {
    if case RpcError.failure(let cause) = error,
      let message = cause.array?.first?["error"]?["message"]?.string ?? cause["message"]?.string
    {
      return PullRequestRules.failure(message, hint: hint)
    }
    return "\(error)"
  }
}

/// Unsent review comments and text, kept per pull request across restarts.
struct PullRequestDrafts: Codable {
  var comments: [ReviewCommentDraft] = []
  var summary = ""
  var comment = ""

  private static let key = "pullRequestReviewDrafts"

  private static func all() -> [String: PullRequestDrafts] {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: PullRequestDrafts].self, from: $0) } ?? [:]
  }

  static func read(_ ref: PullRequestRef) -> PullRequestDrafts { all()[ref.storageKey] ?? PullRequestDrafts() }

  static func update(_ ref: PullRequestRef, _ change: (inout PullRequestDrafts) -> Void) {
    var all = all()
    var drafts = all[ref.storageKey] ?? PullRequestDrafts()
    change(&drafts)
    let empty = drafts.comments.isEmpty && drafts.summary.isEmpty && drafts.comment.isEmpty
    all[ref.storageKey] = empty ? nil : drafts
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key)
  }
}
