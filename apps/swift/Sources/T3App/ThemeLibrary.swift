import AppKit
import SwiftUI
import T3Core

/// Settings → Appearance, "Color scheme" and "Themes" (`ThemeLibrary`).
struct ThemeLibrary: View {
  let edit: (ThemeEditorSeed) -> Void
  @AppStorage("appearance") private var mode = "system"
  @State private var adding = Debug.settingsSheet("add-theme")
  @State private var removing: ThemeRemoval?
  private let themes = ThemeStore.shared
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      heading("Color scheme").frame(minHeight: Zoom.px(28)).settingsTarget("Color scheme")
      HStack(spacing: Zoom.px(12)) {
        tile("system", "System", tooltip: "Follow the system appearance")
        tile("light", "Light", tooltip: "Use light mode")
        tile("dark", "Dark", tooltip: "Use dark mode")
      }
      HStack(spacing: Zoom.px(8)) {
        heading("Themes")
        Spacer(minLength: Zoom.px(4))
        WebButton("Create theme", icon: .paintbrush, variant: .outline, size: .xs) {
          let theme = themes.current(dark: scheme == .dark)
          edit(ThemeEditorSeed(theme: theme, name: "", dark: scheme == .dark))
        }
        WebButton("Add theme", icon: .plus, variant: .outline, size: .xs) { adding = true }
      }
      .padding(.trailing, Zoom.px(16)).padding(.top, Zoom.px(20))
      .settingsTarget("Themes")
      LazyVGrid(columns: [GridItem(.adaptive(minimum: Zoom.px(256)), spacing: Zoom.px(8))], spacing: Zoom.px(8)) {
        ForEach([ThemePalette.standard] + ThemePalette.builtIn) { theme in
          ThemeCard(themes: [theme], duplicate: { duplicate(theme) })
        }
        ForEach(collections, id: \.first?.id) { group in
          ThemeCard(
            themes: group, duplicate: { duplicate($0) },
            edit: { edit(ThemeEditorSeed(theme: $0, name: $0.label, dark: scheme == .dark, editing: true)) },
            export: export, remove: { removing = ThemeRemoval(theme: $0, group: group) })
        }
      }
    }
    .webDialog(isPresented: $adding, width: 768) { ThemeImportDialog() }
    .task { if Debug.settingsSheet("edit-theme") { duplicate(themes.current(dark: scheme == .dark)) } }
    .webAlert(isPresented: $removing.present()) { if let removing { ThemeRemovalDialog(removal: removing) } }
  }

  /// Themes of one extension share a card, in the order they were added.
  private var collections: [[ThemePalette]] {
    var order: [String] = []
    let groups = Dictionary(grouping: themes.custom) { theme in
      let key = theme.collection.map { "collection:\($0.id)" } ?? "theme:\(theme.id)"
      if !order.contains(key) { order.append(key) }
      return key
    }
    return order.compactMap { groups[$0] }
  }

  private func duplicate(_ theme: ThemePalette) {
    edit(ThemeEditorSeed(theme: theme, name: "\(theme.label) copy", dark: scheme == .dark))
  }

  private func export(_ theme: ThemePalette) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "\(theme.id).json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try Data(theme.fileText.utf8).write(to: url) } catch {
      WebToasts.show(.error, "Couldn’t export theme", description: error.localizedDescription)
    }
  }

  private func heading(_ title: String) -> some View {
    Text(title).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).padding(.leading, Zoom.px(16))
      .accessibilityAddTraits(.isHeader)
  }

  private func tile(_ value: String, _ title: String, tooltip: String) -> some View {
    Button {
      themes.setAppearance(value)
    } label: {
      VStack(spacing: Zoom.px(6)) {
        ThemeWireframe(
          light: value == "dark" ? nil : themes.previewColors(dark: false), dark: value == "light" ? nil : themes.previewColors(dark: true))
        Text(title).textStyle(.xs, .medium)
      }
    }
    .buttonStyle(ThemeTileStyle(active: mode == value))
    .accessibilityLabel(tooltip).accessibilityAddTraits(mode == value ? .isSelected : [])
  }
}

