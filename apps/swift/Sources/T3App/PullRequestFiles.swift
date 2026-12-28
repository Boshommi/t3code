import SwiftUI
import T3Core

/// What the reader has picked in the Code tab.
@MainActor @Observable
final class PullRequestFilesState {
  struct Range: Equatable {
    let path: String
    /// Row indexes; `to` is where the selection ended.
    var from: Int
    var to: Int
    func contains(_ row: Int) -> Bool { (min(from, to)...max(from, to)).contains(row) }
  }

  struct Paint {
    let rows: [ReviewDiffFile.Row]
    let pieces: [[DiffPiece]]
  }

  let folds = DiffFolds()
  /// The lines a comment is being written on.
  var editing: Range?
  var reveal: DiffReveal?
  var lastViewed: String?
  /// Replies being written, by conversation.
  var replies: [String: String] = [:]
  /// Settled conversations opened from their line, and those settled while open.
  var shownThreads: Set<String> = []
  var hidesTests = false
  var paints: [String: Paint] = [:]
  /// How far each file is scrolled sideways while lines do not wrap.
  var offsets: [String: CGFloat] = [:]
  @ObservationIgnored var hovered: ReviewDiffFile?

  func show(_ path: String) { reveal = DiffReveal(path: path, request: (reveal?.request ?? 0) + 1) }

  func paint(_ file: ReviewDiffFile) async {
    guard paints[file.path]?.rows != file.rows else { return }
    let name = file.path.split(separator: "/").last.map(String.init) ?? file.path
    let pieces = await DiffPaint.pieces(file, language: SourceView.Coordinator.language(name))
    if !Task.isCancelled { paints[file.path] = Paint(rows: file.rows, pieces: pieces) }
  }
}

/// PullRequestCodeTab.tsx: the diff with its line conversations, held comments and viewed marks.
struct PullRequestFilesTab: View {
  @Bindable var model: PullRequestModel
  let handoffs: PullRequestHandoffs
  @Bindable var state: PullRequestFilesState
  let width: CGFloat
  @AppStorage("t3code:pull-request-file-tree") private var showsTree = false
  @AppStorage("diffLayout") private var layout = "stacked"
  @AppStorage("diffWrap") private var wraps = true
  @AppStorage("diffIgnoreWhitespace") private var ignoresWhitespace = true
  @State private var commitsShown = 20
  @State private var showsElsewhere = false
  @State private var scrolls: Any?

  var body: some View {
    let files = model.files.map { files in state.hidesTests ? files.filter { !ChangedFileKind.isTest($0.path) } : files }
    VStack(spacing: 0) {
      toolbar(files)
      if let files { content(files) } else if let error = model.diffError { unavailable(error) } else { loading }
    }
    .task(id: "\(model.commit ?? "")|\(model.files == nil)") {
      model.ignoresWhitespace = ignoresWhitespace
      if model.files == nil { await model.loadDiff() }
      if Debug.environment["T3_PR_CODE"]?.contains("open") == true { state.folds.setAll(folded: false) }
      if Debug.environment["T3_PR_CODE"]?.contains("comment") == true, let file = model.files?.first {
        state.editing = .init(path: file.path, from: 2, to: 2)
      }
    }
    .onChange(of: ignoresWhitespace) {
      model.ignoresWhitespace = ignoresWhitespace
      state.editing = nil
    }
    .onAppear { watchScroll() }
    .onDisappear {
      scrolls.map(NSEvent.removeMonitor)
      scrolls = nil
    }
  }

  // MARK: Toolbar

