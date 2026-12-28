import SwiftUI
import T3Core

/// PullRequestTimelineTab.tsx: commits, verdicts and conversations in the order they happened.
struct PullRequestTimeline: View {
  let model: PullRequestModel
  let newestFirst: Bool
  let openCommit: (String) -> Void
  /// Conversations opened or closed by hand, also after the tab was left.
  @State private var open: [String: Bool]
  private static var opened: [PullRequestRef: [String: Bool]] = [:]

  init(model: PullRequestModel, newestFirst: Bool, openCommit: @escaping (String) -> Void) {
    (self.model, self.newestFirst, self.openCommit) = (model, newestFirst, openCommit)
    _open = State(initialValue: Self.opened[model.ref] ?? [:])
  }

  var body: some View {
    if let activity = model.activity, let detail = model.detail {
      let rows = PullRequestTimelineRow.all(detail, activity, newestFirst: newestFirst)
      let newest = PullRequestRules.newestCommit(activity)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(rows) { row in self.row(row, newest: newest).padding(.bottom, Zoom.px(20)) }
          if rows.isEmpty { empty }
        }
        .background(alignment: .topLeading) {
          Theme.border.opacity(0.45).frame(width: 1).padding(.leading, Zoom.px(15)).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(20))
        }
        .padding(.vertical, Zoom.px(20))
        .frame(maxWidth: Zoom.px(768))
        .padding(.horizontal, Zoom.px(16))
        .frame(maxWidth: .infinity)
      }
      .foldsPullRequestHeader()
      .id(newestFirst)
      .onChange(of: open) { Self.opened[model.ref] = open }
    } else if let error = model.activityError {
      PullRequestActivityUnavailable(model: model, error: error)
    } else {
      PullRequestConversationGhost().padding(Zoom.px(16)).frame(maxHeight: .infinity, alignment: .top)
    }
  }

  private var empty: some View {
    VStack(spacing: Zoom.px(8)) {
      Icon(.gitPullRequestArrow, size: 20)
      Text("No activity yet.").textStyle(.xs)
    }
    .foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(64)).frame(maxWidth: .infinity)
  }

  @ViewBuilder private func row(_ row: PullRequestTimelineRow, newest: Double) -> some View {
    switch row.content {
    case .state(let kind, let actor, let at): lifecycle(kind, actor, at)
    case .commit(let commit): PullRequestCommitEvent(commit: commit, open: openCommit)
    case .verdict(let comment, let outcome):
      PullRequestVerdictEvent(model: model, comment: comment, outcome: outcome, freshness: PullRequestRules.freshness(comment, newestCommit: newest))
    case .thread(let item):
      let dismissed = PullRequestRules.outcome(item.root) == "dismissed"
      thread(item, dismissed: dismissed, isOpen: open[row.id] ?? (!item.isResolved && !dismissed), id: row.id)
    case .comments(let comments): group(comments, isOpen: open[row.id] ?? false, id: row.id)
    }
  }

  private func lifecycle(_ kind: String, _ actor: JSON?, _ at: String?) -> some View {
    let icon: Lucide = kind == "opened" ? .gitPullRequestArrow : kind == "merged" ? .gitMerge : .gitPullRequestClosed
    return PullRequestTimelineItem(actor: nil, icon: icon) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(spacing: Zoom.px(6)) {
          if let login = actor?["login"]?.string { Text(login) }
          Text("Pull request \(kind)")
        }
        .textStyle(.xs, .semibold).foregroundStyle(Theme.foreground)
        PullRequestTime(iso: at).textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
      }
      .padding(.vertical, Zoom.px(6))
    }
  }

  private func group(_ comments: [JSON], isOpen: Bool, id: String) -> some View {
    var seen: Set<String> = []
    let authors = comments.compactMap { $0["author"] }.filter { !$0.isNull && seen.insert($0["login"]?.string ?? "").inserted }
    return PullRequestTimelineItem(actor: authors.first, icon: .messageSquare, markerY: 24, muted: !isOpen) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        PullRequestHovering { hovering in
          Button { open[id] = !isOpen } label: {
            HStack(spacing: Zoom.px(12)) {
              VStack(alignment: .leading, spacing: 0) {
                Text(PullRequestLook.plural(comments.count, "comment")).textStyle(.xs, .semibold)
                  .foregroundStyle(isOpen ? Theme.foreground : Theme.mutedForeground)
                HStack(spacing: Zoom.px(3)) {
                  Text(PullRequestLook.plural(authors.count, "author"))
                  Text("·")
                  PullRequestTime(iso: comments.first?["createdAt"]?.string)
                }
                .textStyle(.xs3).foregroundStyle(Theme.mutedForeground)
              }
              Spacer(minLength: 0)
              Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.vertical, Zoom.px(8))
            .contentShape(Rectangle())
          }
          .buttonStyle(.webBare)
          .opacity(isOpen || hovering ? 1 : 0.55)
          .accessibilityValue(isOpen ? "expanded" : "collapsed")
        }
        if isOpen {
          ForEach(Array(comments.enumerated()), id: \.offset) { _, comment in PullRequestTimelineCard(model: model, comment: comment) }
        }
      }
    }
  }

  private func thread(_ item: PullRequestConversationItem, dismissed: Bool, isOpen: Bool, id: String) -> some View {
    PullRequestTimelineItem(actor: item.root["author"], icon: .messageSquare, markerY: 16, muted: !isOpen) {
      VStack(alignment: .leading, spacing: 0) {
        PullRequestHovering { hovering in
          Button { open[id] = !isOpen } label: {
            threadHeader(item, dismissed: dismissed, isOpen: isOpen)
              .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
          }
          .buttonStyle(.webBare)
          .accessibilityValue(isOpen ? "expanded" : "collapsed")
        }
        if isOpen {
          PullRequestTimelineCard(model: model, comment: item.root, showsPath: false, thread: item.thread)
          if !item.replies.isEmpty {
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              ForEach(Array(item.replies.enumerated()), id: \.offset) { _, reply in
                PullRequestTimelineCard(model: model, comment: reply, showsPath: false)
              }
            }
            .padding(.leading, Zoom.px(13))
            .overlay(alignment: .leading) { Theme.border.opacity(0.6).frame(width: Theme.borderWidth) }
            .padding(.leading, Zoom.px(8))
          }
        }
        PullRequestMoreReplies(item: item).padding(.horizontal, Zoom.px(8))
      }
    }
  }

  private func threadHeader(_ item: PullRequestConversationItem, dismissed: Bool, isOpen: Bool) -> some View {
    let replies = item.replies.count + item.moreReplies
    return HStack(spacing: Zoom.px(8)) {
      if let path = item.thread?["path"]?.string {
        Icon(.fileCode2, size: 12)
        Text(path + (item.thread?["line"]?.int.map { ":\($0)" } ?? "")).textStyle(.xs2, mono: true).lineLimit(1).truncationMode(.tail)
      } else {
        Text("Overview").lineLimit(1)
      }
      if item.isResolved {
        HStack(spacing: Zoom.px(4)) {
          Icon(.circleCheck, size: 12)
          Text("Resolved").fontWeight(.medium)
        }
        .foregroundStyle(Theme.successForeground).fixedSize()
      }
      if dismissed { Text("Review dismissed").fontWeight(.medium).fixedSize() }
      if item.thread?["isOutdated"]?.bool == true { Text("Outdated").fontWeight(.medium).fixedSize() }
      if !isOpen {
        Text("· \(item.root["author"]?["login"]?.string ?? "ghost")" + (replies > 0 ? " · \(replies.formatted()) repl\(replies == 1 ? "y" : "ies")" : ""))
          .fixedSize()
      }
      Spacer(minLength: 0)
      Icon(.chevronDown, size: 14).rotationEffect(.degrees(isOpen ? 180 : 0))
    }
    .textStyle(.xs2)
    .padding(Zoom.px(8))
    .contentShape(Rectangle())
  }
}