private struct ThemeTileStyle: ButtonStyle {
  let active: Bool

  func makeBody(configuration: Configuration) -> some View {
    WebHovering { hovered in
      configuration.label
        .foregroundStyle(active ? Theme.foreground : Theme.mutedForeground)
        .padding(Zoom.px(8) + Theme.borderWidth).frame(maxWidth: .infinity)
        .box(active ? Theme.accent.opacity(0.3) : hovered ? Theme.accent.opacity(0.1) : Theme.card.opacity(0.6), radius: Theme.Radius.xl)
        .overlay {
          rounded(Theme.Radius.xl).strokeBorder(active ? Theme.ring : Theme.border.opacity(0.7), lineWidth: active ? Zoom.px(2) : Theme.borderWidth)
        }
        .contentShape(rounded(Theme.Radius.xl))
    }
  }
}

struct WebHovering<Content: View>: View {
  @ViewBuilder let content: (Bool) -> Content
  @State private var hovered = false

  var body: some View { content(hovered).onHover { hovered = $0 } }
}

// MARK: - Preview colors

/// The roles a card and a wireframe show, as the theme states them.
struct ThemePreviewColors: Equatable {
  let sidebar, canvas, surface, accentSurface, accent, messageSurface, messageAction: CSSColor

  private static let standard = (
    light: ThemePreviewColors(
      sidebar: CSSColor(hex: 0xFAFAFA), canvas: CSSColor(hex: 0xFCFCFC), surface: .white, accentSurface: CSSColor(hex: 0xF4F4F5),
      accent: CSSColor(hex: 0xF4F4F5), messageSurface: CSSColor(hex: 0xE4E4E7), messageAction: CSSColor(hex: 0x4F46E5)),
    dark: ThemePreviewColors(
      sidebar: CSSColor(hex: 0x0F0F10), canvas: CSSColor(hex: 0x0A0A0A), surface: CSSColor(hex: 0x121212),
      accentSurface: CSSColor(hex: 0x27272A), accent: CSSColor(hex: 0x1C1C1F), messageSurface: CSSColor(hex: 0x27272A),
      messageAction: CSSColor(hex: 0x8B9CFF))
  )

  static func of(_ theme: ThemePalette, dark: Bool) -> ThemePreviewColors {
    let standard = dark ? standard.dark : standard.light
    guard let colors = theme.colors(dark: dark) else { return standard }
    return ThemePreviewColors(
      sidebar: colors["sidebar"] ?? standard.sidebar, canvas: colors["canvas"] ?? standard.canvas,
      surface: colors["surface"] ?? standard.surface, accentSurface: colors["accentSurface"] ?? standard.accentSurface,
      accent: colors["accent"] ?? standard.accent, messageSurface: colors["messageSurface"] ?? standard.messageSurface,
      messageAction: colors["messageAction"] ?? standard.messageAction)
  }
}

extension ThemeStore {
  func previewColors(dark: Bool) -> ThemePreviewColors { .of(current(dark: dark), dark: dark) }
}

extension Color {
  init(_ color: CSSColor) { self.init(nsColor: NSColor(color)) }
}

// MARK: - Wireframe

/// ThemeWireframe.tsx: the app in outline, half light and half dark when both are given.
private struct ThemeWireframe: View {
  let light: ThemePreviewColors?
  let dark: ThemePreviewColors?

  var body: some View {
    Canvas { context, size in
      let half = light != nil && dark != nil
      for (colors, left) in [(light, true), (dark, false)] {
        guard let colors else { continue }
        var pane = context
        if half {
          let middle = size.width / 2
          pane.clip(to: Path(CGRect(x: left ? 0 : middle + 1, y: 0, width: middle - 1, height: size.height)))
        }
        Self.draw(colors, in: &pane, size: size)
      }
    }
    .frame(height: Zoom.px(140) - 2 * Theme.borderWidth)
    .clipShape(rounded(Theme.Radius.lg - Theme.borderWidth))
    .padding(Theme.borderWidth)
    .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
    .accessibilityHidden(true)
  }

