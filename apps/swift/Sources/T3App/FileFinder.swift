import AppKit
import SwiftUI
import T3Core
import T3Net

/// "Go to file" and "Search project contents", over the thread
/// (FilePickerDialog.tsx, ProjectSearchDialog.tsx).
struct FileFinder: View {
  enum Mode: String { case files, contents }

  struct Hit: Identifiable, Equatable {
    let id: Int
    let path: String
    var line: Int?
    var content = ""
    var ranges: [Range<Int>] = []
    /// The first hit of a file's run names the file.
    var leads = true
  }

  let files: FilesModel
  let mode: Mode
  let open: (FileTarget) -> Void
  let close: () -> Void
  @State private var query = ""
  @State private var hits: [Hit] = []
  @State private var selected = 0
  @State private var status = ""
  @AppStorage("projectSearchCaseSensitive") private var caseSensitive = false
  @AppStorage("projectSearchWholeWord") private var wholeWord = false
  @AppStorage("projectSearchUseRegex") private var regex = false

  private struct Request: Equatable {
    let mode: Mode
    let query: String
    let options: [Bool]
  }

  var body: some View {
    ZStack(alignment: .top) {
      Color.black.opacity(0.12).contentShape(.rect).onTapGesture(perform: close).accessibilityHidden(true)
      VStack(spacing: 0) {
        field
        Divider()
        if hits.isEmpty {
          Text(status).font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground)
            .frame(maxWidth: .infinity).padding(Zoom.px(24))
        } else {
          results
          if mode == .contents {
            Divider()
            Text(status).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
          }
        }
      }
      .background(Theme.card, in: .rect(cornerRadius: Theme.radiusLarge))
      .overlay { RoundedRectangle(cornerRadius: Theme.radiusLarge).strokeBorder(Theme.border) }
      .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
      .frame(maxWidth: Zoom.px(mode == .files ? 576 : 720))
      .padding(.horizontal, 16).padding(.top, Zoom.px(48)).padding(.bottom, Zoom.px(48))
    }
    .task(id: Request(mode: mode, query: query, options: [caseSensitive, wholeWord, regex])) { await search() }
    .accessibilityAddTraits(.isModal)
  }

  private var field: some View {
    HStack(spacing: Zoom.px(8)) {
      Image(systemName: mode == .files ? "magnifyingglass" : "text.magnifyingglass")
        .foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
      PaletteSearchField(text: $query, placeholder: mode == .files ? "Go to file" : "Search in \(files.projectName)") { key in
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .enter: choose(selected)
        case .escape: close()
        case .backspaceWhenEmpty: return false
        }
        return true
      }
      .id(mode)
      if mode == .contents {
        option("Aa", "Match case", $caseSensitive)
        option("ab", "Match whole word", $wholeWord)
        option(".*", "Use regular expression", $regex)
      }
    }
    .padding(.horizontal, Zoom.px(14)).frame(height: Zoom.px(44))
  }

  private func option(_ label: String, _ title: String, _ value: Binding<Bool>) -> some View {
    Toggle(isOn: value) { Text(label).font(Theme.Text.mono) }
      .toggleStyle(.button).buttonStyle(.borderless).help(title).accessibilityLabel(title)
  }

  private var results: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(hits) { hit in
            HitRow(hit: hit, selected: hit.id == selected)
              .contentShape(.rect)
              .onTapGesture { choose(hit.id) }
              .contextMenu {
                Button("Open") { choose(hit.id) }
                FileActions(files: files, source: .workspace(hit.path))
              }
          }
        }
        .padding(Zoom.px(6))
      }
      .frame(maxHeight: Zoom.px(420))
      .onChange(of: selected) { _, id in proxy.scrollTo(id) }
    }
  }

  private func move(_ step: Int) {
    guard !hits.isEmpty else { return }
    selected = (selected + step + hits.count) % hits.count
  }

  private func choose(_ index: Int) {
    guard hits.indices.contains(index) else { return }
    let hit = hits[index]
    var target = FileTarget(source: .workspace(hit.path), lines: hit.line.map { $0...$0 })
    // "app.ts:40" goes to the line.
    if mode == .files, let line = FileReference.position(typed: query).line { target.lines = line...line }
    close()
    open(target)
  }

  private func search() async {
    let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if blank {
      if mode == .files {
        show(files.documents.compactMap(\.source.path) + files.changes.keys.sorted())
        if !hits.isEmpty { return }
      } else {
        hits = []
        status = "Type to search across your project."
        return
      }
    }
    // Lets typing settle; a newer query cancels this one.
    try? await Task.sleep(for: .milliseconds(mode == .files ? 60 : 200))
    if Task.isCancelled { return }
    do {
      if mode == .files {
        let typed = FileReference.position(typed: query).path
        let result = try await files.connection.call(
          "projects.searchEntries", payload: FilePayloads.search(cwd: files.cwd, query: typed))
        if Task.isCancelled { return }
        show((result["entries"]?.array ?? []).compactMap { $0["path"]?.string })
        status = "No files found."
      } else {
        let result = try await files.connection.call(
          "projects.searchContents",
          payload: FilePayloads.searchContents(cwd: files.cwd, query: query, caseSensitive: caseSensitive, wholeWord: wholeWord, regex: regex))
        if Task.isCancelled { return }
        show(result)
      }
    } catch {
      if Task.isCancelled { return }
      hits = []
      status = FilesModel.describe(error)
    }
  }

  private func show(_ paths: [String]) {
    var seen: Set<String> = []
    hits = paths.filter { seen.insert($0).inserted }.enumerated().map { Hit(id: $0.offset, path: $0.element) }
    selected = 0
  }

  private func show(_ result: JSON) {
    let matches = result["matches"]?.array ?? []
    var previous: String?
    hits = matches.enumerated().compactMap { index, match in
      guard let path = match["path"]?.string else { return nil }
      defer { previous = path }
      return Hit(
        id: index, path: path, line: match["lineNumber"]?.int, content: match["lineContent"]?.string ?? "",
        ranges: (match["matchRanges"]?.array ?? []).compactMap { range in
          guard let start = range["start"]?.int, let end = range["end"]?.int, start < end else { return nil }
          return start..<end
        }, leads: path != previous)
    }
    selected = 0
    let count = Set(hits.map(\.path)).count
    if let problem = result["regexFallbackError"]?.string {
      status = "Invalid regular expression: \(problem)"
    } else if hits.isEmpty {
      status = "No results found."
    } else {
      let more = result["truncated"]?.bool == true ? "+" : ""
      status = "\(hits.count)\(more) \(hits.count == 1 ? "result" : "results") in \(count) \(count == 1 ? "file" : "files")"
    }
  }
}

