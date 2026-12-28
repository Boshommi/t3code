import AppKit
import SwiftUI
import T3Core
import T3Net

// MARK: - Pull requests

/// ThreadDetailsPrRows.tsx: the current pull request, then the others behind "Show N more".
struct ThreadPullRequestRows: View {
  let thread: ThreadModel
  /// The branch's own pull request, for a thread that links none.
  var branch: PullRequestLink?
  let review: (PullRequestRef) -> Void
  @State private var expanded = false

  var body: some View {
    let links = links
    if let current = links.first {
      row(current)
      if links.count > 1 {
        DetailsMoreButton(expanded: expanded, remaining: links.count - 1) { expanded.toggle() }
        if expanded {
          VStack(spacing: 0) { ForEach(links.dropFirst()) { row($0) } }.detailsGrows()
        }
      }
    }
  }

  /// The current pull request first, then its stack (threadPullRequests.ts).
  private var links: [PullRequestLink] {
    let order = thread.details.pullRequests.compactMap { $0["url"]?.string }
    let links = thread.pullRequestLinks.sorted {
      (order.firstIndex(of: $0.url) ?? order.count) < (order.firstIndex(of: $1.url) ?? order.count)
    }
    return links.isEmpty ? [branch].compactMap { $0 } : links
  }

  private func row(_ link: PullRequestLink) -> some View {
    let raw = thread.details.pullRequests.first { $0["url"]?.string == link.url }
    return PullRequestRow(thread: thread, link: link, linked: raw != nil, watched: raw?["watch"].map { !$0.isNull } ?? false) { open(link) }
      .id(link.id)
  }

  /// openPullRequestLink.ts: in the app's review view unless the setting is off or ⌘ is held;
  /// links the app cannot resolve open in the browser.
  private func open(_ link: PullRequestLink) {
    if ClientSettings.pullRequestLinksOpenInApp, !NSEvent.modifierFlags.contains(.command), let projectId = thread.projectId {
      review(PullRequestRef(projectId: projectId, host: link.host, repository: link.repository, number: link.number))
    } else if let url = URL(string: link.url) {
      NSWorkspace.shared.open(url)
    }
  }
}

/// ThreadDetailsPrRow.tsx.
private struct PullRequestRow: View {
  let thread: ThreadModel
  let link: PullRequestLink
  let linked, watched: Bool
  let open: () -> Void
  @State private var model: PullRequestModel?
  @State private var confirming = false
  @State private var showingChecks = false
  @State private var overWatch = false

  private var detail: JSON? { model?.detail }