  private static func draw(_ colors: ThemePreviewColors, in context: inout GraphicsContext, size: CGSize) {
    let line = Color(white: 0.498).opacity(0.25)
    func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(x: size.width * x, y: size.height * y, width: size.width * width, height: size.height * height)
    }
    func fill(_ rect: CGRect, _ color: Color, radius: CGFloat = 0, border: Bool = false) {
      context.fill(rounded(min(radius, rect.height / 2)).path(in: rect), with: .color(color))
      if border { context.stroke(rounded(min(radius, rect.height / 2)).path(in: rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(line)) }
    }
    let (small, medium, large) = (Theme.Radius.sm, Theme.Radius.md, Theme.Radius.lg)
    let action = Color(colors.messageAction)
    fill(CGRect(origin: .zero, size: size), Color(colors.canvas))
    let sidebar = box(0, 0, 0.22, 1)
    fill(sidebar, Color(colors.sidebar))
    fill(CGRect(x: sidebar.maxX - 1, y: 0, width: 1, height: size.height), line)

    fill(box(0.03, 0.08, 0.16, 0.08), Color(colors.surface), radius: medium, border: true)
    fill(box(0.03, 0.22, 0.16, 0.07), Color(colors.accentSurface), radius: medium)
    fill(box(0.03, 0.32, 0.16, 0.07), Color(colors.messageSurface).opacity(0.7), radius: medium)
    fill(box(0.03, 0.42, 0.16, 0.07), Color(colors.messageSurface).opacity(0.5), radius: medium)

    fill(box(0.48, 0.11, 0.24, 0.09), Color(colors.messageSurface), radius: large)
    fill(box(0.27, 0.28, 0.34, 0.05), line, radius: small)
    fill(box(0.27, 0.38, 0.26, 0.05), line, radius: small)

    let composer = box(0.26, 0.77, 0.68, 0.15)
    fill(composer, Color(colors.surface), radius: medium, border: true)
    let inner = composer.insetBy(dx: Zoom.px(4), dy: 0)
    let bar = CGSize(width: inner.width * 0.34, height: composer.height * 0.26)
    fill(CGRect(origin: CGPoint(x: inner.minX, y: composer.midY - bar.height / 2), size: bar), line.opacity(0.7), radius: 99)
    let send = composer.height * 0.58
    fill(CGRect(x: inner.maxX - send, y: composer.midY - send / 2, width: send, height: send), action, radius: 99)

    let card = box(0.75, 0.08, 0.2, 0.46)
    var shadowed = context
    shadowed.addFilter(.shadow(color: .black.opacity(0.14), radius: 2.5, y: 2))
    shadowed.fill(rounded(large).path(in: card), with: .color(Color(colors.surface)))
    fill(card, Color(colors.surface), radius: large, border: true)
    for (row, color) in [Color(hex: 0x34D399), action, Color(hex: 0xFBBF24)].enumerated() {
      let area = CGRect(
        x: card.minX + card.width * 0.11, y: card.minY + card.height * (0.1 + CGFloat(row) * 0.3), width: card.width * 0.78,
        height: card.height * 0.2)
      let dot = area.height * 0.26
      fill(CGRect(x: area.minX, y: area.midY - dot / 2, width: dot, height: dot), color.opacity(0.55), radius: 99)
      let text = CGSize(width: area.width * 0.52, height: area.height * 0.3)
      fill(CGRect(origin: CGPoint(x: area.minX + dot + Zoom.px(4), y: area.midY - text.height / 2), size: text), line, radius: small)
    }
  }
}

// MARK: - Cards

/// The palette's circle in the ring a card gives it.
private struct ThemeCardCircle: View {
  let palette: ThemePalette
  let dark: Bool

