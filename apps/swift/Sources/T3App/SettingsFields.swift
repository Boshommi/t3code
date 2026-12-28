import AppKit
import SwiftUI
import T3Core

/// A model of the enabled providers, as the composer shows one, and with `traits` its options beside it.
struct ModelSelectionPicker: View {
  let title: String
  let model: AppModel
  let selection: JSON?
  /// Offers `nil` under this name.
  var noneLabel: String?
  var traits = false
  var mixed = false
  let onChange: (JSON?) -> Void

  private struct Choice: Hashable { var instanceId = "", model = "" }

  var body: some View {
    let providers = model.providers
    let settings = ComposerSettings(modelSelection: selection ?? .null, runtimeMode: "", interactionMode: "")
    let provider = providers.first { $0.id == settings.instanceId }
    let known = provider?.models.first { $0.id == settings.model }
    let chosen = mixed || settings.model.isEmpty ? Choice() : Choice(instanceId: settings.instanceId, model: settings.model)
    HStack(spacing: Zoom.px(6)) {
      WebCombobox(search: "Search models…", empty: "No models found.", width: 280, align: .end) {
        let pick = Binding(get: { chosen }, set: { choose($0, settings) })
        if let noneLabel { WebMenuPicker(selection: pick, options: [.init(Choice(), noneLabel)]) }
        for provider in providers where !provider.models.isEmpty {
          WebMenuSection(provider.name) {
            WebMenuPicker(selection: pick, options: provider.models.map { .init(Choice(instanceId: provider.id, model: $0.id), $0.name) })
          }
        }
      } label: {
        HStack(spacing: Zoom.px(6)) {
          if chosen == Choice() {
            text(mixed ? "Mixed" : noneLabel ?? "Choose model")
          } else {
            if let driver = provider?.driver {
              ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16)).foregroundStyle(Theme.mutedForeground)
            }
            text(known.map { $0.shortName.isEmpty ? $0.name : $0.shortName } ?? settings.model)
          }
        }
      }
      .buttonStyle(SettingsValueButtonStyle()).accessibilityLabel(title)
      if traits, !mixed, let options = known?.options, !options.isEmpty { traitsMenu(options, settings) }
    }
  }

  private func text(_ text: String) -> some View { Text(text).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1) }

  private func choose(_ choice: Choice, _ settings: ComposerSettings) {
    guard let provider = model.providers.first(where: { $0.id == choice.instanceId }),
      let next = provider.models.first(where: { $0.id == choice.model })
    else { return onChange(nil) }
    onChange(traits ? settings.switching(to: next, of: provider) : SettingsPatch.selection(instanceId: provider.id, model: next.id))
  }

  private func traitsMenu(_ options: [ProviderOption.OptionDescriptor], _ settings: ComposerSettings) -> some View {
    let label = Self.label(options, settings)
    return WebMenu(align: .end) {
      for option in options {
        if option.choices != nil {
          WebMenuSection(option.label) {
            WebMenuPicker(
              selection: Binding(
                get: { settings.value(of: option).string ?? "" }, set: { onChange(settings.setting(option: option.id, to: .string($0))) }),
              options: option.pickable.map { .init($0.id, $0.label) })
          }
        } else {
          WebMenuToggle(
            option.label,
            isOn: Binding(
              get: { settings.value(of: option).bool ?? false }, set: { onChange(settings.setting(option: option.id, to: .bool($0))) }))
        }
      }
    } label: {
      HStack(spacing: Zoom.px(6)) {
        Icon(.gauge).foregroundStyle(Theme.mutedForeground)
        text(label.isEmpty ? "Options" : label)
      }
    }
    .buttonStyle(SettingsValueButtonStyle()).accessibilityLabel("\(title) options")
  }
}

extension ModelSelectionPicker {
  /// `buildTraitsTriggerDisplay`: an ordinary speed goes without saying, a fast one follows the effort.
  fileprivate static func label(_ options: [ProviderOption.OptionDescriptor], _ settings: ComposerSettings) -> String {
    let fast: Set = ["fast", "priority"]
    var labels: [String] = []
    var (speed, effort): (String?, Int?) = (nil, nil)
    for option in options {
      let value = settings.value(of: option)
      let choice = option.choices?.first { $0.id == value.string }
      if option.id == "fastMode", option.choices == nil {
        if value.bool == true { speed = "Fast" }
      } else if option.id == "serviceTier", let choice, fast.contains(choice.id) || option.choices?.contains(where: { fast.contains($0.id) }) == true {
        if fast.contains(choice.id) { speed = choice.label }
      } else if option.choices != nil {
        guard let choice else { continue }
        if effort == nil, option.isReasoning { effort = labels.count }
        labels.append(choice.label)
      } else if option.id == "ultracode" {
        if value.bool == true { labels.append(option.label) }
      } else {
        labels.append("\(option.label) \(value.bool == true ? "On" : "Off")")
      }
    }
    if let speed { if let effort { labels[effort] += " \(speed)" } else { labels.append(speed) } }
    return labels.isEmpty ? "Normal" : labels.joined(separator: " · ")
  }
}

