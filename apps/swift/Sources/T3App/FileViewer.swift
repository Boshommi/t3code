import AVKit
import AppKit
import PDFKit
import Quartz
import SwiftUI
import T3Core

/// One open file: where it is, what can be done with it, the file, and the explorer beside it (FilePreviewPanel.tsx).
struct FileSurface: View {
  let files: FilesModel
  let document: FileDocument
  let openInBrowser: (URL) -> Void
  @AppStorage("wordWrap") private var wraps = true
  @AppStorage("renderMarkdown") private var rendersMarkdown = false
  @AppStorage("fileExplorerOpen") private var explorerOpen = true
  @AppStorage("fileExplorerWidth") private var explorerWidth: Double = 256
  @State private var copied = false

  private var renders: Bool { document.kind == .markdown || document.kind == .table }
  private var rendered: Bool { renders && !document.showsSource }
  private var isText: Bool { if case .text = document.content { true } else { false } }
  /// Files outside the thread's folder have no place in its tree.
  private var inWorkspace: Bool { document.source.path.map { !$0.hasPrefix("/") } ?? false }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      if document.changedOnDisk { conflict }
      HStack(spacing: 0) {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        if explorerOpen, inWorkspace {
          SidePaneSplit(width: $explorerWidth, limits: 160...560) { FileBrowser(files: files) }
        }
      }
      // The explorer follows git itself while it shows.
      .task(id: explorerOpen && inWorkspace) { if !(explorerOpen && inWorkspace) { await files.run() } }
    }
  }

  private var toolbar: some View {
    PanelSubheader(padding: 12, spacing: 8) {
      FileBreadcrumbs(files: files, source: document.source).frame(maxWidth: .infinity, alignment: .leading)
      if let selection = document.selection, isText, !rendered {
        let lines = selection.lines
        SurfaceAction(
          icon: .quote,
          label: lines.count == 1 ? "Quote L\(lines.lowerBound) in the composer" : "Quote L\(lines.lowerBound)–\(lines.upperBound) in the composer",
          run: quote)
      }
      if let path = document.source.path { OpenInPicker(files: files, path: path) }
      if isText, !rendered {
        SurfaceAction(icon: .textWrap, label: wraps ? "Disable word wrap" : "Enable word wrap", pressed: wraps) { wraps.toggle() }
      }
      if renders {
        SurfaceAction(
          icon: rendered ? .code2 : document.kind == .table ? .table2 : .eye,
          label: document.kind == .table
            ? (rendered ? "Show source" : "Show table") : rendered ? "Show markdown source" : "Show rendered markdown",
          pressed: rendered
        ) {
          document.showsSource.toggle()
          if document.kind == .markdown { rendersMarkdown = !document.showsSource }
        }
      }
      if isText {
        SurfaceAction(icon: copied ? .check : .copy, label: copied ? "Copied" : "Copy contents") {
          guard let text = document.text else { return }
          files.copy(text)
          copied = true
        }
        .task(id: copied) {
          guard copied else { return }
          try? await Task.sleep(for: .seconds(1.5))
          copied = false
        }
      }
      if document.kind == .html || document.kind == .pdf || document.kind == .image {
        SurfaceAction(icon: .globe2, label: "Open file in preview browser") { Task { await openPage() } }
      }
      SurfaceAction(icon: .download, label: "Save file") { files.download(document.source) }
      if inWorkspace {
        SurfaceAction(icon: .folderTree, label: explorerOpen ? "Hide file explorer" : "Show file explorer", pressed: explorerOpen) {
          explorerOpen.toggle()
        }
      }
    }
  }

  private var conflict: some View {
    HStack(spacing: Zoom.px(8)) {
      Text("The file changed on disk while you were editing. Saving replaces that change.").textStyle(.xs)
        .foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, alignment: .leading)
      WebButton("Save", variant: .outline, size: .xs) { Task { await document.save(overwrite: true) } }
      WebButton("Load the file and drop my changes", variant: .outline, size: .xs) { Task { await document.dropDraft() } }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6)).divider(.bottom)
  }

  private func failure(_ message: String, @ViewBuilder actions: () -> some View) -> some View {
    VStack(spacing: Zoom.px(12)) {
      Text(message).textStyle(.xs.leading(times: TextStyle.relaxed)).multilineTextAlignment(.center)
      HStack(spacing: Zoom.px(4)) { actions() }
    }
    .padding(.horizontal, Zoom.px(24))
  }

  @ViewBuilder private var content: some View {
    switch document.content {
    case .loading:
      WebSpinner(size: 18, color: Theme.mutedForeground).accessibilityLabel("Loading file")
    case .failed(let message):
      failure(message) { WebButton("Try again", variant: .outline, size: .xs) { Task { await document.load() } } }
        .foregroundStyle(Theme.destructive)
    case .remote:
      failure("This file is on another computer. Download it to preview it here.") {
        WebButton("Load anyway", variant: .outline, size: .xs) { Task { await document.load(fetchRemote: true) } }
      }
      .foregroundStyle(Theme.mutedForeground)
    case .text(let text, let complete):
      VStack(spacing: 0) {
        if !complete {
          Text("Only the first 20 MB are shown.").textStyle(.xs2).foregroundStyle(Theme.warningForeground)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
            .background(Theme.warningSurface).divider(.bottom, Theme.warning.opacity(0.2))
        }
        if rendered, document.kind == .table {
          TableFileView(text: text, separator: document.source.name.lowercased().hasSuffix(".tsv") ? "\t" : ",", version: document.version)
        } else if rendered, text.utf8.count <= 500_000 {
          ScrollView {
            MarkdownView(text: text)
              .textSelection(.enabled)
              .frame(maxWidth: Theme.chatContentMaxWidth, alignment: .leading)
              .padding(Zoom.px(16))
              .frame(maxWidth: .infinity)
          }
          .environment(\.openURL, OpenURLAction { follow($0) })
        } else {
          SourceView(document: document, text: text, wraps: wraps, quote: quote)
        }
      }
    case .file(let url):
      Group {
        switch document.kind {
        case .image: ImageFileView(url: url)
        case .pdf: PDFFileView(url: url)
        case .audio, .video: MediaFileView(url: url)
        default: QuickLookView(url: url)
        }
      }
      .id(document.version)
    }
  }

  /// A markdown file's relative links start at its own folder.
  private func follow(_ url: URL) -> OpenURLAction.Result {
    guard let path = document.source.path else { return .systemAction }
    let folder = (files.absolute(path) as NSString).deletingLastPathComponent
    guard var reference = FileReference(href: url.relativeString, cwd: folder) else {
      return url.scheme == nil ? .discarded : .systemAction
    }
    reference.path = FileReference.relative(FileReference.resolve(reference.path, cwd: folder), to: files.cwd)
    files.open(FileTarget(reference))
    return .handled
  }

  private func quote() {
    guard let selection = document.selection else { return }
    let path = document.source.path ?? document.source.name
    ComposerInbox.insert(FileReference.quote(path: path, lines: selection.lines, code: selection.code))
  }

  private func openPage() async {
    do { openInBrowser(try await files.url(document.source, inline: true)) } catch {
      WebToasts.show(.error, "Unable to open file in browser", description: FilesModel.describe(error))
    }
  }
}

