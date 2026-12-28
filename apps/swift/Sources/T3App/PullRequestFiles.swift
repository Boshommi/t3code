import SwiftUI
import T3Core

/// What the reader has picked in the Files tab.
@MainActor @Observable
final class PullRequestFilesState {
  struct Range: Equatable {
    let path: String
    /// Row indexes; `to` is where the selection ended.
    var from: Int
    var to: Int
    func contains(_ row: Int) -> Bool { (min(from, to)...max(from, to)).contains(row) }
  }

  let folds = DiffFolds()
  var selection: Range?
  var editing: Range?
  var reveal: DiffReveal?
  var lastViewed: String?

  func show(_ path: String) { reveal = DiffReveal(path: path, request: (reveal?.request ?? 0) + 1) }
}

/// The review: file tree, diff with line conversations, held comments and
/// viewed marks (PullRequestCodeTab.tsx).
struct PullRequestFilesTab: View {
  let model: PullRequestModel
  let state: PullRequestFilesState
  @AppStorage("pullRequestFileTree") private var showsTree = true

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if let files = model.files {
        if files.isEmpty, model.withheld.isEmpty {
          ContentUnavailableView("No changes", systemImage: "checkmark.circle")
        } else {
          HStack(spacing: 0) {
            if showsTree {
              DiffFileTree(files: files, isViewed: model.isViewed, select: state.show).frame(width: Zoom.px(240))
              Divider()
            }
            list(files)
          }
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: "\(model.commit ?? "")|\(model.files == nil)") { if model.files == nil { await model.loadDiff() } }
  }

  private var toolbar: some View {
    HStack(spacing: Zoom.px(10)) {
      Button { showsTree.toggle() } label: { Image(systemName: "sidebar.left") }
        .help(showsTree ? "Hide file tree" : "Show file tree").accessibilityLabel(showsTree ? "Hide file tree" : "Show file tree")
      let commits = model.activity?["commits"]?.array ?? []
      if !commits.isEmpty {
        Picker("Changes", selection: Binding(get: { model.commit ?? "" }, set: { model.show(commit: $0.isEmpty ? nil : $0) })) {
          Text("All commits").tag("")
          Divider()
          ForEach(commits.reversed(), id: \.self["oid"]) { commit in
            Text("\(String((commit["oid"]?.string ?? "").prefix(7)))  \(commit["messageHeadline"]?.string ?? "")").tag(commit["oid"]?.string ?? "")
          }
        }
        .labelsHidden().frame(maxWidth: Zoom.px(260))
      }
      if let files = model.files {
        if model.tracksViewed {
          Text("\(files.count { model.isViewed($0.path) }) of \(files.count) viewed").foregroundStyle(.secondary)
        }
        Spacer()
        Button("Collapse all") { state.folds.setAll(folded: true) }
        Button("Expand all") { state.folds.setAll(folded: false) }
      } else {
        Spacer()
      }
    }
    .font(.ui(.callout))
    .buttonStyle(.borderless)
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
  }

  private struct Placement {
    var threads: [String: [Int: [JSON]]] = [:]
    var drafts: [String: [Int: [ReviewCommentDraft]]] = [:]
    /// Conversations on lines this diff does not show.
    var elsewhere: [JSON] = []
  }

  private func placement(_ files: [ReviewDiffFile]) -> Placement {
    let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    var result = Placement()
    for thread in model.activity?["reviewThreads"]?.array ?? [] {
      if model.commit == nil, let path = thread["path"]?.string, let line = thread["line"]?.int,
        let row = byPath[path]?.row(line: line, left: thread["side"]?.string == "left")
      {
        result.threads[path, default: [:]][row, default: []].append(thread)
      } else {
        result.elsewhere.append(thread)
      }
    }
    if model.commit == nil {
      for draft in model.drafts {
        let row = byPath[draft.path]?.rows.firstIndex { $0.position == draft.position } ?? -1
        result.drafts[draft.path, default: [:]][row, default: []].append(draft)
      }
    }
    return result
  }

