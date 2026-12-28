import SwiftUI
import T3Core

/// A search typed in the sidebar: titles match at once, messages when the servers answer.
@MainActor @Observable final class SidebarSearch {
  struct Result: Identifiable, Equatable {
    let row: ThreadRow
    /// Where the words were found, for matches in messages.
    var match: AppModel.SearchMatch?
    var id: String { row.id }
  }

  private(set) var results: [Result] = []
  private(set) var searching = false
  private(set) var failed = false
  /// The result Return opens; the first until the arrows or the pointer move it.
  var highlight = 0
  var byKeyboard = false

  func run(_ query: String, state: AppState) async {
    guard !query.isEmpty else {
      (results, searching, failed) = ([], false, false)
      return
    }
    highlight = 0
    let titles = state.list.all.filter { row in
      row.title.localizedStandardContains(query) || (row.pullRequest.map { query.contains($0.text) } ?? false)
    }
    let old = results
    results = titles.map { row in Result(row: row, match: old.first { $0.id == row.id }?.match) }
    guard query.count >= 2 else { return }
    searching = true
    defer { searching = false }
    // Waits for a pause in typing before asking the servers.
    guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
    var found: [String: AppModel.SearchMatch] = [:]
    for model in state.environments where model.phase == .live {
      for match in await model.searchThreads(query) where found["\(model.key)|\(match.threadId)"] == nil && match.source != "title" {
        found["\(model.key)|\(match.threadId)"] = match
      }
    }
    guard !Task.isCancelled else { return }
    failed = !state.environments.contains { $0.phase == .live }
    let listed = Set(titles.map(\.id))
    results = titles.map { Result(row: $0, match: found[$0.id]) }
      + state.list.all.filter { !listed.contains($0.id) && found[$0.id] != nil }
      .sorted { (found[$0.id]?.quality ?? 1) > (found[$1.id]?.quality ?? 1) }
      .map { Result(row: $0, match: found[$0.id]) }
  }

  func move(_ step: Int, count: Int) {
    guard count > 0 else { return }
    byKeyboard = true
    highlight = min(max(highlight + step, 0), count - 1)
  }
}

struct SidebarSearchField: View {
  @Bindable var model: SidebarModel
  let search: SidebarSearch
  let state: AppState
  var focused: FocusState<Bool>.Binding
  @State private var hovered = false

  var body: some View {
    let recents = RecentSearches.shared.queries
    HStack(spacing: Zoom.px(8)) {
      Icon(.search, size: 16).foregroundStyle(SidebarTone.control)
      TextField("", text: $model.query)
        .textFieldStyle(.plain)
        .font(.scaled(14, weight: .medium))
        .focused(focused)
        .overlay(alignment: .leading) {
          if model.query.isEmpty {
            Text("Search").font(.scaled(14, weight: .medium)).foregroundStyle(Theme.mutedForeground).allowsHitTesting(false)
          }
        }
        .accessibilityLabel("Search threads")
        .onSubmit(open)
        .onKeyPress(.downArrow) {
          search.move(1, count: model.query.isEmpty ? recents.count : search.results.count)
          return .handled
        }
        .onKeyPress(.upArrow) {
          search.move(-1, count: model.query.isEmpty ? recents.count : search.results.count)
          return .handled
        }
        .onKeyPress(.escape) {
          if model.query.isEmpty { focused.wrappedValue = false } else { model.query = "" }
          return .handled
        }
      if !model.query.isEmpty {
        RowButton(label: "Clear thread search", icon: .x, size: 12, pad: 4) { model.query = "" }
      }
    }
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(32))
    .frame(maxWidth: .infinity)
    .background(hovered || focused.wrappedValue ? Theme.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
    .overlay {
      if focused.wrappedValue { RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.primary.opacity(0.7)) }
    }
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .onTapGesture { focused.wrappedValue = true }
  }

  private func open() {
    if model.query.isEmpty {
      if let query = RecentSearches.shared.queries[safe: search.highlight] { model.query = query }
    } else if let result = search.results[safe: search.highlight] {
      SidebarSearch.open(result, query: model.query, state: state)
    }
  }
}

extension SidebarSearch {
  /// Opening a result keeps the search.
  static func open(_ result: Result, query: String, state: AppState) {
    RecentSearches.shared.remember(query)
    SidebarModel.shared.sheet = false
    state.open(result.row)
  }
}

struct SidebarSearchResults: View {
  let search: SidebarSearch
  let state: AppState
  let query: String

