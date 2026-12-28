import AppKit
import SwiftUI
import T3Core

/// Settings → Appearance (`AppearanceSettingsPanel`).
struct AppearanceSettingsView: View {
  let state: AppState
  private let themes = ThemeStore.shared

  var body: some View {
    ThemeLibrary { ThemeEditorModel.shared.open($0) }
    interface
    TypographySettings()
  }

  static func apply(_ value: String) {
    NSApplication.shared.appearance =
      value == "light" ? NSAppearance(named: .aqua) : value == "dark" ? NSAppearance(named: .darkAqua) : nil
  }

  private var interface: some View {
    @Bindable var themes = themes
    let items = ThreadDetailsItems.shared
    return SettingsSection("Interface") {
      SettingsRow(
        "Contrast", description: "Adjust the contrast of colors and borders across the interface.",
        reset: themes.contrast == 100 ? nil : { themes.contrast = 100 }
      ) {
        SettingsSlider("Contrast", value: $themes.contrast, range: 50...200, step: 5, unit: "%")
      }
      SettingsRow(
        "Glass opacity", description: "Higher values make menus, dialogs, and the composer more solid.",
        reset: themes.glassOpacity == 80 ? nil : { themes.glassOpacity = 80 }
      ) {
        SettingsSlider("Glass opacity", value: $themes.glassOpacity, range: 40...100, step: 5, unit: "%")
      }
      SettingsRow(
        "Chat width", description: "Set how wide messages and the composer can grow on large screens.",
        reset: themes.chatWidth == "comfortable" ? nil : { themes.chatWidth = "comfortable" }
      ) {
        SettingsSelect("Chat width", selection: $themes.chatWidth, options: [
          .init("comfortable", "Comfortable"), .init("wide", "Wide"), .init("full", "Full"),
        ])
      }
      SettingsRow(
        "Thread details",
        description: "Choose what the thread details card shows. On the card, right-click for this list.",
        reset: items.customized ? { items.reset() } : nil
      ) {
        WebMenu(align: .end, content: { ThreadDetailsItems.shared.menu }) {
          HStack(spacing: 0) {
            Text("\(items.count) of \(ThreadDetailsItem.allCases.count) on")
            Spacer(minLength: Zoom.px(8))
            Icon(.chevronDown, size: 16).foregroundStyle(Theme.mutedForeground)
          }
          .frame(width: Zoom.px(160 - 20) - 2 * Theme.borderWidth)
        }
        .buttonStyle(.web(.outline, size: .sm))
      }
      SidebarRowsSettingRow()
      SettingsAdvanced("Panel animations") {
        SettingsRow(
          "Panel animations", description: "Set how fast panels open and close.",
          reset: ClientPrefs.shared.isDefault("panelAnimationDurationMs") ? nil : { ClientPrefs.shared.reset("panelAnimationDurationMs") }
        ) {
          HStack(spacing: Zoom.px(16)) {
            PanelAnimationsPreview(milliseconds: duration.wrappedValue).frame(width: Zoom.px(112))
            SettingsSlider("Panel animations", value: duration, range: 0...400, step: 25, unit: " ms", output: 64)
          }
        }
      }
    }
  }

  private var duration: Binding<Int> {
    let prefs = ClientPrefs.shared
    return Binding(get: { Int(prefs["panelAnimationDurationMs"].number ?? 0) }, set: { prefs["panelAnimationDurationMs"] = .number(Double($0)) })
  }
}

/// `.settings-slider` with its value beside it.
struct SettingsSlider: View {
  private let label: String
  @Binding private var value: Int
  private let range: ClosedRange<Int>
  private let step: Int
  private let unit: String
  private let output: CGFloat
  @State private var hovered = false
  @GestureState private var dragging = false
  @FocusState private var focused: Bool

