import SwiftUI
import T3Core

/// One `PullRequestMetaRow`: a muted label, and what it is.
struct PullRequestMetaRow<Content: View>: View {
  let icon: Lucide
  let title: String
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(6)) {
        Icon(icon, size: 14)
        Text(title)
      }
      .foregroundStyle(Theme.mutedForeground)
      .frame(width: Zoom.px(96), alignment: .leading)
      content
      Spacer(minLength: 0)
    }
    .textStyle(.xs).foregroundStyle(Theme.foreground)
    .frame(minHeight: Zoom.px(24))
  }
}

/// PullRequestSummaryTab.tsx: reviewers and labels, the description, the checks and the comments.
struct PullRequestSummary: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let openFile: (String) -> Void
  /// Sections and cards opened or closed by hand, also after the tab was left.
  @State private var open: [String: Bool]
  @State private var shown = 10
  @State private var description: String?
  @AppStorage("t3code:pull-request-comment-order:v1") private var order = "newest"
  @AppStorage("pullRequest.comments.bots") private var bots = false
  @AppStorage("pullRequest.comments.resolved") private var resolved = false
  private static var opened: [PullRequestRef: [String: Bool]] = [:]

  init(model: PullRequestModel, handoffs: PullRequestHandoffs, openFile: @escaping (String) -> Void) {
    (self.model, self.handoffs, self.openFile) = (model, handoffs, openFile)
    var open = Self.opened[model.ref] ?? [:]
    if let name = Debug.environment["T3_PR_SECTIONS"] { for part in name.split(separator: ",") { open[String(part)] = true } }
    _open = State(initialValue: open)
  }

  private var detail: JSON { model.detail ?? .null }

  var body: some View {
    let provider = detail["provider"]?.string
    let items = model.items.filter { $0.isShown(bots: bots, resolved: resolved, provider: provider) }
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          PullRequestMetaRow(icon: .users, title: "Reviewers") { reviewers }
          if detail["capabilities"]?["labels"]?.bool == true || detail["labels"]?.array?.isEmpty == false {
            PullRequestMetaRow(icon: .tag, title: "Labels") { labels }
          }
        }
        .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(10)).padding(.bottom, Zoom.px(4))
        section("Description", key: "description", startsOpen: true) { descriptionBody }
        section("Checks", key: "checks", startsOpen: false) { checks }
        section("Comments (\(model.activity == nil && model.activityError == nil ? "…" : model.commentCount.formatted()))", key: "comments", startsOpen: true) {
          comments(items)
        } actions: {
          commentActions(hidden: model.items.reduce(0) { $0 + $1.comments.count } - items.reduce(0) { $0 + $1.comments.count })
        }
      }
      .padding(.bottom, Zoom.px(48))
    }
    .foldsPullRequestHeader()
    .onChange(of: open) { Self.opened[model.ref] = open }
  }

  // MARK: Sections

  private func section(
    _ title: String, key: String, startsOpen: Bool, @ViewBuilder content: () -> some View, @ViewBuilder actions: () -> some View = { EmptyView() }
  ) -> some View {
    let isOpen = open[key] ?? startsOpen
    return Section {
      if isOpen { content().padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(16)) }
    } header: {
      HStack(spacing: 0) {
        PullRequestSectionHeading(title: title, isOpen: isOpen) { open[key] = !isOpen }
        actions()
      }
      .padding(.trailing, Zoom.px(16))
      .background(Theme.background)
    }
  }

  // MARK: People and labels

  private struct Standing: Identifiable {
    let id: String
    let actor: JSON?
    var outcome: String?
    var stale = false
  }

  private var standings: [Standing] {
    let given = PullRequestRules.reviewers(model.activity).compactMap { entry -> Standing? in
      let outcome = ["APPROVED": "approved", "CHANGES_REQUESTED": "changes-requested"][entry.state]
      guard let outcome else { return nil }
      let actor = model.items.lazy.flatMap(\.comments).first { $0["author"]?["login"]?.string == entry.login }?["author"]
      return Standing(
        id: (entry.login ?? entry.id).lowercased(), actor: actor ?? entry.login.map { ["login": .string($0)] }, outcome: outcome, stale: entry.outdated)
    }
    let asked = (model.activity?["reviewers"]?.array ?? detail["reviewers"]?.array ?? []).map { actor in
      let id = actor["login"]?.string?.lowercased() ?? ""
      let review = given.first { $0.id == id }
      return Standing(id: id, actor: actor, outcome: review?.outcome, stale: review?.stale ?? false)
    }
    return asked + given.filter { review in !asked.contains { $0.id == review.id } }
  }

  private var reviewers: some View {
    let standings = standings
    let decision = PullRequestLook.decision(detail["reviewDecision"]?.string)
    return HStack(spacing: Zoom.px(6)) {
      if !standings.isEmpty {
        HStack(spacing: Zoom.px(-4)) { ForEach(standings) { PullRequestStandingAvatar(actor: $0.actor, outcome: $0.outcome, stale: $0.stale) } }
      } else if decision == nil {
        Text(model.activity == nil && model.activityError == nil ? "…" : "None").foregroundStyle(Theme.mutedForeground)
      }
      if let decision {
        HStack(spacing: Zoom.px(4)) {
          Icon(decision.icon, size: 14).foregroundStyle(decision.color)
          Text(decision.label)
        }
      }
      if detail["capabilities"]?["reviewers"]?["request"]?.bool == true, detail["capabilities"]?["reviewers"]?["listCandidates"]?.bool == true {
        PullRequestCandidatePicker(model: model, kind: .reviewers)
      }
    }
  }

  private var labels: some View {
    let labels = detail["labels"]?.array ?? []
    return PullRequestFlow(spacing: Zoom.px(4)) {
      if labels.isEmpty { Text("None").foregroundStyle(Theme.mutedForeground) }
      ForEach(Array(labels.enumerated()), id: \.offset) { _, label in PullRequestLabelChip(label: label, maxWidth: 192) }
      if detail["capabilities"]?["labels"]?.bool == true { PullRequestCandidatePicker(model: model, kind: .labels) }
    }
  }

  // MARK: Description

  @ViewBuilder private var descriptionBody: some View {
    let text = detail["body"]?.string ?? ""
    if let draft = description {
      PullRequestMarkdownEditor(
        model: model, text: Binding { draft } set: { description = $0 }, label: "Pull request description",
        placeholder: "Describe this pull request", allowEmpty: true, saving: model.pending == "update",
        save: {
          Task {
            if await model.mutate("update", model.ref.update(body: draft), failure: "Could not save the description") { description = nil }
          }
        }, cancel: { description = nil })
    } else {
      PullRequestHovering { hovering in
        HStack(alignment: .top, spacing: Zoom.px(4)) {
          MarkdownView(text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "_No description provided._" : text)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          if model.canEditChangeRequest {
            PullRequestEditButton(label: "Edit description", shown: hovering) { description = text }
          }
        }
      }
    }
  }

  // MARK: Checks

  @ViewBuilder private var checks: some View {
    let checks = detail["checks"]?.array ?? []
    if checks.isEmpty {
      Text("No checks reported.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    } else {
      VStack(spacing: 0) {
        ForEach(Array(checks.enumerated()), id: \.offset) { _, check in PullRequestCheckRow(check: check, detail: detail, handoffs: handoffs) }
      }
    }
  }

  // MARK: Comments

  private func commentActions(hidden: Int) -> some View {
    HStack(spacing: Zoom.px(4)) {
      WebMenu(align: .end) {
        WebMenuSection("Show") {
          WebMenuToggle("Bot comments", isOn: $bots)
          WebMenuToggle("Resolved or dismissed", isOn: $resolved)
        }
      } label: {
        WebButtonLabel(title: hidden > 0 ? "\(hidden) hidden" : "Filter", icon: .listFilter, variant: .ghostMuted, size: .xs, iconSize: 12)
      }
      .buttonStyle(.web(.ghostMuted, size: .xs))
      .accessibilityLabel("Filter comments")
      Button { order = order == "newest" ? "oldest" : "newest" } label: {
        WebButtonLabel(
          title: order == "newest" ? "Newest first" : "Oldest first", icon: .arrowDownUp, variant: .ghostMuted, size: .xs, iconSize: 12)
      }
      .buttonStyle(.web(.ghostMuted, size: .xs))
      .accessibilityLabel(order == "newest" ? "Show oldest comments first" : "Show newest comments first")
    }
  }

  @ViewBuilder private func comments(_ items: [PullRequestConversationItem]) -> some View {
    if let activity = model.activity {
      let total = model.items.reduce(0) { $0 + $1.comments.count }
      let page = Array(items.suffix(shown))
      let older = items.count - page.count
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        if activity["commentsTruncated"]?.bool == true {
          Text(
            "This conversation is only partially loaded. \(PullRequestLook.plural(total, "comment")) \(total == 1 ? "is" : "are") loaded; open it on the host to read the rest."
          )
          .textStyle(.xs)
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
          .frame(maxWidth: .infinity, alignment: .leading)
          .box(Theme.warningSurface, border: Theme.warning.opacity(0.3), radius: Theme.Radius.md)
        }
        if model.items.isEmpty {
          note("No comments yet.")
        } else if items.isEmpty {
          note(total == 1 ? "The only comment is hidden by the filter." : "All \(total) comments are hidden by the filter.")
        } else {
          LazyVStack(alignment: .leading, spacing: Zoom.px(12)) {
            if order == "oldest", older > 0 { olderButton(older) }
            ForEach(order == "newest" ? page.reversed() : page) { item in
              PullRequestConversationCard(
                model: model, handoffs: handoffs, item: item, isOpen: Binding { open[item.id] ?? false } set: { open[item.id] = $0 },
                openFile: detail["capabilities"]?["diff"]?.bool == true ? openFile : nil)
            }
            if order == "newest", older > 0 { olderButton(older) }
            if shown > 10 { WebButton("Show only 10 recent conversations", variant: .ghost, size: .sm, fill: true) { shown = 10 } }
          }
        }
      }
    } else if let error = model.activityError {
      PullRequestActivityUnavailable(model: model, error: error, compact: true)
    } else {
      PullRequestConversationGhost()
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(8))
  }

  private func olderButton(_ hidden: Int) -> some View {
    WebButton(
      "Show \(min(hidden, 10)) older conversation\(hidden == 1 ? "" : "s") (\(hidden) hidden)", variant: .outline, size: .sm, fill: true
    ) { shown += 10 }
  }
}

