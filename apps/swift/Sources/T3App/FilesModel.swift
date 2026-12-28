import AppKit
import SwiftUI
import T3Core
import T3Net

extension RpcConnection {
  /// The server runs on this Mac, so its paths are this Mac's paths.
  @MainActor var isLocal: Bool {
    guard let host = server.httpBase.host else { return false }
    return ["localhost", "127.0.0.1", "::1"].contains(host) && !SshEnvironments.shared.isTunnel(server.httpBase)
  }
}

extension Notification.Name {
  /// `userInfo`: `threadId` and `file` (a `FileTarget`). The thread's `PreviewHost` opens it.
  static let openFile = Notification.Name("T3OpenFile")
}

/// A file the viewer can show: one on the server's disk, or one attached to a message.
enum FileSource: Hashable {
  /// Relative to the thread's folder, or absolute outside it.
  case workspace(String)
  case attachment(id: String, name: String, mimeType: String)

  var name: String {
    switch self {
    case .workspace(let path): (path as NSString).lastPathComponent
    case .attachment(_, let name, _): name
    }
  }

  var path: String? { if case .workspace(let path) = self { path } else { nil } }
  var mimeType: String? { if case .attachment(_, _, let type) = self { type } else { nil } }
}

struct FileTarget {
  let source: FileSource
  var lines: ClosedRange<Int>?

  init(source: FileSource, lines: ClosedRange<Int>? = nil) {
    self.source = source
    self.lines = lines
  }

  init(_ reference: FileReference) {
    source = .workspace(reference.path)
    lines = reference.line.map { $0...max($0, reference.endLine ?? $0) }
  }
}

/// The files surface of a thread's right panel: the folder tree, git's changed
/// paths, and the open files.
@MainActor @Observable
final class FilesModel {
  struct Entry: Equatable, Identifiable {
    let path: String
    let isDirectory: Bool
    let ignored: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
  }

  struct Row: Identifiable, Equatable {
    let entry: Entry
    let depth: Int
    let expanded: Bool
    let changed: Bool
    var id: String { entry.path }
  }

  let connection: RpcConnection
  let threadId: String
  let cwd: String
  let editors: [String]
  let isLocal: Bool

  private(set) var rows: [Row] = []
  private(set) var loadedRoot = false
  private(set) var truncated = false
  var error: String?
  private(set) var expanded: Set<String> = []
  private(set) var changes: [String: SourceControlModel.File] = [:]
  @ObservationIgnored private var documents: [FileSource: FileDocument] = [:]
  /// What the search field holds, and the rows it found; nil shows the tree.
  private(set) var found: [Row]?
  private(set) var foundMore = false
  private(set) var searching = false
  /// The row in the tree the keyboard moves.
  var selection: String?

  @ObservationIgnored private var children: [String: [Entry]] = [:]
  @ObservationIgnored private var changedFolders: Set<String> = []
  let panel: RightPanelModel

  init(connection: RpcConnection, threadId: String, cwd: String, editors: [String], panel: RightPanelModel) {
    self.panel = panel
    self.connection = connection
    self.threadId = threadId
    self.cwd = cwd
    self.editors = editors
    isLocal = connection.isLocal
  }

  var projectName: String { (cwd as NSString).lastPathComponent }

  // MARK: Tree

  /// Follows git status until cancelled, relisting folders when the set of
  /// changed paths moves and reloading open files whose changes do.
  func run() async {
    await refresh()
    do {
      for try await events in connection.stream("subscribeVcsStatus", payload: ["cwd": .string(cwd), "includeRemote": false]) {
        for event in events { if let local = event["local"] { await apply(local) } }
      }
    } catch {
      // Not a repository, or an older server: the tree works without status colours.
    }
  }