/// The actions on one file or folder, for context menus.
@MainActor enum FileActions {
  @WebMenuBuilder static func entries(_ files: FilesModel, _ source: FileSource, isDirectory: Bool = false) -> [WebMenuEntry] {
    if let path = source.path {
      for editor in files.editors {
        WebMenuItem(editor == "file-manager" ? "Reveal in Finder" : "Open in \(Editors.label(editor))") {
          files.openInEditor(path, editor)
        }
      }
      if files.isLocal, !files.editors.contains("file-manager") {
        WebMenuItem("Reveal in Finder") { files.openInEditor(path, "file-manager") }
      }
      WebMenuDivider()
    }
    if !isDirectory { WebMenuItem("Save file") { files.download(source) } }
    if let path = source.path {
      if files.isLocal {
        WebMenuItem(isDirectory ? "Copy folder" : "Copy file") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.writeObjects([URL(fileURLWithPath: files.absolute(path)) as NSURL])
        }
      }
      WebMenuItem("Copy path") { files.copy(files.absolute(path)) }
      WebMenuItem("Copy relative path") { files.copy(path) }
      WebMenuDivider()
      WebMenuItem("Mention in composer") { ComposerInbox.insert(FileReference.link(path) + " ") }
    }
  }
}

/// `FileSurfaceAction`: one of the 28 px buttons in a surface's header, a toggle when it has a state.
struct SurfaceAction: View {
  let icon: Lucide
  let label: String
  var pressed: Bool?
  let run: () -> Void

