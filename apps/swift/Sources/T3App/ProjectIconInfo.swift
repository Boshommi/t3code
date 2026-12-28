import SwiftUI
import T3Core

/// ProjectFavicon.tsx's inputs: the icon the user chose, else the repository's own.
struct ProjectIconInfo: Equatable {
  let title: String
  var icon: JSON?
  var favicon: ProjectFavicon.Source?

  init(title: String) { self.title = title }

  @MainActor init(_ projectId: String?, title: String?, model: AppModel?) {
    let project = projectId.flatMap { model?.project($0) }
    self.title = title ?? project?["title"]?.string ?? "Project"
    icon = project?["projectIcon"].flatMap { $0.isNull ? nil : $0 }
    favicon = project?["workspaceRoot"]?.string.flatMap { root in
      model?.viewConnection.map { ProjectFavicon.Source(connection: $0, root: root, path: project?["faviconPath"]?.string) }
    }
  }
}

struct ProjectIconView: View {
  let info: ProjectIconInfo
  var size: CGFloat = 16

  var body: some View { ProjectFavicon(title: info.title, icon: info.icon, source: info.favicon, size: size) }
}

extension AppModel {
  /// "laptop", "server", …; environments that do not say count as a laptop here, as on this Mac.
  var machineKind: String {
    let environment = config["environment"]
    return environment?["machine"]?.string ?? environment?["platform"]?["machine"]?.string ?? (serverIsLocal ? "laptop" : "server")
  }
}
