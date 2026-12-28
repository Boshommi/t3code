import AppKit
import SwiftUI
import T3Core
import UniformTypeIdentifiers

/// ProjectIconPickerDialog.tsx.
struct ProjectIconDialog: View {
  let current: JSON?
  let name: String
  let save: (JSON) -> Void
  @State private var draft: IconDraft
  @Environment(\.webDismiss) private var dismiss

  init(current: JSON?, name: String, save: @escaping (JSON) -> Void) {
    (self.current, self.name, self.save) = (current, name, save)
    _draft = State(initialValue: IconDraft(icon: current, name: name))
  }

  var body: some View {
    let icon = draft.icon
    WebDialog("Choose project icon", description: "Choose an icon, emoji, or monogram.") {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        preview(icon)
        IconPicker(draft: $draft, saved: current?["name"]?.string)
      }
    } footer: {
      WebDialogClose()
      WebDialogAction("Save icon") {
        guard let icon else { return }
        save(icon)
        dismiss()
      }
      .disabled(icon == nil)
    }
  }

  private func preview(_ icon: JSON?) -> some View {
    let shown = icon ?? ["kind": "monogram", "text": .string(ProjectMonogram.letters(name)), "color": .string(draft.color)]
    let kind = shown["kind"]?.string
    let label =
      kind == "lucide" ? draft.symbol.split(separator: "-").map(\.capitalized).joined(separator: " ") : kind == "emoji" ? "Emoji" : "Monogram"
    return HStack(spacing: Zoom.px(12)) {
      ProjectFavicon(title: name, icon: shown, size: kind == "monogram" ? 32 : 24)
        .frame(width: Zoom.px(44), height: Zoom.px(44)).box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
      VStack(alignment: .leading, spacing: 0) {
        Text(name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(Zoom.px(12)).box(Theme.muted.opacity(0.4), border: Theme.border, radius: Theme.Radius.xl)
  }
}

/// ProjectFaviconPickerDialog.tsx: a project's image files, in the command palette's box.
struct ProjectImagePicker: View {
  let model: AppModel
  let root, name: String
  let pick: (String) -> Void
  @State private var query = ""
  @State private var paths: [String] = []
  @State private var selected = 0
  /// Moved with a key, which scrolls; the pointer only marks what it is over.
  @State private var stepped = 0
  @State private var searching = true
  @State private var problem: String?
  @Environment(\.webDismiss) private var dismiss

  private var blank: Bool { query.allSatisfy(\.isWhitespace) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Icon(.search, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.8)).accessibilityHidden(true)
        PaletteSearchField(text: $query, placeholder: "Search image files…") { key in
          switch key {
          case .up: move(-1)
          case .down: move(1)
          case .enter: choose(selected)
          case .escape: dismiss()
          case .backspaceWhenEmpty: return false
          }
          return true
        }
      }
      .padding(.horizontal, Zoom.px(19)).frame(height: Zoom.px(50))
      if paths.isEmpty {
        Text(empty).textStyle(.sm).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center)
          .padding(.horizontal, Zoom.px(24)).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        rows
      }
      footer
    }
    .frame(height: Zoom.px(420))
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dialog, radius: Theme.Radius.xl2)
    .task(id: query) { await search() }
    .accessibilityElement(children: .contain).accessibilityLabel("Choose project icon")
  }

  private var empty: String {
    if let problem { return problem }
    return blank ? searching ? "Indexing project files…" : "No image files found." : searching ? "Searching project files…" : "No matching image files."
  }

  private var rows: some View {
    ScrollViewReader { proxy in
      WebScrollArea(fade: true) {
        LazyVStack(alignment: .leading, spacing: 0) {
          Text(name).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
          ForEach(Array(paths.enumerated()), id: \.element) { index, path in
            HStack(spacing: Zoom.px(8)) {
              WorkspaceThumbnail(model: model, root: root, path: path)
              Text((path as NSString).lastPathComponent).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1).layoutPriority(1)
              Text(path).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7)).lineLimit(1).truncationMode(.middle)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(40))
            .background(index == selected ? Theme.accent : .clear, in: rounded(Theme.Radius.lg))
            .contentShape(Rectangle()).onTapGesture { choose(index) }.onHover { if $0 { selected = index } }
            .accessibilityElement(children: .combine).accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { choose(index) }
            .id(index)
          }
        }
        .padding(Zoom.px(8))
      }
      .onChange(of: stepped) { proxy.scrollTo(selected) }
    }
  }

  private var footer: some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        WebKbd("↑")
        WebKbd("↓")
        Text("Navigate")
      }
      HStack(spacing: Zoom.px(4)) {
        WebKbd("Enter")
        Text("Select icon")
      }
      HStack(spacing: Zoom.px(4)) {
        WebKbd("Esc")
        Text("Close")
      }
      Spacer(minLength: 0)
      if model.serverIsLocal { WebButton("Open in Finder", variant: .ghostMuted, size: .xs, action: pickInFinder) }
    }
    .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(16)).frame(height: Zoom.px(41)).background(Theme.muted.opacity(0.3)).divider(.top)
  }

  private func move(_ step: Int) {
    guard !paths.isEmpty else { return }
    selected = (selected + step + paths.count) % paths.count
    stepped += 1
  }

  private func choose(_ index: Int) {
    guard paths.indices.contains(index), !searching else { return }
    dismiss()
    pick(paths[index])
  }

  private func pickInFinder() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.directoryURL = URL(fileURLWithPath: root)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    dismiss()
    pick(url.path)
  }

  private func search() async {
    searching = true
    defer { if !Task.isCancelled { searching = false } }
    if !blank { try? await Task.sleep(for: .milliseconds(60)) }
    guard !Task.isCancelled, let connection = model.viewConnection else { return }
    do {
      let result = try await connection.call("projects.searchEntries", payload: FilePayloads.searchImages(cwd: root, query: query))
      guard !Task.isCancelled else { return }
      (paths, selected, problem) = ((result["entries"]?.array ?? []).compactMap { $0["path"]?.string }, 0, nil)
    } catch {
      guard !Task.isCancelled else { return }
      (paths, problem) = ([], SendFailure.describe(error))
    }
  }
}

/// ProjectFaviconThumbnail.tsx: loaded once its row shows.
private struct WorkspaceThumbnail: View {
  let model: AppModel
  let root, path: String
  @State private var image: NSImage?

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFit().clipShape(rounded(Theme.Radius.sm))
      } else {
        FileTypeIcon(path: path)
      }
    }
    .frame(width: Zoom.px(32), height: Zoom.px(32)).accessibilityHidden(true)
    .task {
      guard image == nil, let connection = model.viewConnection else { return }
      let resource: JSON = ["_tag": "draft-workspace-file", "cwd": .string(root), "path": .string(path)]
      guard let url = try? await connection.call("assets.createUrl", payload: ["resource": resource])["relativeUrl"]?.string,
        let resolved = connection.resolve(url), let (data, _) = try? await URLSession.shared.data(from: resolved)
      else { return }
      image = NSImage(data: data)
    }
  }
}
