import SwiftUI
import T3Core
import T3Net

/// packages/contracts/src/editor.ts: the apps a folder can open in.
@MainActor enum Editors {
  static let preferenceKey = "preferredEditor"

  static let labels: KeyValuePairs = [
    "cursor": "Grok Build", "trae": "Trae", "kiro": "Kiro", "vscode": "VS Code", "vscode-insiders": "VS Code Insiders",
    "vscodium": "VSCodium", "zed": "Zed", "antigravity": "Antigravity", "idea": "IntelliJ IDEA", "aqua": "Aqua", "clion": "CLion",
    "datagrip": "DataGrip", "dataspell": "DataSpell", "goland": "GoLand", "phpstorm": "PhpStorm", "pycharm": "PyCharm",
    "rider": "Rider", "rubymine": "RubyMine", "rustrover": "RustRover", "webstorm": "WebStorm", "file-manager": "Finder",
    "devin": "Devin",
  ]

  static func label(_ id: String) -> String { labels.first { $0.key == id }?.value ?? id.prefix(1).uppercased() + id.dropFirst() }

  /// The picked editor while the machine has it, else the first one in the web's order.
  static func preferred(_ available: [String], picked: String? = UserDefaults.standard.string(forKey: preferenceKey)) -> String? {
    if let picked, available.contains(picked) { return picked }
    return labels.first { available.contains($0.key) }?.key ?? available.first
  }

  static func open(_ cwd: String, in editor: String, on connection: RpcConnection) {
    Task {
      do {
        _ = try await connection.call("shell.openInEditor", payload: ["cwd": .string(cwd), "editor": .string(editor)])
      } catch {
        WebToasts.show(.error, "Unable to open in \(label(editor))", description: SendFailure.describe(error), stacked: true)
      }
    }
  }
}

/// OpenInPicker.tsx in the details card.
struct OpenInRow: View {
  let editors: [String]
  let cwd: String?
  let connection: RpcConnection?
  @AppStorage(Editors.preferenceKey) private var picked = ""

  var body: some View {
    let editor = Editors.preferred(editors, picked: picked)
    let title = editor.map { "Open in \(Editors.label($0))" } ?? "Open in editor"
    DetailsMenuRow(title, menuLabel: "Choose editor", disabled: editor == nil || cwd == nil) {
      guard let editor, let cwd, let connection else { return }
      picked = editor
      Editors.open(cwd, in: editor, on: connection)
    } menu: {
      if editors.isEmpty { WebMenuItem("No installed editors found", disabled: true) {} }
      for id in Editors.labels.map(\.key).filter(editors.contains) {
        WebMenuItem(Editors.label(id), shortcut: id == editor ? Shortcuts.shared.label("editor.openFavorite") : nil) { picked = id }
          .image { BrandIcon(editor: id, size: 16) }
      }
    } leading: {
      if let editor { BrandIcon(editor: editor, size: 16) } else { Icon(.squareArrowOutUpRight, size: 16) }
    }
    .webTooltip(title, describes: false)
  }
}
