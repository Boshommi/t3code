import SwiftUI
import T3Core

enum PullRequestLabels {
  static let approvalNote = "Without write access, your approval is visible but doesn't count toward required reviews."

  static func merge(_ method: String) -> String {
    ["merge": "Merge", "squash": "Squash and merge", "rebase": "Rebase and merge", "fast-forward": "Fast-forward merge"][method] ?? method.capitalized
  }

  static func autoMerge(_ method: String?) -> String {
    switch method {
    case "squash": "Auto-merge (squash and merge)"
    case "rebase": "Auto-merge (rebase and merge)"
    case "merge": "Auto-merge (merge)"
    case "fast-forward": "Auto-merge (fast-forward merge)"
    default: "Auto-merge"
    }
  }

  static func queue(_ entry: JSON) -> String {
    let state = ["queued": "waiting", "mergeable": "ready to merge", "unmergeable": "cannot merge", "locked": "locked"][entry["state"]?.string ?? ""]
    return "Queued (#\(entry["position"]?.int ?? 0), \(state ?? "awaiting checks"))"
  }
}

/// A button that asks once more in its own place, for three seconds (useInlineActionConfirm.ts).
/// It keeps the width of its first words, so the second click lands on it.
struct PullRequestConfirmButton: View {
  let title: String
  let confirm: String
  var icon: Lucide?
  var variant = WebButtonVariant.default
  /// The words while the action runs.
  var busy: String?
  var showsTitle = true
  /// A second line of the tooltip.
  var note: String?
  let action: () -> Void
  @State private var armed = false

  var body: some View {
    let words = busy ?? (armed ? confirm : title)
    Button {
      if armed { action() }
      armed.toggle()
    } label: {
      HStack(spacing: Zoom.px(6)) {
        if let icon { Icon(armed && variant == .default ? .check : icon, size: 14).webIconInset() }
        if showsTitle {
          ZStack {
            Text(title).hidden()
            Text(words)
          }
          .textStyle(.xs, .medium)
        }
      }
    }
    .buttonStyle(.web(variant, size: .xs))
    .webTooltip(note.map { "\(words)\n\($0)" } ?? words, side: .bottom, describes: note != nil)
    .accessibilityLabel(words)
    .task(id: armed) {
      guard armed else { return }
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { armed = false }
    }
  }
}

