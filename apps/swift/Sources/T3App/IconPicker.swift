import SwiftUI
import T3Core

/// projectIconOptions.ts.
enum IconChoices {
  static let icons: [(title: String, names: [String])] = [
    ("Work", [
      "briefcase", "kanban", "list-todo", "clipboard-list", "calendar", "target", "flag", "trophy", "presentation",
      "chart-line", "chart-pie", "users", "message-square", "mail", "inbox", "megaphone", "handshake",
    ]),
    ("Code", [
      "folder-code", "code-2", "terminal", "braces", "bug", "git-branch", "git-pull-request", "git-merge",
      "git-commit-horizontal", "server", "database", "cpu", "bot", "sparkles", "workflow", "blocks", "puzzle", "cloud-cog",
    ]),
    ("Files", [
      "folder", "folder-open", "folder-git-2", "file", "file-text", "file-code", "files", "archive", "book-open",
      "notebook-pen", "bookmark", "image", "paperclip", "package",
    ]),
    ("Status", [
      "circle-check", "circle-alert", "circle-dot", "clock", "hourglass", "timer", "eye", "shield-check", "lock", "flame",
      "zap", "star", "heart", "pin", "bell",
    ]),
    ("Objects", [
      "rocket", "wrench", "cog", "lightbulb", "flask-conical", "key", "palette", "pen-tool", "camera", "music", "gamepad-2",
      "gift", "coffee", "shopping-bag", "brain",
    ]),
    ("Places", [
      "globe-2", "cloud", "smartphone", "monitor", "layers-3", "house", "map", "compass", "plane", "leaf", "sun", "moon",
    ]),
  ]

  static let emoji: [(title: String, options: [(emoji: String, label: String)])] = [
    ("Work and tech", [
      ("💻", "Computer"), ("🖥️", "Desktop"), ("⌨️", "Keyboard"), ("📱", "Mobile"), ("🌐", "Web"), ("🤖", "Robot"), ("🧠", "Brain"),
      ("⚙️", "Gear"), ("🛠️", "Tools"), ("🧪", "Test tube"), ("🗄️", "Database"), ("☁️", "Cloud"), ("📦", "Package"),
      ("🔒", "Lock"),
    ]),
    ("Ideas and status", [
      ("🚀", "Rocket"), ("✨", "Sparkles"), ("⚡", "Lightning"), ("🔥", "Fire"), ("💡", "Idea"), ("🧩", "Puzzle"), ("📊", "Chart"),
      ("📚", "Books"),
    ]),
    ("Fun and life", [
      ("🎮", "Game"), ("🎵", "Music"), ("🎬", "Movie"), ("🖼️", "Picture"), ("🛍️", "Shopping"), ("🦄", "Unicorn"), ("🐙", "Octopus"),
      ("🌱", "Seedling"),
    ]),
  ]

  static func isListed(emoji: String) -> Bool { Self.emoji.contains { $0.options.contains { $0.emoji == emoji } } }

  /// iconSearch.ts `searchIconNames`: the exact name, then up to 60 that hold the query. Nil without a query.
  static func search(_ query: String) -> [String]? {
    let filter = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacing(#/\s+/#, with: "-")
      // Lucide splits dimensions after the x: Grid2x2 is "grid-2x-2".
      .replacing(#/(\d)x(?=\d)/#) { "\($0.1)x-" }
    guard !filter.isEmpty else { return nil }
    let names = Lucide.allNames
    return Array(((names.contains(filter) ? [filter] : []) + names.lazy.filter { $0 != filter && $0.contains(filter) }).prefix(60))
  }
}

/// ProjectIconPickerDialog.tsx `ProjectIconDraft`.
struct IconDraft: Equatable {
  enum Mode: Hashable { case symbol, emoji, monogram }
  var mode = Mode.symbol
  var symbol = "folder-code"
  var color: String
  var letters: String
  var emoji = "💻"

  @MainActor init(icon: JSON?, name: String) {
    color = icon?["color"]?.string ?? ProjectIconColor.name(for: name)
    letters = ProjectMonogram.letters(name)
    switch icon?["kind"]?.string {
    case "emoji":
      mode = .emoji
      emoji = icon?["emoji"]?.string ?? emoji
    case "monogram":
      mode = .monogram
      letters = icon?["text"]?.string ?? letters
    default: symbol = icon?["name"]?.string ?? symbol
    }
  }

  /// Nil while the letters or the emoji are not valid.
  var icon: JSON? {
    switch mode {
    case .symbol: ["kind": "lucide", "name": .string(symbol), "color": .string(color)]
    case .emoji: ThreadGroups.emoji(emoji).map { ["kind": "emoji", "emoji": .string($0)] }
    case .monogram: ThreadGroups.monogram(letters).map { ["kind": "monogram", "text": .string($0), "color": .string(color)] }
    }
  }
}

/// ProjectIconPickerDialog.tsx `ProjectIconPicker`, below the caller's preview.
struct IconPicker: View {
  @Binding var draft: IconDraft
  /// The saved icon's name, listed first when no section holds it.
  let saved: String?

  var body: some View {
    WebToggleGroup(
      selection: $draft.mode, options: [.init(.symbol, "Icons"), .init(.emoji, "Emoji"), .init(.monogram, "Monogram")], fill: true
    )
    .accessibilityLabel("Icon type")
    if draft.mode != .emoji { colors }
    switch draft.mode {
    case .symbol: SymbolPane(draft: $draft, saved: saved)
    case .emoji: EmojiPane(draft: $draft)
    case .monogram: letters
    }
  }

  private var colors: some View {
    PickerSection("Color") {
      HStack(spacing: 0) {
        ForEach(ProjectIconColor.names, id: \.self) { name in
          let chosen = draft.color == name
          Button { draft.color = name } label: {
            Circle().fill(ProjectIconColor.swatch(name)).frame(width: Zoom.px(14), height: Zoom.px(14))
              .overlay {
                if chosen { Circle().strokeBorder(Theme.foreground.opacity(0.8), lineWidth: Zoom.px(2)).padding(-Zoom.px(4)) }
              }
              .frame(width: Zoom.px(24), height: Zoom.px(24))
          }
          .buttonStyle(.webBare).accessibilityLabel(name.capitalized).accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }
    }
  }

  private var letters: some View {
    let valid = ThreadGroups.monogram(draft.letters) != nil
    return VStack(alignment: .leading, spacing: Zoom.px(6)) {
      Text("Letters").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
      WebInput(text: $draft.letters, invalid: !valid).frame(width: Zoom.px(112)).accessibilityLabel("Letters")
      Text("One or two letters or numbers.").textStyle(.xs)
        .foregroundStyle(valid ? Theme.mutedForeground : Theme.destructiveForeground)
    }
  }
}

private struct PickerSection<Content: View>: View {
  let title: String
  let content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      Text(title).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
      content
    }
  }
}

/// `repeat(auto-fill, minmax(2.25rem, 1fr))` with 2 px gaps.
private struct PickerGrid<Data: RandomAccessCollection, Cell: View>: View where Data.Element: Hashable {
  let data: Data
  let label: (Data.Element) -> String
  let chosen: (Data.Element) -> Bool
  let pick: (Data.Element) -> Void
  @ViewBuilder let cell: (Data.Element) -> Cell

