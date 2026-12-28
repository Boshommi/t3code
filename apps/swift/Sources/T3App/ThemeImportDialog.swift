import AppKit
import SwiftUI
import T3Core
import UniformTypeIdentifiers

/// ThemeImportDialog.tsx: themes from Open VSX, from files, or pasted.
struct ThemeImportDialog: View {
  @State private var json = ""
  @State private var fileName: String?
  @State private var error: String?
  @State private var dropping = false
  /// Themes whose ids are taken, waiting for a choice.
  @State private var conflicts: [ThemePalette] = []
  @State private var conflictFile: String?
  @Environment(\.webDismiss) private var dismiss
  private let store = ThemeStore.shared

  var body: some View {
    WebDialog("Add a theme") {
      VStack(alignment: .leading, spacing: Zoom.px(24)) {
        ThemeSearch { themes, updated in
          announce(themes, updated: updated)
          dismiss()
        }
        HStack(spacing: Zoom.px(12)) {
          WebSeparator()
          Text("OR IMPORT A FILE").textStyle(.xs2).tracking(Zoom.px(0.55)).foregroundStyle(Theme.mutedForeground).fixedSize()
            .accessibilityLabel("or import a file")
          WebSeparator()
        }
        if conflicts.isEmpty { importer } else { conflict }
        if let error { WebCallout(nil, description: error, variant: .error) }
      }
    }
  }

  private var importer: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      HStack(spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Theme file").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Text(fileName ?? "Drop T3 Code or VS Code .json files").textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: 0)
        WebButton("Choose files", icon: .download, variant: .outline, size: .sm, action: choose)
      }
      .padding(Zoom.px(12) + Theme.borderWidth)
      .background(dropping ? Theme.accent.opacity(0.2) : Theme.muted.opacity(0.2), in: rounded(Theme.Radius.xl))
      .overlay {
        rounded(Theme.Radius.xl).strokeBorder(dropping ? Theme.ring : Theme.border.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      }
      .dropDestination(for: URL.self) { urls, _ in
        read(urls)
        return !urls.isEmpty
      } isTargeted: { dropping = $0 }
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        Text("Theme JSON").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        WebTextArea(
          "{\n  \"version\": 1,\n  \"name\": \"Rosewood\",\n  \"appearance\": \"light\",\n  \"colors\": { ... }\n}",
          text: Binding { json } set: { (json, error) = ($0, nil) }, size: .code, highlight: ThemeJson.highlight
        )
        .accessibilityLabel("Theme JSON")
      }
      HStack(spacing: Zoom.px(8)) {
        Spacer()
        WebDialogClose(variant: .ghost)
        WebButton("Add theme", icon: .plus, action: submit).disabled(json.allSatisfy(\.isWhitespace))
      }
    }
  }

  private var conflict: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Already installed").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(conflicts.map(\.label).joined(separator: ", ")).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .padding(Zoom.px(12) + Theme.borderWidth).frame(maxWidth: .infinity, alignment: .leading)
      .box(Theme.muted.opacity(0.2), border: Theme.border.opacity(0.7), radius: Theme.Radius.xl)
      HStack(spacing: Zoom.px(8)) {
        WebButton("Update existing", size: .sm) { resolve(update: true) }
        WebButton("Keep both", variant: .outline, size: .sm) { resolve(update: false) }
        WebButton("Back", variant: .ghost, size: .sm) { conflicts = [] }
        WebButton("Cancel", variant: .ghost, size: .sm) { dismiss() }
      }
    }
  }

  // MARK: Actions

  private func choose() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = true
    if panel.runModal() == .OK { read(panel.urls) }
  }

  private static func oversized(_ bytes: Int) -> String? {
    guard bytes > 256 << 10 else { return nil }
    let size = { (bytes: Int) in ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary) }
    return "That file is \(size(bytes)). Theme files are only a few KB, so this one was not read (limit \(size(256 << 10)))."
  }

  private static func text(_ url: URL) throws -> String {
    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, let problem = oversized(size) { throw ThemeFileError(problem) }
    guard let text = try? String(contentsOf: url, encoding: .utf8)
    else { throw ThemeFileError("Could not read that file. Paste the JSON below instead.") }
    return text
  }

  /// One file lands in the editor to look at; several are added at once.
  private func read(_ urls: [URL]) {
    if urls.count == 1 {
      do { (json, fileName, error) = (try Self.text(urls[0]), urls[0].lastPathComponent, nil) } catch { self.error = error.localizedDescription }
      return
    }
    var failures: [String] = []
    let parsed = urls.compactMap { url -> (theme: ThemePalette, file: String?)? in
      do { return (try ThemePalette.parseImport(Self.text(url)), url.lastPathComponent) } catch {
        failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
        return nil
      }
    }
    let themes = ThemePalette.distinct(ThemePalette.paired(ThemePalette.distinct(parsed)).map { ($0, nil) })
    let new = themes.filter { !isTaken($0) }
    if !new.isEmpty {
      store.save(new)
      announce(new, updated: false)
    }
    error = failures.isEmpty ? nil : failures.joined(separator: "; ")
    (conflicts, conflictFile) = (themes.filter { theme in !new.contains { $0.id == theme.id } }, nil)
    if conflicts.isEmpty, failures.isEmpty, !new.isEmpty { dismiss() }
  }

  private func isTaken(_ theme: ThemePalette) -> Bool { store.custom.contains { $0.id == theme.id } }

  private func submit() {
    if let problem = Self.oversized(json.utf8.count) { return error = problem }
    do {
      let theme = try ThemePalette.parseImport(json)
      if isTaken(theme) { return (error, conflictFile, conflicts) = (nil, fileName, [theme]) }
      store.save([theme])
      store.use(theme)
      WebToasts.show(
        .success, "\(theme.label) added", description: theme.onlyAppearance.map { "It’s now your \($0) theme." } ?? "It’s now active.", stacked: true)
      dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func resolve(update: Bool) {
    let file = conflicts.count == 1 ? conflictFile.map { ThemePalette.humanized($0.replacing(/\.[^.]+$/, with: "")) } : nil
    var failures: [String] = []
    var done: [ThemePalette] = []
    for theme in conflicts {
      do {
        let next = update
          ? theme.with(collection: store.custom.first { $0.id == theme.id }?.collection)
          : try theme.copy(taken: isTaken, preferring: file)
        store.save([next])
        done.append(next)
      } catch {
        failures.append("\(theme.label): \(error.localizedDescription)")
      }
    }
    if !done.isEmpty { announce(done, updated: update) }
    conflicts = []
    if !failures.isEmpty { error = ([error].compactMap(\.self) + failures).joined(separator: "; ") } else if error == nil { dismiss() }
  }

  private func announce(_ themes: [ThemePalette], updated: Bool) {
    let what = themes.count == 1 ? themes[0].label : "\(themes.count) themes"
    WebToasts.show(
      .success, "\(what) \(updated ? "updated" : "added")", description: themes.map(\.label).joined(separator: ", "), stacked: true)
  }
}

private enum ThemeJson {
  /// Strings, numbers and words in the theme's own colors. Long pastes stay plain.
  static func highlight(_ text: String) -> [(NSRange, NSColor)] {
    guard text.utf16.count <= 20_000 else { return [] }
    let pattern = /"(?:\\.|[^"\\])*"|\/\/[^\r\n]*|\/\*(?s:.*?)(?:\*\/|$)|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null/
    return text.matches(of: pattern).compactMap { match in
      let token = text[match.range]
      let color: NSColor
      switch token.first {
      case "/": return nil
      case "\"":
        let isKey = text[match.range.upperBound...].first { !$0.isWhitespace } == ":"
        color = isKey ? role("accent", light: 0x155DFC) : role("messageAction", light: 0x009966)
      case "t", "f", "n": color = role("accentSurfaceForeground", light: 0x7F22FE)
      default: color = role("secondaryForeground", light: 0xE17100)
      }
      return (NSRange(match.range, in: text), color)
    }
  }

  private static func role(_ role: String, light: UInt32) -> NSColor {
    NSColor(name: nil) { appearance in
      let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return NSColor(ThemeStore.shared.current(dark: dark).colors(dark: dark)?[role] ?? CSSColor(hex: light))
    }
  }
}

