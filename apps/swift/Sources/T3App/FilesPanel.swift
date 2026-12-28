import AppKit
import SwiftUI
import T3Core

/// What the thread's right panel shows.
enum PanelSurface: String { case browser, files }

/// The files surface: the folder tree, and a tab per open file.
struct FilesPanel: View {
  let files: FilesModel
  let find: (FileFinder.Mode) -> Void
  let openInBrowser: (URL) -> Void

  var body: some View {
    VStack(spacing: 0) {
      if !files.documents.isEmpty {
        tabs
        Divider()
      }
      if let document = files.current {
        FileViewer(files: files, document: document, openInBrowser: openInBrowser).id(document.source)
      } else {
        FileTreeView(files: files, find: find)
      }
      if let saved = files.saved {
        HStack(spacing: 8) {
          Text("Saved \(saved.lastPathComponent)").lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
          Button("Dismiss", systemImage: "xmark") { files.saved = nil }.labelStyle(.iconOnly)
        }
        .font(.caption).buttonStyle(.borderless).padding(8).background(.bar)
      }
      if let error = files.error, files.loadedRoot {
        Button { files.error = nil } label: {
          Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).padding(8)
        }
        .buttonStyle(.plain).help("Dismiss").accessibilityHint("Dismisses the error")
      }
    }
    // Git status and the tree follow the server only while they are on screen.
    .task(id: ObjectIdentifier(files)) { await files.run() }
  }

  private var tabs: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 2) {
        tab(selected: files.selected == nil) {
          Button { files.selected = nil } label: { Label("All files", systemImage: "folder").contentShape(.rect) }
        }
        ForEach(files.documents) { document in
          let source = document.source
          tab(selected: files.selected == source) {
            Button { files.selected = source } label: { Text(source.name).lineLimit(1).frame(maxWidth: 160).contentShape(.rect) }
              .help(source.path ?? source.name)
            Button("Close file", systemImage: "xmark") { files.close(source) }
              .labelStyle(.iconOnly).font(.caption2).help("Close file")
          }
          .contextMenu {
            Button("Close") { files.close(source) }
            Button("Close Others") { for other in files.documents where other.source != source { files.close(other.source) } }
            Divider()
            FileActions(files: files, source: source)
          }
        }
      }
      .padding(.horizontal, 8).padding(.vertical, 4)
    }
  }

  private func tab(selected: Bool, @ViewBuilder content: () -> some View) -> some View {
    HStack(spacing: 4, content: content)
      .buttonStyle(.plain)
      .font(.caption)
      .padding(.horizontal, 8).padding(.vertical, 4)
      .background(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct FileTreeView: View {
  let files: FilesModel
  let find: (FileFinder.Mode) -> Void
  @State private var selection: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Text(files.projectName).font(Theme.Text.xs.weight(.medium)).lineLimit(1).help(files.cwd)
        Spacer(minLength: 0)
        Button("Go to file", systemImage: "magnifyingglass") { find(.files) }.help(hint("Go to file", "filePicker.toggle"))
        Button("Search project contents", systemImage: "text.magnifyingglass") { find(.contents) }
          .help(hint("Search project contents", "projectSearch.toggle"))
        Button("Collapse all folders", systemImage: "arrow.down.right.and.arrow.up.left") { files.collapseAll() }
          .help("Collapse all folders").disabled(files.expanded.isEmpty)
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await files.refresh() } }.help("Refresh")
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(6))
      Divider()
      if files.rows.isEmpty {
        Group {
          if let error = files.error, !files.loadedRoot {
            ContentUnavailableView {
              Label("Can’t list files", systemImage: "folder.badge.questionmark")
            } description: {
              Text(error)
            } actions: {
              Button("Try Again") { Task { await files.refresh() } }
            }
          } else {
            Text(files.loadedRoot ? "This folder is empty." : "Loading…").foregroundStyle(Theme.mutedForeground)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        list
        if files.truncated {
          Text("Some files are not listed.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(6))
        }
      }
    }
  }

  private var list: some View {
    List(files.rows, selection: $selection) { row in
      FileRow(row: row, change: files.changes[row.id])
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .listRowSeparator(.hidden)
        .contentShape(.rect)
        // Simultaneous, so the click still selects the row for the keyboard.
        .simultaneousGesture(TapGesture().onEnded { activate(row) })
        .draggable(files.isLocal ? files.absolute(row.id) : row.id)
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .environment(\.defaultMinListRowHeight, Zoom.px(24))
    .contextMenu(forSelectionType: String.self) { ids in
      if let row = files.rows.first(where: { ids.contains($0.id) }) {
        Button(row.entry.isDirectory ? (row.expanded ? "Collapse" : "Expand") : "Open") { activate(row) }
        FileActions(files: files, source: .workspace(row.id), isDirectory: row.entry.isDirectory)
      }
    }
    .onKeyPress(.return) { act { activate($0) } }
    .onKeyPress(.rightArrow) { act { if $0.entry.isDirectory, !$0.expanded { activate($0) } } }
    .onKeyPress(.leftArrow) {
      act { row in
        if row.expanded {
          activate(row)
        } else {
          let parent = (row.id as NSString).deletingLastPathComponent
          if !parent.isEmpty { selection = parent }
        }
      }
    }
  }

  private func act(_ run: (FilesModel.Row) -> Void) -> KeyPress.Result {
    guard let row = files.rows.first(where: { $0.id == selection }) else { return .ignored }
    run(row)
    return .handled
  }

  private func activate(_ row: FilesModel.Row) {
    selection = row.id
    if row.entry.isDirectory {
      Task { await files.toggle(row.entry) }
    } else {
      files.open(FileTarget(source: .workspace(row.id)))
    }
  }

  private func hint(_ title: String, _ command: String) -> String {
    Shortcuts.shared.label(command).map { "\(title) (\($0))" } ?? title
  }
}

private struct FileRow: View {
  let row: FilesModel.Row
  let change: SourceControlModel.File?

  var body: some View {
    HStack(spacing: Zoom.px(5)) {
      Image(systemName: "chevron.right")
        .font(.scaled(9, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
        .rotationEffect(.degrees(row.expanded ? 90 : 0))
        .opacity(row.entry.isDirectory ? 1 : 0)
        .frame(width: Zoom.px(10))
        .accessibilityHidden(true)
      Image(systemName: row.entry.isDirectory ? "folder" : FileIcon.symbol(row.entry.name))
        .font(.scaled(12)).foregroundStyle(row.changed ? Theme.warning : Theme.mutedForeground).frame(width: Zoom.px(16))
        .accessibilityHidden(true)
      Text(row.entry.name).font(Theme.Text.sm).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(row.changed ? Theme.warning : Theme.foreground)
      Spacer(minLength: 0)
      if let change {
        HStack(spacing: Zoom.px(4)) {
          if change.insertions > 0 { Text("+\(change.insertions)").foregroundStyle(Theme.success) }
          if change.deletions > 0 { Text("−\(change.deletions)").foregroundStyle(Theme.error) }
        }
        .font(Theme.Text.xs2).monospacedDigit()
      }
    }
    .padding(.leading, CGFloat(row.depth) * Zoom.px(14))
    .opacity(row.entry.ignored ? 0.5 : 1)
    .help(row.id)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.entry.name)
    .accessibilityValue(
      [row.entry.isDirectory ? (row.expanded ? "Folder, expanded" : "Folder, collapsed") : nil, row.changed ? "Changed" : nil]
        .compactMap { $0 }.joined(separator: ", "))
    .accessibilityAddTraits(.isButton)
  }
}

enum FileIcon {
  static func symbol(_ name: String) -> String {
    switch FileKind(name: name) {
    case .text: "doc.text"
    case .markdown: "text.document"
    case .html: "globe"
    case .image: "photo"
    case .pdf: "doc.richtext"
    case .audio: "waveform"
    case .video: "film"
    case .table: "tablecells"
    case .other: "doc"
    }
  }
}
