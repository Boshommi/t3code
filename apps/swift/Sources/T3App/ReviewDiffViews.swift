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
          Icon(folded ? .chevronRight : .chevronDown, size: 12).frame(width: Zoom.px(12))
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

/// `DiffStatLabel`, inline.
struct DiffCounts: View {
  let additions: Int
  let deletions: Int

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Text("+\(additions)").foregroundStyle(Theme.diffAdditionForeground)
      Text("−\(deletions)").foregroundStyle(Theme.diffDeletionForeground)
    }
    .textStyle(.xs2, mono: true)
    .accessibilityElement(children: .ignore).accessibilityLabel("\(additions) added, \(deletions) removed")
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
