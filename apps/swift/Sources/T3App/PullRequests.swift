import SwiftUI
import T3Core
import T3Net

/// One pull request beside the list (PullRequestDetailPanel.tsx): header, tabs and the composer over them.
struct PullRequestDetailView: View {
  enum Tab: String { case summary, guide, timeline, code, artifacts }

  @State private var model: PullRequestModel
  @State private var handoffs: PullRequestHandoffs
  @State private var files = PullRequestFilesState()
  @State private var fold = PullRequestFold()
  @State private var tab: Tab
  @State private var width: CGFloat = 700
  @State private var composing: PullRequestComposer.Mode?
  @AppStorage("t3code:pull-request-comment-order:v1") private var order = "newest"

  init(ref: PullRequestRef, connection: RpcConnection, environment: JSON, app: AppModel? = nil, initialTab: Tab = .summary) {
    _model = State(initialValue: PullRequestModel(ref: ref, connection: connection, environment: environment))
    _handoffs = State(initialValue: PullRequestHandoffs(app: app))
    _tab = State(initialValue: initialTab)
  }

  private var tabs: [WebOption<Tab>] {
    let capabilities = model.detail?["capabilities"]
    var tabs = [WebOption(Tab.summary, "Summary")]
    if model.offersGuides { tabs.append(.init(.guide, "Guide")) }
    tabs.append(.init(.timeline, "Timeline"))
    if capabilities == nil || capabilities?["diff"]?.bool == true { tabs.append(.init(.code, "Code")) }
    if capabilities?["artifacts"]?.bool == true { tabs.append(.init(.artifacts, "Artifacts")) }
    return tabs
  }