  var body: some View {
    let lookup = SidebarLookup(state)
    ScrollViewReader { proxy in
      ScrollView {
        TimelineView(.everyMinute) { tick in
          LazyVStack(alignment: .leading, spacing: Zoom.px(1)) {
            ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
              ResultRow(
                result: result, project: lookup.icon(result.row.environment, result.row.projectId), query: query,
                time: RowTime.label(result.row.activityAt, now: tick.date), highlighted: index == search.highlight,
                ringed: index == search.highlight && search.byKeyboard, open: result.id == state.selectionTag
              )
              .equatable()
              .onTapGesture { SidebarSearch.open(result, query: query, state: state) }
              .onHover { inside in
                if inside {
                  search.byKeyboard = false
                  search.highlight = index
                }
              }
              .onDrag { ThreadDrag.provider(result.row) }
              .contextMenu { ThreadMenu { ThreadActions(state: state, row: result.row).groups } }
            }
            if let note {
              Text(note).font(.scaled(12)).foregroundStyle(Theme.mutedForeground.opacity(0.6))
                .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(search.results.isEmpty ? 24 : 8))
            }
          }
          .padding(.horizontal, Zoom.px(8)).padding(.bottom, Zoom.px(8))
        }
      }
      .onChange(of: search.highlight) { _, index in
        if search.byKeyboard, let id = search.results[safe: index]?.id { proxy.scrollTo(id) }
      }
    }
  }

  private var note: String? {
    if search.searching { return "Searching thread messages…" }
    if search.failed { return "Couldn't search thread messages" }
    return search.results.isEmpty ? "No threads found" : nil
  }
}

private struct ResultRow: View, Equatable {
  let result: SidebarSearch.Result
  let project: ProjectIconInfo
  let query: String
  let time: String
  let highlighted: Bool
  let ringed: Bool
  let open: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.radiusSmall)
    HStack(alignment: .top, spacing: Zoom.px(10)) {
      ProjectIconView(info: project).padding(.top, Zoom.px(2))
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Zoom.px(10)) {
          Text(result.row.title).font(.scaled(14, weight: .medium)).foregroundStyle(Theme.foreground).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let pull = result.row.pullRequest, query.contains(pull.text) { PullRequestMark(badge: pull).font(.scaled(12)) }
          Text(time).font(.scaled(12)).monospacedDigit().foregroundStyle(Theme.mutedForeground.opacity(0.55))
            .frame(minWidth: Zoom.px(32), alignment: .trailing)
        }
        .frame(height: Zoom.px(20))
        if let match = result.match, !match.snippet.isEmpty {
          HStack(spacing: Zoom.px(4)) {
            Text(match.source == "user" ? "You:" : "Agent:")
              .foregroundStyle(match.source == "user" ? ThreadBadge.Tone.infoText : ThreadBadge.Tone.successText).fixedSize()
            Text(Self.excerpt(match.snippet, query)).foregroundStyle(Theme.mutedForeground.opacity(0.85)).lineLimit(1)
          }
          .font(.scaled(12)).frame(height: Zoom.px(16))
        }
      }
    }
    .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(4))
    .frame(minHeight: Zoom.px(36))
    .background(highlighted || open ? Theme.sidebarRowHover : .clear, in: shape)
    .overlay { if ringed { shape.strokeBorder(Theme.primary, lineWidth: 2) } }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
  }

  private static func excerpt(_ snippet: String, _ query: String) -> AttributedString {
    var text = AttributedString(snippet.replacingOccurrences(of: "\n", with: " "))
    for word in query.split(separator: " ") {
      var from = text.startIndex
      while let range = text[from...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
        text[range].font = .scaled(12, weight: .semibold)
        text[range].foregroundColor = Theme.foreground
        from = range.upperBound
      }
    }
    return text
  }
}

/// Under the empty, focused search field.
struct RecentSearchList: View {
  let search: SidebarSearch
  let choose: (String) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(RecentSearches.shared.queries.enumerated()), id: \.element) { index, query in
          RecentRow(title: query, highlighted: index == search.highlight) { search.highlight = index } action: { choose(query) }
        }
        RecentRow(title: "Clear search history", clears: true, highlighted: false) {} action: { RecentSearches.shared.clear() }
      }
      .padding(.horizontal, Zoom.px(8))
    }
  }

  private struct RecentRow: View {
    let title: String
    var clears = false
    let highlighted: Bool
    let hover: () -> Void
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
      HStack(spacing: Zoom.px(8)) {
        Text(title).font(.scaled(clears ? 12 : 14)).opacity(clears ? 0.75 : 1).lineLimit(1)
        Spacer(minLength: 0)
        if !clears { Icon(.arrowUpLeft, size: 14).opacity(highlighted || hovered ? 1 : 0.6) }
      }
      .foregroundStyle(highlighted || hovered ? Theme.foreground : Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
      .background(highlighted || hovered ? Theme.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
      .contentShape(Rectangle())
      .onHover {
        hovered = $0
        if $0 { hover() }
      }
      // On the press: the field losing focus takes this list away before a click would finish.
      .gesture(DragGesture(minimumDistance: 0).onChanged { _ in action() })
      .accessibilityAddTraits(.isButton).accessibilityAction(.default, action)
    }
  }
}
