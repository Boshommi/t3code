import AppKit
import SwiftUI
import T3Core
import T3Net

/// "Go to file" and "Search project contents", in the command palette's box
/// (ProjectFilePicker.tsx, ProjectContentSearchDialog.tsx).
struct FileFinder: View {
  enum Mode: String { case files, contents }

  struct Hit: Identifiable, Equatable {
    let id: Int
    let path: String
    var line: Int?
    var content = ""
    var ranges: [Range<Int>] = []
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
  }

  /// The hits of one file.
  private struct FileHits: Identifiable {
    var hits: [Hit]
    var id: Int { hits[0].id }
  }

  let files: FilesModel
  let mode: Mode
  let open: (FileTarget) -> Void
  let close: () -> Void
  @State private var query = ""
  /// What the rows on show were found for.
  @State private var matched = ""
  @State private var hits: [Hit] = []
  @State private var groups: [FileHits] = []
  @State private var selected = 0
  /// Selected with a key, which scrolls; the pointer only marks what it is over.
  @State private var stepped = 0
  @State private var searching = false
  @State private var status = ""
  @State private var problem: String?
  @AppStorage("projectSearchCaseSensitive") private var caseSensitive = false
  @AppStorage("projectSearchWholeWord") private var wholeWord = false
  @AppStorage("projectSearchUseRegex") private var regex = false

  private struct Request: Equatable {
    let mode: Mode
    let query: String
    let options: [Bool]
  }