  init(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int, unit: String, output: CGFloat = 48) {
    (self.label, self.range, self.step, self.unit, self.output) = (label, range, step, unit, output)
    _value = value
  }

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      Text("\(value)\(unit)").textStyle(.xs, .medium, mono: true).monospacedDigit().foregroundStyle(Theme.foreground).fixedSize()
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4)).frame(minWidth: Zoom.px(output))
        .background(Theme.muted, in: rounded(Theme.Radius.md))
      track
    }
    .frame(width: Zoom.px(208))
  }

  private var track: some View {
    GeometryReader { proxy in
      let thumb = Zoom.px(16)
      let reach = proxy.size.width - thumb
      let at = CGFloat(value - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound) * reach
      ZStack(alignment: .leading) {
        Theme.mutedForeground.opacity(0.22)
          .overlay(alignment: .leading) { Theme.primary.frame(width: at + thumb / 2) }
          .frame(height: Zoom.px(6)).clipShape(Capsule())
          .overlay { Capsule().strokeBorder(Theme.border.opacity(0.55), lineWidth: 1) }
        Circle().fill(Theme.background).overlay { Circle().strokeBorder(Theme.primary, lineWidth: Zoom.px(2)) }
          .overlay { if focused { Circle().inset(by: 1).strokeBorder(Theme.ring, lineWidth: Zoom.px(2)) } }
          .shadow(color: Theme.foreground.opacity(hovered ? 0.2 : 0.12), radius: 1, y: 1)
          .frame(width: thumb, height: thumb).scaleEffect(dragging ? 0.94 : hovered ? 1.08 : 1)
          .offset(x: at)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in state = true }
          .onChanged { set(CGFloat(range.lowerBound) + ($0.location.x - thumb / 2) / reach * CGFloat(range.upperBound - range.lowerBound)) })
    }
    .frame(height: Zoom.px(24))
    .onHover { hovered = $0 }.webPointer()
    .focusable(interactions: .activate).focused($focused).focusEffectDisabled()
    .onMoveCommand { direction in
      switch direction {
      case .left, .down: set(CGFloat(value - step))
      default: set(CGFloat(value + step))
      }
    }
    .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(value)\(unit)")
    .accessibilityAdjustableAction { set(CGFloat($0 == .increment ? value + step : value - step)) }
  }

  private func set(_ raw: CGFloat) {
    let next = range.lowerBound + Int(((raw - CGFloat(range.lowerBound)) / CGFloat(step)).rounded()) * step
    let clamped = min(max(next, range.lowerBound), range.upperBound)
    if clamped != value { value = clamped }
  }
}

/// PanelAnimationsPreview.tsx: a click plays it.
private struct PanelAnimationsPreview: View {
  let milliseconds: Int
  @State private var open = true

  var body: some View {
    let line = { (width: CGFloat, alpha: Double) in
      GeometryReader { Capsule().fill(Theme.mutedForeground.opacity(alpha)).frame(width: $0.size.width * width) }.frame(height: Zoom.px(2))
    }
    Button { withAnimation(milliseconds == 0 ? nil : .easeOut(duration: Double(milliseconds) / 1000)) { open.toggle() } } label: {
      HStack(spacing: 0) {
        Theme.sidebar.clipShape(rounded(Theme.Radius.md)).frame(width: open ? Zoom.px(16) : 0)
        VStack(spacing: 0) {
          VStack(spacing: Zoom.px(4)) {
            line(1, 0.25)
            line(0.8, 0.2)
            line(0.6, 0.15)
          }
          .padding(.top, Zoom.px(4)).frame(maxHeight: .infinity, alignment: .top)
          line(0.67, 0.25).padding(.horizontal, Zoom.px(8)).frame(height: open ? Zoom.px(8) : 0)
            .background(Theme.foreground.opacity(0.05)).overlay(alignment: .top) { if open { Theme.border.opacity(0.7).frame(height: 1) } }
            .clipped()
        }
        .padding(.horizontal, Zoom.px(4))
        Theme.muted.clipShape(rounded(Theme.Radius.md)).frame(width: open ? Zoom.px(20) : 0)
      }
      .padding(Zoom.px(4) + Theme.borderWidth).frame(height: Zoom.px(40))
      .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg, shadow: .xs)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .accessibilityLabel("Replay panel animation preview")
  }
}

// MARK: - Typography

/// TypographySettings.tsx `TypographySection`.
private struct TypographySettings: View {
  /// The web's `t3code:typography-advanced`: one monospace font, or one for each place.
  @AppStorage("typographyAdvanced") private var separate = false
  private let fonts = FontSettings.shared

