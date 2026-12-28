import SwiftUI
import T3Core

/// SaveFeedback.tsx: follows a field's latest save, for the mark beside its title.
@MainActor @Observable final class SaveFeedback {
  enum Status { case idle, saving, saved, failed }

  private(set) var status = Status.idle
  @ObservationIgnored private var latest = 0

  func track(_ save: @escaping () async -> Bool) async {
    latest += 1
    let attempt = latest
    status = .saving
    let saved = await save()
    guard latest == attempt else { return }
    status = saved ? .saved : .failed
    guard saved else { return }
    Task {
      try? await Task.sleep(for: .seconds(2))
      if latest == attempt { status = .idle }
    }
  }
}

struct SaveMark: View {
  let save: SaveFeedback
  var retry: (() -> Void)?
  @State private var slow = false

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      switch save.status {
      case .idle: EmptyView()
      case .saving:
        // Most saves finish before this appears.
        Text("Saving…").foregroundStyle(Theme.mutedForeground).opacity(slow ? 1 : 0)
          .task {
            try? await Task.sleep(for: .milliseconds(400))
            slow = !Task.isCancelled
          }
          .onDisappear { slow = false }
      case .saved:
        Icon(.check, size: 12).foregroundStyle(Theme.mutedForeground)
        Text("Saved").foregroundStyle(Theme.mutedForeground)
      case .failed:
        Text("Not saved").foregroundStyle(Theme.destructive)
        if let retry { WebButton("Try again", variant: .outline, size: .micro, action: retry) }
      }
    }
    .font(Theme.Text.xs).fixedSize()
  }
}

extension AppModel {
  /// Saves settings; a failure shows as a toast.
  @discardableResult func saveSettings(_ payload: JSON, failure title: String = "Could not save settings") async -> Bool {
    if await updateSettings(payload) { return true }
    WebToasts.show(.error, title, description: actionError)
    actionError = nil
    return false
  }

  /// A call that answers with a toast when it fails.
  @discardableResult func settingsCall(_ method: String, _ payload: JSON, failure title: String, fallback: String) async -> JSON? {
    do { return try await setupCall(method, payload) } catch {
      WebToasts.show(.error, title, description: setupErrorMessage(error, fallback: fallback))
      return nil
    }
  }
}

/// What is wrong with the field above it (`FieldProblem`).
struct FieldProblem: View {
  let text: String?

  init(_ text: String?) { self.text = text }

  var body: some View {
    if let text { Text(text).textStyle(.xs).foregroundStyle(Theme.destructive).fixedSize(horizontal: false, vertical: true) }
  }
}

/// A field in a dialog: its caption, the control, and what is wrong with it.
struct WebFormField<Control: View>: View {
  let title: String
  var problem: String?
  var note: String?
  @ViewBuilder let control: Control

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      WebLabel(title)
      control
      if problem != nil { FieldProblem(problem) }
      else if let note { Text(note).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    }
  }
}

/// An icon-only button for row actions, named by its tooltip.
struct SettingsIconButton: View {
  let icon: Lucide
  let label: String
  var tooltip: String?
  var destructive = false
  var size = WebButtonSize.iconSm
  let action: () -> Void

  var body: some View {
    WebButton(icon: icon, label: label, variant: destructive ? .ghostDestructive : .ghostMuted, size: size, iconSize: size == .iconSm && destructive ? 14 : nil, action: action)
      .webTooltip(tooltip ?? label, describes: false)
  }
}

/// The small outlined button of a section's title.
struct SettingsGhostButton<Label: View>: View {
  var icon: Lucide?
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(4)) {
        if let icon { Icon(icon, size: 14).foregroundStyle(Theme.mutedForeground) }
        label
      }
    }
    .buttonStyle(.web(.outline, size: .xs))
  }
}

extension SettingsGhostButton where Label == Text {
  init(title: String, action: @escaping () -> Void) { self.init(icon: nil, action: action) { Text(title) } }
}

/// "More actions" at the end of a row.
struct SettingsMoreMenu: View {
  let name: String
  @WebMenuBuilder let items: @MainActor () -> [WebMenuEntry]

  var body: some View {
    WebMenu(align: .end, content: items) {
      WebButtonLabel(icon: .moreVertical, variant: .ghostMuted, size: .iconSm)
    }
    .buttonStyle(.web(.ghostMuted, size: .iconSm))
    .accessibilityLabel("More actions for \(name)")
    .webTooltip("More actions", describes: false)
  }
}

/// SettingsItemRow.tsx: one saved connection, whether it is on, editing and removing it.
struct SettingsItemRow<Mark: View, Detail: View>: View {
  let name: String
  var problem: String?
  var isOn: Binding<Bool>?
  var readOnly = false
  @WebMenuBuilder let menu: @MainActor () -> [WebMenuEntry]
  @ViewBuilder let mark: Mark
  @ViewBuilder let detail: Detail

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      mark.foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(20), height: Zoom.px(20))
      VStack(alignment: .leading, spacing: 0) {
        Text(name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        detail.textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        FieldProblem(problem)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if readOnly {
        if isOn?.wrappedValue == false { Text("Off").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      } else {
        HStack(spacing: Zoom.px(8)) {
          SettingsMoreMenu(name: name, items: menu)
          if let isOn { WebSwitch(isOn: isOn, label: "Enable \(name)") }
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }
}

/// Blurred until clicked (RedactedSensitiveText.tsx).
struct RedactedText: View {
  let value: String
  let noun: String
  @State private var revealed = false
  @State private var hovering = false

  init(_ value: String, noun: String = "email") { (self.value, self.noun) = (value, noun) }

  var body: some View {
    Button { revealed.toggle() } label: {
      RedactedLabel(value: value, revealed: revealed).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
    }
    .buttonStyle(.webBare).webPointer()
    .onHover { hovering = $0 }
    .webTooltip("Click to \(revealed ? "hide" : "reveal") \(noun)")
    .accessibilityLabel(revealed ? value : "Hidden \(noun)")
  }
}

struct RedactedLabel: View {
  let value: String
  let revealed: Bool

  var body: some View {
    // Never the text itself: a blur can be undone.
    Text(revealed ? value : String(value.map { $0.isLetter || $0.isNumber ? "x" : $0 }))
      .textStyle(.xs2.leading(times: 1.5), mono: true).lineLimit(1).blur(radius: revealed ? 0 : Zoom.px(4))
      .accessibilityLabel(revealed ? value : "Hidden account")
  }
}

/// `InlineButton` around a link: it opens in the browser.
struct SettingsLink: View {
  let title: String
  let url: String

  init(_ title: String, _ url: String) { (self.title, self.url) = (title, url) }

  var body: some View {
    Button { openExternal(url) } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(title).lineLimit(1)
        Icon(.externalLink, size: 12)
      }
    }
    .buttonStyle(.webInline())
  }
}

extension Text {
  /// Text that ends in a link to the browser (`InlineButton` in a sentence).
  @MainActor func link(_ title: String, _ url: String) -> Text {
    var link = AttributedString(title)
    link.link = URL(string: url)
    link.foregroundColor = Theme.foreground
    return Text("\(self) \(Text(link).fontWeight(.medium))\u{2009}\(Text(Image(lucide: .externalLink, size: 11)).foregroundStyle(Theme.foreground))")
  }
}
