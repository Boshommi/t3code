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
  private(set) var files: [ReviewDiffFile]?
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
  /// Marks not yet confirmed by a fresh read.
  private var viewedChoices: [String: Bool] = [:]
  private(set) var stack: PullRequestStack?
  private(set) var stackPending = false
  private(set) var stackError: String?
  private(set) var error: String?
  /// The write in flight, by its RPC or action name.
  private(set) var pending: String?
  private var session: JSON?
  private(set) var defaultMergeMethod: String?
  var mergeMethodChoice: String?
  /// Line comments held back until the review is submitted.
  private(set) var drafts: [ReviewCommentDraft]
  /// Reads no more than the thread details card's row shows.
  @ObservationIgnored var detailOnly = false

  init(ref: PullRequestRef, connection: RpcConnection, environment: JSON) {
    self.ref = ref
    self.connection = connection
    self.environment = environment
    drafts = PullRequestDrafts.read(ref).comments
  }

  var busy: Bool { pending != nil }

  // MARK: Reading

  func load() async {
    let payload = JSON.object(ref.payload)
    async let detail = connection.call("pullRequests.detail", payload: payload)
    async let activity = detailOnly ? nil : try? connection.call("pullRequests.activity", payload: payload)
    async let guide = detailOnly ? nil : try? connection.call("pullRequests.reviewGuide", payload: payload)
    if session == nil {
      session = try? await connection.get("/api/auth/session")
      if let settings = try? await connection.call("server.getSettings", payload: [:]) {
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
    if let activity = await activity { self.activity = activity }
    if let guide = await guide { self.guide = guide }
    if detailOnly { return }
    async let stack: Void = loadStack()
    async let viewed: Void = loadViewed()
    _ = await (stack, viewed)
  }

  /// Reads the host again instead of the server's cache.
  func refresh() async {
    _ = try? await connection.call("pullRequests.invalidate", payload: ref.invalidate)
    await load()
  }

  /// Reloads when the server says this pull request changed, while the calling task runs.
  func follow() async {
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

  private func loadStack() async {
    guard detail?["capabilities"]?["stacks"]?.bool == true else {
      stack = nil
      return
    }
    stackPending = true
    defer { stackPending = false }
    do {
      stack = PullRequestStack(try await connection.call("pullRequests.stack", payload: .object(ref.payload)))
      stackError = nil
    } catch {
      stackError = Self.message(error)
    }
  }

  private func loadViewed() async {
    guard tracksViewed else { return }
    guard let result = try? await connection.call("pullRequests.filesViewed", payload: .object(ref.payload)) else { return }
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
        let slice = try await connection.post("/api/pull-requests/diff", body: ref.diff(cursor: cursor, commit: commit))
        let text = slice["patch"]?.string ?? ""
        patch += text.utf8.last == 0x0A || text.isEmpty ? text : text + "\n"
        truncated = truncated || slice["truncated"]?.bool == true
        missing += (slice["omittedFileStats"]?.array ?? []).compactMap { $0["path"]?.string }
        readable = readable || slice["withheldFilesReadable"]?.bool == true
        cursor = slice["nextCursor"]?.string
        if cursor == nil { break }
      }
      let files = await ReviewDiffFile.parsed(patch)
      guard commit == self.commit, !Task.isCancelled else { return }
      self.files = files
      diffTruncated = truncated || cursor != nil
      withheld = missing.filter { path in !files.contains { $0.path == path && !$0.rows.isEmpty } }
      withheldReadable = readable && environment["withheldFileDiff"]?.bool == true
    } catch {
      guard !Task.isCancelled else { return }
      self.error = Self.message(error)
      files = files ?? []
    }
  }

  func show(commit: String?) {
    self.commit = commit
    files = nil
  }

  /// One file the host left out of the whole diff for its size.
  func loadWithheld(_ path: String) async {
    do {
      let slice = try await connection.post("/api/pull-requests/diff", body: ref.diff(commit: commit, path: path))
      let loaded = await ReviewDiffFile.parsed(slice["patch"]?.string ?? "")
      withheld.removeAll { $0 == path }
      files = (files ?? []).filter { file in !loaded.contains { $0.path == file.path } } + loaded
    } catch {
      self.error = Self.message(error)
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
  var canReply: Bool { allowed(PullRequestRules.canReply) }
  var canEditMaintainerEdits: Bool { allowed(PullRequestRules.canEditMaintainerEdits) }
  func canResolve(_ thread: JSON) -> Bool { allowed { PullRequestRules.canResolve(thread, $0) } }
  func canEdit(_ comment: JSON) -> Bool { allowed { PullRequestRules.canEdit(comment, $0) } }
  func canReact(_ kind: String?) -> Bool { allowed { PullRequestRules.canReact($0, commentKind: kind) } }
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

  var threads: [JSON] {
    (activity?["reviewThreads"]?.array ?? []) + (activity?["overviewThreads"]?.array ?? [])
  }

  // MARK: Viewed files

  var tracksViewed: Bool { detail?["capabilities"]?["viewedFiles"]?.bool == true }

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
        _ = try await connection.call("pullRequests.setFilesViewed", payload: ref.setFilesViewed(marks, viewed: viewed))
      } catch {
        for (path, choice) in previous where viewedChoices[path] == viewed { viewedChoices[path] = choice }
        self.error = "The viewed state could not be saved. " + Self.message(error)
      }
    }
  }

  // MARK: Writing

  /// Sends one write, then reads the pull request again. False when the host refused.
  @discardableResult func mutate(_ method: String, _ payload: JSON, as name: String? = nil, reload: Bool = true) async -> Bool {
    guard canWrite, pending == nil else { return false }
    pending = name ?? method
    do {
      _ = try await connection.call(method, payload: payload)
      error = nil
      pending = nil
      if reload { await load() }
      return true
    } catch {
      self.error = Self.message(error)
      pending = nil
      return false
    }
  }

  func comment(_ body: String) async -> Bool { await mutate("pullRequests.comment", ref.comment(body)) }

  /// A review with every held line comment. A comment added while it was sent stays a draft.
  func review(verdict: String, body: String) async -> Bool {
    let sent = drafts
    let done = await mutate(
      "pullRequests.submitReview", ref.review(verdict: verdict, body: body, comments: sent, head: shownHead))
    if done { setDrafts(drafts.filter { draft in !sent.contains { $0.id == draft.id } }) }
    return done
  }

  /// `stack` acts on this layer and the open ones below it.
  @discardableResult func run(_ action: String, updateMethod: String? = nil, stack: Bool = false) async -> Bool {
    let merging = action == "merge" || action == "enable-auto-merge"
    let method = merging ? mergeMethod : nil
    var scope: (number: Int, heads: [PullRequestStack.Head])?
    if stack, let stack = self.stack {
      scope = (stack.number, merging ? stack.mergeScope(ref.number).heads : [])
    }
    let done = await mutate(
      "pullRequests.runAction",
      ref.action(action, mergeMethod: method, updateMethod: updateMethod, head: merging ? shownHead : nil, stack: scope), as: action)
    if done, let method { UserDefaults.standard.set(method, forKey: "pullRequestMergeMethod") }
    return done
  }

  func rebaseStack() async {
    guard let stack, let rebase = stack.rebase else { return }
    await mutate(
      "pullRequests.runAction",
      ref.layer(rebase.target).action("update-branch", updateMethod: "rebase", stack: (stack.number, rebase.heads)),
      as: "rebase-stack")
  }

  func react(_ content: String, subject: String?, reacted: Bool) async -> Bool {
    do {
      _ = try await connection.call(
        "pullRequests.setReaction", payload: ref.reaction(content, subject: subject, reacted: reacted))
      if let activity = try? await connection.call("pullRequests.activity", payload: .object(ref.payload)) { self.activity = activity }
      return true
    } catch {
      self.error = Self.message(error)
      return false
    }
  }

  /// Spends a model turn on the server's account, so only on request.
  func generateGuide() async {
    guard pending == nil else { return }
    pending = "guide"
    defer { pending = nil }
    do {
      guide = try await connection.call("pullRequests.generateReviewGuide", payload: .object(ref.payload))
    } catch {
      self.error = Self.message(error)
    }
  }

  func dismissError() { error = nil }
  func report(_ error: Error) { self.error = Self.message(error) }

  func setDrafts(_ drafts: [ReviewCommentDraft]) {
    self.drafts = drafts
    PullRequestDrafts.update(ref) { $0.comments = drafts }
  }

  static func message(_ error: Error) -> String {
    if case RpcError.failure(let cause) = error,
      let message = cause.array?.first?["error"]?["message"]?.string ?? cause["message"]?.string
    {
      return PullRequestRules.failure(message)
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
