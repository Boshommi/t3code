import AppKit
import SwiftUI
import T3Core

extension AppState {
  /// The server a section's new threads and renames go to.
  func owner(of section: ProjectSection) -> AppModel? { environment(section.representative.environment) ?? current }
}

/// SidebarFolderDrop.tsx: folders dropped from Finder open as projects, files go to the thread under them.
struct SidebarFolderDrop: ViewModifier {
  let state: AppState
  @State private var over = false

  /// What the drag holds, split into files and folders.
  static func dropped() -> (files: [URL], folders: [URL]) {
    let urls =
      NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    let folder = { (url: URL) in (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    return (urls.filter { !folder($0) }, urls.filter(folder))
  }

  static func add(_ folders: [URL], state: AppState) {
    guard !folders.isEmpty else { return }
    let local = ([state.current].compactMap { $0 } + state.environments).first { $0.serverIsLocal && $0.phase == .live }
    guard let local else {
      WebToasts.show(.error, "This computer's server is not connected yet", description: "Try again when it connects.", stacked: true)
      return
    }
    // One at a time, so the last folder is the one left open.
    Task { for folder in folders { await ProjectEntry.add(folder.path, on: local, state: state) } }
  }

  func body(content: Content) -> some View {
    content
      .overlay {
        if over {
          VStack(spacing: Zoom.px(8)) {
            Icon(.folderPlus, size: 20).foregroundStyle(Theme.InSidebar.mutedForeground)
            Text("Drop folders to add projects").textStyle(.sm).foregroundStyle(Theme.InSidebar.foreground)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Theme.InSidebar.sidebar.opacity(0.9), in: rounded(Theme.Radius.lg))
          .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.primary.opacity(0.7), lineWidth: 1) }
          .padding(Zoom.px(6)).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onDrop(of: [.fileURL], isTargeted: $over) { _ in
        let (files, folders) = Self.dropped()
        Self.add(folders, state: state)
        if !files.isEmpty {
          WebToasts.show(.info, "Only folders can be added as projects", description: "Drop files on a thread to attach them.", stacked: true)
        }
        return true
      }
  }
}