  var body: some View {
    @Bindable var fonts = fonts
    SettingsSection("Typography") {
      if separate {
        FontRow(
          title: "Interface font", description: "Everything outside code blocks and the terminal.", standard: "SF Pro",
          family: $fonts.interfaceFamily, size: $fonts.interfaceSize, sizes: 12...20, standardSize: 16) { EmptyView() }
        FontRow(
          title: "Prompt font", description: "Only the box you write prompts in. Mono works well here.",
          standard: fonts.interfaceFamily.isEmpty ? "SF Pro" : fonts.interfaceFamily, family: $fonts.composerFamily, size: $fonts.promptSize,
          sizes: 12...20, standardSize: 14) { PromptFontPreview() }
        FontRow(
          title: "Code font", description: "Code blocks, diffs, and file previews.", standard: mono, monospace: true,
          family: $fonts.codeFamily, size: $fonts.codeSize, sizes: 10...18, standardSize: 13) { CodeFontPreview() }
        FontRow(
          title: "Terminal font", description: "Terminal output, independent from code blocks and diffs.", standard: mono, monospace: true,
          family: $fonts.terminalFamily, size: $fonts.terminalSize, sizes: 8...20, standardSize: 12) { TerminalFontPreview() }
      } else {
        FontRow(
          title: "Interface font", description: "Everything outside code blocks and the terminal.", standard: "SF Pro",
          family: $fonts.interfaceFamily, size: $fonts.interfaceSize, sizes: 12...20, standardSize: 16) { PromptFontPreview() }
        FontRow(
          title: "Monospace font", description: "Code blocks, diffs, file previews, and the terminal.", standard: mono, monospace: true,
          family: $fonts.codeFamily, size: $fonts.codeSize, sizes: 10...18, standardSize: 13
        ) {
          CodeFontPreview()
          TerminalFontPreview()
        }
      }
      SettingsAdvanced("Separate fonts") {
        SettingsToggleRow(
          "Use separate fonts", description: "Set the prompt, code, and terminal fonts separately instead of one monospace font.",
          isOn: $separate)
      }
    }
  }

  private var mono: String { FontSettings.monoFamily }
}

private struct FontRow<Preview: View>: View {
  let title: String
  let description: String
  let standard: String
  var monospace = false
  @Binding var family: String
  @Binding var size: CGFloat
  let sizes: ClosedRange<Int>
  let standardSize: CGFloat
  @ViewBuilder let preview: Preview

  var body: some View {
    let changed = !family.isEmpty || size != standardSize
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow(title, description: description, reset: changed ? { (family, size) = ("", standardSize) } : nil) {
        FontFamilyPicker(title: title, standard: standard, monospace: monospace, family: $family).frame(width: Zoom.px(176))
        SettingsSelect(
          "\(title) size", selection: $size, options: sizes.map { WebOption(CGFloat($0), "\($0) px") }, width: 88)
          .frame(width: Zoom.px(88))
      }
      VStack(spacing: Zoom.px(8)) { preview }
        .padding(.horizontal, Zoom.px(16)).padding(.top, -Zoom.px(8)).padding(.bottom, Preview.self == EmptyView.self ? 0 : Zoom.px(12))
    }
  }
}

/// FontFamilyPicker.tsx: the installed fonts, each in its own letters.
private struct FontFamilyPicker: View {
  let title: String
  let standard: String
  let monospace: Bool
  @Binding var family: String

  var body: some View {
    WebCombobox(search: "Search fonts…", empty: "No fonts found.", width: 288, align: .end) {
      item(standard, value: "", badge: "default")
      for name in Self.families { item(name, value: name) }
    } label: {
      Text(family.isEmpty ? standard : family).lineLimit(1)
    }
    .buttonStyle(.webSelect(size: .sm, fill: true))
    .accessibilityLabel(title).accessibilityValue(family.isEmpty ? standard : family)
  }

  private static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

  private func item(_ name: String, value: String, badge: String? = nil) -> [WebMenuEntry] {
    [WebMenuEntry(
      title: name, badge: badge, mark: .trailingCheck(value == family),
      action: {
        guard value.isEmpty || !monospace || Self.isMonospace(value) else {
          WebToasts.show(
            .error, "\"\(value)\" isn't monospace", description: "Code and terminal need a fixed-width font, so the current font was kept.",
            stacked: true)
          return
        }
        family = value
      }, titleFont: { .custom(name, fixedSize: $0) })]
  }

  private static func isMonospace(_ family: String) -> Bool {
    guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 16) else { return false }
    let width = { (text: String) in NSAttributedString(string: text, attributes: [.font: font]).size().width }
    return abs(width("iiiiiiii") - width("MMMMMMMM")) < 0.5
  }
}

// MARK: - Font previews (SettingsFontPreviews.tsx)

private struct PromptFontPreview: View {
  @State private var text = "Use $frontend-design to fix the flaky test in [surface.test.ts] and align the header with [SettingsPanels.tsx] before shipping."
  @State private var caret = 0
  @State private var handle = ComposerEditorHandle()