  private func toolbar(_ files: [ReviewDiffFile]?) -> some View {
    HStack(spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(12)) {
        commits
        meta(files)
      }
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(4)) {
        if width < Zoom.px(512) { options } else { layoutToggles }
        if let files, !files.isEmpty {
          let folded = files.allSatisfy(isFolded)
          tool(folded ? .chevronsUpDown : .chevronsDownUp, folded ? "Expand all files" : "Collapse all files") { state.folds.setAll(folded: !folded) }
        }
        if model.files?.contains(where: { ChangedFileKind.isTest($0.path) }) == true {
          tool(.flaskConicalOff, state.hidesTests ? "Show test files" : "Hide test files", on: state.hidesTests) { state.hidesTests.toggle() }
        }
        if files?.isEmpty == false {
          tool(.folderTree, showsTree ? "Hide file tree" : "Show file tree", on: showsTree) { showsTree.toggle() }
        }
      }
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(16)).frame(height: Zoom.px(40))
    .overlay(alignment: .bottom) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
  }

  @ViewBuilder private func tool(_ icon: Lucide, _ label: String, on: Bool? = nil, action: @escaping () -> Void) -> some View {
    if let on {
      WebToggle(icon: icon, label: label, isOn: Binding { on } set: { _ in action() }, variant: .ghost, size: .sm).webTooltip(label, describes: false)
    } else {
      WebButton(icon: icon, label: label, variant: .ghost, size: .iconSm, iconSize: 14, action: action)
    }
  }

  @ViewBuilder private var layoutToggles: some View {
    tool(.pilcrow, ignoresWhitespace ? "Show whitespace changes" : "Hide whitespace changes", on: ignoresWhitespace) { ignoresWhitespace.toggle() }
    WebToggleGroup(
      selection: $layout, options: [.init("stacked", "Stacked diff view", icon: .rows3), .init("split", "Split diff view", icon: .columns2)],
      iconsOnly: true)
    tool(.textWrap, wraps ? "Disable line wrapping" : "Enable line wrapping", on: wraps) { wraps.toggle() }
  }

  private var options: some View {
    WebMenu(align: .end) {
      WebMenuToggle("Hide whitespace changes", isOn: $ignoresWhitespace)
      WebMenuToggle("Wrap lines", isOn: $wraps)
      WebMenuDivider()
      WebMenuPicker(selection: $layout, options: [.init("stacked", "Stacked"), .init("split", "Split")])
    } label: {
      Icon(.settings2, size: 14)
    }
    .buttonStyle(.web(.ghost, size: .iconSm))
    .accessibilityLabel("Diff options").webTooltip("Diff options")
  }

  @ViewBuilder private var commits: some View {
    let all = model.activity?["commits"]?.array ?? []
    let commits = Array(
      model.detail?["provider"]?.string == "github"
        ? all.reversed() : all.sorted { ($0["committedDate"]?.string ?? "") > ($1["committedDate"]?.string ?? "") })
    if !commits.isEmpty {
      let chosen = commits.first { $0["oid"]?.string == model.commit }
      WebMenu(align: .start) {
        [entry(nil, "All commits")] + commits.prefix(commitsShown).map { entry($0["oid"]?.string, $0["messageHeadline"]?.string ?? "") }
        if commits.count > commitsShown {
          [WebMenuEntry(title: "Show more (\(commits.count - commitsShown) left)", staysOpen: true) { commitsShown += 20 }]
        }
      } label: {
        HStack(spacing: Zoom.px(4)) {
          Text(chosen?["messageHeadline"]?.string ?? "All commits").textStyle(.xs, .medium).lineLimit(1)
          Icon(.chevronDown, size: 14).opacity(0.7)
        }
        .frame(maxWidth: Zoom.px(240)).fixedSize(horizontal: chosen == nil, vertical: false)
      }
      .buttonStyle(.web(.secondary, size: .xs))
      .accessibilityLabel("Diff scope: \(chosen?["messageHeadline"]?.string ?? "All commits")")
    }
  }

  private func entry(_ oid: String?, _ title: String) -> WebMenuEntry {
    WebMenuEntry(title: title, detail: oid.map { String($0.prefix(7)) }, mark: .check(model.commit == oid)) {
      if model.commit != oid { model.show(commit: oid) }
    }
  }

  private func meta(_ files: [ReviewDiffFile]?) -> some View {
    let hidden = (model.files?.count ?? 0) - (files?.count ?? 0)
    let commit = model.activity?["commits"]?.array?.first { $0["oid"]?.string == model.commit }
    let reported = state.hidesTests ? 0 : (commit ?? model.detail)?["changedFiles"]?.int ?? 0
    let count = max(reported, files?.count ?? 0)
    return HStack(spacing: Zoom.px(6)) {
      Text(PullRequestLook.plural(count, "file")).monospacedDigit().fixedSize()
      if hidden > 0, width >= Zoom.px(672) {
        dot
        PullRequestLinkText("\(PullRequestLook.plural(hidden, "test file")) hidden") { state.hidesTests = false }.fixedSize()
      }
      if model.tracksViewed, let files, !files.isEmpty {
        dot
        let here = model.detail?["capabilities"]?["viewedFiles"]?.string == "environment"
        Text("\(files.count { model.isViewed($0.path) }) / \(count) \(here ? "viewed in T3 Code" : "viewed")").monospacedDigit().lineLimit(1)
        if here {
          Icon(.info, size: 14).accessibilityLabel("These ticks are kept here, not on the host")
            .webTooltip(
              "This host keeps no shared record of which files you have read, so these ticks are kept by this environment. They follow you between the apps connected to it, but the host's own web UI will not show them."
            )
        }
        if let error = model.viewedError {
          warning(
            "The boxes below are whatever was last read, and empty if nothing has been read yet. \(error)", "Your ticks could not be read")
        }
        if model.viewedTruncated {
          warning(
            "This change has more files than the host will report ticks for in one read, so the count is short and some boxes below start empty.",
            "This count covers only part of the change")
        }
      }
      if model.diffTruncated || !model.withheld.isEmpty {
        dot
        warning("The host withheld part of this diff: a binary file, or a change too large to inline.", "Some of this diff was not shown")
      }
      if model.commit != nil, model.detail?["capabilities"]?["review"]?["inlineComment"]?.bool == true {
        dot
        Icon(.messageSquareOff, size: 14).accessibilityLabel("Line comments are written from the whole change")
          .webTooltip("A comment is anchored to the whole change, so switch to All commits to write one.")
      }
    }
  }

  private var dot: some View { Text("·").opacity(0.5).accessibilityHidden(true) }

  private func warning(_ text: String, _ label: String) -> some View {
    Icon(.triangleAlert, size: 14).foregroundStyle(Theme.warningForeground).accessibilityLabel(label).webTooltip(text)
  }

  // MARK: States

  private var loading: some View {
    VStack(spacing: Zoom.px(12)) {
      WebSpinner(size: 16, color: Theme.mutedForeground)
      Text("Loading pull request diff...").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// PullRequestDiffUnavailableState.tsx
  private func unavailable(_ error: String) -> some View {
    let host = PullRequestLook.hostName(model.detail?["provider"]?.string) ?? "the host"
    let limited = error.range(of: #"(?i)\brate limit\b|\brate[-_]limited\b|\btoo many requests\b"#, options: .regularExpression) != nil
    return ScrollView {
      VStack(spacing: Zoom.px(16)) {
        Icon(.triangleAlert, size: 20).foregroundStyle(Theme.warning)
          .frame(width: Zoom.px(44), height: Zoom.px(44)).background(Theme.warningSurface, in: Circle())
        VStack(spacing: Zoom.px(4)) {
          Text(limited ? "\(host) rate limit reached" : "Couldn't load the changes")
            .textStyle(TextStyle(size: 17, lineHeight: 24), .semibold).foregroundStyle(Theme.foreground)
          Text(
            limited
              ? "\(host) is temporarily limiting requests, so this diff couldn't be loaded. Try again after the limit resets, or view the changes on \(host)."
              : "The environment couldn't load this pull request's diff. Try again, or view the changes on \(host)."
          )
          .textStyle(TextStyle(size: 13, lineHeight: 18)).foregroundStyle(Theme.mutedForeground)
        }
        .multilineTextAlignment(.center).frame(maxWidth: Zoom.px(384))
        HStack(spacing: Zoom.px(8)) {
          WebButton("Try again", icon: .refreshCw, size: .sm) { Task { await model.loadDiff() } }
          WebButton(PullRequestLook.openOnHost(model.detail?["provider"]?.string), icon: .externalLink, variant: .outline, size: .sm) {
            PullRequestLook.open(model.detail?["url"]?.string)
          }
        }
        PullRequestTechnicalDetails(text: error).frame(maxWidth: Zoom.px(512))
      }
      .padding(Zoom.px(40)).frame(maxWidth: .infinity).containerRelativeFrame(.vertical, alignment: .center) { height, _ in max(height, Zoom.px(256)) }
    }
  }

  // MARK: Files

  private struct Placement {
    var threads: [String: [Int: [JSON]]] = [:]
    var drafts: [String: [Int: [ReviewCommentDraft]]] = [:]
    /// Conversations on lines this diff does not show, by path.
    var elsewhere: [(path: String, threads: [JSON])] = []
    /// Held comments whose line a newer commit moved out of the diff.
    var lost: [ReviewCommentDraft] = []
  }

  private func placement(_ files: [ReviewDiffFile]) -> Placement {
    let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    var result = Placement()
    for thread in model.activity?["reviewThreads"]?.array ?? [] {
      let path = thread["path"]?.string ?? ""
      if let line = thread["line"]?.int, let row = byPath[path]?.row(line: line, left: thread["side"]?.string == "left") {
        result.threads[path, default: [:]][row, default: []].append(thread)
      } else if let index = result.elsewhere.firstIndex(where: { $0.path == path }) {
        result.elsewhere[index].threads.append(thread)
      } else {
        result.elsewhere.append((path, [thread]))
      }
    }
    if model.commit == nil {
      for draft in model.drafts {
        let row = byPath[draft.path]?.rows.first { row in
          if row.position == draft.position { return true }
          // A line kept as unchanged once its spacing is ignored.
          return switch draft.position {
          case .added(let new): row.kind == .context && row.new == new
          case .deleted(let old): row.kind == .context && row.old == old
          case .context: false
          }
        }
        if let row { result.drafts[draft.path, default: [:]][row.id, default: []].append(draft) } else { result.lost.append(draft) }
      }
    }
    return result
  }

  private func isFolded(_ file: ReviewDiffFile) -> Bool { state.folds.isFolded(file.path, byDefault: true) }

  @ViewBuilder private func content(_ files: [ReviewDiffFile]) -> some View {
    if files.isEmpty, model.withheld.isEmpty {
      let hidden = model.files?.count ?? 0
      HStack(spacing: Zoom.px(8)) {
        if hidden > 0 {
          Text("\(PullRequestLook.plural(hidden, "test file")) hidden")
          PullRequestLinkText("Show test files", color: Theme.foreground) { state.hidesTests = false }
        } else {
          Text(model.commit == nil ? "This pull request has no file changes." : "This commit has no file changes.")
        }
      }
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(20))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      let placement = placement(files)
      elsewhere(placement)
      HStack(spacing: 0) {
        list(files, placement)
        if showsTree {
          Theme.border.opacity(0.6).frame(width: Theme.borderWidth)
          DiffFileTree(files: files, select: state.show)
            .frame(width: max(Zoom.px(192), min(Zoom.px(320), width * 0.4)))
        }
      }
    }
  }

  @ViewBuilder private func elsewhere(_ placement: Placement) -> some View {
    let count = placement.elsewhere.reduce(0) { $0 + $1.threads.count }
    if count > 0 || !placement.lost.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        if count > 0 {
          Button { showsElsewhere.toggle() } label: {
            HStack(spacing: Zoom.px(6)) {
              Text("Conversations not on the current diff")
              Icon(.chevronRight, size: 14).rotationEffect(.degrees(showsElsewhere ? 90 : 0))
              Text(count.formatted()).monospacedDigit()
              Spacer(minLength: 0)
            }
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
            .contentShape(Rectangle())
          }
          .buttonStyle(.webBare)
          .accessibilityValue(showsElsewhere ? "expanded" : "collapsed")
        }
        if showsElsewhere {
          PullRequestCappedScroll(maxHeight: 256) {
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              ForEach(placement.elsewhere, id: \.path) { group in
                Text(group.path).lineLimit(1).truncationMode(.tail).webTooltip(group.path, describes: false).padding(.horizontal, Zoom.px(12))
                ForEach(group.threads, id: \.id) { thread in
                  if let line = thread["line"]?.int { Text("Line \(line)").padding(.horizontal, Zoom.px(12)) }
                  PullRequestThreadCard(model: model, handoffs: handoffs, state: state, thread: thread)
                }
              }
            }
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(4)).padding(.bottom, Zoom.px(4))
          }
        }
        ForEach(placement.lost) { draft in
          VStack(alignment: .leading, spacing: 0) {
            Text("\(draft.path), \(draft.lineLabel)").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
            PullRequestDraftCard(model: model, draft: draft)
          }
        }
      }
      .overlay(alignment: .bottom) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
    }
  }

  private func list(_ files: [ReviewDiffFile], _ placement: Placement) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
          ForEach(files) { file in
            Section {
              if !isFolded(file) {
                PullRequestFileLines(
                  model: model, handoffs: handoffs, state: state, file: file, threads: placement.threads[file.path] ?? [:],
                  drafts: placement.drafts[file.path] ?? [:], split: layout == "split", wraps: wraps)
              }
              if model.withheld.contains(file.path) { PullRequestWithheldFile(model: model, path: file.path) }
            } header: {
              header(file, files).id(file.path)
            }
          }
          ForEach(model.withheld.filter { path in !files.contains { $0.path == path } }, id: \.self) { path in
            header(ReviewDiffFile(path: path), files)
            PullRequestWithheldFile(model: model, path: path)
          }
        }
        .padding(.trailing, Zoom.px(6)).padding(.bottom, Zoom.px(48))
      }
      .foldsPullRequestHeader()
      .onChange(of: state.reveal, initial: true) {
        guard let path = state.reveal?.path, files.contains(where: { $0.path == path }) else { return }
        state.folds.set(path, folded: false)
        proxy.scrollTo(path, anchor: .top)
      }
    }
  }

  private func header(_ file: ReviewDiffFile, _ files: [ReviewDiffFile]) -> some View {
    let folded = isFolded(file)
    let toggle = { state.folds.set(file.path, folded: !folded) }
    return PullRequestHovering { hovering in
      HStack(spacing: Zoom.px(8)) {
        Button(action: toggle) {
          HStack(spacing: Zoom.px(8)) {
            Icon(folded ? .chevronRight : .chevronDown, size: 16).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(20))
              .padding(.trailing, Zoom.px(4))
            DiffChangeIcon(change: file.change).frame(width: Zoom.px(16), height: Zoom.px(16))
            HStack(spacing: Zoom.px(4)) {
              if let old = file.oldPath {
                Text(old).foregroundStyle(Theme.mutedForeground)
                Icon(.arrowRight, size: 12).foregroundStyle(Theme.mutedForeground)
              }
              Text(file.path)
            }
            .textStyle(.xs).foregroundStyle(Theme.codeForeground).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .accessibilityLabel(folded ? "Expand diff" : "Collapse diff").accessibilityValue(file.path)
        PullRequestStat(additions: file.additions, deletions: file.deletions).textStyle(.xs2, mono: true)
        if model.tracksViewed { viewed(file, files).padding(.leading, Zoom.px(4)) }
      }
      .padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(model.tracksViewed ? 5 : 12))
      .frame(height: Zoom.px(32))
      .background(Theme.background)
      .overlay(alignment: .leading) { if hovering { Theme.codeForeground.opacity(0.24).frame(width: Zoom.px(3)) } }
    }
    .webContextMenu { WebMenuItem("Copy path", icon: .copy) { copyToPasteboard(file.path) } }
  }

  /// ⇧-click marks every file from the last one toggled.
  private func viewed(_ file: ReviewDiffFile, _ files: [ReviewDiffFile]) -> some View {
    let stale = model.changedSinceViewed(file.path)
    let isOn = Binding { model.isViewed(file.path) } set: { on in
      var range = [file]
      if NSEvent.modifierFlags.contains(.shift), let index = files.firstIndex(where: { $0.path == file.path }),
        let anchor = files.firstIndex(where: { $0.path == state.lastViewed })
      {
        range = Array(files[min(index, anchor)...max(index, anchor)])
      }
      for file in range { state.folds.set(file.path, folded: on ? true : nil) }
      state.lastViewed = file.path
      model.setViewed(range, on)
    }
    return HStack(spacing: Zoom.px(6)) {
      WebCheckbox(isOn: isOn).accessibilityLabel(stale ? "Changed" : "Viewed")
      Text(stale ? "Changed" : "Viewed").textStyle(.xs2).foregroundStyle(stale ? Theme.warningForeground : Theme.mutedForeground)
        .onTapGesture { isOn.wrappedValue.toggle() }
        .webTooltip(stale ? "This file has been pushed to since you marked it viewed." : nil, side: .bottom)
    }
    .frame(width: Zoom.px(72), alignment: .leading)
    .disabled(!model.canWrite)
  }

  /// Sideways scrolling of unwrapped lines, which lazy rows cannot share a scroll view for.
  private func watchScroll() {
    guard scrolls == nil else { return }
    let state = state
    scrolls = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      guard !UserDefaults.standard.bool(forKey: "diffWrap"), abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let file = state.hovered
      else { return event }
      let longest = file.rows.lazy.map(\.text.count).max() ?? 0
      let next = (state.offsets[file.path] ?? 0) - event.scrollingDeltaX
      state.offsets[file.path] = min(max(0, next), max(0, Zoom.px(CGFloat(longest) * 7.8 - 200)))
      return nil
    }
  }
}