  var body: some View {
    let detail = detail
    let checks = detail?["checks"]?.array ?? []
    let conflicting = detail?["state"]?.string == "open" && detail?["mergeability"]?.string == "conflicting"
    let shown = conflicting || detail?["isDraft"]?.bool == true ? nil : PullRequestRules.checksState(checks)
    let action = pendingAction ?? detail.flatMap(PullRequestRules.threadAction)
    let watching = watched && (detail?["state"]?.string ?? link.state ?? "open") == "open"
    Group {
      if let detail, shown != nil || action != nil || watching {
        VStack(alignment: .leading, spacing: 0) {
          title(detail)
          HStack(spacing: Zoom.px(2)) {
            Text(verbatim: "#\(link.number)").monospacedDigit().padding(.trailing, Zoom.px(4))
            if let shown { checksButton(shown, checks) }
            if watching { watch(.icon) }
            Spacer(minLength: 0)
            if let action { button(action, detail) }
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .frame(height: Zoom.px(20)).padding(.leading, Zoom.px(36)).padding(.trailing, Zoom.px(10))
        }
        .padding(.bottom, Zoom.px(6))
      } else if watching {
        DetailsSplit { oneLine(.primary) } secondary: { watch(.secondary) }
      } else {
        oneLine(.row)
      }
    }
    .webContextMenu { menu }
    .task(id: ObjectIdentifier(thread.connection)) {
      guard let projectId = thread.projectId else { return }
      let model = PullRequestModel(
        ref: PullRequestRef(projectId: projectId, host: link.host, repository: link.repository, number: link.number),
        connection: thread.connection, environment: thread.capabilities)
      model.detailOnly = true
      self.model = model
      await model.load()
      await model.follow()
    }
    .webAlert(isPresented: $confirming) {
      WebDialog(
        "Merge \(term.long)?", description: "This merges #\(link.number) using \(method).",
        footer: {
          WebButton("Cancel", variant: .outline, size: .sm) { confirming = false }
          WebButton("Merge", size: .sm) {
            confirming = false
            run("merge")
          }
        })
    }
  }

  private var term: GitActionLogic.Term { .init(provider: detail?["provider"]?.string) }
  private var method: String { model?.mergeMethod ?? "merge" }
  private var pendingAction: String? { model?.pending.flatMap { ["ready", "merge"].contains($0) ? $0 : nil } }

  private func title(_ detail: JSON) -> some View {
    let state = PullRequestTone(detail)
    return Button(action: open) {
      HStack(alignment: .top, spacing: Zoom.px(10)) {
        Icon(state.icon, size: 16).foregroundStyle(state.color).padding(.top, Zoom.px(1))
        Text(detail["title"]?.string ?? link.title).textStyle(.px(13).leading(18), .medium).lineLimit(2).multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, Zoom.px(7))
    }
    .buttonStyle(.details(.title))
    .webTooltip(align: .start, variant: .glass) { PullRequestTooltip(detail: detail, state: state) }
  }

  private func oneLine(_ part: DetailsControlStyle.Part) -> some View {
    let state = detail.map { PullRequestTone($0) } ?? link.state.map { PullRequestTone(["state": .string($0)]) }
    let named = !link.title.isEmpty && !link.title.hasSuffix("#\(link.number)")
    return Button(action: open) {
      DetailsRowLabel(title: "#\(link.number)" + (named ? ": \(link.title)" : "")) {
        Icon(state?.icon ?? .gitPullRequestArrow, size: 16).foregroundStyle(state?.color ?? Theme.mutedForeground)
      } trailing: { EmptyView() }
    }
    .buttonStyle(.details(part))
    .webTooltip("\(term.long.prefix(1).uppercased())\(term.long.dropFirst()) #\(link.number)")
  }

  private func checksButton(_ state: String, _ checks: [JSON]) -> some View {
    Button { showingChecks.toggle() } label: {
      HStack(spacing: Zoom.px(4)) {
        if state == "pending", !checks.contains(where: { $0["status"]?.string == "action-required" }) {
          WebSpinner(size: 14, color: .tw("amber-500"))
        } else {
          CheckGlyph(status: state == "failing" ? "failure" : state == "pending" ? "action-required" : "success")
        }
        if let count = PullRequestRules.checksCount(checks) { Text(count).monospacedDigit().lineLimit(1) }
      }
    }
    .buttonStyle(.details(.checks, state == "failing" ? .destructive : .normal))
    .accessibilityLabel("Open checks: \(PullRequestRules.describe(checks))")
    .webPopover(isPresented: $showingChecks, align: .start, width: 320) { ChecksList(state: state, checks: checks) }
  }

  private func watch(_ part: DetailsControlStyle.Part) -> some View {
    Button {
      Task {
        await thread.dispatch(
          ThreadCommands.watchPullRequest(
            threadId: thread.threadId, host: link.host, repository: link.repository, number: link.number, watching: false))
      }
    } label: {
      Icon(overWatch ? .eyeOff : .eye, size: part == .icon ? 14 : 16).frame(maxWidth: .infinity)
    }
    .buttonStyle(.details(part))
    .onHover { overWatch = $0 }
    .accessibilityLabel("Stop watching #\(link.number)")
    .webTooltip("Watching: the agent wakes when checks finish, someone comments, or the branch conflicts. Click to stop.")
  }

  private func button(_ action: String, _ detail: JSON) -> some View {
    let pending = model?.pending == action
    let blocked = action == "merge" && model?.blockedByThreads == true
    let copy: (label: String, pending: String, tooltip: String) =
      switch action {
      case "resolve": ("Resolve", "Preparing...", "Resolve the conflicts in this thread")
      case "ready": ("Ready", "Marking...", "Mark this \(term.long) as ready for review")
      case "fix": ("Fix", "Fix", "Fix the failing checks in this thread")
      default: ("Merge", "Merging...", "Merge this \(term.long) (\(method))")
      }
    return Button {
      switch action {
      case "resolve": handOff(PullRequestRules.resolveConflictsPrompt(detail))
      case "fix": handOff(PullRequestRules.fixChecksPrompt(detail))
      case "ready": run("ready")
      default: if !blocked { confirming = true }
      }
    } label: {
      Text(pending ? copy.pending : copy.label).fixedSize()
    }
    .buttonStyle(.details(.meta, action == "resolve" || action == "fix" ? .destructive : .primary))
    .opacity(blocked ? 0.64 : 1)
    .disabled(model?.busy == true)
    .webTooltip(blocked ? "Resolve all threads before merging" : copy.tooltip)
  }

  private func handOff(_ prompt: String) {
    NotificationCenter.default.post(name: .composerInsert, object: nil, userInfo: ["threadId": thread.threadId, "text": prompt])
    WebToasts.show(.success, "Added to the composer", description: "The task is in the composer. Read it over, then send.")
  }

  private func run(_ action: String) {
    guard let model else { return }
    Task {
      if await !model.run(action), let error = model.error {
        WebToasts.show(.error, action == "merge" ? "Merge failed" : "Action failed", description: error, stacked: true)
        await model.load()
      }
    }
  }

  @WebMenuBuilder private var menu: [WebMenuEntry] {
    WebMenuItem("Open on \(IssueText.trackerName(detail?["provider"]?.string ?? "github"))", icon: .externalLink) {
      if let url = URL(string: link.url) { NSWorkspace.shared.open(url) }
    }
    WebMenuItem("Copy link", icon: .copy) { NSPasteboard.general.copy(link.url) }
    if linked {
      WebMenuDivider()
      WebMenuItem("Unlink from thread", icon: .unlink2) {
        Task {
          await thread.dispatch(
            ThreadCommands.unlinkPullRequest(
              threadId: thread.threadId, host: link.host, repository: link.repository, number: link.number))
        }
      }
    }
  }
}

extension NSPasteboard {
  func copy(_ text: String) {
    clearContents()
    setString(text, forType: .string)
  }
}

/// pullRequestIcons.tsx `PULL_REQUEST_STATE_PRESENTATION`.
struct PullRequestTone {
  let label: String
  let icon: Lucide
  let color: Color

