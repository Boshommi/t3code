import SwiftUI
import T3Core

/// Which files of a diff are folded: the reader's own choice, then "collapse
/// all", then the caller's default (client-runtime pullRequestDiffFold.ts).
@MainActor @Observable
final class DiffFolds {
  private var choices: [String: Bool] = [:]
  private(set) var all: Bool?

  func isFolded(_ path: String, byDefault: Bool = false) -> Bool { choices[path] ?? all ?? byDefault }
  func set(_ path: String, folded: Bool?) { choices[path] = folded }
  func setAll(folded: Bool) {
    choices = [:]
    all = folded
  }
}

/// A file to bring into view; each request counts, also for the same file.
struct DiffReveal: Equatable {
  let path: String
  var request = 0
}

/// A diff with line numbers: a pinned header per file, folding, and the caller's own rows.
struct ReviewDiffList<Lead: View, HeaderEnd: View, RowView: View>: View {
  let files: [ReviewDiffFile]
  let folds: DiffFolds
  var foldedByDefault: (String) -> Bool = { _ in false }
  var reveal: DiffReveal?
  @ViewBuilder let lead: Lead
  @ViewBuilder let headerEnd: (ReviewDiffFile) -> HeaderEnd
  @ViewBuilder let row: (ReviewDiffFile, ReviewDiffFile.Row) -> RowView

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
          lead
          ForEach(files) { file in
            Section {
              if !folds.isFolded(file.path, byDefault: foldedByDefault(file.path)) {
                if file.rows.isEmpty {
                  Text(file.isBinary ? "Binary file" : file.change == .renamed ? "Renamed without changes" : "No lines to show")
                    .font(.ui(.callout)).foregroundStyle(.secondary).padding(Zoom.px(12))
                }
                ForEach(file.rows) { line in row(file, line) }
              }
            } header: {
              header(file).id(file.path)
            }
          }
        }
      }
      .onChange(of: reveal, initial: true) {
        guard let reveal, files.contains(where: { $0.path == reveal.path }) else { return }
        folds.set(reveal.path, folded: false)
        proxy.scrollTo(reveal.path, anchor: .top)
      }
    }
  }

  private func header(_ file: ReviewDiffFile) -> some View {
    let folded = folds.isFolded(file.path, byDefault: foldedByDefault(file.path))
    return HStack(spacing: Zoom.px(6)) {
      Button { folds.set(file.path, folded: !folded) } label: {
        HStack(spacing: Zoom.px(6)) {
          Image(systemName: folded ? "chevron.right" : "chevron.down").imageScale(.small).frame(width: Zoom.px(12))
          Text(file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
            .font(.scaled(12, weight: .bold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
          DiffCounts(additions: file.additions, deletions: file.deletions)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(file.path), \(folded ? "folded" : "unfolded")")
      Spacer(minLength: 0)
      headerEnd(file)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
    .background(.bar)
    .contextMenu { Button("Copy path") { copyToPasteboard(file.path) } }
  }
}

struct DiffCounts: View {
  let additions: Int
  let deletions: Int

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Text("+\(additions)").foregroundStyle(Theme.success)
      Text("−\(deletions)").foregroundStyle(Theme.error)
    }
    .font(.ui(.caption)).monospacedDigit()
  }
}

/// One diff line: both line numbers, then the text.
struct ReviewDiffLine: View {
  let row: ReviewDiffFile.Row
  var selected = false

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      if row.kind == .hunk || row.kind == .note {
        Text(row.text).foregroundStyle(row.kind == .hunk ? Theme.info : Theme.mutedForeground).padding(.leading, Zoom.px(12))
      } else {
        number(row.old)
        number(row.new)
        Text(row.kind == .added ? "+" : row.kind == .removed ? "−" : " ").frame(width: Zoom.px(16))
        Text(row.text.isEmpty ? " " : row.text).textSelection(.enabled)
      }
      Spacer(minLength: 0)
    }
    .font(.scaled(12, design: .monospaced))
    .padding(.trailing, Zoom.px(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? Theme.primary.opacity(0.22) : background)
  }

  private func number(_ value: Int?) -> some View {
    Text(value.map(String.init) ?? "").foregroundStyle(.tertiary).monospacedDigit()
      .frame(width: Zoom.px(42), alignment: .trailing)
  }

  private var background: Color {
    switch row.kind {
    case .added: Theme.success.opacity(0.14)
    case .removed: Theme.error.opacity(0.14)
    case .hunk: Theme.info.opacity(0.06)
    default: .clear
    }
  }
}

/// The changed files as folders; single-child folders share a row.
struct DiffFileTree: View {
  struct Node: Identifiable {
    let id: String
    let name: String
    var children: [Node]?
    var file: ReviewDiffFile?
  }

  let files: [ReviewDiffFile]
  var isViewed: (String) -> Bool = { _ in false }
  let select: (String) -> Void

  var body: some View {
    List {
      OutlineGroup(Self.nodes(files.map { ($0.path.split(separator: "/").map(String.init)[...], $0) }, prefix: ""), children: \.children) { node in
        if let file = node.file {
          Button { select(file.path) } label: {
            HStack(spacing: Zoom.px(5)) {
              if isViewed(file.path) { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Viewed") }
              Text(node.name).lineLimit(1).truncationMode(.middle).foregroundStyle(isViewed(file.path) ? .secondary : .primary)
              Spacer(minLength: 0)
              DiffCounts(additions: file.additions, deletions: file.deletions)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(file.path)
        } else {
          Label(node.name, systemImage: "folder").lineLimit(1).foregroundStyle(.secondary)
        }
      }
    }
    .listStyle(.sidebar)
    .font(.ui(.callout))
  }

  static func nodes(_ files: [(ArraySlice<String>, ReviewDiffFile)], prefix: String) -> [Node] {
    var folders: [String: [(ArraySlice<String>, ReviewDiffFile)]] = [:]
    var leaves: [Node] = []
    for (parts, file) in files {
      if parts.count > 1, let folder = parts.first {
        folders[folder, default: []].append((parts.dropFirst(), file))
      } else {
        leaves.append(Node(id: file.path, name: parts.first ?? file.path, file: file))
      }
    }
    let nested = folders.keys.sorted().map { name -> Node in
      let path = prefix + name + "/"
      let children = nodes(folders[name] ?? [], prefix: path)
      if children.count == 1, children[0].file == nil {
        return Node(id: children[0].id, name: "\(name)/\(children[0].name)", children: children[0].children)
      }
      return Node(id: path, name: name, children: children)
    }
    return nested + leaves.sorted { $0.name < $1.name }
  }
}