  private func apply(_ local: JSON) async {
    let root = local["workingTree"]?["rootPath"]?.string
    var next: [String: SourceControlModel.File] = [:]
    for file in local["workingTree"]?["files"]?.array ?? [] {
      guard let path = file["path"]?.string else { continue }
      let mine = root.map { FileReference.relative($0 + "/" + path, to: cwd) } ?? path
      next[mine] = SourceControlModel.File(
        path: mine, insertions: file["insertions"]?.int ?? 0, deletions: file["deletions"]?.int ?? 0)
    }
    guard next != changes else { return }
    let moved = Set(next.keys) != Set(changes.keys)
    let edited = Set(next.keys).union(changes.keys).filter { next[$0] != changes[$0] }
    changes = next
    changedFolders = []
    for path in next.keys {
      var folder = (path as NSString).deletingLastPathComponent
      while !folder.isEmpty, folder != "/", changedFolders.insert(folder).inserted {
        folder = (folder as NSString).deletingLastPathComponent
      }
    }
    if moved { await refresh() } else { flatten() }
    for document in documents.values where document.source.path.map(edited.contains) == true { await document.refresh() }
  }

  func refresh() async {
    for folder in [""] + expanded.sorted() { await list(folder) }
    flatten()
  }

  private func list(_ folder: String) async {
    do {
      let result = try await connection.call("projects.listEntries", payload: FilePayloads.list(cwd: cwd, directory: folder))
      let entries = (result["entries"]?.array ?? []).compactMap { entry -> Entry? in
        guard let path = entry["path"]?.string, (path as NSString).deletingLastPathComponent == folder else { return nil }
        return Entry(path: path, isDirectory: entry["kind"]?.string == "directory", ignored: entry["ignored"]?.bool == true)
      }
      children[folder] = entries.sorted {
        $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
      if folder.isEmpty {
        loadedRoot = true
        truncated = result["truncated"]?.bool == true
        error = nil
      }
    } catch {
      if Task.isCancelled { return }
      if folder.isEmpty { self.error = Self.describe(error) }
      children[folder] = nil
      expanded.remove(folder)
    }
  }

  private func flatten() {
    var next: [Row] = []
    func add(_ folder: String, _ depth: Int) {
      for entry in children[folder] ?? [] {
        let open = entry.isDirectory && expanded.contains(entry.path)
        let changed = entry.isDirectory ? changedFolders.contains(entry.path) : changes[entry.path] != nil
        next.append(Row(entry: entry, depth: depth, expanded: open, changed: changed))
        if open { add(entry.path, depth + 1) }
      }
    }
    add("", 0)
    if next != rows { rows = next }
  }

  func toggle(_ entry: Entry) async {
    if expanded.remove(entry.path) == nil {
      expanded.insert(entry.path)
      if children[entry.path] == nil { await list(entry.path) }
    }
    flatten()
  }

  func collapseAll() {
    expanded = []
    flatten()
  }

  /// Opens the folders on show, like the web's button: those below them stay closed.
  func expandAll() async {
    for row in rows where row.entry.isDirectory && !row.entry.ignored {
      expanded.insert(row.id)
      if children[row.id] == nil { await list(row.id) }
    }
    flatten()
  }

  /// The children of a folder for the breadcrumb menus.
  func entries(in folder: String) async -> [Entry]? {
    if children[folder] == nil { await list(folder) }
    return children[folder]
  }

  /// `projects.searchEntries`, shown as a flat list under the search field.
  func search(_ query: String) async {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      (found, foundMore, searching) = (nil, false, false)
      return
    }
    searching = true
    try? await Task.sleep(for: .milliseconds(120))
    guard !Task.isCancelled else { return }
    let result = try? await connection.call("projects.searchEntries", payload: FilePayloads.search(cwd: cwd, query: query))
    guard !Task.isCancelled else { return }
    found = (result?["entries"]?.array ?? []).compactMap { entry in
      guard let path = entry["path"]?.string else { return nil }
      return Row(entry: Entry(path: path, isDirectory: false, ignored: false), depth: 0, expanded: false, changed: false)
    }
    foundMore = result?["truncated"]?.bool == true
    searching = false
  }