/// A row beside the line, with its author's picture or an icon on it.
private struct PullRequestTimelineItem<Content: View>: View {
  let actor: JSON?
  let icon: Lucide
  /// Where the mark's middle is; nil is the row's own middle.
  var markerY: CGFloat?
  var muted = false
  @ViewBuilder let content: Content

  var body: some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, Zoom.px(48))
      .overlay(alignment: markerY == nil ? .leading : .topLeading) {
        ZStack {
          Theme.background
          if let actor, !actor.isNull {
            PullRequestAvatar(actor: actor, size: 28).grayscale(muted ? 1 : 0).opacity(muted ? 0.45 : 1)
          } else {
            Icon(icon, size: 14).foregroundStyle(Theme.mutedForeground)
          }
        }
        .frame(width: Zoom.px(32), height: Zoom.px(32))
        .offset(y: markerY.map { Zoom.px($0 - 16) } ?? 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
      }
  }
}

private struct PullRequestCommitEvent: View {
  let commit: JSON
  let open: (String) -> Void

  var body: some View {
    let oid = commit["oid"]?.string ?? ""
    PullRequestTimelineItem(actor: commit["authors"]?.array?.first ?? commit["author"], icon: .gitCommitHorizontal) {
      PullRequestHovering { hovering in
        Button { open(oid) } label: {
          HStack(spacing: Zoom.px(10)) {
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              Text(commit["messageHeadline"]?.string ?? "Untitled commit").textStyle(.xs, .semibold).lineLimit(1)
                .foregroundStyle(hovering ? Theme.primary : Theme.foreground)
              HStack(spacing: Zoom.px(8)) {
                Text(oid.prefix(7)).textStyle(.xs3, mono: true)
                PullRequestTime(iso: commit["committedDate"]?.string)
              }
              .textStyle(.xs3).foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 0)
            if let additions = commit["additions"]?.int, let deletions = commit["deletions"]?.int {
              PullRequestStat(additions: additions, deletions: deletions).textStyle(.xs3, mono: true)
            }
          }
          .padding(.vertical, Zoom.px(6))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .accessibilityLabel("View commit \(oid)")
      }
    }
  }
}

