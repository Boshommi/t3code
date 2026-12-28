import SwiftUI
import T3Core

/// ProviderAccentColorPicker.tsx: the button that shows the colour, and its popover.
struct ProviderAccentColorControl: View {
  let name: String
  /// A normalized `#rrggbb`, or nil for none.
  let value: String?
  let commit: (String?) -> Void
  @State private var open = false
  /// Shown until `value` moves on from the one it was picked against.
  @State private var draft: (hex: String?, base: String?, dragging: Bool)?

  private var shown: String? { draft.map { $0.base == value ? $0.hex : value } ?? value }

  var body: some View {
    Button { open.toggle() } label: {
      if let color = providerAccentColor(shown) {
        Circle().fill(color).strokeBorder(Theme.foreground.opacity(0.15), lineWidth: 1).frame(width: Zoom.px(16), height: Zoom.px(16))
      } else {
        Icon(.palette)
      }
    }
    .buttonStyle(.web(.outline, size: .iconSm))
    .accessibilityLabel("\(shown == nil ? "Add" : "Change") accent color for \(name)")
    .webTooltip("Accent color", describes: false)
    .webPopover(isPresented: $open, align: .start, offset: 6, width: 224, padding: .none) {
      ProviderAccentPanel(value: shown, preview: { draft = ($0, value, true) }, commit: save)
    }
    .onChange(of: open) { if !open, let draft, draft.dragging, draft.base == value { save(draft.hex) } }
  }

  private func save(_ hex: String?) {
    draft = (hex, value, false)
    commit(hex)
  }
}

private struct ProviderAccentPanel: View {
  let value: String?
  let preview: (String) -> Void
  let commit: (String?) -> Void
  @State private var hsv: WebHSV
  @State private var typed: String?
  @FocusState private var typing: Bool
  @Environment(\.webDismiss) private var dismiss

  init(value: String?, preview: @escaping (String) -> Void, commit: @escaping (String?) -> Void) {
    (self.value, self.preview, self.commit) = (value, preview, commit)
    _hsv = State(initialValue: WebHSV(hex: value ?? "#2563eb") ?? WebHSV(h: 0, s: 0, v: 0))
  }

  var body: some View {
    let drag = Binding(get: { hsv }, set: {
      hsv = $0
      preview($0.hex)
    })
    VStack(spacing: 0) {
      WebColorPlane(value: drag, label: "Accent color") { commit(hsv.hex) }.frame(height: Zoom.px(144))
      VStack(spacing: Zoom.px(12)) {
        WebHueSlider(value: drag, label: "Accent color") { commit(hsv.hex) }
        WebInput("", text: Binding(get: { typed ?? value ?? hsv.hex }, set: type), size: .compact, mono: true)
          .focused($typing).accessibilityLabel("Custom hex accent color")
          .onChange(of: typing) { if !typing { typed = nil } }
        if value == nil {
          WebButton("Add color", size: .compact, fill: true) {
            commit(hsv.hex)
            dismiss()
          }
        }
      }
      .padding(Zoom.px(12))
      if value != nil {
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        Button {
          commit(nil)
          dismiss()
        } label: {
          HStack(spacing: Zoom.px(6)) {
            Icon(.x, size: 14)
            Text("Clear color")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.web(.ghostMuted, size: .compact)).padding(Zoom.px(4))
      }
    }
  }

  private func type(_ text: String) {
    typed = text
    guard let next = WebHSV(hex: text) else { return }
    hsv = next
    commit(text)
  }
}

func providerAccentColor(_ hex: String?) -> Color? {
  SettingsPatch.normalizedAccentColor(hex).flatMap(WebHSV.init(hex:))?.color
}

/// providerInstanceDisplay.ts `providerInstanceInitials`.
func providerInitials(_ label: String) -> String {
  let words = label.replacing(/[_-]+/, with: " ").split(whereSeparator: \.isWhitespace)
  guard let first = words.first else { return "" }
  if words.count == 1 { return String(first.prefix(2)).uppercased() }
  return words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
}

/// The initials tab beside a small provider logo (ProviderInstanceIcon.tsx, `badgePlacement="inline"`).
struct ProviderAccentBadge: View {
  let name: String
  let hex: String