  var body: some View {
    Group {
      if let pressed {
        WebToggle(icon: icon, label: label, isOn: Binding(get: { pressed }, set: { _ in run() }), variant: .ghost, size: .sm, iconSize: 14)
      } else {
        WebButton(icon: icon, label: label, size: .iconSm, iconSize: 14, action: run)
      }
    }
    .webTooltip(label, describes: false)
  }
}

/// A pane on the right of a surface, with its width dragged at its edge.
struct SidePaneSplit<Content: View>: View {
  @Binding var width: Double
  let limits: ClosedRange<Double>
  @ViewBuilder let content: Content
  @State private var start: Double?
  @State private var hovering = false

  var body: some View {
    content
      .frame(width: Zoom.px(width))
      .overlay(alignment: .leading) {
        ZStack(alignment: .leading) {
          Rectangle().fill(hovering || start != nil ? Theme.border : Theme.border.opacity(0.6)).frame(width: Theme.borderWidth)
          Color.clear.frame(width: Zoom.px(8)).contentShape(.rect)
            .onHover { hovering = $0 }
            .pointerStyle(.columnResize)
            .gesture(
              DragGesture(coordinateSpace: .global).onChanged { drag in
                let from = start ?? width
                start = from
                width = min(max(limits.lowerBound, from - drag.translation.width / Zoom.shared.factor), limits.upperBound)
              }.onEnded { _ in start = nil })
            .accessibilityHidden(true)
        }
      }
  }
}

/// The preferred editor, and a menu of the others (OpenInPicker.tsx, compact).
private struct OpenInPicker: View {
  let files: FilesModel
  let path: String
  @AppStorage("preferredEditor") private var preferred = ""

  private var editors: [String] {
    files.editors.contains("file-manager") || !files.isLocal ? files.editors : files.editors + ["file-manager"]
  }
  private var editor: String? {
    editors.contains(preferred) ? preferred : editors.first { $0 != "file-manager" } ?? editors.first
  }

  var body: some View {
    if let editor {
      WebButtonGroup {
        Button { files.openInEditor(path, editor) } label: { logo(editor, 14) }
          .buttonStyle(.web(.outline, size: .iconXs))
          .accessibilityLabel("Open in \(Editors.label(editor))")
          .webTooltip("Open in \(Editors.label(editor))", describes: false)
        WebMenu(align: .end) {
          for id in editors {
            WebMenuItem(Editors.label(id), shortcut: id == editor ? Shortcuts.shared.label("editor.openFavorite") : nil) {
              preferred = id
              files.openInEditor(path, id)
            }
            .image { logo(id, 16) }
          }
        } label: {
          WebButtonLabel(icon: .chevronDown, size: .iconXs, iconSize: 16)
        }
        .buttonStyle(.web(.outline, size: .iconXs))
        .accessibilityLabel("Open options")
      }
      .fixedSize()
    }
  }

  @ViewBuilder private func logo(_ editor: String, _ size: CGFloat) -> some View {
    if let brand = BrandIcon(editor: editor, size: size) { brand } else {
      Icon(editor == "file-manager" ? .folderClosed : .externalLink, size: size)
    }
  }
}

/// The file's folders, each with a menu of what is in it (FileBreadcrumbs.tsx).
private struct FileBreadcrumbs: View {
  let files: FilesModel
  let source: FileSource