  static let open = Color.tw("emerald-600", dark: "emerald-300")
  static let merged = Color.tw("violet-600", dark: "violet-300")
  static let draft = Color.tw("zinc-500", dark: "zinc-400")

  init(_ detail: JSON) {
    switch detail["state"]?.string {
    case "merged": (label, icon, color) = ("Merged", .gitMerge, Self.merged)
    case "closed": (label, icon, color) = ("Closed", .gitPullRequestClosed, .tw("red-600", dark: "red-300"))
    case _ where detail["isDraft"]?.bool == true: (label, icon, color) = ("Draft", .gitPullRequestDraft, Self.draft)
    default: (label, icon, color) = ("Open", .gitPullRequestArrow, Self.open)
    }
  }
}

/// `PullRequestCheckStatusIcon`.
private struct CheckGlyph: View {
  let status: String?
  var size: CGFloat = 14

  var body: some View {
    switch status {
    case "pending": WebSpinner(size: size, color: .tw("amber-500"))
    case "action-required": Icon(.circleDot, size: size).foregroundStyle(Color.tw("amber-600", dark: "amber-400"))
    case "success": Icon(.circleCheck, size: size).foregroundStyle(PullRequestTone.open)
    case "failure": Icon(.circleX, size: size).foregroundStyle(Theme.destructive)
    case "cancelled": Icon(.octagonX, size: size).foregroundStyle(Theme.mutedForeground.opacity(0.7))
    case "skipped": Icon(.circleSlash, size: size).foregroundStyle(Theme.mutedForeground.opacity(0.7))
    default: Icon(.circleDashed, size: size).foregroundStyle(Theme.mutedForeground.opacity(0.7))
    }
  }
}

private struct PullRequestTooltip: View {
  let detail: JSON
  let state: PullRequestTone