  var body: some View {
    ThemePreviewCircle(palette: palette, dark: dark, size: 52)
      .padding(Zoom.px(2))
      .background { Circle().fill(Theme.background).shadow(color: .black.opacity(dark ? 0.18 : 0.08), radius: 1, y: 1) }
      .accessibilityHidden(true)
  }
}

/// `ThemeLibraryCard`. Several themes are the variants of one extension.
private struct ThemeCard: View {
  let themes: [ThemePalette]
  let duplicate: (ThemePalette) -> Void
  var edit: ((ThemePalette) -> Void)?
  var export: ((ThemePalette) -> Void)?
  var remove: ((ThemePalette) -> Void)?
  @State private var index: Int?
  @State private var hovered = false
  /// The appearance whose variants are fanned out.
  @State private var fan: Bool?
  private let store = ThemeStore.shared

  init(
    themes: [ThemePalette], duplicate: @escaping () -> Void
  ) { (self.themes, self.duplicate) = (themes, { _ in duplicate() }) }

  init(
    themes: [ThemePalette], duplicate: @escaping (ThemePalette) -> Void, edit: @escaping (ThemePalette) -> Void,
    export: @escaping (ThemePalette) -> Void, remove: @escaping (ThemePalette) -> Void
  ) { (self.themes, self.duplicate, self.edit, self.export, self.remove) = (themes, duplicate, edit, export, remove) }

  private var theme: ThemePalette {
    let picked = index ?? themes.firstIndex { $0.id == store.lightId || $0.id == store.darkId } ?? 0
    return themes[min(picked, themes.count - 1)]
  }

  private func isPicked(_ theme: ThemePalette, dark: Bool) -> Bool { (dark ? store.darkId : store.lightId) == theme.id }

  var body: some View {
    let theme = theme
    VStack(spacing: 0) {
      if themes.count > 1 { variants } else { circles(theme) }
      HStack(spacing: Zoom.px(8)) {
        Text(themes.count > 1 ? theme.collection?.label ?? theme.label : theme.label)
          .textStyle(.sm, .medium).lineLimit(1).foregroundStyle(Theme.foreground).frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(4)) {
          action(.copy, "Duplicate theme") { duplicate(theme) }
          if let edit { action(.penLine, "Edit theme") { edit(theme) } }
          if let export { action(.upload, "Export theme file") { export(theme) } }
          if let remove { action(.trash2, themes.count > 1 ? "Remove themes" : "Remove theme", variant: .ghostDestructive) { remove(theme) } }
        }
      }
      .padding(EdgeInsets(top: Zoom.px(8), leading: Zoom.px(12), bottom: Zoom.px(12), trailing: Zoom.px(12)))
    }
    .padding(Theme.borderWidth)
    .box(hovered ? Theme.accent.opacity(0.1) : Theme.card.opacity(0.6), border: Theme.border.opacity(0.7), radius: Theme.Radius.xl)
    .contentShape(rounded(Theme.Radius.xl))
    .onTapGesture(perform: use)
    .onHover {
      hovered = $0
      if !$0 { fan = nil }
    }
    .webPointer()
    .webTooltip(
      themes.count > 1 ? "Use the first variants for light and dark"
        : theme.onlyAppearance == nil ? "Use for both light and dark" : "Use for \(theme.onlyAppearance!) mode only", describes: false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(theme.label)
    .accessibilityAction(named: "Use \(theme.label) theme", use)
  }

  private func use() {
    guard themes.count > 1 else { return store.use(themes[0]) }
    if let light = themes.first(where: { $0.onlyAppearance != "dark" }) { store.use(light.id, dark: false) }
    if let dark = themes.first(where: { $0.onlyAppearance != "light" }) { store.use(dark.id, dark: true) }
    index = 0
  }

  private func action(_ icon: Lucide, _ title: String, variant: WebButtonVariant = .ghost, run: @escaping () -> Void) -> some View {
    WebButton(icon: icon, label: title, variant: variant, size: .iconXs, action: run).webTooltip(title, describes: false)
  }