/// `WithheldFileNotice`.
private struct PullRequestWithheldFile: View {
  let model: PullRequestModel
  let path: String
  @State private var status = "withheld"

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Icon(.triangleAlert, size: 14).foregroundStyle(Theme.warning)
      Text(status == "error" ? "Couldn't load this diff." : "Diff too large to display.")
      if model.withheldReadable {
        WebButton(status == "loading" ? "Loading..." : status == "error" ? "Retry" : "Load diff", variant: .warningOutline, size: .micro) {
          status = "loading"
          Task { if await !model.loadWithheld(path) { status = "error" } }
        }
        .disabled(status == "loading")
      }
    }
    .textStyle(.xs).foregroundStyle(Theme.warningForeground)
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.warning.opacity(0.08))
  }
}

/// As high as its content, up to a limit it scrolls in.
struct PullRequestCappedScroll<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder let content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    WebScrollArea { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
      .frame(height: min(max(1, height), Zoom.px(maxHeight)))
  }
}

/// A technical message, folded away.
struct PullRequestTechnicalDetails: View {
  let text: String
  @State private var isOpen = false

  var body: some View {
    VStack(spacing: Zoom.px(8)) {
      Button { isOpen.toggle() } label: {
        HStack(spacing: Zoom.px(4)) {
          Icon(isOpen ? .chevronDown : .chevronRight, size: 12)
          Text("Technical details").textStyle(.xs)
        }
        .foregroundStyle(Theme.mutedForeground)
      }
      .buttonStyle(.webBare)
      if isOpen {
        PullRequestCappedScroll(maxHeight: 160) {
          Text(text).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
            .padding(Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .box(Theme.muted.opacity(0.4), border: Theme.border, radius: Theme.Radius.lg)
      }
    }
  }
}

/// A file's lines, stacked or side by side, with what is written under them.
struct PullRequestFileLines: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let state: PullRequestFilesState
  let file: ReviewDiffFile
  let threads: [Int: [JSON]]
  let drafts: [Int: [ReviewCommentDraft]]
  /// Marks of the review guide, by row.
  var notes: [Int: [(marker: String, title: String)]] = [:]
  var split = false
  var wraps = true

  private struct Line: Identifiable {
    let id: Int
    var left: ReviewDiffFile.Row?
    var right: ReviewDiffFile.Row?
  }

  /// Stacked, every row is its own line; side by side, a removed line faces the added one in its place.
  private var lines: [Line] {
    guard split else { return file.rows.map { Line(id: $0.id, right: $0) } }
    var lines: [Line] = []
    var index = 0
    while index < file.rows.count {
      let row = file.rows[index]
      guard row.kind == .removed || row.kind == .added else {
        lines.append(Line(id: row.id, left: row, right: row))
        index += 1
        continue
      }
      let end = file.rows[index...].firstIndex { $0.kind != .removed && $0.kind != .added } ?? file.rows.count
      let removed = file.rows[index..<end].filter { $0.kind == .removed }
      let added = file.rows[index..<end].filter { $0.kind == .added }
      for at in 0..<max(removed.count, added.count) {
        let (left, right) = (removed.indices.contains(at) ? removed[at] : nil, added.indices.contains(at) ? added[at] : nil)
        lines.append(Line(id: (left ?? right)!.id, left: left, right: right))
      }
      index = end
    }
    return lines
  }

  var body: some View {
    let digits = String(file.rows.last { $0.new != nil }?.new ?? 0).count
    let paint = state.paints[file.path]
    let pieces = paint?.rows == file.rows ? paint?.pieces : nil
    if file.rows.isEmpty {
      Text(file.isBinary ? "Binary file" : file.change == .renamed ? "Renamed without changes" : "No text diff for this file.")
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    }
    ForEach(lines) { line in
      let row = line.right ?? line.left
      if let row, row.kind == .hunk {
        let gap = file.gap(before: row)
        if gap > 0 {
          PullRequestDiffGap(
            title: "\(gap.formatted()) unmodified line\(gap == 1 ? "" : "s")", icon: row.id == 0 ? .chevronUp : .chevronsUpDown, digits: digits
          ) { Task { await model.expand(file.path, at: row.id) } }
        }
      } else if let row, row.kind == .note {
        Text(row.text).textStyle(.xs2).foregroundStyle(Theme.mutedForeground).padding(.leading, Zoom.px(PullRequestDiffLine.gutter(digits) + 9))
          .frame(height: Zoom.px(20))
      } else {
        VStack(spacing: 0) {
          HStack(alignment: .top, spacing: 0) {
            if split {
              half(line.left, pieces, digits, old: true)
              half(line.right, pieces, digits, old: false)
            } else {
              half(line.right, pieces, digits, old: false)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .onHover { if $0 { state.hovered = file } }
          under(line, digits)
        }
      }
    }
    .task(id: file.rows.count) { await state.paint(file) }
    if !file.rows.isEmpty, !file.isComplete, file.change != .added, file.change != .deleted {
      PullRequestDiffGap(title: "More unchanged context may be available", icon: .chevronDown, digits: digits) {
        Task { await model.expand(file.path, at: nil) }
      }
    }
    Color.clear.frame(height: Zoom.px(8))
  }

  private func half(_ row: ReviewDiffFile.Row?, _ pieces: [[DiffPiece]]?, _ digits: Int, old: Bool) -> some View {
    let settled = row.map { row in (threads[row.id] ?? []).filter { $0["isResolved"]?.bool == true } } ?? []
    return PullRequestSelectableLine(
      state: state, path: file.path, row: row, commentable: row?.position != nil && model.canCommentInline, takesRanges: model.takesRanges,
      gutter: PullRequestDiffLine.gutter(digits)
    ) {
      PullRequestDiffLine(
        row: row, pieces: row.flatMap { row in pieces.flatMap { $0.indices.contains(row.id) ? $0[row.id] : nil } }, old: old, digits: digits,
        wraps: wraps, offset: state.offsets[file.path] ?? 0,
        selected: row.map { state.editing?.path == file.path && state.editing?.contains($0.id) == true } ?? false)
    }
    .overlay(alignment: .topTrailing) {
      if !old, !settled.isEmpty { PullRequestSettledThreads(state: state, threads: settled).padding(.trailing, Zoom.px(12)) }
    }
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder private func under(_ line: Line, _ digits: Int) -> some View {
    let ids = Set([line.left?.id, line.right?.id].compactMap { $0 })
    let threads = ids.sorted().flatMap { self.threads[$0] ?? [] }
      .filter { $0["isResolved"]?.bool != true || state.shownThreads.contains($0.id ?? "") }
    let drafts = ids.sorted().flatMap { self.drafts[$0] ?? [] }
    let range = state.editing.flatMap { $0.path == file.path && ids.contains($0.to) ? $0 : nil }
    let marks = ids.sorted().flatMap { notes[$0] ?? [] }
    if !threads.isEmpty || !drafts.isEmpty || range != nil || !marks.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        if !marks.isEmpty {
          PullRequestFlow(spacing: Zoom.px(12), lineSpacing: Zoom.px(4)) {
            ForEach(marks, id: \.marker) { mark in
              HStack(spacing: Zoom.px(6)) {
                PullRequestNoteMarker(mark.marker)
                Text(mark.title).textStyle(.xs).foregroundStyle(Theme.foreground)
              }
            }
          }
          .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(4))
        }
        ForEach(threads, id: \.id) { thread in
          PullRequestThreadCard(model: model, handoffs: handoffs, state: state, thread: thread)
            // A conversation seen open stays when it is settled, so it does not vanish under the reader.
            .onAppear { state.shownThreads.insert(thread.id ?? "") }
        }
        ForEach(drafts) { draft in PullRequestDraftCard(model: model, draft: draft) }
        if let range { PullRequestLineEditor(model: model, add: { add($0, range) }, cancel: { state.editing = nil }) }
      }
      .padding(.vertical, Zoom.px(4)).padding(.leading, Zoom.px(1))
      .background(Theme.diffBuffer)
      .padding(.leading, Zoom.px(PullRequestDiffLine.gutter(digits) + 9))
      .background(Theme.diffContext)
    }
  }

  private func add(_ body: String, _ range: PullRequestFilesState.Range) {
    guard let anchor = file.anchor(from: range.from, to: range.to, ranged: model.takesRanges) else {
      WebToasts.show(.info, "Comments must be anchored to a line within the diff.")
      return
    }
    model.setDrafts(
      model.drafts + [ReviewCommentDraft(path: file.path, oldPath: file.oldPath, position: anchor.position, start: anchor.start, body: body)])
    state.editing = nil
  }
}

/// A click on the number or the plus writes a comment there; ⇧-click takes the lines in between too.
private struct PullRequestSelectableLine<Content: View>: View {
  let state: PullRequestFilesState
  let path: String
  let row: ReviewDiffFile.Row?
  let commentable: Bool
  let takesRanges: Bool
  let gutter: CGFloat
  @ViewBuilder let content: Content
  @State private var hovering = false