  var body: some View {
    let checks = detail["checks"]?.array ?? []
    let open = detail["state"]?.string == "open"
    let files = detail["changedFiles"]?.int ?? 0
    let (added, removed) = (detail["additions"]?.int ?? 0, detail["deletions"]?.int ?? 0)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(6)) {
        Text(detail["title"]?.string ?? "").fontWeight(.medium).foregroundStyle(Theme.foreground).lineLimit(1)
        Text(verbatim: "#\(detail["number"]?.int ?? 0)").foregroundStyle(Theme.mutedForeground).fixedSize()
      }
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        line(state.label) { Icon(state.icon, size: 12).foregroundStyle(state.color) }
        line("\(detail["baseBranch"]?.string ?? "") ← \(detail["headBranch"]?.string ?? "")") { Icon(.gitBranch, size: 12) }
        if open, let rollup = PullRequestRules.checksState(checks) {
          line(PullRequestRules.describe(checks)) {
            CheckGlyph(status: rollup == "failing" ? "failure" : rollup == "pending" ? "pending" : "success")
          }
        }
        if detail["isDraft"]?.bool == true, detail["mergeability"]?.string == "conflicting" {
          HStack(alignment: .top, spacing: Zoom.px(8)) {
            Icon(.triangleAlert, size: 12).padding(.top, Zoom.px(2))
            Text("Merge conflicts with \(detail["baseBranch"]?.string ?? "")")
          }
          .foregroundStyle(Theme.destructive)
        }
        HStack(spacing: Zoom.px(8)) {
          Icon(.fileDiff, size: 12)
          HStack(spacing: Zoom.px(4)) {
            Text(files == 1 ? "1 file" : "\(files.formatted()) files").foregroundStyle(Theme.foreground.opacity(0.75))
            if added > 0 || removed > 0 {
              Text("+\(added.formatted())").foregroundStyle(Theme.diffAdditionForeground)
              Text("-\(removed.formatted())").foregroundStyle(Theme.diffDeletionForeground)
            }
          }
          .monospacedDigit()
        }
      }
      .padding(.leading, Zoom.px(2)).foregroundStyle(Theme.mutedForeground)
    }
    .textStyle(.xs).padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(8))
    .frame(maxWidth: Zoom.px(320), alignment: .leading).fixedSize(horizontal: false, vertical: true)
  }

  private func line(_ text: String, @ViewBuilder icon: () -> some View) -> some View {
    HStack(spacing: Zoom.px(8)) {
      icon()
      Text(text).lineLimit(1).foregroundStyle(Theme.foreground.opacity(0.75))
    }
  }
}

/// PullRequestChecksPopover.tsx.
private struct ChecksList: View {
  let state: String
  let checks: [JSON]
  @State private var showingAll = false

  var body: some View {
    let (attention, running, completed) = PullRequestRules.groupedChecks(checks)
    let folds = !(attention.isEmpty && running.isEmpty) && !completed.isEmpty
    let shown = attention + running + (showingAll || !folds ? completed : [])
    VStack(alignment: .leading, spacing: 0) {
      Text(heading).textStyle(.sm, .medium).padding(.bottom, Zoom.px(8))
      Text(PullRequestRules.describe(checks)).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(8))
      ScrollView {
        Grid(alignment: .leading, horizontalSpacing: Zoom.px(8), verticalSpacing: Zoom.px(4)) {
          ForEach(shown.indices, id: \.self) { index in
            let check = shown[index]
            GridRow {
              CheckGlyph(status: check["status"]?.string)
              Text(check["name"]?.string ?? "").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .webTooltip(check["description"]?.string ?? check["name"]?.string)
              Text(label(check)).foregroundStyle(Theme.mutedForeground).fixedSize().gridColumnAlignment(.trailing)
              if let url = check["url"]?.string.flatMap(URL.init(string:)) {
                Button("Details") { NSWorkspace.shared.open(url) }.buttonStyle(.webBare).foregroundStyle(Theme.primary)
              }
            }
          }
        }
        .textStyle(.xs)
      }
      .scrollBounceBehavior(.basedOnSize).frame(maxHeight: Zoom.px(256)).fixedSize(horizontal: false, vertical: true)
      if folds {
        WebButton(showingAll ? "Show less" : "Show all", variant: .ghost, size: .xs) { showingAll.toggle() }
      }
    }
  }

  private var heading: String {
    switch state {
    case "failing": "Some checks were not successful"
    case "pending": "Some checks haven't completed yet"
    default: "All checks have passed"
    }
  }

  private func label(_ check: JSON) -> String {
    switch check["status"]?.string {
    case "pending": "Running"
    case "action-required": check["url"]?.string?.contains(/\/actions\/runs\/\d+(\/|$)/) == true ? "Awaiting approval" : "Awaiting action"
    case "success": "Passed"
    case "failure": "Failed"
    case "cancelled": "Cancelled"
    case "skipped": "Skipped"
    default: "Neutral"
    }
  }
}

