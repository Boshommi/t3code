import SwiftUI
import T3Core

extension ComposerSettings {
  /// TraitsPicker.tsx `getReasoningTraitStep`: the next effort level, wrapping
  /// at the ends. Nil when the model has fewer than two to pick from.
  func steppingReasoning(_ direction: Int, in providers: [ProviderOption]) -> JSON? {
    guard let descriptor = descriptors(in: providers).first(where: { $0.isReasoning && $0.choices != nil }),
      descriptor.pickable.count > 1
    else { return nil }
    let all = (descriptor.choices ?? []).map(\.id)
    let ordered = direction > 0 ? all : all.reversed()
    let position =
      [value(of: descriptor).string, descriptor.defaultValue.string].lazy
      .compactMap { value in ordered.firstIndex { $0 == value } }.first ?? -1
    let after = Array(ordered[(position + 1)...]) + ordered.prefix(max(position, 0))
    let pickable = Set(descriptor.pickable.map(\.id))
    return after.first(where: pickable.contains).map { setting(option: descriptor.id, to: .string($0)) }
  }
}

/// ProviderModelPicker.tsx as one native menu: the effort levels and options
/// of the current model, then each account's models.
struct ComposerModelMenu<Footer: View>: View {
  let settings: ComposerSettings
  let providers: [ProviderOption]
  let preferences: JSON
  let showsTraits: Bool
  let onModelSelection: (JSON) -> Void
  let onAddProvider: (() -> Void)?
  @ViewBuilder let footer: Footer

  var body: some View {
    let provider = providers.first { $0.id == settings.instanceId }
    let descriptors = settings.descriptors(in: providers)
    Menu {
      ForEach(descriptors.filter { $0.isReasoning && $0.choices != nil }) { descriptor in
        choicePicker(descriptor).pickerStyle(.inline)
      }
      ForEach(descriptors.filter { !$0.isReasoning || $0.choices == nil }) { descriptor in
        if descriptor.choices != nil {
          choicePicker(descriptor)
        } else {
          Toggle(
            descriptor.label,
            isOn: Binding(
              get: { settings.value(of: descriptor).bool ?? false },
              set: { onModelSelection(settings.setting(option: descriptor.id, to: .bool($0))) }))
        }
      }
      Divider()
      ForEach(providers) { provider in providerMenu(provider) }
      if let onAddProvider {
        Divider()
        Button("Add Provider…", systemImage: "plus", action: onAddProvider)
      }
      footer
    } label: {
      PillLabel(title: title(provider, descriptors)) { ProviderMarkView(driver: provider?.driver ?? "") }
    }
    .composerPill()
    .shortcutAnchor("composer.model")
    .help(provider.map { "\($0.name) · \(settings.label(in: providers))" } ?? "Model")
    .accessibilityLabel("Model and effort: \(title(provider, descriptors))")
  }

  private func choicePicker(_ descriptor: ProviderOption.OptionDescriptor) -> some View {
    Picker(
      descriptor.label,
      selection: Binding(
        get: { settings.value(of: descriptor).string ?? "" },
        set: { onModelSelection(settings.setting(option: descriptor.id, to: .string($0))) })
    ) {
      ForEach(descriptor.pickable, id: \.id) { Text($0.label).tag($0.id) }
    }
  }

  private func providerMenu(_ provider: ProviderOption) -> some View {
    let now = Date()
    let alert = QuotaAlert(provider.limits, now: now)
    let models = listed(provider)
    let note = !provider.ready ? " (unavailable)" : alert.map { " (\($0.menuLabel(now: now)))" } ?? ""
    return Menu(provider.name + note) {
      if alert != nil {
        Section(QuotaAlert.details(provider.limits, now: now).joined(separator: " · ")) { rows(models.current, provider) }
      } else {
        rows(models.current, provider)
      }
      if !models.legacy.isEmpty {
        Divider()
        Menu("Older Models") { rows(models.legacy, provider) }
      }
    }
    .disabled(!provider.ready)
  }

  private func rows(_ models: [ProviderOption.Model], _ provider: ProviderOption) -> some View {
    ForEach(models) { model in
      Button {
        onModelSelection(settings.switching(to: model, of: provider))
      } label: {
        if isCurrent(model, provider) { Label(model.name, systemImage: "checkmark") } else { Text(model.name) }
      }
    }
  }

  private func isCurrent(_ model: ProviderOption.Model, _ provider: ProviderOption) -> Bool {
    provider.id == settings.instanceId && model.id == settings.model
  }

  /// listedModels.ts: hidden models stay out and the user's order applies;
  /// custom models and the current one always show.
  private func listed(_ provider: ProviderOption) -> (current: [ProviderOption.Model], legacy: [ProviderOption.Model]) {
    let own = preferences[provider.id]
    let hidden = Set((own?["hiddenModels"]?.array ?? []).compactMap(\.string))
    let order = Dictionary(
      (own?["modelOrder"]?.array ?? []).compactMap(\.string).enumerated().map { ($0.element, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    let models = provider.models.filter { $0.isCustom || !hidden.contains($0.id) || isCurrent($0, provider) }
      .enumerated().sorted {
        (order[$0.element.id] ?? .max, $0.offset) < (order[$1.element.id] ?? .max, $1.offset)
      }.map(\.element)
    return (models.filter { !$0.isLegacy }, models.filter(\.isLegacy))
  }

  /// "Opus 5.6 · High", naming the account only when another shares its provider.
  private func title(_ provider: ProviderOption?, _ descriptors: [ProviderOption.OptionDescriptor]) -> String {
    let model = provider?.models.first { $0.id == settings.model }
    var parts = [model?.shortName ?? settings.label(in: providers)]
    if let provider, providers.contains(where: { $0.id != provider.id && $0.driver == provider.driver }) {
      parts.append(provider.name)
    }
    if showsTraits, !descriptors.isEmpty { parts.append(traits(descriptors)) }
    return parts.joined(separator: " · ")
  }

  /// modelTraits.ts `buildTraitsTriggerDisplay`: selected labels joined by
  /// " · ", with fast mode folded into the first label.
  private func traits(_ descriptors: [ProviderOption.OptionDescriptor]) -> String {
    var labels: [String] = []
    var fast: Bool?
    for descriptor in descriptors {
      let value = settings.value(of: descriptor)
      if let choices = descriptor.choices {
        labels.append(choices.first { $0.id == value.string }?.label ?? value.string ?? "")
      } else if descriptor.id == "fastMode" {
        fast = value.bool == true
      } else {
        labels.append("\(descriptor.label) \(value.bool == true ? "On" : "Off")")
      }
    }
    labels.removeAll(where: \.isEmpty)
    if fast == true {
      if labels.isEmpty { labels.append("Fast") } else { labels[0] += " Fast" }
    }
    return labels.isEmpty ? (fast == nil ? "Options" : "Normal") : labels.joined(separator: " · ")
  }
}