/// An outline trigger that shows a value: a select without its chevron.
private struct SettingsValueButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, Zoom.px(9)).frame(height: Zoom.px(28))
      .background { WebFieldSurface(shape: WebShape(radius: Zoom.px(8)), focused: false) }
      .overlay { if configuration.isPressed { rounded(Zoom.px(8)).fill(Theme.accent.opacity(0.5)) } }
      .contentShape(Rectangle()).webPointer()
  }
}

/// A model in a server setting.
struct ServerModelRow: View {
  let title: String
  let description: String
  let key: String
  var noneLabel: String?
  var shown: JSON?
  @Environment(\.settingsScope) private var scope

  var body: some View {
    if let scope {
      let value = scope.value(key)
      SettingsRow(title, description: description) {
        ModelSelectionPicker(
          title: title, model: scope.model, selection: value.isNull ? shown : value, noneLabel: noneLabel, traits: true,
          mixed: scope.isMixed(key)
        ) { scope.set(key, $0 ?? .null) }
      }
      .setting(key)
    }
  }
}

/// A line of text in a server setting, saved on Return or blur.
struct ServerTextRow: View {
  let title: String
  let description: String
  let key: String
  let placeholder: String
  var multiline = false
  var width: CGFloat = 178
  var size = WebInputSize.default
  @Environment(\.settingsScope) private var scope

  var body: some View {
    if let scope {
      let mixed = scope.isMixed(key)
      SettingsRow(title, description: description, stacked: multiline) {
        SettingsTextField(
          value: mixed ? "" : scope.value(key).string ?? "",
          placeholder: !mixed ? placeholder : multiline ? "Mixed. Enter instructions to apply to all selected targets." : "Mixed",
          width: multiline ? nil : width, multiline: multiline, rows: 4, size: size
        ) { scope.set(key, .string(SettingsPatch.trimmed($0))) }
        .frame(maxWidth: multiline ? Zoom.px(672) : nil)
      }
      .setting(key)
    }
  }
}

/// `RetentionControl`: a rule's age in days. Saving one can start a cleanup, so switching a rule on only opens a
/// draft; Return or leaving the field saves it.
struct RetentionControl: View {
  let label: String
  let days: Int?
  var minimum = 1
  let save: (Int?) -> Void
  @State private var draft: Int?

  var body: some View {
    let on = days != nil || draft != nil
    if on {
      WebNumberField(
        label, value: Binding(get: { draft ?? days ?? 8 }, set: { if days == nil { draft = $0 } else { save($0) } }),
        in: minimum...3650, size: .sm, suffix: (draft ?? days) == 1 ? "day" : "days", startsFocused: days == nil,
        ended: { if days == nil, let draft { save(draft) } }
      )
      .frame(width: Zoom.px(160))
    } else {
      Text("Off").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(4))
    }
    WebSwitch(
      isOn: Binding(
        get: { on },
        set: { turnedOn in
          if turnedOn { draft = 8 } else {
            draft = nil
            if days != nil { save(nil) }
          }
        }), label: label
    )
    .onChange(of: days) { draft = nil }
  }
}

/// `FoldedSettingsSection` inside a card.
struct SettingsFold<Content: View>: View {
  let title: String
  let summary: String
  @ViewBuilder let content: Content
  @State private var open = false

  var body: some View {
    SettingsCard {
      Button { open.toggle() } label: {
        HStack(spacing: Zoom.px(8)) {
          Icon(.chevronRight).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.mutedForeground)
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Text(summary).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Zoom.px(16)).frame(minHeight: Zoom.px(44)).contentShape(Rectangle())
      }
      .buttonStyle(.webBare).accessibilityValue(open ? "Expanded" : "Collapsed")
      if open { content }
    }
  }
}

enum SettingsFormat {
  /// lib/formatBytes.ts: three digits at most, the unit chosen after rounding.
  static func bytes(_ value: Double?) -> String {
    guard let value else { return "—" }
    if value.rounded() < 1024 { return "\(Int(value.rounded())) B" }
    let units = ["KB", "MB", "GB", "TB"]
    var next = value / 1024
    var unit = 0
    let digits = { (value: Double) in value < 10 ? 2 : value < 100 ? 1 : 0 }
    let rounded = { (value: Double) in (value * pow(10, Double(digits(value)))).rounded() / pow(10, Double(digits(value))) }
    while rounded(next) >= 1024, unit < units.count - 1 { (next, unit) = (next / 1024, unit + 1) }
    return String(format: "%.\(digits(next))f \(units[unit])", next)
  }
}