  var body: some View {
    let columns = [GridItem(.adaptive(minimum: Zoom.px(36)), spacing: Zoom.px(2), alignment: .leading)]
    LazyVGrid(columns: columns, alignment: .leading, spacing: Zoom.px(2)) {
      ForEach(data, id: \.self) { item in
        PickerCell(chosen: chosen(item), pick: { pick(item) }) { cell(item) }.accessibilityLabel(label(item))
      }
    }
  }
}

private struct PickerCell<Content: View>: View {
  let chosen: Bool
  let pick: () -> Void
  @ViewBuilder let content: Content
  @State private var hovered = false

  var body: some View {
    let shape = rounded(Theme.Radius.md)
    Button(action: pick) {
      content
        .foregroundStyle(hovered && !chosen ? Theme.foreground : Theme.mutedForeground)
        .frame(width: Zoom.px(36), height: Zoom.px(36))
        .background(chosen || hovered ? Theme.accent : .clear, in: shape)
        .overlay { if chosen { shape.strokeBorder(Theme.border, lineWidth: 1) } }
    }
    .buttonStyle(.webBare)
    .onHover { hovered = $0 }
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

private struct SymbolPane: View {
  @Binding var draft: IconDraft
  let saved: String?
  @State private var query = ""

  var body: some View {
    let matches = IconChoices.search(query)
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      WebInput("Search all Lucide icons", text: $query, icon: .search)
        .onKeyPress(.escape) {
          guard !query.isEmpty else { return .ignored }
          query = ""
          return .handled
        }
      WebScrollArea(fade: true) {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          if let matches {
            if matches.isEmpty {
              Text("No icons found.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
                .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(40))
            } else {
              grid(matches)
            }
          } else {
            let current = [draft.symbol, saved].compactMap { $0 }.filter { name in !IconChoices.icons.contains { $0.names.contains(name) } }
            if !current.isEmpty { PickerSection("Current") { grid(current.count == 2 && current[0] == current[1] ? [current[0]] : current) } }
            ForEach(IconChoices.icons, id: \.title) { section in PickerSection(section.title) { grid(section.names) } }
          }
        }
        .padding(Zoom.px(2))
      }
      .frame(height: Zoom.px(256))
    }
  }

  private func grid(_ names: [String]) -> some View {
    PickerGrid(
      data: names, label: { $0.split(separator: "-").map(\.capitalized).joined(separator: " ") }, chosen: { $0 == draft.symbol },
      pick: { draft.symbol = $0 }
    ) { name in
      let icon = Icon(Lucide(named: name) ?? .folder, size: 18)
      if name == draft.symbol { icon.foregroundStyle(ProjectIconColor.color(draft.color)) } else { icon }
    }
  }
}

private struct EmojiPane: View {
  @Binding var draft: IconDraft
  @State private var custom: String
  /// Emptying the box falls back to the last pick from the grid.
  @State private var picked: String

  init(draft: Binding<IconDraft>) {
    _draft = draft
    let emoji = draft.wrappedValue.emoji
    let listed = IconChoices.isListed(emoji: emoji)
    _custom = State(initialValue: listed ? "" : emoji)
    _picked = State(initialValue: listed ? emoji : "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      WebScrollArea(fade: true) {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          ForEach(IconChoices.emoji, id: \.title) { section in
            PickerSection(section.title) {
              PickerGrid(
                data: section.options.map(\.emoji), label: { emoji in section.options.first { $0.emoji == emoji }?.label ?? "" },
                chosen: { $0 == draft.emoji },
                pick: { (custom, picked, draft.emoji) = ("", $0, $0) }
              ) { Text($0).textStyle(.xl) }
            }
          }
        }
        .padding(Zoom.px(2))
      }
      .frame(height: Zoom.px(224))
      PickerSection("Or paste any emoji") {
        WebInput("Paste an emoji", text: $custom, invalid: !custom.isEmpty && ThreadGroups.emoji(custom) == nil)
          .accessibilityLabel("Custom emoji")
          .onChange(of: custom) { if !custom.isEmpty { draft.emoji = custom } else if !IconChoices.isListed(emoji: draft.emoji) { draft.emoji = picked } }
      }
    }
  }
}