/// Tells its content whether the pointer is over it.
struct PullRequestHovering<Content: View>: View {
  @ViewBuilder let content: (Bool) -> Content
  @State private var hovering = false

  var body: some View { content(hovering).contentShape(Rectangle()).onHover { hovering = $0 } }
}

private struct PullRequestSectionHeading: View {
  let title: String
  let isOpen: Bool
  let toggle: () -> Void

  var body: some View {
    PullRequestHovering { hovering in
      Button(action: toggle) {
        HStack(spacing: Zoom.px(6)) {
          Text(title).textStyle(.xs, .medium).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
          Icon(.chevronRight, size: 14).foregroundStyle(Theme.mutedForeground.opacity(0.6)).rotationEffect(.degrees(isOpen ? 90 : 0))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
    }
    .accessibilityAddTraits(.isHeader)
    .accessibilityValue(isOpen ? "expanded" : "collapsed")
  }
}

/// A reviewer's picture, ringed and marked with their standing verdict.
private struct PullRequestStandingAvatar: View {
  let actor: JSON?
  let outcome: String?
  let stale: Bool

  private var ring: Color {
    let base: Color = outcome == "approved" ? .tw("emerald-500", dark: "emerald-400") : Theme.destructive
    return stale ? base.mix(with: Theme.background, by: 0.65) : base
  }

  var body: some View {
    let name = PullRequestActor.name(actor)
    PullRequestAvatar(actor: actor)
      .background { if outcome != nil { Circle().fill(ring).padding(Zoom.px(-2)) } }
      .overlay(alignment: .bottomTrailing) {
        if let outcome {
          Icon(outcome == "approved" ? .check : .x, size: 9).foregroundStyle(Theme.background)
            .frame(width: Zoom.px(12), height: Zoom.px(12)).background(ring, in: Circle())
            .offset(x: Zoom.px(4), y: Zoom.px(4))
        }
      }
      .accessibilityHidden(false)
      .accessibilityLabel(label(name))
      .webTooltip(label(name), side: .bottom, describes: false)
  }

  private func label(_ name: String) -> String {
    guard let outcome else { return name }
    let verdict = outcome == "approved" ? "Approved" : "Changes requested"
    return "\(name): \(verdict)\(stale ? " earlier changes" : "")"
  }
}

private struct PullRequestCheckRow: View {
  let check: JSON
  let detail: JSON
  let handoffs: PullRequestHandoffs

  var body: some View {
    let url = check["url"]?.string
    let failing = ["failure", "cancelled"].contains(check["status"]?.string)
    PullRequestHovering { hovering in
      HStack(spacing: Zoom.px(8)) {
        Button { PullRequestLook.open(url) } label: {
          HStack(alignment: .top, spacing: Zoom.px(8)) {
            PullRequestCheckIcon(check: check).padding(.top, Zoom.px(3))
            Text(check["name"]?.string ?? "").frame(maxWidth: .infinity, alignment: .leading)
            Text(PullRequestLook.check(check).label).foregroundStyle(Theme.mutedForeground).fixedSize()
          }
          .textStyle(.xs.leading(20))
          .padding(Zoom.px(8))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .allowsHitTesting(url != nil)
        if failing, handoffs.app != nil {
          let finding = PullRequestFinding.check(check)
          Button { handoffs.fix(finding, of: detail) } label: {
            WebButtonLabel(title: handoffs.running == finding.key ? "Preparing..." : "Fix", icon: .hammer, variant: .ghost, size: .xs, iconSize: 12)
          }
          .buttonStyle(.web(.ghost, size: .xs))
          .disabled(handoffs.running != nil || !handoffs.canCheckOut(detail))
        }
      }
      .padding(.trailing, Zoom.px(4))
      .background(hovering ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.md))
    }
  }
}

/// A remark or a whole line conversation; a settled one folds to its status and first words.
private struct PullRequestConversationCard: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let item: PullRequestConversationItem
  @Binding var isOpen: Bool
  let openFile: ((String) -> Void)?

  var body: some View {
    let withdrawn = PullRequestRules.outcome(item.root) == "dismissed" && model.detail?["provider"]?.string != "gitlab"
    if item.isResolved || withdrawn {
      folded(item.isResolved ? "Resolved" : "Review dismissed")
    } else {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        card(item.root, reply: false)
        replies
        PullRequestMoreReplies(item: item)
      }
    }
  }