/// "4h ago · path".
private struct PullRequestEventMeta: View {
  let comment: JSON
  var showsPath = true

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      PullRequestTime(iso: comment["createdAt"]?.string)
      if showsPath, let path = comment["path"]?.string {
        Text("·").opacity(0.5)
        Icon(.fileCode2, size: 12).padding(.trailing, Zoom.px(-2))
        Text(path).lineLimit(1).truncationMode(.tail)
      }
    }
    .textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
  }
}

private struct PullRequestEventLink: View {
  let comment: JSON

  var body: some View {
    if let url = comment["url"]?.string {
      WebButton(icon: .externalLink, label: "Open activity on host", variant: .ghostMuted, size: .iconXs, iconSize: 12) { PullRequestLook.open(url) }
        .padding(.trailing, Zoom.px(-4))
    }
  }
}

private struct PullRequestVerdictEvent: View {
  let model: PullRequestModel
  let comment: JSON
  let outcome: String
  let freshness: String

  var body: some View {
    let mark = PullRequestLook.outcome(outcome)
    let label = freshness == "historical" ? "Previously approved" : mark?.label ?? ""
    let current = freshness == "current"
    PullRequestTimelineItem(actor: comment["author"], icon: mark?.icon ?? .circleCheck, markerY: 24) {
      PullRequestHovering { hovering in
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: Zoom.px(8)) {
            VStack(alignment: .leading, spacing: Zoom.px(2)) {
              HStack(spacing: Zoom.px(6)) {
                Text(comment["author"]?["login"]?.string ?? "ghost").fontWeight(.semibold).foregroundStyle(Theme.foreground)
                Text(label.lowercased()).fontWeight(.medium)
                  .foregroundStyle(current ? mark?.color ?? Theme.mutedForeground : Theme.mutedForeground.opacity(0.7))
                  .webTooltip(freshness == "outdated" ? "\(label) earlier changes" : nil)
              }
              .textStyle(.xs)
              PullRequestEventMeta(comment: comment)
            }
            Spacer(minLength: 0)
            PullRequestReactionBar(model: model, comment: comment)
            PullRequestEventLink(comment: comment)
          }
          .padding(.vertical, Zoom.px(6))
          if PullRequestCommentBody.isVisible(comment, model) {
            PullRequestCommentBody(model: model, comment: comment, hovering: hovering).padding(.top, Zoom.px(12))
          }
        }
      }
    }
  }
}

/// One remark (`ConversationCard`).
private struct PullRequestTimelineCard: View {
  let model: PullRequestModel
  let comment: JSON
  var showsPath = true
  /// The conversation this remark heads, to settle it from here.
  var thread: JSON?

  var body: some View {
    let state = comment["reviewState"]?.string.map { $0.lowercased().replacing("_", with: " ").replacing("-", with: " ") }
    PullRequestHovering { hovering in
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(8)) {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            HStack(spacing: Zoom.px(6)) {
              Text(comment["author"]?["login"]?.string ?? "ghost").fontWeight(.semibold).foregroundStyle(Theme.foreground)
              Text(comment["kind"]?.string == "review" ? "reviewed" : "commented")
                .foregroundStyle(Theme.mutedForeground)
              if let state, !state.isEmpty {
                Text(state.prefix(1).uppercased() + state.dropFirst()).textStyle(.xs3, .medium).foregroundStyle(Theme.mutedForeground)
              }
            }
            .textStyle(.xs)
            PullRequestEventMeta(comment: comment, showsPath: showsPath)
          }
          Spacer(minLength: 0)
          if let thread { PullRequestResolveButton(model: model, thread: thread) }
          PullRequestReactionBar(model: model, comment: comment)
          PullRequestEventLink(comment: comment)
        }
        if PullRequestCommentBody.isVisible(comment, model) {
          PullRequestCommentBody(model: model, comment: comment, hovering: hovering)
            .padding(.top, Zoom.px(12)).padding(.bottom, Zoom.px(8))
        }
      }
      .padding(Zoom.px(8))
    }
  }
}
