import SwiftUI
import T3Core

/// How much of a row fits, from the list column's width (the `pr-list` and `pr-row-meta` containers).
struct PullRequestRowWidth: Equatable {
  /// The title takes its own lines, and the status a line under the author's.
  let narrow: Bool
  let labels: Int
  let showsLogin: Bool

  init(column: CGFloat) {
    let column = column / Zoom.shared.factor
    let meta = min(column - 12, 1152) - 48 - 48
    narrow = column < 448
    labels = meta >= 768 ? 3 : meta >= 576 ? 2 : 1
    showsLogin = meta >= 320
  }
}

/// PullRequestRow.tsx with PullRequestListRow.tsx: one pull request of the page's list.
struct PullRequestListRow: View {
  let list: PullRequestListModel
  let entry: JSON
  let selected: Bool
  let width: PullRequestRowWidth
  let open: (PullRequestRef) -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 0) {
      Button { if let ref = PullRequestRef(entry: entry) { open(ref) } } label: {
        HStack(alignment: .top, spacing: Zoom.px(8)) {
          glyph.padding(.top, Zoom.px(3))
          lines
        }
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
      }
      .buttonStyle(.webBare)
      PullRequestQuickActions(list: list, entry: entry)
    }
    .background(selected ? Theme.accent : hovering ? Theme.accent.opacity(0.6) : .clear, in: rounded(Theme.Radius.md))
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .onAppear { list.wantStats(entry) }
  }

  private var glyph: some View {
    let state = PullRequestLook.state(entry)
    return Icon(state.icon).foregroundStyle(state.color).webTooltip(state.label).accessibilityLabel(state.label)
      .overlay(alignment: .bottomTrailing) {
        if let conflict = PullRequestLook.conflict(entry) {
          ZStack {
            Icon(conflict.icon, size: 12, strokeWidth: 2.5, filled: true).foregroundStyle(Theme.background)
            Icon(conflict.icon, size: 12, strokeWidth: 2.5).foregroundStyle(conflict.color)
          }
          .webTooltip(conflict.label)
          .offset(x: Zoom.px(4), y: Zoom.px(4))
        }
      }
  }

  // MARK: Lines

  @ViewBuilder private var lines: some View {
    let title = Text(entry["title"]?.string ?? "").textStyle(.sm).foregroundStyle(Theme.foreground)
    VStack(alignment: .leading, spacing: 0) {
      if width.narrow {
        title.lineLimit(2).padding(.bottom, Zoom.px(4))
        HStack(spacing: Zoom.px(6)) {
          number
          lock
          Spacer(minLength: 0)
          stats
        }
        let status = status
        HStack(spacing: Zoom.px(6)) {
          meta
          if status == nil {
            Spacer(minLength: 0)
            PullRequestTime(iso: entry["updatedAt"]?.string)
          }
        }
        if let status {
          HStack(spacing: Zoom.px(8)) {
            status
            Spacer(minLength: 0)
            PullRequestTime(iso: entry["updatedAt"]?.string)
          }
          .padding(.top, Zoom.px(4))
        }
      } else {
        HStack(spacing: Zoom.px(6)) {
          title.lineLimit(1)
          number
          lock
          Spacer(minLength: 0)
          stats
        }
        HStack(spacing: Zoom.px(6)) {
          meta
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(8)) {
            status
            PullRequestTime(iso: entry["updatedAt"]?.string)
          }
          .padding(.leading, Zoom.px(8))
          .layoutPriority(1)
        }
      }
    }
    .textStyle(.xs2)
    .foregroundStyle(Theme.mutedForeground)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var number: some View {
    Text(verbatim: "#\(entry["number"]?.int ?? 0)").textStyle(.xs, mono: true).fixedSize()
      .webContextMenu { PullRequestLook.linkMenu(entry) }
  }

  @ViewBuilder private var lock: some View {
    if entry["visibility"]?.string == "private" {
      Icon(.lock, size: 12).webTooltip("Private").accessibilityLabel("Private")
    }
  }

  private var stats: some View {
    HStack(spacing: Zoom.px(6)) {
      if let stack = entry["stack"], !stack.isNull, let ref = PullRequestRef(entry: entry) {
        PullRequestStackChip(model: list, ref: ref, membership: stack, open: open)
      }
      let (additions, deletions) = (entry["additions"]?.int ?? 0, entry["deletions"]?.int ?? 0)
      if additions + deletions > 0 {
        PullRequestStat(additions: additions, deletions: deletions).textStyle(.xs2, mono: true)
          // `leading-4` inside a 16 px line.
          .frame(height: Zoom.px(16))
      }
    }
  }

  @ViewBuilder private var meta: some View {
    let author = entry["author"]
    let login = author?["login"]?.string ?? "ghost"
    if list.matchedElsewhere(entry) {
      HStack(spacing: Zoom.px(4)) {
        Icon(.search, size: 12)
        if width.showsLogin { Text("matched in the description").lineLimit(1) }
      }
      .textStyle(.xs3).padding(.horizontal, Zoom.px(4)).frame(minWidth: Zoom.px(24))
      .overlay { Capsule().strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth) }
      .webTooltip("Matched in the description").accessibilityLabel("matched in the description")
    }
    if list.showsProvider {
      BrandIcon(PullRequestLook.logo(entry["provider"]?.string), size: 12)
    }
    HStack(spacing: Zoom.px(4)) {
      PullRequestAvatar(actor: author, size: 14)
      if width.showsLogin { Text(login).lineLimit(1) }
    }
    .frame(maxWidth: Zoom.px(160), alignment: .leading).fixedSize()
    .webTooltip(author?["name"]?.string.flatMap { $0 == login ? nil : "\($0) (@\(login))" } ?? login)
    Text(entry["repository"]?.string ?? "").lineLimit(1)
    let labels = entry["labels"]?.array ?? []
    let shown = labels.prefix(width.labels)
    ForEach(Array(shown.enumerated()), id: \.offset) { index, label in
      PullRequestLabelChip(label: label, size: .sm, more: index == shown.count - 1 ? labels.count - shown.count : 0)
    }
  }

  // MARK: Status

  /// What an open pull request waits on (`pullRequestRowStatus`).
  private var status: AnyView? {
    guard entry["state"]?.string == "open" else { return nil }
    let checks = entry["checksState"]?.string
    let decision = entry["reviewDecision"]?.string
    let review = PullRequestLook.decision(decision)
    if checks == "failing" { return checked("Checks failing") }
    if let conflict = PullRequestLook.conflict(entry, evenDraft: true) { return word(conflict.icon, conflict.label, conflict.color) }
    if decision == "changes-requested", let review { return word(review.icon, review.label, review.color) }
    if entry["isDraft"]?.bool == true {
      let draft = PullRequestLook.state(entry)
      return word(draft.icon, draft.label, draft.color)
    }
    if entry["viewerReviewRequested"]?.bool == true { return word(.eye, "Your review", Theme.mutedForeground) }
    if checks == "pending" { return checked("Checks running") }
    if decision == "review-required", let review { return word(review.icon, review.label, review.color) }
    if decision == "approved", let review { return checked("Ready to merge") ?? word(review.icon, review.label, review.color) }
    return checked("Checks passing")
  }

  private func word(_ icon: Lucide, _ text: String, _ color: Color) -> AnyView {
    AnyView(
      HStack(spacing: Zoom.px(4)) {
        Icon(icon, size: 12).foregroundStyle(color)
        Text(text).lineLimit(1)
      })
  }

  private func checked(_ text: String) -> AnyView? {
    guard let state = entry["checksState"]?.string, let ref = PullRequestRef(entry: entry) else { return nil }
    return AnyView(PullRequestChecksWord(list: list, ref: ref, state: state, text: text))
  }
}

