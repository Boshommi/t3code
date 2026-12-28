import AppKit
import SwiftUI
import T3Core

/// Settings → Appearance (ThemeSettings.tsx): appearance mode, the theme
/// library (stock, built-ins, imported theme files), then interface options.
struct AppearanceSettingsView: View {
  @AppStorage("appearance") private var appearance = "system"
  @State private var importFailed = false
  private let themes = ThemeStore.shared

  var body: some View {
    SettingsSection("Appearance") {
      HStack(spacing: 12) {
        ForEach(["system", "light", "dark"], id: \.self) { mode in
          AppearanceModeTile(mode: mode, selected: appearance == mode) {
            appearance = mode
            Self.apply(mode)
          }
        }
      }
      .padding(16)
    }
    SettingsSection("Themes", header: {
      Button("Import theme") { importTheme() }.controlSize(.small)
        .help("Import a theme file exported from the web or desktop app")
    }) {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
        ForEach(themes.all) { palette in
          ThemeCard(
            palette: palette, selected: themes.selectedId == palette.id,
            removable: themes.custom.contains { $0.id == palette.id }, select: { themes.select(palette.id) },
            remove: { themes.remove(palette.id) })
        }
      }
      .padding(16)
      if importFailed {
        Text("That file is not a T3 Code theme file.").font(Theme.Text.xs).foregroundStyle(Theme.error)
          .padding(.horizontal, 16).padding(.bottom, 12)
      }
    }
    ClientInterfaceSettingsSection()
  }

  private func importTheme() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.message = "Choose a theme file (Settings → Appearance → Export theme file in the web or desktop app)."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    importFailed = !themes.importFile(url)
  }

  static func apply(_ value: String) {
    NSApplication.shared.appearance =
      value == "light" ? NSAppearance(named: .aqua) : value == "dark" ? NSAppearance(named: .darkAqua) : nil
  }
}

private struct AppearanceModeTile: View {
  let mode: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: 6) {
        HStack(spacing: 0) {
          if mode != "dark" { swatch(ThemeStore.shared.palette(ThemeStore.shared.selectedId)?.light ?? []) }
          if mode != "light" { swatch(ThemeStore.shared.palette(ThemeStore.shared.selectedId)?.dark ?? []) }
        }
        .frame(height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        Text(mode == "system" ? "System" : mode == "light" ? "Light" : "Dark")
          .font(Theme.Text.xs.weight(.medium))
          .foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground)
      }
      .padding(8)
      .frame(maxWidth: .infinity)
      .background(selected ? Theme.accent.opacity(0.3) : Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(selected ? Theme.primary : Theme.border.opacity(0.7), lineWidth: 1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(mode == "system" ? "Follow the system appearance" : "Use \(mode) mode")
  }

  /// Canvas with a sidebar strip and an accent bar, like ThemeWireframe.tsx.
  private func swatch(_ colors: [UInt32]) -> some View {
    HStack(spacing: 0) {
      Color(hex: colors.count > 3 ? colors[3] : 0).frame(width: 18)
      ZStack(alignment: .bottomLeading) {
        Color(hex: colors.first ?? 0)
        Capsule().fill(Color(hex: colors.count > 9 ? colors[9] : 0)).frame(width: 24, height: 6).padding(8)
      }
    }
  }
}

private struct ThemeCard: View {
  let palette: ThemePalette
  let selected: Bool
  let removable: Bool
  let select: () -> Void
  let remove: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: select) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 4) {
          ForEach([palette.light, palette.dark].indices, id: \.self) { index in
            let colors = index == 0 ? palette.light : palette.dark
            HStack(spacing: -4) {
              ForEach([0, 6, 9], id: \.self) { role in
                Circle().fill(Color(hex: colors[role])).frame(width: 14, height: 14)
                  .overlay { Circle().strokeBorder(Theme.border.opacity(0.6)) }
              }
            }
          }
          Spacer(minLength: 0)
          if removable && hovered {
            Button(action: remove) { Image(systemName: "trash").font(.system(size: 11)) }
              .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help("Remove \(palette.label)")
          }
        }
        Text(palette.label).font(Theme.Text.sm.weight(.medium)).foregroundStyle(Theme.foreground).lineLimit(1)
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(selected ? Theme.accent.opacity(0.3) : Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(selected ? Theme.primary : Theme.border.opacity(0.7), lineWidth: 1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}