  private struct Crumb: Identifiable {
    let id: String
    let label: String
  }

  private var crumbs: [Crumb] {
    guard let path = source.path else { return [Crumb(id: "/", label: source.name)] }
    let parts = path.split(separator: "/").map(String.init)
    let steps = parts.indices.map { Crumb(id: (path.hasPrefix("/") ? "/" : "") + parts[...$0].joined(separator: "/"), label: parts[$0]) }
    return path.hasPrefix("/") ? steps : [Crumb(id: "", label: files.projectName)] + steps
  }

  var body: some View {
    WebScrollArea(.horizontal, fade: true) {
      HStack(spacing: 0) {
        let crumbs = crumbs
        ForEach(crumbs) { crumb in
          if crumb.id == crumbs.last?.id {
            Text(crumb.label).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
              .frame(maxWidth: Zoom.px(160)).fixedSize()
              .padding(.horizontal, Zoom.px(2))
              .webTooltip(source.path, variant: .path)
          } else {
            FolderCrumb(files: files, source: source, folder: crumb.id, label: crumb.label)
          }
        }
      }
      .frame(height: Zoom.px(27))
    }
    .defaultScrollAnchor(.trailing, for: .initialOffset)
  }
}

private struct FolderCrumb: View {
  let files: FilesModel
  let source: FileSource
  let folder: String
  let label: String
  @State private var hovering = false
  @State private var open = false
  @State private var overMenu = false
  /// The folder the menu has walked down to, and what is in it.
  @State private var shown = ""
  @State private var entries: [FilesModel.Entry]?

  private var hostPath: Bool { source.path?.hasPrefix("/") == true }

  var body: some View {
    Button { if !hostPath { Task { await files.showFolder(folder) } } } label: {
      Text(label).textStyle(.xs).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: Zoom.px(160)).fixedSize()
        .padding(.horizontal, Zoom.px(2))
        .foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
        .background(hovering ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 && !hostPath }
    .webTooltip(folder.isEmpty ? files.projectName : folder, variant: .path)
    if hostPath {
      Icon(.chevronRight, size: 14).foregroundStyle(Theme.mutedForeground.opacity(0.6)).padding(.horizontal, Zoom.px(3))
    } else {
      Button {
        shown = folder
        entries = nil
        open = true
      } label: {
        Icon(.chevronRight, size: 14).foregroundStyle(open || overMenu ? Theme.foreground : Theme.mutedForeground.opacity(0.6))
          .frame(width: Zoom.px(16), height: Zoom.px(20))
          .background(open || overMenu ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
      }
      .buttonStyle(.webBare)
      .onHover { overMenu = $0 }
      .padding(.horizontal, Zoom.px(2))
      .accessibilityLabel("Browse \(label)")
      .webMenu(isOpen: $open, placement: WebPopupPlacement(align: .start), content: menu)
      .task(id: open ? shown : nil) { if open { entries = await files.entries(in: shown) ?? [] } }
    }
  }

  private func menu() -> [WebMenuEntry] {
    guard let entries else { return [WebMenuEntry(title: "Loading folder…", disabled: true)] }
    if entries.isEmpty { return [WebMenuEntry(title: "This folder is empty.", disabled: true)] }
    var rows: [WebMenuEntry] = []
    if shown != folder {
      let parent = (shown as NSString).deletingLastPathComponent
      rows += WebMenuItem(
        "Back to \(parent.isEmpty ? files.projectName : (parent as NSString).lastPathComponent)", icon: .arrowLeft, staysOpen: true
      ) { shown = parent }.entries + WebMenuDivider().entries
    }
    for entry in entries {
      let image = AnyView(FileTypeIcon(path: entry.name, directory: entry.isDirectory))
      if entry.isDirectory {
        rows.append(WebMenuEntry(title: entry.name, image: image, detail: "›", staysOpen: true, action: { shown = entry.path }))
      } else {
        rows.append(
          WebMenuEntry(title: entry.name, image: image, mark: .selected(entry.path == source.path)) {
            files.open(FileTarget(source: .workspace(entry.path)))
          })
      }
    }
    return rows
  }
}

private struct ImageFileView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = FittingScrollView()
    scroll.contentView = CenteringClipView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.allowsMagnification = true
    scroll.minMagnification = 0.02
    scroll.maxMagnification = 32
    let view = NSImageView()
    view.animates = true
    view.imageScaling = .scaleAxesIndependently
    view.setAccessibilityLabel(url.lastPathComponent)
    scroll.documentView = view
    let url = url
    Task {
      let data = await Task.detached { try? Data(contentsOf: url) }.value
      guard let image = data.flatMap(NSImage.init(data:)) else { return }
      // Pixels, not the points a high-density image claims.
      let pixels = image.representations.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) }.max { $0.width < $1.width }
      if let pixels, pixels.width > 0, pixels.height > 0 { image.size = pixels }
      view.image = image
      view.setFrameSize(image.size)
      scroll.fit()
    }
    return scroll
  }

  func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// Shows the whole document until the user zooms.