// MARK: - Issues

/// ThreadDetailsIssueRows.tsx: a thread's linked issues with their live state. Draws nothing on servers without issues.
struct ThreadIssueRows: View {
  let thread: ThreadModel
  @Environment(AppModel.self) private var environment: AppModel?
  @State private var summaries: [IssueRef: JSON] = [:]
  @State private var reading: IssueRef?
  @State private var expanded = false

  var body: some View {
    if let environment, environment.servesIssues, !thread.issueLinks.isEmpty {
      let links = thread.issueLinks
      VStack(alignment: .leading, spacing: 0) {
        row(links[0])
        if links.count > 1 {
          if expanded {
            VStack(spacing: 0) { ForEach(links.indices.dropFirst(), id: \.self) { row(links[$0]) } }.detailsGrows()
          }
          DetailsMoreButton(expanded: expanded, remaining: links.count - 1) { expanded.toggle() }
        }
      }
      .task(id: links) { await loadSummaries() }
      .sheet(item: $reading) { ref in
        IssueDetailView(state: nil, environment: environment, ref: ref, done: { reading = nil })
          .frame(minWidth: Zoom.px(720), minHeight: Zoom.px(560))
      }
    }
  }

  @ViewBuilder private func row(_ link: JSON) -> some View {
    if let ref = IssueRef(link) {
      IssueRow(link: link, issue: summaries[ref]) { reading = ref }
        .webContextMenu { menu(link, ref) }
    }
  }

  @WebMenuBuilder private func menu(_ link: JSON, _ ref: IssueRef) -> [WebMenuEntry] {
    if let text = link["url"]?.string, let url = URL(string: text) {
      WebMenuItem("Open in \(IssueText.trackerName(link["tracker"]?.string ?? ""))", icon: .externalLink) { NSWorkspace.shared.open(url) }
      WebMenuItem("Copy link", icon: .copy) { NSPasteboard.general.copy(text) }
    }
    if SessionScopes.shared.allows("orchestration:operate", on: thread.connection) {
      WebMenuDivider()
      WebMenuItem("Unlink from thread", icon: .unlink2) { Task { await thread.dispatch(ref.unlink(threadId: thread.threadId)) } }
    }
  }

  private func loadSummaries() async {
    await SessionScopes.shared.load(thread.connection)
    let scopes = Dictionary(grouping: thread.issueLinks.compactMap(IssueRef.init), by: \.scopeRef)
    for (scope, refs) in scopes {
      guard let answer = try? await thread.connection.call("issues.summaries", payload: scope.summaries(keys: refs.map(\.key)))
      else { continue }
      for issue in answer.array ?? [] {
        if let ref = refs.first(where: { $0.key == issue["key"]?.string }) { summaries[ref] = issue }
      }
    }
  }
}

