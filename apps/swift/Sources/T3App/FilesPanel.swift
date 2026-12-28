import AppKit
import SwiftUI
import T3Core

/// The file explorer: search, the folder tree, and the rows the search found (FileBrowserPanel.tsx).
/// It fills the Files tab, and stands beside an open file.
struct FileBrowser: View {
  let files: FilesModel
  @State private var query = ""
  @FocusState private var searching: Bool
  @FocusState private var listFocused: Bool

  private var rows: [FilesModel.Row] { files.found ?? files.rows }

  var body: some View {
    VStack(spacing: 0) {
      PanelSubheader(height: 35, space: 5) {
        WebButton(icon: .refreshCw, label: "Refresh files", size: .iconXs) { Task { await files.refresh() } }
          .webTooltip("Refresh files", describes: false)
        WebInput("Search files", text: $query, size: .sm, variant: .ghost)
          .focused($searching)
          .onKeyPress(.escape) {
            guard !query.isEmpty else { return .ignored }
            query = ""
            return .handled
          }
          .onSubmit { if let row = rows.first { activate(row) } }
          .accessibilityLabel("Search \(files.projectName) files")
        if files.rows.contains(where: \.entry.isDirectory) {
          let collapses = !files.expanded.isEmpty
          let label = collapses ? "Collapse all folders" : "Expand all folders"
          WebButton(icon: collapses ? .chevronsDownUp : .chevronsUpDown, label: label, size: .iconXs) {
            if collapses { files.collapseAll() } else { Task { await files.expandAll() } }
          }
          .webTooltip(label, describes: false)
        }
      }
      if let error = files.error, !files.loadedRoot {
        Button("\(error) Click to retry.") { Task { await files.refresh() } }
          .buttonStyle(.webBare).textStyle(.xs.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.destructive)
          .frame(maxWidth: .infinity, alignment: .leading).padding(Zoom.px(16))
      } else if !files.loadedRoot || files.searching && files.found == nil {
        note("Loading files…", padding: 4)
      } else if files.found?.isEmpty == true {
        if !files.searching { note("No matching files.", padding: 16) }
      } else {
        if files.foundMore { note("More matches available. Refine your search.", padding: 4) }
        tree
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Theme.background)
    .task(id: query) { await files.search(query) }
    // Git status and the tree follow the server only while they are on screen.
    .task(id: ObjectIdentifier(files)) { await files.run() }
    .onChange(of: files.selection) { if !query.isEmpty { query = "" } }
  }

  private func note(_ text: String, padding: CGFloat) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(padding))
  }

  private var tree: some View {
    ScrollViewReader { proxy in
      WebScrollArea {
        LazyVStack(spacing: 0) {
          ForEach(rows) { row in
            FileRow(row: row, selected: row.id == files.selection, focused: listFocused && row.id == files.selection) {
              listFocused = true
              activate(row, kept: NSApp.currentEvent?.clickCount == 2)
            }
            .draggable(files.isLocal ? files.absolute(row.id) : row.id)
            .webContextMenu {
              WebMenuItem(row.entry.isDirectory ? (row.expanded ? "Collapse" : "Expand") : "Open") { activate(row, kept: true) }
              FileActions.entries(files, .workspace(row.id), isDirectory: row.entry.isDirectory)
            }
          }
        }
        .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
      }
      .focusable().focusEffectDisabled().focused($listFocused)
      .onKeyPress(.downArrow) { move(1) }
      .onKeyPress(.upArrow) { move(-1) }
      .onKeyPress(.return) { act { activate($0, kept: true) } }
      .onKeyPress(.space) { act { activate($0) } }
      .onKeyPress(.rightArrow) { act { if $0.entry.isDirectory, !$0.expanded { activate($0) } } }
      .onKeyPress(.leftArrow) {
        act { row in
          if row.expanded {
            activate(row)
          } else {
            let parent = (row.id as NSString).deletingLastPathComponent
            if !parent.isEmpty { files.selection = parent }
          }
        }
      }
      .onChange(of: files.selection, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
    }
  }

  private func move(_ step: Int) -> KeyPress.Result {
    guard !rows.isEmpty else { return .ignored }
    let index = rows.firstIndex { $0.id == files.selection }.map { $0 + step } ?? 0
    if rows.indices.contains(index) { files.selection = rows[index].id }
    return .handled
  }

  private func act(_ run: (FilesModel.Row) -> Void) -> KeyPress.Result {
    guard let row = rows.first(where: { $0.id == files.selection }) else { return .ignored }
    run(row)
    return .handled
  }

  private func activate(_ row: FilesModel.Row, kept: Bool = false) {
    if row.entry.isDirectory {
      files.selection = row.id
      Task { await files.toggle(row.entry) }
    } else {
      files.open(FileTarget(source: .workspace(row.id)), asPreview: !kept)
    }
  }
}

private struct FileRow: View {
  let row: FilesModel.Row
  let selected: Bool
  let focused: Bool
  let activate: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: activate) {
      HStack(spacing: Zoom.px(4.8)) {
        Group {
          if row.entry.isDirectory {
            Icon(row.expanded ? .chevronDown : .chevronRight, size: 16).foregroundStyle(Theme.mutedForeground)
          } else {
            FileTypeIcon(path: row.entry.name)
          }
        }
        .accessibilityHidden(true)
        Text(row.entry.name).textStyle(.xs).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(row.entry.ignored ? Theme.mutedForeground : Theme.foreground)
        Spacer(minLength: 0)
      }
      .padding(.leading, Zoom.px(6.4) + CGFloat(row.depth) * Zoom.px(18.7)).padding(.trailing, Zoom.px(6))
      .frame(height: Zoom.px(24))
      .background(alignment: .leading) {
        // One line under each open folder's chevron.
        ForEach(0..<row.depth, id: \.self) { level in
          Rectangle().fill(Theme.mutedForeground.opacity(0.25)).frame(width: Zoom.px(1))
            .offset(x: Zoom.px(13.6) + CGFloat(level) * Zoom.px(18.7))
        }
      }
      .background(
        selected ? Theme.foreground.opacity(0.12) : hovering ? Theme.foreground.opacity(0.07) : .clear, in: rounded(Theme.Radius.md))
      .overlay { if focused { rounded(Theme.Radius.md).strokeBorder(Theme.ring, lineWidth: Zoom.px(1)) } }
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityLabel(row.entry.name)
    .accessibilityValue(row.entry.isDirectory ? (row.expanded ? "Folder, expanded" : "Folder, collapsed") : "")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