private final class FittingScrollView: NSScrollView {
  private var zoomed = false

  func fit() {
    guard !zoomed, let size = documentView?.frame.size, size.width > 0, size.height > 0, contentSize.width > 0 else { return }
    magnification = min(1, frame.width / size.width, frame.height / size.height)
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    fit()
  }

  override func magnify(with event: NSEvent) {
    zoomed = true
    super.magnify(with: event)
  }

  override func smartMagnify(with event: NSEvent) {
    zoomed = true
    super.smartMagnify(with: event)
  }
}

private final class CenteringClipView: NSClipView {
  override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
    var rect = super.constrainBoundsRect(proposed)
    guard let size = documentView?.frame.size else { return rect }
    if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
    if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
    return rect
  }
}

private struct PDFFileView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.document = PDFDocument(url: url)
    return view
  }

  func updateNSView(_ view: PDFView, context: Context) {}
}

private struct MediaFileView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .inline
    view.showsFullScreenToggleButton = true
    view.player = AVPlayer(url: url)
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {}
  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player?.pause() }
}

private struct QuickLookView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> NSView {
    guard let view = QLPreviewView(frame: .zero, style: .compact) else { return NSView() }
    view.shouldCloseWithWindow = false
    view.previewItem = url as NSURL
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
  static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}

/// A CSV or TSV file; its first row names the columns (VirtualTablePreview.tsx).
private struct TableFileView: View {
  let text: String
  let separator: Character
  let version: Int
  @State private var rows: [[String]]?

  nonisolated static let rowLimit = 100_000

