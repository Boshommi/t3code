import AppKit
import SwiftUI
import T3Core

/// Opens files named in the chat in the viewer of the window that was clicked.
@MainActor enum FileLinks {
  /// False for a link that is not a file, which the system opens.
  static func open(_ url: URL) -> Bool {
    guard FileReference(href: url.relativeString, cwd: "/") != nil else { return false }
    NotificationCenter.default.post(name: .openFile, object: nil, userInfo: ["href": url.relativeString])
    return true
  }

  static func open(_ attachment: AttachmentRef) {
    let source = FileSource.attachment(id: attachment.id, name: attachment.name, mimeType: attachment.mimeType)
    NotificationCenter.default.post(name: .openFile, object: nil, userInfo: ["file": FileTarget(source: source)])
  }
}

extension PreviewHost {
  func show(_ target: PanelSurface) {
    if target == .files { _ = filesModel() }
    surface = target
    shown = true
  }

  /// The files model, made on first use: a thread whose files stay closed asks the server nothing.
  func filesModel() -> FilesModel? {
    if let files { return files }
    guard let connection else { return nil }
    let model = FilesModel(connection: connection, threadId: threadId, cwd: cwd ?? "", editors: editors)
    files = model
    return model
  }

  func open(_ target: FileTarget) {
    guard let files = filesModel() else { return }
    files.open(target)
    show(.files)
  }

  func find(_ mode: FileFinder.Mode) -> Bool {
    guard cwd != nil, filesModel() != nil else { return false }
    if finder == mode { closeFinder() } else { finder = mode }
    return true
  }

  func closeFinder() { finder = nil }

  func receive(_ note: Notification) {
    // A side thread's files open in the window's own panel.
    guard !inSidePane, anchor.window != nil, anchor.window === NSApp.keyWindow ?? NSApp.mainWindow else { return }
    if let target = note.userInfo?["file"] as? FileTarget {
      open(target)
    } else if let href = note.userInfo?["href"] as? String, let cwd, let reference = FileReference(href: href, cwd: cwd) {
      open(FileTarget(reference))
    }
  }

  /// `T3_OPEN_FILE=<path[:line]>` opens a file, `T3_OPEN_FILES=1` the tree, and
  /// `T3_OPEN_FINDER=files|contents` a finder, at launch, for scripted checks.
  func openForDebug() {
    if let path = Debug.environment["T3_OPEN_FILE"], let cwd, let reference = FileReference(href: path, cwd: cwd) {
      open(FileTarget(reference))
    } else if Debug.environment["T3_OPEN_FILES"] != nil {
      show(.files)
    }
    if let mode = Debug.environment["T3_OPEN_FINDER"].flatMap(FileFinder.Mode.init(rawValue:)) { _ = find(mode) }
  }

  @ViewBuilder var panel: some View {
    VStack(spacing: 0) {
      Picker("Panel", selection: Binding(get: { surface }, set: { show($0) })) {
        Text("Browser").tag(PanelSurface.browser)
        Text("Files").tag(PanelSurface.files)
      }
      .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
      .frame(maxWidth: .infinity)
      .overlay(alignment: .trailing) {
        Button(
          maximized ? "Restore panel" : "Maximize panel",
          systemImage: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        ) { maximized.toggle() }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help("\(maximized ? "Restore panel" : "Maximize panel") (\(Shortcuts.shared.label("rightPanel.toggleMaximized") ?? ""))")
        .padding(.trailing, 10)
      }
      .padding(.vertical, 6)
      Divider()
      Group {
        switch surface {
        case .browser:
          Group {
            if let model { PreviewPanel(model: model) } else { disconnected }
          }
          .shortcutAnchor("preview")
        case .files:
          if cwd == nil, files?.current == nil {
            ContentUnavailableView("No folder", systemImage: "folder", description: Text("This thread has no project folder."))
          } else if let files {
            FilesPanel(files: files, find: { _ = find($0) }) { url in
              guard let model else { return }
              show(.browser)
              Task { await model.open(url.absoluteString) }
            }
          } else {
            // A new connection or folder dropped the old model.
            disconnected.onAppear { _ = filesModel() }.id(connection.map(ObjectIdentifier.init))
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var disconnected: some View { Text("Not connected").foregroundStyle(.secondary) }

  var resizeEdge: some View {
    Color.clear.frame(width: 6).contentShape(.rect)
      .pointerStyle(.columnResize)
      .gesture(
        DragGesture(coordinateSpace: .global).onChanged { drag in
          let start = dragStart ?? width
          dragStart = start
          let limit = max(320, (anchor.window?.frame.width ?? 1260) * 0.6)
          liveWidth = min(max(320, start - drag.translation.width), limit)
        }.onEnded { _ in
          if let liveWidth { storedWidth = liveWidth }
          liveWidth = nil
          dragStart = nil
        })
      .accessibilityHidden(true)
  }
}