  private func list(_ files: [ReviewDiffFile]) -> some View {
    let placement = placement(files)
    return ReviewDiffList(
      files: files, folds: state.folds, foldedByDefault: model.isViewed, reveal: state.reveal,
      lead: { lead(placement) },
      headerEnd: { file in
        let threads = placement.threads[file.path]?.values.joined().count { $0["isResolved"]?.bool != true } ?? 0
        if threads > 0 { Label("\(threads)", systemImage: "text.bubble").foregroundStyle(.secondary).help("Open conversations") }
        if model.tracksViewed { viewedToggle(file, files) }
      },
      row: { file, row in
        PullRequestDiffRow(
          model: model, state: state, file: file, row: row, threads: placement.threads[file.path]?[row.id] ?? [],
          drafts: placement.drafts[file.path]?[row.id] ?? [])
      })
  }

  @ViewBuilder private func lead(_ placement: Placement) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if model.commit != nil {
        Text("One commit is shown. Switch to all commits to comment on lines.").foregroundStyle(.secondary)
      }
      if model.diffTruncated, model.withheld.isEmpty {
        Text("Some files could not be shown here (binary or too large).").foregroundStyle(.secondary)
      }
      ForEach(model.withheld, id: \.self) { path in WithheldFile(model: model, path: path) }
      // Held comments whose line a newer commit moved out of the diff can still be sent or removed.
      let lost = placement.drafts.values.compactMap { $0[-1] }.joined()
      ForEach(Array(lost)) { draft in PullRequestDraftCard(model: model, draft: draft, showsPath: true) }
      if !placement.elsewhere.isEmpty {
        DisclosureGroup("\(placement.elsewhere.count) conversation\(placement.elsewhere.count == 1 ? "" : "s") on lines not shown here") {
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            ForEach(Array(placement.elsewhere.enumerated()), id: \.element.id) { _, thread in
              PullRequestThreadCard(model: model, thread: thread, openFile: state.show)
            }
          }
          .padding(.top, Zoom.px(6))
        }
      }
    }
    .font(.ui(.callout))
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
  }

  private struct WithheldFile: View {
    let model: PullRequestModel
    let path: String
    @State private var loading = false

    var body: some View {
      HStack {
        Text(path).font(Theme.Text.mono).lineLimit(1).truncationMode(.middle)
        Text("too large to show with the rest").foregroundStyle(.secondary)
        if model.withheldReadable {
          Button("Load") {
            loading = true
            Task {
              await model.loadWithheld(path)
              loading = false
            }
          }
          .disabled(loading)
        }
      }
    }
  }

  /// ⇧-click marks every file from the last one toggled.
  private func viewedToggle(_ file: ReviewDiffFile, _ files: [ReviewDiffFile]) -> some View {
    let viewed = model.isViewed(file.path)
    return HStack(spacing: Zoom.px(6)) {
      if model.changedSinceViewed(file.path) {
        Text("Changed").font(.ui(.caption)).foregroundStyle(Theme.warning).help("Changed since you viewed it")
      }
      Toggle("Viewed", isOn: Binding(get: { viewed }, set: { on in
        var range = [file]
        if NSEvent.modifierFlags.contains(.shift), let index = files.firstIndex(where: { $0.path == file.path }),
          let anchor = files.firstIndex(where: { $0.path == state.lastViewed })
        {
          range = Array(files[min(index, anchor)...max(index, anchor)])
        }
        for file in range { state.folds.set(file.path, folded: on ? true : nil) }
        state.lastViewed = file.path
        model.setViewed(range, on)
      }))
      .toggleStyle(.checkbox)
      .disabled(!model.canWrite)
      .help("Mark as viewed. Shift-click marks every file since the last one you marked.")
    }
    .font(.ui(.caption))
  }
}

/// A diff line in a review: selecting it for a comment, and what is said about it.
private struct PullRequestDiffRow: View {
  let model: PullRequestModel
  let state: PullRequestFilesState
  let file: ReviewDiffFile
  let row: ReviewDiffFile.Row
  let threads: [JSON]
  let drafts: [ReviewCommentDraft]
  @State private var hovering = false

  private var commentable: Bool { row.position != nil && model.canCommentInline }