/// The controls at the right of the header (PullRequestDetailActions.tsx, PullRequestActionsMenu.tsx).
struct PullRequestActionBar: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  /// The header's width; narrow ones drop the words beside the icons.
  let width: CGFloat
  let openLayer: (Int) -> Void
  let finishReview: () -> Void
  let writeGuide: () -> Void
  /// Set by the first click on a menu row that asks once more.
  @State private var armed: String?
  @State private var linking = false

  private var roomy: Bool { width >= Zoom.px(480) }

  var body: some View {
    if let detail = model.detail {
      HStack(spacing: Zoom.px(4)) {
        if detail["visibility"]?.string == "private" { mark("Private", .lock, variant: .outline, muted: true) }
        if !model.linkedThreads.isEmpty { linkedThreads }
        if model.stack == nil, model.stackError != nil, model.actsOnStacks {
          WebButton("Retry stack lookup", variant: .ghost, size: .xs) { Task { await model.load() } }
        }
        if let stack = model.stack {
          PullRequestStackMenu(model: model, stack: stack, open: openLayer)
        }
        approve(detail)
        primary(detail)
        if handoffs.app != nil { checkOut(detail) }
        more(detail)
      }
      .fixedSize()
      .webDialog(isPresented: $linking, width: 448) { PullRequestThreadPicker(model: model, app: handoffs.app) }
      .task(id: armed) {
        guard armed != nil else { return }
        try? await Task.sleep(for: .seconds(3))
        if !Task.isCancelled { armed = nil }
      }
    }
  }

  private var linkedThreads: some View {
    let count = model.linkedThreads.count
    return WebMenu(align: .end) {
      WebMenuSection("Linked threads") {
        for thread in model.linkedThreads {
          WebMenuItem(thread["title"]?.string ?? "Thread", icon: .messageSquare) {
            if let id = thread.id { handoffs.app?.onActivate?(); handoffs.app?.open(threadId: id) }
          }
        }
      }
    } label: {
      WebButtonLabel(title: "\(count)", icon: .messageSquare, variant: .ghost, size: .xs)
    }
    .buttonStyle(.web(.ghost, size: .xs))
    .webTooltip("Linked from \(count) thread\(count == 1 ? "" : "s")", side: .bottom)
  }

  /// A `Badge size="control"` that only says something.
  private func mark(_ title: String, _ icon: Lucide, variant: WebBadge.Variant, muted: Bool = false, color: Color? = nil, tip: String? = nil) -> some View {
    let tint = color ?? (muted ? Theme.mutedForeground : variant == .info ? Theme.infoForeground : Theme.foreground)
    return HStack(spacing: Zoom.px(4)) {
      Icon(icon, size: 14).foregroundStyle(tint)
      if roomy || muted || color != nil { Text(title).textStyle(.xs, .medium).foregroundStyle(tint) }
    }
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(24))
    .background(variant == .info ? Theme.info.opacity(0.12) : Theme.input.opacity(0.2), in: rounded(Theme.Radius.lg))
    .overlay { if variant == .outline { rounded(Theme.Radius.lg).strokeBorder(Theme.input, lineWidth: Theme.borderWidth) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .webTooltip(tip, side: .bottom)
  }

  // MARK: Review

  @ViewBuilder private func approve(_ detail: JSON) -> some View {
    if let own = model.canWrite ? PullRequestRules.viewerReview(detail, model.activity) : nil {
      let advisory = detail["viewerPermissions"]?["approvalAdvisory"]?.bool == true
      let control = PullRequestRules.primaryControl(detail, stackOwnsMerge: model.mergesStack)
      let leads = !advisory && !model.mergesStack && control != "merge" && control != "enable-auto-merge"
      if model.reviewStarted {
        let variant: WebButtonVariant = leads ? .default : .outline
        Button(action: finishReview) {
          WebButtonLabel(title: roomy ? "Finish review" : nil, icon: .messageSquare, variant: variant, size: .xs)
        }
        .buttonStyle(.web(variant, size: .xs))
        .webTooltip("Finish review", side: .bottom, describes: false).accessibilityLabel("Finish review")
      } else if own == "approved" {
        mark("You approved", .check, variant: .outline, tip: "You approved")
      } else {
        PullRequestConfirmButton(
          title: "Approve", confirm: "Confirm approve?", icon: .check, variant: leads ? .default : .outline,
          busy: model.pending == "submitReview" ? "Approving..." : nil, showsTitle: roomy,
          note: advisory ? PullRequestLabels.approvalNote : nil
        ) { Task { await model.review(verdict: "approve", body: "") } }
        .disabled(model.busy)
      }
    }
  }

  // MARK: Merge

  @ViewBuilder private func primary(_ detail: JSON) -> some View {
    let control = PullRequestRules.primaryControl(detail, stackOwnsMerge: model.mergesStack)
    let queue = detail["mergeQueue"] ?? .null
    let label = queue.isNull ? PullRequestLabels.autoMerge(detail["autoMergeMethod"]?.string) : PullRequestLabels.queue(queue)
    if detail["state"]?.string == "open", detail["autoMergeEnabled"]?.bool == true {
      mark(
        label, .gitMerge, variant: .info, tip: "\(label): the host will merge this on its own once its requirements are met")
    }
    switch control {
    case "resolve":
      let busy = handoffs.running == "conflicts"
      Button { handoffs.resolveConflicts(detail) } label: {
        WebButtonLabel(
          title: roomy ? busy ? "Preparing..." : "Resolve conflicts" : nil, icon: .triangleAlert, variant: .destructiveOutline, size: .xs)
      }
      .buttonStyle(.web(.destructiveOutline, size: .xs))
      .disabled(handoffs.running != nil || !handoffs.canCheckOut(detail))
      .webTooltip(busy ? "Preparing..." : "Resolve conflicts", side: .bottom, describes: false)
    case "ready" where model.can("ready"):
      Button { run("ready") } label: { WebButtonLabel(title: roomy ? "Ready for review" : nil, icon: .gitPullRequestArrow, variant: .default, size: .xs) }
        .buttonStyle(.web(.default, size: .xs)).disabled(model.busy)
        .webTooltip("Ready for review", side: .bottom, describes: false)
    case "enable-auto-merge" where model.can("enable-auto-merge"):
      merge("Auto-merge", confirm: "Confirm auto-merge?", busy: "Enabling...", action: "enable-auto-merge", blocked: blocked(false, detail))
    case "merge" where model.can("merge"):
      merge(
        PullRequestLabels.merge(model.mergeMethod), confirm: "Confirm merge?", busy: "Merging...", action: "merge",
        blocked: blocked(true, detail))
    case "merged", "closed":
      let state = PullRequestLook.state(detail)
      mark(state.label, state.icon, variant: .outline, color: state.color)
    default: EmptyView()
    }
  }

  private func merge(_ title: String, confirm: String, busy: String, action: String, blocked: String?) -> some View {
    PullRequestConfirmButton(
      title: title, confirm: confirm, icon: .gitMerge, busy: model.pending == action ? busy : nil, showsTitle: roomy
    ) { run(action) }
    .disabled(model.busy || blocked != nil)
    .webTooltip(blocked, side: .bottom)
  }

  private func blocked(_ now: Bool, _ detail: JSON) -> String? {
    if !model.mergesAlone { return model.stackError == nil ? "Checking stack membership…" : "Couldn't check stack membership" }
    return now && model.blockedByThreads ? "Resolve all threads before merging" : nil
  }

  // MARK: Check out

  private func checkOut(_ detail: JSON) -> some View {
    let busy = handoffs.running?.hasPrefix("checkout") == true
    return WebMenu(align: .end) {
      WebMenuItem(
        "In a separate worktree", icon: .gitBranch, description: "Its own folder and thread. Nothing you have open moves.",
        disabled: !model.canOperate
      ) { handoffs.checkOut(detail, worktree: true) }
      WebMenuItem("In this repository", icon: .folderGit2, description: "Switches the branch you are working in.", disabled: !model.canOperate) {
        handoffs.checkOut(detail, worktree: false)
      }
    } label: {
      WebButtonLabel(
        title: width >= Zoom.px(560) ? busy ? "Checking out..." : "Check out" : nil, icon: .gitBranch, trailingIcon: .chevronDown, size: .xs)
    }
    .buttonStyle(.web(.outline, size: .xs))
    .disabled(handoffs.running != nil || !handoffs.canCheckOut(detail))
    .webTooltip("Check out this pull request", side: .bottom)
    .accessibilityLabel(busy ? "Checking out..." : "Check out")
  }

  // MARK: More

  private func more(_ detail: JSON) -> some View {
    WebMenu(align: .end) { moreItems(detail) } label: {
      if model.refreshing {
        WebRefreshIcon(refreshing: true, size: 14, color: Theme.mutedForeground)
      } else {
        Icon(.ellipsis, size: 16).foregroundStyle(Theme.mutedForeground)
      }
    }
    .buttonStyle(.web(.ghostMuted, size: .iconXs))
    .accessibilityLabel(model.refreshing ? "Refreshing pull request" : "More pull request actions")
    .webTooltip(model.refreshing ? "Refreshing pull request" : "More pull request actions", side: .bottom, describes: false)
  }

  @WebMenuBuilder private func moreItems(_ detail: JSON) -> [WebMenuEntry] {
    let open = detail["state"]?.string == "open"
    let control = PullRequestRules.primaryControl(detail, stackOwnsMerge: model.mergesStack)
    let queued = !(detail["mergeQueue"] ?? .null).isNull
    let armedAuto = open && detail["autoMergeEnabled"]?.bool == true
    if handoffs.app != nil { WebMenuItem("Link to thread", icon: .link) { linking = true } }
    WebMenuItem("Refresh", icon: .refreshCw, disabled: model.refreshing) { Task { await model.refresh() } }
    if handoffs.app != nil {
      WebMenuItem(
        "Ask a question", icon: .messageCircleQuestion, description: "Opens a thread that knows which pull request you mean.",
        disabled: handoffs.running != nil
      ) { handoffs.ask(detail) }
      WebMenuItem(
        "Explain this PR", icon: .bookOpen, description: "A walk through the diff and what to read closely.", disabled: handoffs.running != nil
      ) { handoffs.explain(detail) }
      WebMenuItem(
        handoffs.running == "findings" ? "Preparing..." : "Fix findings in a thread", icon: .hammer,
        disabled: handoffs.running != nil || !handoffs.canCheckOut(detail) || model.activity == nil
      ) { handoffs.fixFindings(detail, model.activity ?? .null) }
    }
    if model.canOperate {
      WebMenuItem(
        model.writingGuide ? "Writing guide..." : model.guide?["guide"]?.isNull == false ? "Rewrite guide" : "Write guide",
        icon: .scrollText, disabled: model.writingGuide) { writeGuide() }
    }
    WebMenuDivider()
    if model.canEditMaintainerEdits {
      let on = detail["maintainerCanModify"]?.bool == true
      [
        WebMenuEntry(
          title: "Allow edits from maintainers",
          description: "Maintainers can push to this branch. If your fork has workflows, this can also give access to its secrets.",
          disabled: model.busy, mark: .check(on), staysOpen: true
        ) {
          Task { await model.mutate("update", model.ref.update(maintainerCanModify: !on), failure: "Could not save maintainer access", hint: "Try again.") }
        }
      ]
      WebMenuDivider()
    }
    if open {
      let draft = detail["isDraft"]?.bool == true
      if model.can(draft ? "ready" : "draft"), !(draft && control == "ready") {
        WebMenuItem(draft ? "Ready for review" : "Convert to draft", icon: draft ? .gitPullRequestArrow : .gitPullRequestDraft, disabled: model.busy) {
          run(draft ? "ready" : "draft")
        }
      }
      if !queued, model.mergesAlone, control == "enable-auto-merge" || control == "auto-merge-armed", !model.blockedByThreads, model.can("merge") {
        asking("merge", "Merge now", "Confirm merge?", .gitMerge)
      }
      if model.mergesAlone {
        if armedAuto, model.can("disable-auto-merge") {
          WebMenuItem(queued ? "Remove from queue" : "Disable auto-merge", icon: .gitMerge, disabled: model.busy) { run("disable-auto-merge") }
        } else if control != "enable-auto-merge", model.can("enable-auto-merge") {
          asking("enable-auto-merge", "Enable auto-merge", "Confirm auto-merge?", .gitMerge)
        }
      }
      if !queued, model.can("merge"), model.mergeMethods.count > 1 {
        WebMenuDivider()
        WebMenuPicker(
          selection: Binding { model.mergeMethod } set: { model.mergeMethodChoice = $0 },
          options: model.mergeMethods.map { WebOption($0, PullRequestLabels.merge($0), icon: .gitMerge) })
      }
      WebMenuDivider()
    }
    let url = detail["url"]?.string ?? ""
    WebMenuItem(PullRequestLook.openOnHost(detail["provider"]?.string), icon: .arrowUpRight) { PullRequestLook.open(url) }
    WebMenuItem("Copy link", icon: .link, shortcut: Shortcuts.shared.label("thread.copyReference")) { copyToPasteboard(url) }
    WebMenuItem("Copy PR number", icon: .copy, shortcut: Shortcuts.shared.label("pullRequest.copyNumber")) {
      copyToPasteboard("#\(model.ref.number)")
    }
    WebMenuDivider()
    if model.can("close") {
      asking("close", "Close pull request", "Confirm close?", .gitPullRequestClosed, destructive: true)
    } else if model.can("reopen") {
      WebMenuItem("Reopen pull request", icon: .gitPullRequestArrow, disabled: model.busy) { run("reopen") }
    } else if model.can("revert") {
      asking("revert", "Revert changes", "Confirm revert?", .rotateCcw, destructive: armed == "revert")
    }
    if model.can("delete-branch") {
      let branch = detail["headBranch"]?.string ?? ""
      WebMenuDivider()
      WebMenuItem("Delete branch", icon: .trash2, description: branch, role: .destructive, disabled: model.busy) {
        let repository = detail["headRepositoryNameWithOwner"]?.string ?? model.ref.repository
        Task {
          let message = "Delete branch \(branch)?\nThis deletes \(branch) from \(repository). Local branches and worktrees are not changed."
          if await WebConfirm.ask(message, variant: .destructive) { run("delete-branch") }
        }
      }
    }
  }

  /// A menu row whose first click asks and whose second one acts.
  private func asking(_ action: String, _ title: String, _ confirm: String, _ icon: Lucide, destructive: Bool = false) -> [WebMenuEntry] {
    let asks = armed != action
    return [
      WebMenuEntry(
        title: asks ? title : confirm, icon: icon, destructive: destructive, disabled: model.busy, staysOpen: asks
      ) {
        armed = asks ? action : nil
        if !asks { run(action) }
      }
    ]
  }

  private func run(_ action: String) { Task { await model.run(action) } }
}