private struct IssueRow: View {
  let link: JSON
  let issue: JSON?
  let read: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        if NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty {
          read()
        } else if let url = link["url"]?.string.flatMap(URL.init(string:)) {
          NSWorkspace.shared.open(url)
        }
      } label: {
        HStack(alignment: .top, spacing: Zoom.px(10)) {
          glyph.padding(.top, Zoom.px(1))
          Text(title).textStyle(.px(13).leading(18), .medium).lineLimit(2).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Zoom.px(7))
      }
      .buttonStyle(.details(.title))
      .webTooltip(align: .start, variant: .glass) { tooltip }
      .accessibilityLabel("Issue \(displayKey): \(title)")
      HStack(spacing: Zoom.px(6)) {
        Text(displayKey).monospacedDigit().lineLimit(1)
        IssueTrackerIcon(tracker: link["tracker"]?.string, size: 12)
        status
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      .frame(height: Zoom.px(20)).padding(.leading, Zoom.px(36)).padding(.trailing, Zoom.px(10))
    }
    .padding(.bottom, Zoom.px(6))
  }

  private var title: String { issue?["title"]?.string ?? link["title"]?.string ?? displayKey }
  private var displayKey: String { IssuePresentation.displayKey(link) }

  @ViewBuilder private var glyph: some View {
    if let state = issue?["state"] {
      let open = state["category"]?.string == "open"
      let stopped = state["closeReason"]?.string.map { $0 != "completed" } ?? false
      Icon(open ? .circleDot : stopped ? .circleSlash : .circleCheck, size: 16)
        .foregroundStyle(open ? PullRequestTone.open : stopped ? PullRequestTone.draft : PullRequestTone.merged)
        .accessibilityLabel(state["name"]?.string ?? "")
    } else {
      Icon(.circleDot, size: 16).foregroundStyle(Theme.mutedForeground)
    }
  }

  @ViewBuilder private var status: some View {
    let people = issue?["assignees"]?.array ?? []
    let comments = issue?["commentCount"]?.int ?? 0
    if !people.isEmpty {
      let names = people.compactMap { $0["name"]?.string ?? $0["login"]?.string }.formatted(.list(type: .and))
      HStack(spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(-4)) {
          ForEach(people.prefix(3).indices, id: \.self) { ActorAvatar(actor: people[$0]) }
        }
        if people.count > 3 { Text("+\(people.count - 3)") }
      }
      .webTooltip("Assignees: \(names)").accessibilityLabel("Assignees: \(names)")
    }
    if comments > 0 {
      HStack(spacing: Zoom.px(2)) {
        Icon(.messageSquare, size: 12)
        Text(comments.formatted()).monospacedDigit()
      }
      .accessibilityLabel(comments == 1 ? "1 comment" : "\(comments) comments")
    }
  }

  private var tooltip: some View {
    HStack(spacing: Zoom.px(8)) {
      glyph
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(6)) {
          Text(displayKey).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).fixedSize()
          Text(title).textStyle(.sm).lineLimit(1)
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(6)) { status }.textStyle(.xs2)
        }
        HStack(spacing: Zoom.px(6)) {
          if let author = issue?["author"], let login = author["login"]?.string {
            HStack(spacing: Zoom.px(4)) {
              ActorAvatar(actor: author, size: 14)
              Text(login).lineLimit(1)
            }
          }
          IssueTrackerIcon(tracker: link["tracker"]?.string, size: 12)
          Text(link["scope"]?.string ?? "").lineLimit(1)
          Spacer(minLength: 0)
          Text(IssueText.ago(issue?["updatedAt"]?.string ?? link["linkedAt"]?.string)).monospacedDigit().fixedSize()
        }
        .textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(width: Zoom.px(304))
  }
}

/// `issueTrackerPresentation(…).Icon`.
struct IssueTrackerIcon: View {
  let tracker: String?
  var size: CGFloat = 12

  var body: some View {
    switch tracker {
    case "linear": BrandIcon(.linear, size: size)
    case "jira": BrandIcon(.jira, size: size)
    case "github", "gitlab", "bitbucket", "azure-devops", "forgejo": GitHostIcon(provider: tracker, size: size)
    default: Icon(.ticket, size: size)
    }
  }
}

/// `PullRequestActorAvatar`: the picture, or the first letter while there is none.
struct ActorAvatar: View {
  let actor: JSON
  var size: CGFloat = 16

  var body: some View {
    let letter = Text(actor["login"]?.string?.prefix(1).uppercased() ?? "G").textStyle(.xs3, .medium).foregroundStyle(Theme.mutedForeground)
    Group {
      if let url = actor["avatarUrl"]?.string.flatMap(URL.init(string:)) {
        AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { letter }
      } else {
        letter
      }
    }
    .frame(width: Zoom.px(size), height: Zoom.px(size))
    .background(Theme.muted).clipShape(Circle())
    .overlay { Circle().inset(by: -Zoom.px(1)).strokeBorder(Theme.background, lineWidth: Zoom.px(1)) }
    .accessibilityHidden(true)
  }
}