  var body: some View {
    let selected = state.selection?.path == file.path && state.selection?.contains(row.id) == true
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      ReviewDiffLine(row: row, selected: selected)
        .overlay(alignment: .leading) { if commentable { gutter(selected) } }
        .onHover { hovering = $0 }
      if !threads.isEmpty || !drafts.isEmpty || state.editing.map({ $0.path == file.path && $0.to == row.id }) == true {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          ForEach(threads, id: \.id) { thread in PullRequestThreadCard(model: model, thread: thread) }
          ForEach(drafts) { draft in PullRequestDraftCard(model: model, draft: draft) }
          if let range = state.editing, range.path == file.path, range.to == row.id {
            PullRequestLineEditor(model: model, state: state, file: file, range: range)
          }
        }
        .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(6))
        .frame(maxWidth: Zoom.px(760), alignment: .leading)
      }
    }
  }

  /// The line numbers select (⇧-click extends); the plus comments on the selection.
  private func gutter(_ selected: Bool) -> some View {
    HStack(spacing: 0) {
      Color.clear.frame(width: Zoom.px(84)).contentShape(Rectangle())
        .onTapGesture {
          if NSEvent.modifierFlags.contains(.shift), model.takesRanges, let range = state.selection, range.path == file.path {
            state.selection = .init(path: file.path, from: range.from, to: row.id)
          } else {
            state.selection = .init(path: file.path, from: row.id, to: row.id)
          }
        }
        .help(model.takesRanges ? "Click to select a line, shift-click to select a range" : "Click to select a line")
      Button {
        let range = state.selection
        state.editing = range?.path == file.path && range?.contains(row.id) == true ? range : .init(path: file.path, from: row.id, to: row.id)
        state.selection = state.editing
      } label: {
        Image(systemName: "plus").font(.scaled(9, weight: .bold)).foregroundStyle(.white)
          .frame(width: Zoom.px(16), height: Zoom.px(16))
          .background(Theme.primary, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
      }
      .buttonStyle(.plain)
      .opacity(hovering || (selected && state.selection?.to == row.id) ? 1 : 0)
      .accessibilityLabel("Comment on line \(row.position?.line ?? 0)")
    }
  }
}

/// Writes one line comment into the pending review.
private struct PullRequestLineEditor: View {
  let model: PullRequestModel
  let state: PullRequestFilesState
  let file: ReviewDiffFile
  let range: PullRequestFilesState.Range
  @State private var text = ""

  private var anchor: (position: ReviewPosition, start: ReviewPosition?)? {
    file.anchor(from: range.from, to: range.to, ranged: model.takesRanges)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      if let anchor {
        Text("Comment on \(ReviewCommentDraft(path: file.path, oldPath: nil, position: anchor.position, start: anchor.start, body: "").lineLabel)")
          .font(.ui(.caption)).foregroundStyle(.secondary)
      }
      PullRequestTextBox(model: model, placeholder: "Leave a comment", text: $text, minHeight: 60, focusOnAppear: true, submit: add)
      HStack {
        Text("Sent when you finish the review.").font(.ui(.caption)).foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", action: close)
        Button("Add to review", action: add).buttonStyle(.borderedProminent)
          .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(Zoom.px(10))
    .background(.background, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
    .overlay { RoundedRectangle(cornerRadius: Zoom.px(8)).stroke(Theme.border) }
  }

  private func close() {
    state.editing = nil
    state.selection = nil
  }

  private func add() {
    guard let anchor, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    let draft = ReviewCommentDraft(path: file.path, oldPath: file.oldPath, position: anchor.position, start: anchor.start, body: text)
    model.setDrafts(model.drafts + [draft])
    close()
  }
}

/// A line comment waiting for the review to be submitted.
struct PullRequestDraftCard: View {
  let model: PullRequestModel
  let draft: ReviewCommentDraft
  var showsPath = false
  @State private var editing: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack {
        Text("Pending").foregroundStyle(Theme.warning)
        Text((showsPath ? draft.path + ", " : "") + draft.lineLabel).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        Spacer()
        if editing == nil { Button("Edit") { editing = draft.body } }
        Button("Remove") { model.setDrafts(model.drafts.filter { $0.id != draft.id }) }
      }
      .font(.ui(.caption)).buttonStyle(.borderless)
      if let text = editing {
        PullRequestTextBox(
          model: model, placeholder: "Edit comment", text: Binding(get: { text }, set: { editing = $0 }), minHeight: 60,
          focusOnAppear: true, submit: save)
        HStack {
          Spacer()
          Button("Cancel") { editing = nil }
          Button("Save", action: save).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      } else {
        MarkdownView(text: draft.body).textSelection(.enabled)
      }
    }
    .padding(Zoom.px(10))
    .background(Theme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: Zoom.px(8)))
  }

  private func save() {
    guard let text = editing, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    model.setDrafts(model.drafts.map { held in
      var held = held
      if held.id == draft.id { held.body = text }
      return held
    })
    editing = nil
  }
}
