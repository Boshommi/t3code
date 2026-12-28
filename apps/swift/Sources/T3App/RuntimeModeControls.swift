import SwiftUI
import T3Core

/// runtimeModeConfig.ts
struct RuntimeMode: Identifiable {
  let id: String
  let label: String
  let icon: Lucide
  let detail: String

  static let all = [
    RuntimeMode(id: "approval-required", label: "Supervised", icon: .lock, detail: "Ask before commands and file changes."),
    RuntimeMode(
      id: "auto-accept-edits", label: "Auto-accept edits", icon: .penLine, detail: "Auto-approve edits, ask before other actions."),
    RuntimeMode(
      id: "auto", label: "Auto", icon: .shieldCheck,
      detail: "Supported providers approve routine actions; others still ask."),
    RuntimeMode(id: "full-access", label: "Full access", icon: .shieldOff, detail: "Allow commands and edits without prompts."),
  ]

  static func named(_ id: String) -> RuntimeMode { all.first { $0.id == id } ?? all[0] }
}

/// The permissions popup: four levels side by side, with the chosen one explained.
struct RuntimeModePicker: View {
  let mode: String
  let pick: (String) -> Void
  @State private var hovered: String?

  var body: some View {
    let shown = RuntimeMode.named(hovered ?? mode)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Text("Permissions").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
      HStack(spacing: 0) {
        ForEach(RuntimeMode.all) { option in
          let on = option.id == mode
          Button { pick(option.id) } label: {
            Icon(option.icon, size: 14)
              .foregroundStyle(on || hovered == option.id ? Theme.foreground : Theme.mutedForeground)
              .frame(maxWidth: .infinity).frame(height: Zoom.px(24))
              .background(on ? Theme.input.opacity(0.72) : .clear, in: rounded(Zoom.px(6)))
              .contentShape(Rectangle())
          }
          .buttonStyle(.webBare)
          .onHover { hovered = $0 ? option.id : hovered == option.id ? nil : hovered }
          .accessibilityLabel(option.label).accessibilityHint(option.detail)
          .accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      .padding(Zoom.px(2))
      .background(Theme.input.opacity(0.4), in: rounded(Zoom.px(8)))
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(shown.label).textStyle(.sm)
        Text(shown.detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, minHeight: Zoom.px(32), alignment: .topLeading)
      }
    }
    .foregroundStyle(Theme.foreground)
  }
}

/// ComposerControl.tsx: a quiet button of the composer's footer or of the strip under it.
struct ComposerControlStyle: ButtonStyle {
  var small = false
  var open = false

  func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, small: small, open: open) }

  private struct Look: View {
    let configuration: Configuration
    let small: Bool
    let open: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      let lit = hovering || open || configuration.isPressed
      configuration.label
        .textStyle(small ? .xs : .sm, small ? .regular : .medium)
        .lineLimit(1)
        .foregroundStyle(lit ? Theme.foreground : small ? Theme.mutedForeground : Theme.foreground.opacity(0.8))
        .environment(\.composerControlLit, lit)
        .padding(.horizontal, Zoom.px(small ? 7 : 9))
        .frame(height: Zoom.px(small ? 24 : 28))
        .background(lit ? Theme.accent : .clear, in: rounded(Zoom.px(8)))
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.64)
        .onHover { hovering = $0 }
    }
  }
}

extension EnvironmentValues {
  @Entry var composerControlLit = false
}

/// The permissions control: a chip in the composer's footer, the strip under a draft, or the model picker's footer.
struct RuntimeModeControl: View {
  enum Place { case composer, strip, picker }
  let mode: String
  var place = Place.composer
  var isOpen: Binding<Bool>
  let pick: (String) -> Void

  var body: some View {
    let current = RuntimeMode.named(mode)
    Button { isOpen.wrappedValue.toggle() } label: {
      HStack(spacing: Zoom.px(place == .strip ? 4 : 6)) {
        Icon(current.icon, size: place == .composer ? 16 : place == .picker ? 14 : 12).foregroundStyle(Theme.mutedForeground)
        Text(current.label)
        if place == .picker { Icon(.chevronUp, size: 12).foregroundStyle(Theme.mutedForeground) }
      }
    }
    .buttonStyle(ComposerControlStyle(small: place != .composer, open: isOpen.wrappedValue))
    .webPopover(isPresented: isOpen, side: .top, align: .end, width: 298, padding: .compact) {
      RuntimeModePicker(mode: mode) { id in
        isOpen.wrappedValue = false
        if id != mode { pick(id) }
      }
    }
    .accessibilityLabel("Permissions: \(current.label)")
  }
}