  var body: some View {
    VStack(spacing: 0) {
      if let rows {
        let (count, columns) = (max(rows.count - 1, 0), rows.first?.count ?? 0)
        let all = rows.count <= Self.rowLimit
        Text(
          "\(all ? "" : "First ")\(count.formatted()) row\(count == 1 ? "" : "s") · \(columns.formatted()) column\(columns == 1 ? "" : "s") · \(max(1, text.utf8.count / 1024).formatted()) KB"
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        .frame(maxWidth: .infinity, minHeight: Zoom.px(39), alignment: .leading).padding(.horizontal, Zoom.px(12)).divider(.bottom)
        TableGrid(rows: rows, look: "\(ThemeStore.shared.look) \(Zoom.shared.factor)")
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .task(id: version) {
      let (text, separator) = (text, separator)
      rows = await Task.detached { DelimitedText.parse(text, separator: separator, maxRows: Self.rowLimit + 1) }.value
    }
  }
}

private struct TableGrid: NSViewRepresentable {
  let rows: [[String]]
  let look: String

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let table = NSTableView()
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.allowsMultipleSelection = true
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    guard let table = scroll.documentView as? NSTableView, coordinator.rows != rows || coordinator.look != look else { return }
    (coordinator.rows, coordinator.look) = (rows, look)
    for column in table.tableColumns { table.removeTableColumn(column) }
    table.rowHeight = Zoom.px(29)
    let header = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: Zoom.px(29)))
    table.headerView = header
    let sample = rows.prefix(50)
    let font = FontSettings.shared.nsFont(Zoom.px(12))
    let gutter = Zoom.px(56)
    // NSTableView lays out every column it has, however few are in view.
    var widths = (0..<min(sample.map(\.count).max() ?? 0, 200)).map { index in
      let longest = sample.map { row in
        row.indices.contains(index) ? (row[index].prefix(200) as NSString).size(withAttributes: [.font: font]).width : 0
      }.max() ?? 0
      return min(max(longest + Zoom.px(26), Zoom.px(128)), Zoom.px(320))
    }
    let spare = scroll.contentSize.width - gutter - widths.reduce(0, +)
    if spare > 0, !widths.isEmpty { widths = widths.map { $0 + spare / CGFloat(widths.count) } }
    for (index, width) in ([gutter] + widths).enumerated() {
      let column = NSTableColumn(identifier: .init("\(index - 1)"))
      let title = index > 0 && rows.first?.indices.contains(index - 1) == true ? rows[0][index - 1] : ""
      column.headerCell = TableHeaderCell(textCell: title)
      column.width = width
      column.minWidth = Zoom.px(40)
      if index == 0 { column.resizingMask = [] }
      table.addTableColumn(column)
    }
    table.reloadData()
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [[String]] = []
    var look = ""

    func numberOfRows(in table: NSTableView) -> Int { max(rows.count - 1, 0) }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let column, let index = Int(column.identifier.rawValue) else { return nil }
      let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? TableTextCell ?? TableTextCell(column.identifier)
      let cells = rows[row + 1]
      cell.show(index < 0 ? "\(row + 1)" : cells.indices.contains(index) ? cells[index] : "", isNumber: index < 0)
      return cell
    }
  }
}

/// A cell with the grid's lines at its right and bottom edge.
private final class TableTextCell: NSView {
  private let field = NSTextField(labelWithString: "")
  private var isNumber = false

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    addSubview(field)
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(_ text: String, isNumber: Bool) {
    self.isNumber = isNumber
    field.font = FontSettings.shared.nsFont(Zoom.px(12))
    field.textColor = isNumber ? Theme.ns(.mutedForeground) : Theme.ns(.foreground)
    field.alignment = isNumber ? .right : .natural
    field.isSelectable = !isNumber
    field.stringValue = text
    field.toolTip = text.count > 40 ? String(text.prefix(2000)) : nil
  }

  override func layout() {
    super.layout()
    let (inset, height) = (Zoom.px(isNumber ? 7 : 10), field.intrinsicContentSize.height)
    field.frame = NSRect(x: inset, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - inset * 2, height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    let line = Theme.borderWidth
    (isNumber ? Theme.ns(.border) : Theme.ns(.border).opacity(0.4)).setFill()
    NSRect(x: bounds.maxX - line, y: 0, width: line, height: bounds.height).fill()
    Theme.ns(.border).opacity(isNumber ? 1 : 0.6).setFill()
    NSRect(x: 0, y: 0, width: bounds.width, height: line).fill()
  }
}

private final class TableHeaderCell: NSTableHeaderCell {
  override func draw(withFrame frame: NSRect, in view: NSView) {
    let line = Theme.borderWidth
    Theme.ns(.background).setFill()
    frame.fill()
    if !stringValue.isEmpty {
      Theme.ns(.muted).opacity(0.6).setFill()
      frame.fill()
    }
    Theme.ns(.border).setFill()
    NSRect(x: frame.minX, y: frame.maxY - line, width: frame.width, height: line).fill()
    NSRect(x: frame.maxX - line, y: frame.minY, width: line, height: frame.height).fill()
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let text = NSAttributedString(string: stringValue, attributes: [
      .font: FontSettings.shared.nsFont(Zoom.px(12), weight: .medium), .foregroundColor: Theme.ns(.foreground), .paragraphStyle: paragraph,
    ])
    let height = text.size().height
    text.draw(in: NSRect(x: frame.minX + Zoom.px(12), y: frame.minY + (frame.height - height) / 2, width: frame.width - Zoom.px(24), height: height))
  }
}