/// The status word that opens the checks (PullRequestChecksPopover.tsx).
private struct PullRequestChecksWord: View {
  let list: PullRequestListModel
  let ref: PullRequestRef
  let state: String
  let text: String
  @State private var open = false

  var body: some View {
    let mark = PullRequestLook.checks(state)
    Button { open = true } label: {
      HStack(spacing: Zoom.px(4)) {
        Icon(mark.icon, size: 12).foregroundStyle(mark.color)
        Text(text).lineLimit(1)
      }
    }
    .buttonStyle(.webBare)
    .accessibilityHint(mark.label)
    .webPopover(isPresented: $open, align: .start, width: 320) {
      PullRequestChecksList(state: state, load: { try await list.checks(ref) })
    }
  }
}

/// The checks popover's content. `checks` when the pull request is loaded, else they are read when it opens.
struct PullRequestChecksList: View {
  let state: String
  var checks: [JSON]?
  var load: (() async throws -> [JSON])?
  @State private var loaded: [JSON]?
  @State private var error: String?
  @State private var showAll = false

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Text(PullRequestLook.checks(state).label).textStyle(.sm, .medium)
      if let checks { Text(PullRequestLook.summary(checks)).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      if let checks = checks ?? loaded, !checks.isEmpty {
        rows(checks)
      } else {
        Text(error ?? (checks ?? loaded == nil ? "Loading checks…" : "No checks reported")).textStyle(.xs)
          .foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      guard checks == nil, let load else { return }
      do { loaded = try await load() } catch { self.error = PullRequestModel.message(error) }
    }
  }