  var body: some View {
    ComposerEditor(
      text: $text, caret: $caret, handle: handle, placeholder: "Ask anything, @tag files/folders, $use skills, or / for commands", completion: nil,
      chips: [
        "[surface.test.ts]": ComposerChip(kind: .file(path: "surface.test.ts", directory: false), detail: "surface.test.ts"),
        "[SettingsPanels.tsx]": ComposerChip(kind: .file(path: "SettingsPanels.tsx", directory: false), detail: "SettingsPanels.tsx"),
      ],
      skills: ["frontend-design"], editable: true, focus: { _ in }, key: { _ in false }, attach: { _ in false }, dragging: { _ in })
      .padding(.horizontal, Zoom.px(12) + Theme.borderWidth).padding(.vertical, Zoom.px(8) + Theme.borderWidth)
      .box(Theme.background, border: Theme.border, radius: Theme.Radius.lg)
      .accessibilityLabel("Prompt font preview")
  }
}

private struct CodeFontPreview: View {
  private static let file = ReviewDiffFile.parse(
    """
    diff --git a/src/formatUser.ts b/src/formatUser.ts
    --- a/src/formatUser.ts
    +++ b/src/formatUser.ts
    @@ -1,3 +1,3 @@
     export function formatUser(user: User) {
    -  return user.name.toUpperCase();
    +  return `${user.name} <${user.email}>`; // 0O 1lI
     }

    """
  ).first

  var body: some View {
    if let file = Self.file {
      VStack(spacing: 0) {
        HStack(spacing: Zoom.px(8)) {
          FileTypeIcon(path: file.path)
          Text(file.path).textStyle(.sm).foregroundStyle(Theme.codeForeground)
          Spacer(minLength: 0)
          DiffCounts(additions: file.additions, deletions: file.deletions)
        }
        .padding(.horizontal, Zoom.px(16)).frame(height: Zoom.px(44))
        ForEach(file.rows.filter { $0.kind != .hunk }) { ReviewDiffLine(row: $0) }
      }
      .padding(.bottom, Zoom.px(8)).background(Theme.code)
      .accessibilityElement(children: .ignore).accessibilityLabel("Code font preview")
    }
  }
}

private struct TerminalFontPreview: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let fonts = FontSettings.shared
    let family = UserDefaults.standard.bool(forKey: "typographyAdvanced") ? fonts.terminalFamily : fonts.codeFamily
    let size = UserDefaults.standard.bool(forKey: "typographyAdvanced") ? fonts.terminalSize : fonts.codeSize
    TerminalSampleView(text: Self.transcript, font: TerminalFont.make(size: size * Zoom.shared.factor, family: family), look: "\(ThemeStore.shared.look) \(scheme)")
      .padding(Zoom.px(4) + Theme.borderWidth)
      .box(Theme.terminalBackground, border: Theme.border, radius: Theme.Radius.lg)
      .accessibilityElement(children: .ignore).accessibilityLabel("Terminal font preview")
  }

  private static let prompt = "\u{1b}[1;32m→\u{1b}[0m \u{1b}[1;36mt3code\u{1b}[0m \u{1b}[1;34mgit:(\u{1b}[1;31mmain\u{1b}[1;34m)\u{1b}[0m \u{1b}[1;33m✗\u{1b}[0m "
  static let transcript = [
    prompt + "vpr dev", "", "  \u{1b}[1;32mVITE\u{1b}[0m \u{1b}[32mv7.1.1\u{1b}[0m  \u{1b}[2mready in\u{1b}[0m \u{1b}[1m1.24s\u{1b}[0m", "",
    "  \u{1b}[32m→\u{1b}[0m  \u{1b}[2mLocal:\u{1b}[0m    \u{1b}[4;36mhttp://127.0.0.1:5173/\u{1b}[0m",
    "  \u{1b}[32m→\u{1b}[0m  \u{1b}[2mNetwork:\u{1b}[0m  \u{1b}[4;36mhttp://192.168.1.24:5173/\u{1b}[0m", "",
    "  \u{1b}[32m✓ 85 passed\u{1b}[0m   \u{1b}[33m△ 2 warnings\u{1b}[0m   \u{1b}[31m✗ 0 failed\u{1b}[0m", "",
    "  \u{1b}[42;30m READY \u{1b}[0m \u{1b}[2mwatching for changes, press\u{1b}[0m \u{1b}[1mq\u{1b}[0m \u{1b}[2mto quit\u{1b}[0m", "", prompt,
  ]
}