/// PullRequestStackMenu.tsx: this layer's place, the layers, and what can be done to them together.
private struct PullRequestStackMenu: View {
  let model: PullRequestModel
  let stack: PullRequestStack
  let open: (Int) -> Void
  @State private var asking: PullRequestModel.StackAction?

  var body: some View {
    let detail = model.detail ?? .null
    let position = (stack.layers.firstIndex { $0.number == model.ref.number } ?? -1) + 1
    let scope = stack.mergeScope(model.ref.number)
    let queued = !(detail["mergeQueue"] ?? .null).isNull
    let auto = model.actsOnStacks && detail["capabilities"]?["stackAutoMerge"]?.bool == true
    let armed = !queued && auto && detail["autoMergeEnabled"]?.bool == true
    let canMerge = !queued && model.actsOnStacks && model.can("merge")
    let canAuto = !queued && auto && model.can("enable-auto-merge")
    let canRebase = model.actsOnStacks && model.canWrite && detail["viewerPermissions"]?["stackRebase"]?.bool == true
    let unavailable = model.busy || model.stackPending || scope.blocker != nil
    let checks = PullRequestRules.checksState(detail["checks"]?.array ?? [])
    let leadsAuto = canAuto && checks != nil && checks != "passing"
    WebMenu(align: .start) {
      PullRequestStackItems.layers(stack, current: model.ref.number, open: open)
      if canMerge || canRebase || canAuto || armed {
        WebMenuDivider()
        if canMerge, !armed {
          WebMenuItem("Merge stack (\(scope.layers.count))", icon: .gitMerge, disabled: unavailable) { asking = .merge }
        }
        if canAuto, !armed {
          WebMenuItem("Auto-merge stack (\(scope.layers.count))", icon: .clock, disabled: unavailable) { asking = .autoMerge }
        }
        if armed, model.can("disable-auto-merge") {
          WebMenuItem("Cancel stack auto-merge", icon: .x, disabled: model.busy) { Task { await model.cancelStackAutoMerge() } }
        }
        if canRebase {
          WebMenuItem("Rebase stack", icon: .refreshCw, disabled: model.busy || stack.rebase == nil) { asking = .rebase }
        }
        if ["draft-layers", "closed-layers"].contains(scope.blocker) {
          WebMenuLabel("Every layer being merged must be open and ready for review.")
        }
      }
    } label: {
      WebButtonLabel(title: "\(position)/\(stack.layers.count)", icon: .layers, variant: .ghost, size: .xs)
    }
    .buttonStyle(.web(.ghost, size: .xs))
    .accessibilityLabel("Stack \(stack.number), layer \(position) of \(stack.layers.count)")
    .webTooltip("View stack #\(stack.number), layer \(position) of \(stack.layers.count)", side: .bottom, describes: false)
    .webDialog(item: $asking, width: 448) { action in
      PullRequestStackDialog(model: model, stack: stack, action: action)
    }
    if leadsAuto || canMerge, !armed, detail["state"]?.string == "open" {
      let count = scope.layers.count
      WebButton(leadsAuto ? "Auto-merge stack" : "Merge stack", icon: leadsAuto ? .clock : .gitMerge, size: .xs) {
        asking = leadsAuto ? .autoMerge : .merge
      }
      .disabled(unavailable)
      .webTooltip(
        model.stackPending
          ? "Checking the stack with the host…"
          : "Merge stack through #\(model.ref.number) into \(stack.base) (\(count) pull request\(count == 1 ? "" : "s"))", side: .bottom)
    }
  }
}