  var body: some View {
    if let color = providerAccentColor(hex), let value = UInt32(hex.dropFirst(), radix: 16) {
      Text(providerInitials(name))
        .font(TextStyle(size: 9, lineHeight: 9).font(.bold)).tracking(Zoom.px(0.225))
        .foregroundStyle(Self.prefersBlack(value) ? Color.black : Color.white)
        .padding(.horizontal, Zoom.px(2.5)).frame(height: Zoom.px(12))
        .background(color, in: rounded(Zoom.px(4)))
        .background { rounded(Zoom.px(5.5)).fill(Theme.card).padding(-Zoom.px(1.5)) }
        .fixedSize()
        .padding(.leading, -Zoom.px(4)).padding(.bottom, -Zoom.px(3))
    }
  }

  /// `providerAccentForegroundColor`: black or white, whichever contrasts more.
  static func prefersBlack(_ rgb: UInt32) -> Bool {
    let linear = { (shift: UInt32) -> Double in
      let value = Double((rgb >> shift) & 0xFF) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
  }
}

/// An instance's logo, with its initials when it has an accent colour (`ProviderTitleIcon`).
struct ProviderInstanceMark: View {
  let row: ProviderInstanceRow
  var badge = true

  var body: some View {
    HStack(alignment: .bottom, spacing: 0) {
      Group {
        if let icon { AcpAgentIcon(url: icon) } else { ProviderMarkView(driver: row.driver) }
      }
      .foregroundStyle(Theme.foreground.opacity(0.8)).frame(width: Zoom.px(16), height: Zoom.px(16))
      if badge, let accent = SettingsPatch.normalizedAccentColor(row.instance["accentColor"]?.string) {
        ProviderAccentBadge(name: row.name, hex: accent)
      }
    }
    .frame(minWidth: Zoom.px(20), minHeight: Zoom.px(20), maxHeight: Zoom.px(20))
  }

  /// A registry agent's own icon.
  private var icon: URL? {
    guard row.driver == "acpRegistry", row.config("source") != "local" else { return nil }
    if let url = AcpRegistrySearch.officialIconURL(row.config("registryIconUrl")) { return url }
    guard let agent = row.config("agentId"), agent.wholeMatch(of: /[a-z0-9][a-z0-9._-]*/) != nil else { return nil }
    return URL(string: "https://cdn.agentclientprotocol.com/registry/v1/latest/\(agent).svg")
  }
}

/// A local ACP command's `commandArgs` (`ProviderCommandArguments`, ArgumentRows.tsx).
struct CommandArgumentsEditor: View {
  let args: [String]
  let onChange: ([String]) async -> Bool
  @State private var rows: [CommandArgument] = []
  @State private var published: [String]?
  @State private var save = SaveFeedback()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow("Arguments", description: ArgumentRows.description) {
        WebButton("Add argument", icon: .plus, variant: .outline, size: .sm) { update(rows + [CommandArgument()]) }
      }
      .saveMark(save) { update(rows) }
      if !rows.isEmpty {
        ArgumentRows(rows: rows, update: update).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(20))
      }
    }
    .onAppear { rows = args.map { CommandArgument($0) } }
    .onChange(of: args) { _, now in
      // Our own write echoing back keeps the rows (and their ids) as they are.
      if now != published { rows = now.map { CommandArgument($0) } }
      published = nil
    }
  }

  private func update(_ next: [CommandArgument]) {
    rows = next
    let values = next.map(\.value)
    published = values
    Task { await save.track { await onChange(values) } }
  }
}

/// One field per argument.
struct ArgumentRows: View {
  static let description = "One per row, in order. Each is passed exactly as written, so leave out quotes."
  let rows: [CommandArgument]
  /// For a form that is saved as a whole; otherwise a change counts once its field is left.
  var live = false
  let update: ([CommandArgument]) -> Void
  @FocusState private var focused: UUID?

  var body: some View {
    VStack(spacing: Zoom.px(8)) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        HStack(spacing: Zoom.px(6)) {
          Group {
            if live {
              WebInput("", text: Binding(get: { row.value }, set: { edit(row, $0) }), size: .sm, mono: true)
            } else {
              WebDraftInput("", value: row.value, size: .sm, mono: true) { edit(row, $0) }
            }
          }
          .focused($focused, equals: row.id)
          .accessibilityLabel("Argument \(index + 1)")
          SettingsIconButton(icon: .x, label: "Remove argument \(index + 1)", tooltip: "Remove argument", destructive: true) {
            update(rows.filter { $0.id != row.id })
          }
        }
      }
    }
    // An added row takes the focus.
    .onChange(of: rows.map(\.id)) { before, now in
      if now.count > before.count, let added = now.last(where: { !before.contains($0) }) { focused = added }
    }
  }

  private func edit(_ row: CommandArgument, _ text: String) {
    let next = CommandArgument.edit(rows, row.id, text)
    update(next.rows)
    if let focus = next.focus { focused = focus }
  }
}