// MARK: - Open VSX

/// ThemeSearchSection.tsx.
private struct ThemeSearch: View {
  let installed: (_ themes: [ThemePalette], _ updated: Bool) -> Void
  @State private var query = ""
  @State private var sort = OpenVSX.Sort.downloads
  @State private var results: [OpenVSX.Extension]?
  @State private var error: String?
  @State private var searching: Task<Void, Never>?
  @State private var busy = false
  @State private var installing: String?
  @State private var install: Task<Void, Never>?
  @State private var updating: OpenVSX.Extension?
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text("Search community themes").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text("Find open-source themes from Open VSX.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      WebInput("Search themes...", text: $query, size: .lg, icon: .search).focused($focused).webAutoFocus()
        .onSubmit { if !busy, installing == nil { search() } }
        .onKeyPress(.escape) {
          guard !query.isEmpty else { return .ignored }
          query = ""
          return .handled
        }
        .accessibilityLabel("Search Open VSX themes")
        .onChange(of: query) { search(after: .milliseconds(350)) }
      if !busy || results != nil { options }
      if let error { WebCallout(nil, description: error, variant: .error) }
      if busy, results == nil {
        HStack(spacing: Zoom.px(8)) {
          WebSpinner(color: Theme.mutedForeground)
          Text("Searching themes...").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, minHeight: Zoom.px(80))
      }
      if let results {
        if results.isEmpty {
          VStack(spacing: Zoom.px(4)) {
            Text("No supported open-source themes found").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
            Text("Try a broader search.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          .frame(maxWidth: .infinity, minHeight: Zoom.px(160))
          .overlay { rounded(Theme.Radius.xl2).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
        } else {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(8)), count: 2), spacing: Zoom.px(8)) {
            ForEach(results) { card($0) }
          }
        }
      }
    }
    .webAlert(
      "Update “\(updating?.name ?? "")”?", isPresented: $updating.present(),
      message: "This replaces its installed variants, including any local edits. Variants no longer in the extension will be removed."
    ) {
      if let updating {
        WebDialogAction("Update theme") {
          self.updating = nil
          start(updating)
        }
      }
    }
    .onDisappear {
      searching?.cancel()
      install?.cancel()
    }
  }

  private var options: some View {
    HStack(spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(6)) {
        Text("Popular").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        ForEach(["Dracula", "Catppuccin", "Nord", "Tokyo Night"], id: \.self) { name in
          WebButton(name, variant: .ghost, size: .xs) { if query.trimmingCharacters(in: .whitespaces) == name { search() } else { query = name } }
            .disabled(installing != nil)
        }
      }
      Spacer(minLength: 0)
      if results?.isEmpty == false {
        Text("Sort").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        SettingsSelect(
          "Sort themes", selection: $sort,
          options: [
            .init(.downloads, "Most downloaded"), .init(.rating, "Best rated"), .init(.timestamp, "Newest"), .init(.relevance, "Most relevant"),
          ]
        )
        .disabled(installing != nil)
        .onChange(of: sort) { search() }
      }
    }
  }

  private func card(_ found: OpenVSX.Extension) -> some View {
    let isInstalled = !collection(of: found).isEmpty
    let isInstalling = installing == found.id
    return WebHovering { hovered in
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        HStack(alignment: .top, spacing: Zoom.px(12)) {
          AsyncImage(url: found.icon) { image in image.resizable().scaledToFill() } placeholder: {
            Icon(.palette, size: 16).foregroundStyle(Theme.mutedForeground)
          }
          .frame(width: Zoom.px(40), height: Zoom.px(40)).background(Theme.muted).clipShape(rounded(Theme.Radius.lg)).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 0) {
            Text(found.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
            let count = found.downloads.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
            Text("\(found.publisher) · \(count) download\(found.downloads == 1 ? "" : "s")").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          .lineLimit(1)
        }
        Text(found.description.isEmpty ? "A community color theme for your editor." : found.description)
          .textStyle(.xs.leading(16)).foregroundStyle(Theme.mutedForeground).lineLimit(2, reservesSpace: true)
        Spacer(minLength: 0)
        HStack(spacing: Zoom.px(8)) {
          if let source = found.source { sourceLink(source, name: found.name) }
          Spacer(minLength: 0)
          WebButton(
            isInstalling ? (isInstalled ? "Updating..." : "Installing...") : isInstalled ? "Update" : "Install",
            icon: isInstalled ? .refreshCw : .packagePlus, variant: .outline, size: .xs, loading: isInstalling
          ) { if isInstalled { updating = found } else { start(found) } }
          .disabled(installing != nil)
          .accessibilityLabel("\(isInstalling ? (isInstalled ? "Updating" : "Installing") : isInstalled ? "Update" : "Install") \(found.name)")
        }
      }
      .padding(Zoom.px(12) + Theme.borderWidth).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .box(hovered ? Theme.accent.opacity(0.2) : Theme.card.opacity(0.6), border: Theme.border.opacity(0.7), radius: Theme.Radius.xl)
    }
  }

  private func sourceLink(_ url: URL, name: String) -> some View {
    Button { openExternal(url.absoluteString) } label: {
      Group {
        if ["github.com", "www.github.com"].contains(url.host()?.lowercased()) { BrandIcon(.gitHub, size: 14) } else { Icon(.externalLink, size: 14) }
      }
      .foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(20), height: Zoom.px(20)).contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer()
    .accessibilityLabel("View source for \(name)")
  }

  // MARK: Actions

  private func search(after delay: Duration = .zero) {
    searching?.cancel()
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, installing == nil else {
      if text.isEmpty { (results, error, busy) = (nil, nil, false) }
      return
    }
    let sort = sort
    searching = Task {
      guard (try? await Task.sleep(for: delay)) != nil else { return }
      (busy, error) = (true, nil)
      do {
        let found = try await OpenVSX.search(text, sort: sort)
        guard !Task.isCancelled else { return }
        (results, busy) = (found, false)
      } catch {
        guard !Task.isCancelled else { return }
        (results, busy, self.error) = (nil, false, error.localizedDescription)
      }
    }
  }

  private func collection(of found: OpenVSX.Extension) -> [ThemePalette] {
    ThemeStore.shared.custom.filter { $0.collection?.id == found.collectionId }
  }

  private func start(_ found: OpenVSX.Extension) {
    searching?.cancel()
    (busy, error, installing) = (false, nil, found.id)
    let before = collection(of: found)
    install = Task {
      defer { installing = nil }
      do {
        let themes = try await OpenVSX.themes(of: found)
        guard !Task.isCancelled else { return }
        guard collection(of: found) == before
        else { throw ThemeFileError("Your installed themes changed while this package was downloading. Try again.") }
        ThemeStore.shared.save(themes)
        ThemeStore.shared.remove(Set(before.map(\.id)).subtracting(themes.map(\.id)))
        installed(themes, !before.isEmpty)
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