  @ViewBuilder private func rows(_ checks: [JSON]) -> some View {
    let (attention, running, completed) = PullRequestRules.groupedChecks(checks)
    let collapses = !(attention + running).isEmpty && !completed.isEmpty
    let shown = attention + running + (showAll || !collapses ? completed : [])
    let list = Grid(alignment: .leading, horizontalSpacing: Zoom.px(8), verticalSpacing: Zoom.px(4)) {
      ForEach(Array(shown.enumerated()), id: \.offset) { _, check in
        GridRow {
          PullRequestCheckIcon(check: check)
          Text(check["name"]?.string ?? "").lineLimit(1).webTooltip(check["description"]?.string ?? check["name"]?.string)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(PullRequestLook.check(check).label).foregroundStyle(Theme.mutedForeground).fixedSize().gridColumnAlignment(.trailing)
          if let url = check["url"]?.string {
            Button("Details") { PullRequestLook.open(url) }.buttonStyle(.webBare).foregroundStyle(Theme.primary)
          }
        }
      }
    }
    .textStyle(.xs)
    if shown.count > 12 { WebScrollArea { list.padding(.trailing, Zoom.px(12)) }.frame(height: Zoom.px(256)) } else { list }
    if collapses {
      WebButton(showAll ? "Show less" : "Show all", variant: .ghost, size: .xs) { showAll.toggle() }
    }
  }
}

struct PullRequestCheckIcon: View {
  let check: JSON

  var body: some View {
    let mark = PullRequestLook.check(check)
    if mark.icon == .loaderCircle { WebSpinner(size: 14, color: mark.color) } else { Icon(mark.icon, size: 14).foregroundStyle(mark.color) }
  }
}

/// Whether Shift alone is held, for the rows' quick actions.
@MainActor @Observable final class PullRequestSpeedMode {
  static let shared = PullRequestSpeedMode()
  private(set) var isOn = false
  @ObservationIgnored private var monitor: Any?

  func start() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      let on = event.modifierFlags.intersection([.shift, .command, .control, .option]) == .shift
      if self?.isOn != on { self?.isOn = on }
      return event
    }
  }

  func stop() {
    monitor.map(NSEvent.removeMonitor)
    monitor = nil
    isOn = false
  }
}

/// PullRequestSpeedActions.tsx: close, merge, ready and reopen on the row itself while Shift is held.
private struct PullRequestQuickActions: View {
  let list: PullRequestListModel
  let entry: JSON

  private struct Quick {
    let action: String
    let label: String
    let icon: Lucide
  }

  private var actions: [Quick] {
    let close = Quick(action: "close", label: "Close", icon: .gitPullRequestClosed)
    let offered: [Quick] =
      switch (entry["state"]?.string, entry["isDraft"]?.bool == true) {
      case ("merged", _): []
      case ("closed", _): [Quick(action: "reopen", label: "Reopen", icon: .gitPullRequestArrow)]
      case (_, true): [close, Quick(action: "ready", label: "Ready for review", icon: .gitPullRequestArrow)]
      default: [close, Quick(action: "merge", label: "Merge", icon: .gitMerge)]
      }
    return offered.filter { list.offers($0.action, on: entry) }
  }

  var body: some View {
    let busy = list.acting.contains(PullRequestRows.key(entry))
    if PullRequestSpeedMode.shared.isOn || busy {
      HStack(spacing: Zoom.px(4)) {
        ForEach(actions, id: \.action) { quick in
          let stacked = quick.action == "merge" && entry["stack"].map { !$0.isNull } == true
          WebButton(
            quick.label, icon: quick.icon, variant: quick.action == "close" ? .destructiveOutline : .outline, size: .xs, loading: busy
          ) { if !stacked { Task { await list.act(quick.action, on: entry) } } }
          .disabled(busy)
          .webTooltip(stacked ? "Open this pull request to merge its stack" : "\(quick.label) immediately")
          .accessibilityLabel("\(quick.label) #\(entry["number"]?.int ?? 0)")
        }
      }
      .padding(.trailing, Zoom.px(12))
    }
  }
}
