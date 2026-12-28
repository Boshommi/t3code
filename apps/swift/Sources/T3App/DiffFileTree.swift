import SwiftUI
import T3Core

/// The changed files as open folders, with what happened to each (DiffFileTree.tsx).
/// Folders with a single folder in them share its row.
struct DiffFileTree: View {
  private struct Row: Identifiable {
    let id: String
    let name: String
    let depth: Int
    var file: ReviewDiffFile?
  }

  let files: [ReviewDiffFile]
  var isViewed: (String) -> Bool = { _ in false }
  let select: (String) -> Void
  @State private var closed: Set<String> = []
  @State private var selection: String?

  var body: some View {
    let all = Self.rows(files, closed: [])
    let folders = all.lazy.filter { $0.file == nil }.map(\.id)
    VStack(spacing: 0) {
      PanelSubheader {
        Text("Files").textStyle(.xs, .medium).foregroundStyle(Theme.foreground).padding(.horizontal, Zoom.px(4))
        Spacer(minLength: 0)
        Text("\(files.count)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        if !folders.isEmpty {
          let label = closed.isEmpty ? "Collapse all folders" : "Expand all folders"
          WebButton(icon: closed.isEmpty ? .chevronsDownUp : .chevronsUpDown, label: label, size: .iconXs, iconSize: 14) {
            closed = closed.isEmpty ? Set(folders) : []
          }
          .webTooltip(label, describes: false)
        }
      }
      WebScrollArea {
        LazyVStack(spacing: 0) {
          ForEach(closed.isEmpty ? all : Self.rows(files, closed: closed)) { row in
            DiffTreeRow(
              name: row.name, depth: row.depth, change: row.file?.change, path: row.id, open: !closed.contains(row.id),
              viewed: row.file != nil && isViewed(row.id), selected: selection == row.id
            ) {
              if row.file != nil {
                selection = row.id
                select(row.id)
              } else if closed.remove(row.id) == nil {
                closed.insert(row.id)
              }
            }
          }
        }
        .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Theme.background)
    .accessibilityLabel("Changed files")
  }

  private final class Folder {
    var folders: [String: Folder] = [:]
    var files: [String: ReviewDiffFile] = [:]
    /// Names as the diff lists them, folders ending in a slash.
    var order: [String] = []
  }

  private static func rows(_ files: [ReviewDiffFile], closed: Set<String>) -> [Row] {
    let root = Folder()
    for file in files {
      let parts = file.path.split(separator: "/").map(String.init)
      var folder = root
      for part in parts.dropLast() {
        if folder.folders[part] == nil {
          folder.folders[part] = Folder()
          folder.order.append(part + "/")
        }
        folder = folder.folders[part]!
      }
      let name = parts.last ?? file.path
      if folder.files.updateValue(file, forKey: name) == nil { folder.order.append(name) }
    }
    var rows: [Row] = []
    func add(_ folder: Folder, _ prefix: String, _ depth: Int) {
      for entry in folder.order {
        if entry.hasSuffix("/") {
          let name = String(entry.dropLast())
          var (inner, label) = (folder.folders[name]!, name)
          var path = prefix + name + "/"
          while inner.files.isEmpty, inner.folders.count == 1, let only = inner.folders.first {
            (inner, label, path) = (only.value, "\(label) / \(only.key)", path + only.key + "/")
          }
          rows.append(Row(id: path, name: label, depth: depth))
          if !closed.contains(path) { add(inner, path, depth + 1) }
        } else if let file = folder.files[entry] {
          rows.append(Row(id: file.path, name: entry, depth: depth, file: file))
        }
      }
    }
    add(root, "", 0)
    return rows
  }
}

private struct DiffTreeRow: View {
  let name: String
  let depth: Int
  /// nil for a folder.
  let change: ReviewDiffFile.Change?
  let path: String
  let open: Bool
  let viewed: Bool
  let selected: Bool
  let activate: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: activate) {
      HStack(spacing: Zoom.px(4.8)) {
        Group {
          if change == nil {
            Icon(open ? .chevronDown : .chevronRight, size: 16).foregroundStyle(Theme.mutedForeground)
          } else {
            FileTypeIcon(path: name)
          }
        }
        .accessibilityHidden(true)
        Text(name).textStyle(.xs).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(change.map(Self.color) ?? Theme.foreground)
          .opacity(viewed ? 0.6 : 1)
        Spacer(minLength: Zoom.px(4))
        if viewed { Icon(.check, size: 12).foregroundStyle(Theme.mutedForeground) }
        if let change {
          Text(Self.letter(change)).textStyle(.xs, .medium).foregroundStyle(Self.color(change)).frame(width: Zoom.px(12))
        } else {
          Circle().fill(Self.color(.modified).opacity(0.5)).frame(width: Zoom.px(6), height: Zoom.px(6)).frame(width: Zoom.px(12))
        }
      }
      .padding(.leading, Zoom.px(6.4) + CGFloat(depth) * Zoom.px(18.7)).padding(.trailing, Zoom.px(6.4))
      .frame(height: Zoom.px(24))
      .background(selected ? Theme.foreground.opacity(0.12) : hovering ? Theme.foreground.opacity(0.07) : .clear, in: rounded(Theme.Radius.md))
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityLabel(change.map { "\(path), \($0.rawValue)\(viewed ? ", viewed" : "")" } ?? "\(name), folder")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private static func letter(_ change: ReviewDiffFile.Change) -> String {
    switch change {
    case .added: "A"
    case .deleted: "D"
    case .renamed: "R"
    case .modified: "M"
    }
  }

  /// `--trees-status-*` of @pierre/trees, which no theme changes.
  private static func color(_ change: ReviewDiffFile.Change) -> Color {
    let (light, dark): (UInt32, UInt32) =
      switch change {
      case .added: (0x16A994, 0x00CAB1)
      case .deleted: (0xFF2E3F, 0xFF6762)
      case .renamed: (0xD5A910, 0xFFD452)
      case .modified: (0x1CA1C7, 0x08C0EF)
      }
    return Color(nsColor: NSColor(name: nil) { NSColor(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) })
  }
}