  private var blank: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(spacing: 0) {
      field
      if mode == .contents, !blank {
        statusLine.textStyle(.xs).foregroundStyle(problem == nil ? Theme.mutedForeground : Theme.destructive)
          .frame(maxWidth: .infinity, minHeight: Zoom.px(36), maxHeight: Zoom.px(36), alignment: .leading)
          .padding(.horizontal, Zoom.px(12)).divider(.bottom)
      }
      Group {
        if hits.isEmpty {
          Text(empty).textStyle(.sm).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center)
            .padding(.horizontal, Zoom.px(24)).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if mode == .files {
          fileRows
        } else {
          contentRows
        }
      }
      .frame(maxHeight: .infinity)
      footer
    }
    .frame(height: Zoom.px(420))
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dialog, radius: Theme.Radius.xl2)
    .task(id: Request(mode: mode, query: query, options: [caseSensitive, wholeWord, regex])) { await search() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(mode == .files ? "File picker" : "Search file contents in \(files.projectName)")
  }

  private var field: some View {
    HStack(spacing: Zoom.px(8)) {
      Icon(.search, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.8)).accessibilityHidden(true)
      PaletteSearchField(text: $query, placeholder: mode == .files ? "Search files…" : "Search in \(files.projectName)") { key in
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
        HStack(spacing: Zoom.px(2)) {
          option("Aa", "Match case", $caseSensitive)
          option("ab", "Match whole word", $wholeWord)
          option(".*", "Use regular expression", $regex)
        }
        .padding(Zoom.px(2))
        .box(Theme.muted.opacity(0.3), border: Theme.border, radius: Theme.Radius.lg)
      }
    }
    .padding(.leading, Zoom.px(19)).padding(.trailing, Zoom.px(10)).frame(height: Zoom.px(50))
  }

  private func option(_ label: String, _ title: String, _ value: Binding<Bool>) -> some View {
    Button { value.wrappedValue.toggle() } label: {
      Text(label).textStyle(.sm, mono: true).underline(label == "ab")
        .foregroundStyle(value.wrappedValue ? Theme.foreground : Theme.mutedForeground)
        .frame(width: Zoom.px(40), height: Zoom.px(24))
        .background(value.wrappedValue ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
    }
    .buttonStyle(.webBare)
    .webTooltip(title, describes: false)
    .accessibilityLabel(title).accessibilityAddTraits(value.wrappedValue ? [.isToggle, .isSelected] : .isToggle)
  }

  @ViewBuilder private var statusLine: some View {
    if searching {
      HStack(spacing: Zoom.px(8)) {
        WebSpinner(size: 14, color: Theme.mutedForeground)
        Text("Searching…")
      }
    } else {
      Text(problem ?? status).lineLimit(1)
    }
  }

  private var empty: String {
    if mode == .files {
      return problem ?? (searching ? "Searching workspace files…" : blank ? "No files found." : "No matching files.")
    }
    return blank ? "Type to search across your project." : searching || problem != nil ? "" : "No results found."
  }

  private var footer: some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        WebKbd("↑")
        WebKbd("↓")
        Text("Navigate")
      }
      HStack(spacing: Zoom.px(4)) {
        WebKbd("Enter")
        Text("Open file")
      }
      HStack(spacing: Zoom.px(4)) {
        WebKbd("Esc")
        Text("Back")
      }
      Spacer(minLength: 0)
    }
    .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(16)).frame(height: Zoom.px(41))
    .background(Theme.muted.opacity(0.3)).divider(.top)
    .accessibilityHidden(true)
  }

  // MARK: Files

  private var fileRows: some View {
    ScrollViewReader { proxy in
      WebScrollArea(fade: true) {
        LazyVStack(alignment: .leading, spacing: 0) {
          Text(files.projectName).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
          ForEach(hits) { hit in
            HStack(spacing: Zoom.px(8)) {
              FileTypeIcon(path: hit.path).accessibilityHidden(true)
              HStack(spacing: Zoom.px(6)) {
                Text(Self.marked(hit.name, matched)).textStyle(.sm).lineLimit(1).layoutPriority(1)
                Text(Self.marked(hit.path, matched)).textStyle(.xs).lineLimit(1).truncationMode(.middle)
              }
              .foregroundStyle(Theme.mutedForeground)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
            .background(hit.id == selected ? Theme.accent : .clear, in: rounded(Theme.Radius.lg))
            .modifier(HitRow(hit: hit, finder: self, selected: $selected))
          }
        }
        .padding(.horizontal, Zoom.px(8)).padding(.top, Zoom.px(7)).padding(.bottom, Zoom.px(8))
      }
      .onChange(of: stepped) { proxy.scrollTo(selected) }
    }
  }

  /// `HighlightedFuzzyText`: the typed text where it stands together, else its letters in order.
  private static func marked(_ text: String, _ query: String) -> AttributedString {
    var result = AttributedString(text)
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return result }
    var ranges: [Range<String.Index>] = []
    let folder = text.range(of: "/", options: .backwards)?.upperBound ?? text.startIndex
    if let hit = text.range(of: query, options: .caseInsensitive, range: folder..<text.endIndex) ?? text.range(of: query, options: .caseInsensitive) {
      ranges = [hit]
    } else {
      var at = text.startIndex
      for letter in query {
        guard let next = text[at...].firstIndex(where: { $0.lowercased() == String(letter) }) else { return result }
        ranges.append(next..<text.index(after: next))
        at = text.index(after: next)
      }
    }
    for range in ranges {
      guard let range = Range(range, in: result) else { continue }
      result[range].foregroundColor = Theme.foreground
      result[range].inlinePresentationIntent = .stronglyEmphasized
    }
    return result
  }

  // MARK: Contents

  private var contentRows: some View {
    let digits = CGFloat(String(hits.lazy.compactMap(\.line).max() ?? 1).count)
    return ScrollViewReader { proxy in
      WebScrollArea(fade: true) {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
          ForEach(groups) { group in
            Section {
              ForEach(group.hits) { hit in
                HStack(spacing: Zoom.px(12)) {
                  Text(verbatim: "\(hit.line ?? 0)").foregroundStyle(Theme.mutedForeground.opacity(0.7))
                    .frame(width: Zoom.px(max(40, digits * 7.3)), alignment: .trailing)
                  Text(Self.code(hit)).lineLimit(1).truncationMode(.tail)
                  Spacer(minLength: 0)
                }
                .textStyle(.xs, mono: true)
                .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(28))
                .background(hit.id == selected ? Theme.accent : .clear)
                .modifier(HitRow(hit: hit, finder: self, selected: $selected))
              }
              Color.clear.frame(height: Zoom.px(8))
            } header: {
              HStack(spacing: Zoom.px(8)) {
                FileTypeIcon(path: group.hits[0].path, size: 14).accessibilityHidden(true)
                Text(group.hits[0].name).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1).layoutPriority(1)
                Text(group.hits[0].folder).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Text("\(group.hits.count)").textStyle(.xs3).monospacedDigit().foregroundStyle(Theme.mutedForeground)
                  .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2)).background(Theme.muted, in: .capsule)
              }
              .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(32))
              .background(Theme.popover)
            }
          }
        }
        .padding(.vertical, Zoom.px(8))
      }
      .onChange(of: stepped) { proxy.scrollTo(selected) }
    }
  }

  /// The line in its language's colors, with the matches marked.
  private static func code(_ hit: Hit) -> AttributedString {
    let whole = hit.content as NSString
    var start = 0
    // A long line starts near its first match.
    if let first = hit.ranges.first?.lowerBound, first > 60 { start = whole.rangeOfComposedCharacterSequence(at: min(first - 30, max(0, whole.length - 1))).location }
    let end = min(whole.length, start + 400)
    let line = whole.substring(with: NSRange(location: start, length: end - start))
    let text = NSMutableAttributedString(string: line)
    for (range, kind) in SourceView.Coordinator.ranges(line, language: SourceView.Coordinator.language(hit.name)) {
      if let color = SyntaxColors.color(kind) { text.addAttribute(.foregroundColor, value: NSColor(color), range: range) }
    }
    for range in hit.ranges {
      let (from, to) = (max(range.lowerBound, start), min(range.upperBound, end))
      if from < to {
        text.addAttribute(.backgroundColor, value: Theme.ns(.primary).opacity(0.25), range: NSRange(location: from - start, length: to - from))
      }
    }
    return (try? AttributedString(text, including: \.appKit)) ?? AttributedString(line)
  }

  // MARK: Choosing

  private func move(_ step: Int) {
    guard !hits.isEmpty else { return }
    selected = (selected + step + hits.count) % hits.count
    stepped += 1
  }

  fileprivate func choose(_ index: Int) {
    guard hits.indices.contains(index) else { return }
    let hit = hits[index]
    var target = FileTarget(source: .workspace(hit.path), lines: hit.line.map { $0...$0 })
    // "app.ts:40" goes to the line.
    if mode == .files, let line = FileReference.position(typed: query).line { target.lines = line...line }
    close()
    open(target)
  }

  private func search() async {
    if blank, mode == .contents {
      (hits, groups, problem, searching) = ([], [], nil, false)
      return
    }
    searching = true
    defer { if !Task.isCancelled { searching = false } }
    // Lets typing settle; a newer query cancels this one.
    if !blank { try? await Task.sleep(for: .milliseconds(mode == .files ? 60 : 200)) }
    if Task.isCancelled { return }
    do {
      if mode == .files {
        let typed = FileReference.position(typed: query).path
        let result = try await files.connection.call("projects.searchEntries", payload: FilePayloads.search(cwd: files.cwd, query: typed))
        if Task.isCancelled { return }
        show(typed, (result["entries"]?.array ?? []).compactMap { $0["path"]?.string })
      } else {
        let result = try await files.connection.call(
          "projects.searchContents",
          payload: FilePayloads.searchContents(cwd: files.cwd, query: query, caseSensitive: caseSensitive, wholeWord: wholeWord, regex: regex))
        if Task.isCancelled { return }
        show(result)
      }
    } catch {
      if Task.isCancelled { return }
      (hits, groups) = ([], [])
      problem = FilesModel.describe(error)
    }
  }

  private func show(_ typed: String, _ paths: [String]) {
    var seen: Set<String> = []
    // The files already open come first while nothing is typed.
    let recent: [String] = typed.isEmpty ? files.panel.tabs.compactMap { if case .file(let source) = $0 { source.path } else { nil } } : []
    hits = (recent + paths).filter { seen.insert($0).inserted }.enumerated().map { Hit(id: $0.offset, path: $0.element) }
    (matched, selected, problem) = (typed, 0, nil)
  }

  private func show(_ result: JSON) {
    hits = (result["matches"]?.array ?? []).enumerated().compactMap { index, match in
      guard let path = match["path"]?.string else { return nil }
      return Hit(
        id: index, path: path, line: match["lineNumber"]?.int, content: match["lineContent"]?.string ?? "",
        ranges: (match["matchRanges"]?.array ?? []).compactMap { range in
          guard let start = range["start"]?.int, let end = range["end"]?.int, start < end else { return nil }
          return start..<end
        })
    }
    groups = []
    for hit in hits {
      if groups.last?.hits[0].path == hit.path { groups[groups.count - 1].hits.append(hit) } else { groups.append(FileHits(hits: [hit])) }
    }
    selected = 0
    problem = result["regexFallbackError"]?.string == nil ? nil : "Invalid regular expression"
    let more = result["truncated"]?.bool == true ? "+" : ""
    let count = groups.count
    status = "\(hits.count.formatted())\(more) result\(hits.count == 1 && more.isEmpty ? "" : "s") in \(count.formatted()) file\(count == 1 ? "" : "s")"
  }
}

/// What every hit does, however it looks.
private struct HitRow: ViewModifier {
  let hit: FileFinder.Hit
  let finder: FileFinder
  @Binding var selected: Int

  func body(content: Content) -> some View {
    content
      .contentShape(.rect)
      .onTapGesture { finder.choose(hit.id) }
      .onHover { if $0 { selected = hit.id } }
      .webContextMenu {
        WebMenuItem("Open") { finder.choose(hit.id) }
        FileActions.entries(finder.files, .workspace(hit.path))
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(selected == hit.id ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { finder.choose(hit.id) }
  }
}