  /// Opens every folder on the way to `path`, so its row exists.
  func reveal(_ path: String) async {
    guard !path.hasPrefix("/") else { return }
    var folder = (path as NSString).deletingLastPathComponent
    var folders: [String] = []
    while !folder.isEmpty {
      folders.append(folder)
      folder = (folder as NSString).deletingLastPathComponent
    }
    for folder in folders.reversed() {
      expanded.insert(folder)
      if children[folder] == nil { await list(folder) }
    }
    flatten()
  }

  /// A link to a folder opens the tree at it.
  func showFolder(_ path: String) async {
    let source = FileSource.workspace(path)
    guard !path.hasPrefix("/") || path == cwd else { return }
    close(source)
    panel.open(.files)
    panel.remove([.file(source)])
    await reveal(path + "/")
    selection = path
  }

  // MARK: Open files

  /// The document behind a tab, made when the tab first shows.
  func document(_ source: FileSource) -> FileDocument {
    if let existing = documents[source] { return existing }
    let document = FileDocument(source: source, files: self)
    documents[source] = document
    Task { await document.load() }
    return document
  }

  /// `asPreview`: a single click in the tree, whose tab the next click reuses.
  func open(_ target: FileTarget, asPreview: Bool = false) {
    let document = document(target.source)
    if let lines = target.lines { document.reveal(lines) }
    let replaced = asPreview ? panel.preview : nil
    panel.open(.file(target.source), asPreview: asPreview)
    if case .file(let source)? = replaced, source != target.source { close(source) }
    selection = target.source.path
    if let path = target.source.path { Task { await reveal(path) } }
  }

  func close(_ source: FileSource) {
    documents.removeValue(forKey: source)?.close()
  }

  // MARK: Actions

  func absolute(_ path: String) -> String { path.isEmpty ? cwd : FileReference.resolve(path, cwd: cwd) }