  var body: some View {
    content
      .overlay(alignment: .topLeading) {
        if commentable, let row {
          Color.clear.frame(width: Zoom.px(gutter)).frame(maxHeight: .infinity).contentShape(Rectangle()).onTapGesture { pick(row.id) }
            .accessibilityHidden(true)
          if hovering {
            Button { pick(row.id) } label: {
              Icon(.plus, size: 14).foregroundStyle(Theme.primaryForeground)
                .frame(width: Zoom.px(20), height: Zoom.px(20))
                .background(Theme.primary, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
            }
            .buttonStyle(.webBare)
            .padding(.leading, Zoom.px(gutter - 10))
            .accessibilityLabel("Comment on line \(row.position?.line ?? 0)")
          }
        }
      }
      .onHover { hovering = $0 }
  }

  private func pick(_ row: Int) {
    if takesRanges, NSEvent.modifierFlags.contains(.shift), let range = state.editing, range.path == path {
      state.editing = .init(path: path, from: range.from, to: row)
    } else {
      state.editing = .init(path: path, from: row, to: row)
    }
  }
}

/// Settled conversations behind their authors' pictures, on the commented line itself.
private struct PullRequestSettledThreads: View {
  let state: PullRequestFilesState
  let threads: [JSON]

  var body: some View {
    let ids = Set(threads.compactMap(\.id))
    let expanded = ids.isSubset(of: state.shownThreads)
    let label = threads.count == 1 ? "Resolved conversation" : "\(threads.count) resolved conversations"
    var seen: Set<String> = []
    let authors = threads.flatMap { $0["comments"]?.array ?? [] }.map { $0["author"] ?? .null }
      .filter { seen.insert($0["login"]?.string ?? "ghost").inserted }
    Button { if expanded { state.shownThreads.subtract(ids) } else { state.shownThreads.formUnion(ids) } } label: {
      HStack(spacing: Zoom.px(-4)) {
        ForEach(Array(authors.prefix(3).enumerated()), id: \.offset) { _, author in
          PullRequestAvatar(actor: author).background { Circle().fill(Theme.background).padding(-1) }
        }
      }
      .frame(height: Zoom.px(20))
    }
    .buttonStyle(.webBare)
    .accessibilityLabel(label).accessibilityValue(expanded ? "expanded" : "collapsed")
    .webTooltip(label, side: .leading, describes: false)
  }
}