private struct PullRequestStackDialog: View {
  let model: PullRequestModel
  let stack: PullRequestStack
  let action: PullRequestModel.StackAction
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let layers = action == .rebase ? stack.layers.filter { $0.state != "merged" } : stack.mergeScope(model.ref.number).layers
    let host = PullRequestLook.hostName(model.detail?["provider"]?.string) ?? "The host"
    let scope = "Merge #\(model.ref.number) and its unmerged layers below into \(stack.base) using \(model.mergeMethod)"
    let noun = "\(layers.count) pull request\(layers.count == 1 ? "" : "s")?"
    let (title, text, verb): (String, String, String) =
      switch action {
      case .merge:
        ("Merge \(noun)",
          "\(scope). \(host) checks their rules before merging or queueing them and rebases the remaining stack after merging.", "Merge stack")
      case .autoMerge:
        ("Auto-merge \(noun)", "\(scope) once every one of them meets the requirements on \(host). This may happen immediately.",
          "Enable auto-merge")
      case .rebase:
        ("Rebase \(noun)",
          "Rebase the remote branches from bottom to top onto \(stack.base). This rewrites branch history and may restart checks. If a layer fails, earlier updates remain.",
          "Rebase stack")
      }
    WebDialog(title, description: text) {
      VStack(spacing: Zoom.px(4)) {
        ForEach(layers) { layer in
          let mark = PullRequestLook.state(layer.state, draft: layer.isDraft)
          HStack(spacing: Zoom.px(8)) {
            Icon(mark.icon).foregroundStyle(mark.color)
            Text(layer.title ?? layer.headBranch).lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: "#\(layer.number)").foregroundStyle(Theme.mutedForeground)
          }
          .textStyle(.sm)
          .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
          .background(Theme.muted.opacity(0.5), in: rounded(Theme.Radius.md))
        }
      }
    } footer: {
      WebDialogClose()
      WebDialogAction(verb) {
        dismiss()
        Task { await model.run(stack: action) }
      }
    }
  }
}

