import AppKit
import SwiftUI
import T3Core

extension AppState {
  /// The server a section's new threads and renames go to.
  func owner(of section: ProjectSection) -> AppModel? { environment(section.representative.environment) ?? current }
}

extension View {
  /// SidebarFolderDrop.tsx: a folder dropped here becomes a project on this Mac's server.
  func addsDroppedFolders(_ state: AppState) -> some View {
    dropDestination(for: URL.self) { urls, _ in
      let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
      guard !folders.isEmpty, let model = [state.current].compactMap({ $0 }).first(where: \.serverIsLocal) ?? state.environments.first(where: \.serverIsLocal)
      else { return false }
      Task { for folder in folders { await ProjectEntry.add(folder.path, on: model, state: state) } }
      return true
    }
  }
}