  private var shown: Tab { tabs.contains { $0.value == tab } ? tab : .summary }

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      VStack(spacing: 0) {
        if model.detail == nil, let error = model.error {
          unavailable(error)
        } else {
          VStack(spacing: 0) {
            PullRequestHeader(model: model, width: width, condensed: fold.condensed) {
              PullRequestActionBar(
                model: model, handoffs: handoffs, width: width, openLayer: openLayer, finishReview: { composing = .review },
                writeGuide: {
                  if model.offersGuides { tab = .guide }
                  Task { await model.generateGuide() }
                })
            }
            if model.hasNewerCommits { newerCommits }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fold.measured($0) }
          tabBar
          if model.detail == nil {
            PullRequestDetailGhost()
          } else {
            content.overlay(alignment: .bottomTrailing) {
              PullRequestComposer(model: model, mode: $composing)
            }
          }
        }
      }
      .environment(\.pullRequestNow, max(timeline.date, .now))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .background(Theme.background)
    .environment(fold)
    .task {
      await model.load()
      if let state = Debug.environment["T3_PR_COMPOSE"].flatMap(PullRequestComposer.Mode.init) { composing = state }
    }
    .task { await model.follow() }
    .onReceive(NotificationCenter.default.publisher(for: .showPullRequests)) { note in
      let presenter = PullRequestsPresenter.shared
      guard note.object as? PullRequestRef == model.ref, presenter.start != .summary else { return }
      (tab, presenter.start) = (presenter.start, .summary)
    }
    .onChange(of: model.detail?["state"]) { mark() }
    .onChange(of: model.detail?["isDraft"]) { mark() }
    .onChange(of: tab) { fold.condensed = false }
    .shortcutHandlers([
      "pullRequest.copyNumber": {
        copyToPasteboard("#\(model.ref.number)")
        return true
      },
      "thread.copyReference": {
        guard let url = model.detail?["url"]?.string else { return false }
        copyToPasteboard(url)
        return true
      },
    ])
  }

  private func mark() {
    if let detail = model.detail { PullRequestsPresenter.shared.mark(model.ref, detail) }
  }

  private func openLayer(_ number: Int) {
    if number != model.ref.number { PullRequestsPresenter.shared.show(model.ref.layer(number)) }
  }

  private func openFile(_ path: String) {
    if model.commit != nil { model.show(commit: nil) }
    files.show(path)
    tab = .code
  }

  @ViewBuilder private var content: some View {
    switch shown {
    case .summary: PullRequestSummary(model: model, handoffs: handoffs, openFile: openFile)
    case .guide: PullRequestGuideTab(model: model, handoffs: handoffs, width: width, openFile: openFile, finishReview: { composing = .review })
    case .timeline:
      PullRequestTimeline(model: model, newestFirst: order == "newest") { commit in
        model.show(commit: commit)
        tab = .code
      }
    case .code: PullRequestFilesTab(model: model, handoffs: handoffs, state: files, width: width)
    case .artifacts: PullRequestArtifactsTab(model: model)
    }
  }

  @ViewBuilder private func unavailable(_ error: String) -> some View {
    let missing = error.localizedCaseInsensitiveContains("not found") || error.localizedCaseInsensitiveContains("could not resolve to a")
    Group {
      if missing {
        WebEmpty(
          "Pull request #\(model.ref.number) not found", icon: .gitPullRequestArrow,
          description: "It may be an issue rather than a pull request, or this account can't see it.")
      } else {
        WebEmpty("Could not load this pull request", icon: .gitPullRequestArrow, description: error) {
          WebButton("Retry", icon: .refreshCw, variant: .outline, size: .sm, loading: model.refreshing) { Task { await model.refresh() } }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var newerCommits: some View {
    WebCallout(
      nil, icon: .triangleAlert,
      description: "New commits were pushed. A merge or review still applies to \((model.shownHead ?? "").prefix(7)).", variant: .warning
    ) {
      WebButton("Load new commits", variant: .outline, size: .xs) { model.showNewerCommits() }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
  }

  // MARK: Tabs

  private var tabBar: some View {
    HStack(spacing: Zoom.px(8)) {
      WebToggleGroup(selection: Binding { shown } set: { tab = $0 }, options: tabs)
      Spacer(minLength: 0)
      if model.detail != nil {
        switch shown {
        case .summary: checks
        case .timeline: timelineMeta
        default: EmptyView()
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
    .overlay(alignment: .top) { line }
    .overlay(alignment: .bottom) { line }
  }

  private var line: some View { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }

  @ViewBuilder private var checks: some View {
    let checks = model.detail?["checks"]?.array ?? []
    let workflows = model.detail?["workflowApprovalsRequired"]?.int ?? 0
    if model.can("approve-workflows"), workflows > 0 {
      PullRequestConfirmButton(
        title: "Approve workflow\(workflows == 1 ? "" : "s") to run", confirm: "Confirm approve?", icon: .play, variant: .warningOutline,
        busy: model.pending == "approve-workflows" ? "Approving..." : nil
      ) { Task { await model.run("approve-workflows") } }
      .disabled(model.busy)
    } else if let state = PullRequestRules.checksState(checks) {
      HStack(spacing: Zoom.px(6)) {
        PullRequestChecksButton(state: state, checks: checks)
        Text(PullRequestLook.summary(checks)).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      }
    } else {
      Text("No checks reported").textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
    }
  }

  private var timelineMeta: some View {
    HStack(spacing: Zoom.px(12)) {
      if let activity = model.activity {
        HStack(spacing: Zoom.px(6)) {
          count(.messageSquare, model.commentCount, "comment")
          dot
          count(.gitCommitHorizontal, activity["commits"]?.array?.count ?? 0, "commit")
          if let decision = PullRequestLook.decision(model.detail?["reviewDecision"]?.string) {
            dot
            HStack(spacing: Zoom.px(4)) {
              Icon(decision.icon, size: 14).foregroundStyle(decision.color)
              Text(decision.label)
            }
          }
        }
        .textStyle(.xs2).foregroundStyle(Theme.mutedForeground).fixedSize()
      }
      WebButton(order == "newest" ? "Newest first" : "Oldest first", icon: .arrowDownUp, variant: .ghostMuted, size: .xs) {
        order = order == "newest" ? "oldest" : "newest"
      }
    }
  }

  private var dot: some View { Text("·").opacity(0.5).accessibilityHidden(true) }

  private func count(_ icon: Lucide, _ count: Int, _ noun: String) -> some View {
    HStack(spacing: Zoom.px(4)) {
      Icon(icon, size: 12)
      Text(count.formatted()).monospacedDigit()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(PullRequestLook.plural(count, noun))
    .webTooltip(PullRequestLook.plural(count, noun), describes: false)
  }
}

/// The header shrinks to two lines once the tab under it is scrolled, without moving what is being read.
@MainActor @Observable
final class PullRequestFold {
  var condensed = false
  @ObservationIgnored private var full: CGFloat = 0
  @ObservationIgnored private var small: CGFloat = 0
  var height: CGFloat { max(0, full - (small > 0 ? small : Zoom.px(56))) }

  func measured(_ height: CGFloat) { if condensed { small = height } else { full = height } }
}

extension View {
  /// Folds the header as this scroll view moves.
  func foldsPullRequestHeader() -> some View { modifier(PullRequestFoldScroll()) }
}

private struct PullRequestFoldScroll: ViewModifier {
  @Environment(PullRequestFold.self) private var fold
  @State private var position = ScrollPosition()

  private struct Offset: Equatable {
    var top: CGFloat
    var room: CGFloat
  }

  func body(content: Content) -> some View {
    content
      .scrollPosition($position)
      .onScrollGeometryChange(for: Offset.self) { Offset(top: $0.contentOffset.y, room: $0.contentSize.height - $0.containerSize.height) } action: {
        _, offset in
        if fold.condensed {
          if offset.top < 4 { fold.condensed = false }
        } else if offset.top > fold.height + 32, offset.room > fold.height * 2 + 32 {
          fold.condensed = true
          position.scrollTo(y: offset.top - fold.height)
        }
      }
  }
}

/// Bars in the places of what is being read.
struct PullRequestDetailGhost: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      PullRequestMetaRow(icon: .users, title: "Reviewers") { bar(40, 12) }
      PullRequestMetaRow(icon: .tag, title: "Labels") {
        HStack(spacing: Zoom.px(4)) {
          bar(96, 18)
          bar(80, 18)
        }
      }
      HStack(spacing: Zoom.px(6)) {
        Text("Description").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
        Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground.opacity(0.6))
      }
      .padding(.vertical, Zoom.px(12))
      bar(160, 20).padding(.bottom, Zoom.px(4))
      GeometryReader { box in
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          ForEach([1, 11.0 / 12, 0.8, 2.0 / 3], id: \.self) { part in
            WebSkeleton().frame(width: box.size.width * part, height: Zoom.px(16))
          }
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(10))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Loading pull request")
  }

  private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
    WebSkeleton().frame(width: Zoom.px(width), height: Zoom.px(height))
  }
}