  private func circles(_ theme: ThemePalette) -> some View {
    HStack(spacing: Zoom.px(10)) {
      ForEach([false, true].filter { theme.onlyAppearance == nil || theme.onlyAppearance == ($0 ? "dark" : "light") }, id: \.self) { dark in
        let picked = isPicked(theme, dark: dark)
        Button { store.use(theme.id, dark: dark) } label: {
          ThemeCardCircle(palette: theme, dark: dark)
            .padding(Zoom.px(6))
            .overlay { if picked { Circle().strokeBorder(Theme.ring, lineWidth: Zoom.px(2)) } }
            .overlay(alignment: .bottomTrailing) { if picked { ModeBadge(dark: dark, size: 20, icon: 12).padding(Zoom.px(2)) } }
            .contentShape(Circle())
        }
        .buttonStyle(ThemeCircleStyle(grows: !picked))
        .webTooltip(dark ? "Use for dark mode only" : "Use for light mode only", describes: false)
        .accessibilityLabel("Use \(theme.label) \(dark ? "dark" : "light") mode").accessibilityAddTraits(picked ? .isSelected : [])
      }
    }
    .padding(.top, Zoom.px(12)).frame(maxWidth: .infinity)
  }

  // MARK: Variants

  /// The words the variants' names do not share.
  private var names: [String] {
    let words = themes.map { $0.label.split(separator: " ").map(String.init) }
    let shared = words[0].indices.first { at in words.contains { $0.count <= at || $0[at].lowercased() != words[0][at].lowercased() } }
      ?? words[0].count - 1
    return zip(themes, words).map { theme, words in
      let short = words.dropFirst(shared).joined(separator: " ")
      return short.isEmpty ? theme.label : short
    }
  }

