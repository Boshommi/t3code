import AppKit
import SwiftUI
import T3Core

extension AppState {
  /// The server a section's new threads and renames go to.
  func owner(of section: ProjectSection) -> AppModel? { environment(section.representative.environment) ?? current }
}

/// Adding a project from anywhere in the window (`.addProject`, whose object may name the server).
struct AddProjectFlow: ViewModifier {
  let state: AppState
  @State private var entering = false
  @State private var path = ""
  @State private var target: AppModel?
  @State private var choosingServer = false

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .addProject)) { note in
        if let model = (note.object as? String).flatMap(state.environment) {
          add(on: model)
        } else if state.environments.count > 1 {
          choosingServer = true
        } else if let model = state.current {
          add(on: model)
        }
      }
      .alert("Add project on \(target.map(state.label) ?? "the server")", isPresented: $entering) {
        TextField("Folder path on the server", text: $path)
        Button("Add") { Task { await target?.addProject(path: path, title: nil) } }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The server is on another machine, so enter the folder's path there.")
      }
      .confirmationDialog("Add a project on which server?", isPresented: $choosingServer) {
        ForEach(state.environments, id: \.key) { environment in
          Button(state.label(environment)) { add(on: environment) }
        }
      }
  }

  /// A local server can use this Mac's folder picker; a remote one needs its own path.
  private func add(on model: AppModel) {
    target = model
    guard model.serverIsLocal else {
      path = ""
      entering = true
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Add Project"
    if state.environments.count > 1 { panel.message = "Add a project on \(state.label(model))" }
    // After the server dialog has closed, so the panel is not opened under it.
    DispatchQueue.main.async {
      if panel.runModal() == .OK, let url = panel.url {
        Task { await model.addProject(path: url.path, title: nil) }
      }
    }
  }
}

extension View {
  /// SidebarFolderDrop.tsx: a folder dropped here becomes a project on this Mac's server.
  func addsDroppedFolders(_ state: AppState) -> some View {
    dropDestination(for: URL.self) { urls, _ in
      let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
      guard !folders.isEmpty, let model = [state.current].compactMap({ $0 }).first(where: \.serverIsLocal) ?? state.environments.first(where: \.serverIsLocal)
      else { return false }
      Task { for folder in folders { await model.addProject(path: folder.path, title: nil) } }
      return true
    }
  }
}