/// The dialog behind "Link to thread" (ThreadLinkPicker): this environment's threads, searched by title.
private struct PullRequestThreadPicker: View {
  let model: PullRequestModel
  let app: AppModel?
  @State private var query = ""
  @State private var busy = false
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let needle = query.trimmingCharacters(in: .whitespaces)
    let threads = (app?.snapshot?["threads"]?.array ?? []).compactMap { thread -> (thread: JSON, project: String)? in
      let project = thread["projectId"]?.string.flatMap { app?.project($0)?["title"]?.string } ?? ""
      guard (thread["archivedAt"] ?? .null).isNull, thread["lineage"]?["relationshipToParent"]?.string != "subagent",
        needle.isEmpty || "\(thread["title"]?.string ?? "") \(project)".localizedStandardContains(needle)
      else { return nil }
      return (thread, project)
    }.sorted { ($0.thread["updatedAt"]?.string ?? "") > ($1.thread["updatedAt"]?.string ?? "") }.prefix(50)
    WebDialog(nil, showsClose: false) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        WebInput("Search threads or projects...", text: $query, icon: .search)
        if threads.isEmpty {
          Text("No active threads found.").textStyle(.sm).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity)
            .padding(.vertical, Zoom.px(24))
        }
        PullRequestCappedScroll(maxHeight: 320) {
          VStack(spacing: 0) { ForEach(Array(threads), id: \.thread.id) { entry in row(entry.thread, entry.project) } }
        }
      }
    }
  }

  private func row(_ thread: JSON, _ project: String) -> some View {
    let linked = (thread["pullRequests"]?.array ?? []).contains { $0["url"]?.string == model.detail?["url"]?.string }
    let title = thread["title"]?.string ?? ""
    return Button { link(thread) } label: {
      HStack(spacing: Zoom.px(8)) {
        Icon(.messageSquare, size: 16).foregroundStyle(Theme.mutedForeground)
        VStack(alignment: .leading, spacing: 0) {
          Text(title.isEmpty ? "Untitled thread" : title).textStyle(.sm).lineLimit(1)
          if !project.isEmpty { Text(project).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
        }
        Spacer(minLength: Zoom.px(8))
        if linked {
          HStack(spacing: Zoom.px(4)) {
            Icon(.check, size: 14)
            Text("Linked").textStyle(.xs)
          }
          .foregroundStyle(Theme.mutedForeground)
        }
      }
      .padding(.vertical, Zoom.px(6))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(.web(.ghost, size: .multiline, fill: true))
    .disabled(linked || busy)
  }

  private func link(_ thread: JSON) {
    guard let id = thread.id, let url = model.detail?["url"]?.string, let command = ThreadCommands.linkPullRequest(threadId: id, url: url)
    else { return }
    busy = true
    Task {
      do {
        _ = try await model.connection.call(
          "orchestration.dispatchCommand",
          payload: .object(command.merging(["commandId": .string(UUID().uuidString.lowercased())]) { _, new in new }))
        dismiss()
        await model.load()
      } catch {
        WebToasts.show(.error, "Could not link the pull request", description: PullRequestModel.message(error))
      }
      busy = false
    }
  }
}