  private var variants: some View {
    let names = names
    return ZStack(alignment: .top) {
      ForEach([false, true], id: \.self) { dark in
        let options = themes.indices.filter { themes[$0].onlyAppearance != (dark ? "light" : "dark") }
        if let picked = options.first(where: { isPicked(themes[$0], dark: dark) }) ?? options.first {
          let root: CGFloat = dark ? 52 : -52
          let active = isPicked(themes[picked], dark: dark)
          Button { pick(picked, dark: dark) } label: {
            ThemeCardCircle(palette: themes[picked], dark: dark)
              .overlay { if active { Circle().strokeBorder(Theme.ring, lineWidth: Zoom.px(2)) } }
              .overlay(alignment: .bottomTrailing) { if active { ModeBadge(dark: dark, size: 16, icon: 10).offset(x: Zoom.px(2), y: Zoom.px(2)) } }
              .contentShape(Circle())
          }
          .buttonStyle(.webBare)
          .onHover { if $0 { fan = dark } }
          .webTooltip("\(dark ? "Dark" : "Light"): \(names[picked])", describes: false)
          .offset(x: Zoom.px(root), y: Zoom.px(8))
          HStack(spacing: Zoom.px(4)) {
            Text(names[picked]).textStyle(.xs2, .medium).lineLimit(1)
            if options.count > 1 {
              Text("+\(options.count - 1)").textStyle(.xs3).foregroundStyle(Theme.mutedForeground)
                .padding(.horizontal, Zoom.px(4)).background(Theme.muted, in: Capsule()).fixedSize()
            }
          }
          .foregroundStyle(Theme.foreground).frame(maxWidth: Zoom.px(96)).offset(x: Zoom.px(root), y: Zoom.px(64))
          if options.count > 1, fan == dark {
            ForEach(Array(options.enumerated()), id: \.element) { position, option in
              let progress = CGFloat(position) / CGFloat(options.count - 1) - 0.5
              let on = isPicked(themes[option], dark: dark)
              Button { pick(option, dark: dark) } label: {
                ThemeCardCircle(palette: themes[option], dark: dark).scaleEffect(0.43)
                  .frame(width: Zoom.px(28), height: Zoom.px(28))
                  .background(Theme.background, in: Circle())
                  .overlay { Circle().strokeBorder(on ? Theme.ring : Theme.border.opacity(0.7), lineWidth: on ? Zoom.px(2) : Theme.borderWidth) }
                  .contentShape(Circle())
              }
              .buttonStyle(.webBare)
              .webTooltip("Use \(names[option]) for \(dark ? "dark" : "light") mode", describes: false)
              .offset(x: Zoom.px(root + progress * 68), y: Zoom.px(4 + abs(progress) * 10))
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, minHeight: Zoom.px(80), maxHeight: Zoom.px(80), alignment: .top)
  }

  private func pick(_ option: Int, dark: Bool) {
    index = option
    store.use(themes[option].id, dark: dark)
  }
}

private struct ModeBadge: View {
  let dark: Bool
  let size, icon: CGFloat

  var body: some View {
    Icon(dark ? .moon : .sun, size: icon).foregroundStyle(Theme.foreground)
      .frame(width: Zoom.px(size), height: Zoom.px(size))
      .box(Theme.background, border: Theme.border.opacity(0.7), radius: Zoom.px(size / 2), shadow: .sm)
      .allowsHitTesting(false)
  }
}

private struct ThemeCircleStyle: ButtonStyle {
  let grows: Bool

  func makeBody(configuration: Configuration) -> some View {
    WebHovering { hovered in configuration.label.scaleEffect(grows && hovered ? 1.05 : 1) }
  }
}

// MARK: - Removal

private struct ThemeRemoval {
  let theme: ThemePalette
  let group: [ThemePalette]
}

private struct ThemeRemovalDialog: View {
  let removal: ThemeRemoval
  @State private var picked: Set<String> = []
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let several = removal.group.count > 1
    let ids = several ? picked : [removal.theme.id]
    WebDialog(
      several ? "Remove themes from “\(removal.theme.collection?.label ?? removal.theme.label)”?" : "Remove “\(removal.theme.label)”?",
      description: several
        ? "Select the variants you want to remove. You can restore them by importing the extension again."
        : "You can bring it back anytime by importing its JSON file."
    ) {
      if several {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(8)), count: 2), spacing: Zoom.px(8)) {
          ForEach(removal.group) { theme in choice(theme) }
        }
      }
    } footer: {
      WebDialogClose()
      WebButton(
        several ? (ids.isEmpty ? "Remove selected" : "Remove selected (\(ids.count))") : "Remove theme", variant: .destructive
      ) {
        ThemeStore.shared.remove(ids)
        dismiss()
      }
      .disabled(ids.isEmpty)
    }
  }

  private func choice(_ theme: ThemePalette) -> some View {
    let on = picked.contains(theme.id)
    return Button { picked.formSymmetricDifference([theme.id]) } label: {
      VStack(spacing: Zoom.px(8)) {
        HStack(spacing: Zoom.px(4)) {
          ForEach([false, true].filter { theme.onlyAppearance == nil || theme.onlyAppearance == ($0 ? "dark" : "light") }, id: \.self) { dark in
            ThemeCardCircle(palette: theme, dark: dark).scaleEffect(0.75).frame(width: Zoom.px(44), height: Zoom.px(44))
          }
        }
        .frame(minHeight: Zoom.px(48))
        Text(theme.label).textStyle(.sm, .medium).lineLimit(1).foregroundStyle(Theme.foreground)
      }
      .padding(Zoom.px(12)).frame(maxWidth: .infinity, minHeight: Zoom.px(112))
      .box(on ? Theme.accent.opacity(0.2) : Theme.muted.opacity(0.25), border: on ? Theme.ring : Theme.border.opacity(0.7), radius: Theme.Radius.lg)
      .overlay(alignment: .topTrailing) { WebCheckboxMark(isOn: on).padding(Zoom.px(8)) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .accessibilityLabel(theme.label).accessibilityAddTraits(on ? .isSelected : [])
  }
}