  func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// "file-manager" reveals the file on the server's machine; others open it.
  func openInEditor(_ path: String, _ editor: String, line: Int? = nil) {
    let target = absolute(path)
    if editor == "file-manager", isLocal {
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target)])
      return
    }
    let finder = editor == "file-manager"
    let place = !finder && line != nil ? "\(target):\(line!)" : target
    Task {
      do {
        _ = try await connection.call("shell.openInEditor", payload: FilePayloads.openInEditor(path: place, editor: editor, reveal: finder))
      } catch { WebToasts.show(.error, "Unable to open file", description: Self.describe(error)) }
    }
  }

  /// Asks where to save the file's bytes, then downloads them.
  func download(_ source: FileSource) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = source.name
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    Task {
      do {
        let bytes = try await fetch(source)
        defer { try? FileManager.default.removeItem(at: bytes.deletingLastPathComponent()) }
        if FileManager.default.fileExists(atPath: destination.path) {
          _ = try FileManager.default.replaceItemAt(destination, withItemAt: bytes)
        } else {
          try FileManager.default.moveItem(at: bytes, to: destination)
        }
        WebToasts.show(
          .success, "Saved \(destination.lastPathComponent)",
          actions: [.init("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([destination]) }])
      } catch { WebToasts.show(.error, "Could not save file", description: Self.describe(error)) }
    }
  }

  /// A signed URL for the file's bytes.
  func url(_ source: FileSource, inline: Bool = false) async throws -> URL {
    let payload =
      switch source {
      case .workspace(let path):
        inline
          ? FilePayloads.inlineURL(cwd: cwd, path: absolute(path)) : FilePayloads.bytesURL(cwd: cwd, path: absolute(path))
      case .attachment(let id, let name, let mimeType): FilePayloads.attachmentURL(id: id, name: name, mimeType: mimeType)
      }
    let result = try await connection.call("assets.createUrl", payload: payload)
    guard let relative = result["relativeUrl"]?.string, let url = connection.resolve(relative) else { throw FileProblem("The server returned no address for this file.") }
    return url
  }

  /// The bytes in a temporary folder of their own, under the file's name.
  func fetch(_ source: FileSource) async throws -> URL {
    let (download, response) = try await URLSession.shared.download(from: try await url(source))
    if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
      try? FileManager.default.removeItem(at: download)
      throw FileProblem(status == 404 ? "The file no longer exists." : "The server answered \(status).")
    }
    let folder = FileManager.default.temporaryDirectory.appending(path: "t3-files-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = source.name.replacingOccurrences(of: "/", with: "_")
    let file = folder.appending(path: name.isEmpty || name == "." || name == ".." ? "file" : name)
    try FileManager.default.moveItem(at: download, to: file)
    return file
  }

  /// The contract's `failure` codes in the web's words.
  static func describe(_ error: Error) -> String {
    if let problem = error as? FileProblem { return problem.message }
    guard case RpcError.failure(let cause) = error else { return error.localizedDescription }
    func find(_ value: JSON, _ key: String) -> String? {
      if let hit = value[key]?.string { return hit }
      let nested = value.array ?? value.object.map { Array($0.values) } ?? []
      return nested.lazy.compactMap { find($0, key) }.first
    }
    switch find(cause, "failure") {
    case "path_not_file": return "The path is a directory or special file, not a regular file."
    case "binary_file": return "The file is binary and cannot be displayed as text."
    case "workspace_path_outside_root", "resolved_path_outside_root": return "The file is outside this workspace."
    case "operation_failed": return "The file could not be read. It may have been moved or deleted."
    default: return find(cause, "message") ?? find(cause, "detail") ?? "\(error)"
    }
  }
}

struct FileProblem: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

/// One open file and what the viewer needs to draw it.
@MainActor @Observable
final class FileDocument: Identifiable {
  enum Content {
    case loading
    /// `complete` is false when only the start of a very long file is shown.
    case text(String, complete: Bool)
    /// On this Mac: the original for a local server, else a temporary copy.
    case file(URL)
    /// A file only Quick Look can show, not fetched from a remote server yet.
    case remote
    case failed(String)
  }

  struct Reveal: Equatable {
    let lines: ClosedRange<Int>
    let serial: Int
  }

  /// Text past this is cut: a viewer is not where a 100 MB log gets read.
  static let textLimit = 20_000_000

  let source: FileSource
  private(set) var kind: FileKind
  private(set) var content = Content.loading
  /// Counts loads, so views keyed on it redraw a changed file.
  private(set) var version = 0
  private(set) var reveal: Reveal?
  /// The lines the user has selected, and their text.
  var selection: (lines: ClosedRange<Int>, code: String)?
  /// Shows a markdown or CSV file's source instead of its rendering.
  var showsSource: Bool
  /// Unsaved edits, or the file changed under them.
  private(set) var pending = false
  private(set) var changedOnDisk = false
  /// The text as edited, which reloads leave alone until it is saved.
  @ObservationIgnored private var draft: String?
  /// What the server is known to hold.
  @ObservationIgnored private var stored: String?
  @ObservationIgnored private var saving: Task<Void, Never>?
  @ObservationIgnored private weak var files: FilesModel?
  @ObservationIgnored private var temporary: URL?

  init(source: FileSource, files: FilesModel) {
    self.source = source
    self.files = files
    let kind = FileKind(name: source.name, mimeType: source.mimeType)
    self.kind = kind
    showsSource = kind == .markdown && !UserDefaults.standard.bool(forKey: "renderMarkdown")
  }

  func reveal(_ lines: ClosedRange<Int>) {
    reveal = Reveal(lines: lines, serial: (reveal?.serial ?? 0) + 1)
    showsSource = true
  }

  /// The text can be edited in place: a whole file inside the workspace.
  var isEditable: Bool {
    guard case .text(_, complete: true) = content, case .workspace(let path) = source, !path.hasPrefix("/") else { return false }
    return stored != nil
  }

  /// Edits are saved half a second after the last one (fileSaveSessions.ts).
  func edit(_ text: String) {
    guard text != stored || draft != nil else { return }
    draft = text
    pending = true
    guard !changedOnDisk else { return }
    saving?.cancel()
    saving = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      if !Task.isCancelled { await self?.save() }
    }
  }

  /// `overwrite` replaces what another program wrote meanwhile.
  func save(overwrite: Bool = false) async {
    guard let draft, let files, case .workspace(let path) = source else { return }
    let known = overwrite ? nil : stored
    // Not the debounce task itself: closing the file must not cut a write short.
    let write = Task { [connection = files.connection, cwd = files.cwd] in
      try await connection.call("projects.writeFile", payload: FilePayloads.write(cwd: cwd, path: path, contents: draft, replacing: known))
    }
    do {
      _ = try await write.value
      stored = draft
      changedOnDisk = false
      if self.draft == draft {
        self.draft = nil
        pending = false
        content = .text(draft, complete: true)
      } else {
        edit(self.draft ?? draft)
      }
    } catch RpcError.failure(let cause) where cause.serialized().contains("changed_on_disk") {
      changedOnDisk = true
    } catch {
      WebToasts.show(.error, "Could not save file", description: FilesModel.describe(error))
    }
  }

  func dropDraft() async {
    draft = nil
    (pending, changedOnDisk) = (false, false)
    await load()
  }

  /// Writes what is left to write, then forgets the temporary copy.
  func close() {
    saving?.cancel()
    if pending, !changedOnDisk { Task { await save() } }
    discard()
  }

  /// The file changed on disk; its own unsaved edits stay.
  func refresh() async { if draft == nil { await load() } }

  /// The words on show, for Copy contents.
  var text: String? {
    if let draft { return draft }
    if case .text(let text, _) = content { return text }
    return nil
  }

  func load(fetchRemote: Bool = false) async {
    guard let files else { return }
    do {
      switch kind {
      case .text, .markdown, .html, .table: try await loadText(files)
      case .image, .pdf, .audio, .video: content = .file(try await file(files))
      case .other: content = files.isLocal || source.path == nil || fetchRemote ? .file(try await file(files)) : .remote
      }
    } catch {
      content = .failed(FilesModel.describe(error))
    }
    version += 1
  }

  private func loadText(_ files: FilesModel) async throws {
    if case .workspace(let path) = source {
      do {
        let result = try await files.connection.call("projects.readFile", payload: FilePayloads.read(cwd: files.cwd, path: path))
        if result["truncated"]?.bool != true {
          let text = result["contents"]?.string ?? ""
          // Our own save comes back as a change: the view keeps its caret.
          if text == stored, case .text = content { version -= 1 }
          stored = text
          content = .text(text, complete: true)
          return
        }
      } catch RpcError.failure(let cause) where cause.serialized().contains("\"binary_file\"") {
        // An unknown extension on a binary file: Quick Look may know it.
        kind = .other
        await load()
        version -= 1
        return
      } catch RpcError.failure(let cause) where cause.serialized().contains("\"path_not_file\"") {
        await files.showFolder(path)
        return
      }
    }
    let file = try await file(files)
    let limit = Self.textLimit
    let read = try await Task.detached {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: limit + 1) ?? Data()
      let binary = data.prefix(8192).contains(0)
      return (binary ? nil : String(decoding: data.prefix(limit), as: UTF8.self), data.count <= limit)
    }.value
    if let text = read.0 {
      content = .text(text, complete: read.1)
    } else {
      kind = .other
      content = .file(file)
    }
  }

  private func file(_ files: FilesModel) async throws -> URL {
    if files.isLocal, let path = source.path {
      let url = URL(fileURLWithPath: files.absolute(path))
      guard FileManager.default.isReadableFile(atPath: url.path) else { throw FileProblem("The file no longer exists.") }
      return url
    }
    let url = try await files.fetch(source)
    discard()
    temporary = url
    return url
  }

  /// Deletes the temporary copy.
  func discard() {
    if let temporary { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
    temporary = nil
  }
}