private struct HitRow: View {
  let hit: FileFinder.Hit
  let selected: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      if hit.leads || hit.line == nil {
        HStack(spacing: Zoom.px(6)) {
          Image(systemName: FileIcon.symbol(hit.path)).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
          Text((hit.path as NSString).lastPathComponent).lineLimit(1).layoutPriority(1)
          Text((hit.path as NSString).deletingLastPathComponent)
            .foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.head)
        }
        .font(Theme.Text.sm)
        .padding(.top, hit.line != nil && hit.id > 0 ? Zoom.px(6) : 0)
      }
      if let line = hit.line {
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(10)) {
          Text(verbatim: "\(line)").foregroundStyle(Theme.mutedForeground).frame(minWidth: Zoom.px(36), alignment: .trailing)
          Text(content).lineLimit(1)
        }
        .font(Theme.Text.mono)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
    .background(selected ? Theme.accent : .clear, in: .rect(cornerRadius: Theme.radiusSmall))
    .help(hit.path)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
  }

  /// The line without its indent, starting near the first match, matches tinted.
  private var content: AttributedString {
    let text = hit.content as NSString
    var start = 0
    while start < text.length, [0x20, 0x09].contains(text.character(at: start)) { start += 1 }
    if let first = hit.ranges.first?.lowerBound, first - start > 60 { start = first - 30 }
    start = min(start, text.length)
    if start > 0, start < text.length { start = text.rangeOfComposedCharacterSequence(at: start).location }
    let end = min(text.length, start + 400)
    let shown = NSMutableAttributedString(string: text.substring(with: NSRange(location: start, length: end - start)))
    for range in hit.ranges {
      let (from, to) = (max(range.lowerBound, start), min(range.upperBound, end))
      if from < to {
        shown.addAttribute(
          .backgroundColor, value: NSColor(Theme.warning.opacity(0.35)), range: NSRange(location: from - start, length: to - from))
      }
    }
    return (try? AttributedString(shown, including: \.appKit)) ?? AttributedString(shown.string)
  }
}