  @ViewBuilder private var replies: some View {
    if !item.replies.isEmpty {
      VStack(spacing: Zoom.px(8)) { ForEach(Array(item.replies.enumerated()), id: \.offset) { _, reply in card(reply, reply: true) } }
        .padding(.leading, Zoom.px(14))
        .overlay(alignment: .leading) { Theme.border.opacity(0.6).frame(width: 2) }
        .padding(.leading, Zoom.px(16))
    }
  }

  private var radius: CGFloat { Theme.Radius.lg }

  private func card(_ comment: JSON, reply: Bool) -> some View {
    PullRequestHovering { hovering in
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(8)) {
          identity(comment)
          Spacer(minLength: 0)
          state(comment)
          if !reply { fix(comment) }
          if !reply, let thread = item.thread { PullRequestResolveButton(model: model, thread: thread) }
          PullRequestReactionBar(model: model, comment: comment)
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
        .background(Theme.muted.opacity(0.25))
        if !reply { location(comment).padding(.horizontal, Zoom.px(12)) }
        if PullRequestCommentBody.isVisible(comment, model) {
          PullRequestCommentBody(model: model, comment: comment, clips: true, hovering: hovering).padding(Zoom.px(12))
        }
      }
      .clipShape(rounded(radius))
      .box(Theme.background, border: Theme.border.opacity(0.6), radius: radius)
    }
  }

  private func identity(_ comment: JSON) -> some View {
    let url = comment["url"]?.string
    let date = comment["createdAt"]?.string.flatMap(Sidebar.parse).map { ClientSettings.formatDateTime(Date(timeIntervalSince1970: $0 / 1000)) }
    return HStack(spacing: Zoom.px(8)) {
      PullRequestActor(actor: comment["author"])
      PullRequestHovering { hovering in
        Button { PullRequestLook.open(url) } label: {
          PullRequestTime(iso: comment["createdAt"]?.string, plain: true).textStyle(.xs).underline(hovering && url != nil)
            .foregroundStyle(hovering && url != nil ? Theme.foreground : Theme.mutedForeground)
        }
        .buttonStyle(.webBare).allowsHitTesting(url != nil)
      }
      .webTooltip((date ?? "") + (url == nil ? "" : " · Open comment on host"))
    }
  }

  @ViewBuilder private func state(_ comment: JSON) -> some View {
    if let outcome = PullRequestRules.outcome(comment), let mark = PullRequestLook.outcome(outcome) {
      if comment["approvalConfirmed"]?.bool == false {
        WebBadge("Previously approved", variant: .outline, size: .sm)
      } else {
        WebBadge(
          mark.label, icon: mark.icon, variant: outcome == "approved" ? .success : outcome == "dismissed" ? .outline : .error, size: .sm)
      }
    } else if let state = comment["reviewState"]?.string, !state.isEmpty {
      let words = state.lowercased().replacingOccurrences(of: "_", with: " ")
      Text(words.prefix(1).uppercased() + words.dropFirst()).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    }
  }

  @ViewBuilder private func fix(_ comment: JSON) -> some View {
    let kind = comment["kind"]?.string
    if handoffs.app != nil, kind == "review" || kind == "review-comment", PullRequestRules.outcome(comment) != "approved" {
      let finding: PullRequestFinding? =
        if let thread = item.thread, thread["path"]?.string != nil { .thread(thread) } else {
          PullRequestText.visible(comment["body"]?.string) == nil ? nil : .comment(comment)
        }
      if let finding, let detail = model.detail {
        Button { handoffs.fix(finding, of: detail) } label: {
          WebButtonLabel(
            title: handoffs.running == finding.key ? "Preparing..." : "Fix in a thread", icon: .hammer, variant: .ghost, size: .xs, iconSize: 12)
        }
        .buttonStyle(.web(.ghost, size: .xs))
        .disabled(handoffs.running != nil || !handoffs.canCheckOut(detail))
      }
    }
  }

  @ViewBuilder private func location(_ comment: JSON) -> some View {
    if let path = item.thread?["path"]?.string ?? comment["path"]?.string {
      let label = path + (item.thread?["line"]?.int.map { ":\($0)" } ?? "")
      HStack(spacing: Zoom.px(8)) {
        PullRequestLinkText(label) { openFile?(path) }.textStyle(.xs, mono: true).allowsHitTesting(openFile != nil)
          .accessibilityLabel("Open \(label) in Code").webTooltip(label, describes: false)
        if item.thread?["isOutdated"]?.bool == true { Text("Outdated").textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize() }
      }
      .padding(.top, Zoom.px(8))
    }
  }

  private func folded(_ status: String) -> some View {
    PullRequestHovering { hovering in
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: Zoom.px(8)) {
            identity(item.root)
            Spacer(minLength: 0)
            let count = item.replies.count + item.moreReplies
            if count > 0 {
              Text("\(count) repl\(count == 1 ? "y" : "ies")").textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize()
            }
            if isOpen, let thread = item.thread { PullRequestResolveButton(model: model, thread: thread) }
            PullRequestHovering { over in
              Button { isOpen.toggle() } label: {
                HStack(spacing: Zoom.px(6)) {
                  Text(status)
                  Icon(.chevronDown, size: 14).rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .textStyle(.xs).foregroundStyle(over ? Theme.foreground : Theme.mutedForeground)
                .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
                .background(over ? Theme.muted : .clear, in: rounded(Theme.Radius.md))
              }
              .buttonStyle(.webBare)
              .accessibilityValue(isOpen ? "expanded" : "collapsed")
            }
            .fixedSize()
            PullRequestReactionBar(model: model, comment: item.root)
          }
          location(item.root)
          if !isOpen, let text = PullRequestText.visible(item.root["body"]?.string) {
            PullRequestLinkText(PullRequestText.preview(text)) { isOpen = true }.textStyle(.xs).padding(.top, Zoom.px(8))
          }
        }
        .padding(Zoom.px(12))
        if isOpen {
          VStack(alignment: .leading, spacing: Zoom.px(12)) {
            if PullRequestCommentBody.isVisible(item.root, model) {
              PullRequestCommentBody(model: model, comment: item.root, clips: true, hovering: hovering).padding(.top, Zoom.px(8))
            }
            replies
          }
          .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(12))
        }
        if item.hasMoreReplies { PullRequestMoreReplies(item: item).padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(12)) }
      }
      .outline(Theme.border.opacity(0.6), radius: radius)
    }
  }
}
