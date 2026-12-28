import AVKit
import AppKit
import PDFKit
import Quartz
import SwiftUI
import T3Core

/// One open file, drawn by its kind (FilePreviewPanel.tsx).
struct FileViewer: View {
  let files: FilesModel
  let document: FileDocument
  let openInBrowser: (URL) -> Void
  @AppStorage("fileViewerWraps") private var wraps = false

  private var rendered: Bool { (document.kind == .markdown || document.kind == .table) && !document.showsSource }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var toolbar: some View {
    HStack(spacing: Zoom.px(8)) {
      Text(document.source.path ?? document.source.name)
        .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.head)
        .help(document.source.path.map(files.absolute) ?? document.source.name)
      Spacer(minLength: 0)
      if let selection = document.selection, case .text = document.content, !rendered {
        Button { quote() } label: {
          Label(
            selection.lines.count == 1 ? "Quote L\(selection.lines.lowerBound)" : "Quote L\(selection.lines.lowerBound)–\(selection.lines.upperBound)",
            systemImage: "text.quote")
        }
        .font(Theme.Text.xs).fixedSize()
        .help("Quote the selected lines in the composer")
      }
      if document.kind == .markdown || document.kind == .table {
        Button {
          document.showsSource.toggle()
        } label: {
          Label(document.showsSource ? "Show preview" : "Show source", systemImage: document.showsSource ? "eye" : "chevron.left.forwardslash.chevron.right")
            .labelStyle(.iconOnly)
        }
        .help(document.showsSource ? "Show preview" : "Show source")
      }
      if document.kind == .html {
        Button { Task { await openPage() } } label: { Label("Open in browser panel", systemImage: "globe").labelStyle(.iconOnly) }
          .help("Open in browser panel")
      }
      if case .text = document.content, !rendered {
        Toggle(isOn: $wraps) { Label("Wrap lines", systemImage: "text.word.spacing").labelStyle(.iconOnly) }
          .toggleStyle(.button).help("Wrap lines")
      }
      Menu {
        FileActions(files: files, source: document.source)
      } label: {
        Label("File actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("File actions")
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(5))
  }

  @ViewBuilder private var content: some View {
    switch document.content {
    case .loading:
      Text("Loading…").foregroundStyle(Theme.mutedForeground)
    case .failed(let message):
      ContentUnavailableView {
        Label("Can’t show this file", systemImage: "doc.questionmark")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") { Task { await document.load() } }
        Button("Download…") { files.download(document.source) }
      }
    case .remote:
      ContentUnavailableView {
        Label(document.source.name, systemImage: "doc")
      } description: {
        Text("This file is on another computer. Download it to preview it here.")
      } actions: {
        Button("Preview") { Task { await document.load(fetchRemote: true) } }
        Button("Download…") { files.download(document.source) }
      }
    case .text(let text, let complete):
      VStack(spacing: 0) {
        if !complete {
          Text("Only the first 20 MB are shown.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(6))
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
    do { openInBrowser(try await files.url(document.source, inline: true)) } catch { files.error = FilesModel.describe(error) }
  }
}

/// The actions on one file or folder, for context menus and the viewer's menu.
struct FileActions: View {
  let files: FilesModel
  let source: FileSource
  var isDirectory = false

  var body: some View {
    if let path = source.path {
      ForEach(files.editors, id: \.self) { editor in
        Button(editor == "file-manager" ? "Reveal in Finder" : "Open in \(ThreadDetailsPanel.editorLabel(editor))") {
          files.openInEditor(path, editor)
        }
      }
      if files.isLocal, !files.editors.contains("file-manager") {
        Button("Reveal in Finder") { files.openInEditor(path, "file-manager") }
      }
      Divider()
    }
    if !isDirectory { Button("Download…") { files.download(source) } }
    if let path = source.path {
      if files.isLocal {
        Button(isDirectory ? "Copy Folder" : "Copy File") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.writeObjects([URL(fileURLWithPath: files.absolute(path)) as NSURL])
        }
      }
      Button("Copy Path") { files.copy(files.absolute(path)) }
      Button("Copy Relative Path") { files.copy(path) }
      Divider()
      Button("Mention in Composer") { ComposerInbox.insert(FileReference.link(path) + " ") }
    }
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

/// A CSV or TSV file; its first row names the columns.
private struct TableFileView: View {
  let text: String
  let separator: Character
  let version: Int
  @State private var rows: [[String]]?

  nonisolated static let rowLimit = 100_000

  var body: some View {
    VStack(spacing: 0) {
      if let rows {
        TableGrid(rows: rows)
        Divider()
        Text(rows.count > Self.rowLimit ? "First \(Self.rowLimit.formatted()) rows" : "\(max(rows.count - 1, 0).formatted()) rows")
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(4))
      }
    }
    .task(id: version) {
      let (text, separator) = (text, separator)
      rows = await Task.detached { DelimitedText.parse(text, separator: separator, maxRows: Self.rowLimit + 1) }.value
    }
  }
}

private struct TableGrid: NSViewRepresentable {
  let rows: [[String]]

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let table = NSTableView()
    table.usesAlternatingRowBackgroundColors = true
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.allowsMultipleSelection = true
    table.gridStyleMask = [.solidVerticalGridLineMask]
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let table = scroll.documentView as? NSTableView, context.coordinator.rows != rows else { return }
    context.coordinator.rows = rows
    for column in table.tableColumns { table.removeTableColumn(column) }
    let sample = rows.prefix(50)
    // NSTableView lays out every column it has, however few are in view.
    for index in 0..<min(sample.map(\.count).max() ?? 0, 200) {
      let column = NSTableColumn(identifier: .init("\(index)"))
      column.title = rows.first.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? ""
      let longest = sample.map { $0.indices.contains(index) ? $0[index].count : 0 }.max() ?? 0
      column.width = min(max(CGFloat(longest) * 7 + 16, 50), 320)
      table.addTableColumn(column)
    }
    table.reloadData()
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [[String]] = []

    func numberOfRows(in table: NSTableView) -> Int { max(rows.count - 1, 0) }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let column, let index = Int(column.identifier.rawValue) else { return nil }
      let field =
        table.makeView(withIdentifier: column.identifier, owner: nil) as? NSTextField
        ?? {
          let field = NSTextField(labelWithString: "")
          field.identifier = column.identifier
          field.lineBreakMode = .byTruncatingTail
          field.maximumNumberOfLines = 1
          field.isSelectable = true
          field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
          return field
        }()
      let cells = rows[row + 1]
      field.stringValue = cells.indices.contains(index) ? cells[index] : ""
      field.toolTip = field.stringValue.count > 40 ? String(field.stringValue.prefix(2000)) : nil
      return field
    }
  }
}
