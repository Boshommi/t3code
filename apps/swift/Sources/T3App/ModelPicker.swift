import AppKit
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

  /// modelTraits.ts `serviceTierSpeed`.
  static func isFast(_ choice: (id: String, label: String)?) -> Bool {
    guard let choice, choice.id != "default" else { return false }
    return ["fast", "priority", "ultrafast"].contains(choice.id) || ["Fast", "Ultrafast"].contains(choice.label)
  }

  func isFast(in providers: [ProviderOption]) -> Bool {
    descriptors(in: providers).contains { descriptor in
      let value = value(of: descriptor)
      if descriptor.id == "fastMode" { return value.bool == true }
      return descriptor.id == "serviceTier" && Self.isFast(descriptor.choices?.first { $0.id == value.string })
    }
  }

  /// ComposerModelEffort.tsx `composerModelEffort`: the word after the model's name.
  func effortWord(in providers: [ProviderOption]) -> String? {
    guard let effort = descriptors(in: providers).first(where: \.isReasoning) else { return nil }
    let value = value(of: effort)
    if let choices = effort.choices { return choices.first { $0.id == value.string }?.label ?? value.string }
    return "\(effort.label) \(value.bool == true ? "On" : "Off")"
  }

  func contextWindow(in providers: [ProviderOption]) -> String? {
    guard let window = descriptors(in: providers).first(where: { $0.id == "contextWindow" }) else { return nil }
    return window.choices?.first { $0.id == value(of: window).string }?.label
  }
}

/// What the picker shows and highlights; the popup's keys act on it.
@MainActor @Observable final class ModelPickerModel {
  struct Row: Identifiable {
    let provider: ProviderOption
    let model: ProviderOption.Model
    var id: String { provider.id + "/" + model.id }
  }

  static let favorites = "favorites"

  let settings: ComposerSettings
  let providers: [ProviderOption]
  let preferences: JSON
  var tab: String
  var query = "" { didSet { if query != oldValue { highlighted = query.isEmpty ? nil : 0 } } }
  var highlighted: Int?
  /// The level the keys are on while they walk the effort column.
  var effort: Int?
  var showsLegacy = false
  var permissionsOpen = false
  var starred: [String]
  @ObservationIgnored let select: (JSON) -> Void
  @ObservationIgnored let star: (Row, Bool) -> Void
  @ObservationIgnored let close: () -> Void
  /// The selection as picked here, ahead of the server's answer.
  var current: ComposerSettings

  init(
    settings: ComposerSettings, providers: [ProviderOption], preferences: JSON, favorites: JSON, select: @escaping (JSON) -> Void,
    star: @escaping (Row, Bool) -> Void, close: @escaping () -> Void
  ) {
    (self.settings, current, self.providers, self.preferences) = (settings, settings, providers, preferences)
    (self.select, self.star, self.close) = (select, star, close)
    starred = (favorites.array ?? []).compactMap { item in
      item["provider"]?.string.flatMap { provider in item["model"]?.string.map { "\(provider)/\($0)" } }
    }
    tab = settings.instanceId
    if !favoriteRows.isEmpty { tab = Self.favorites }
  }

  // MARK: Rows

  private var favoriteRows: [Row] {
    starred.compactMap { id in
      for provider in providers where provider.ready {
        if let model = provider.models.first(where: { provider.id + "/" + $0.id == id }) { return Row(provider: provider, model: model) }
      }
      return nil
    }
  }

  /// listedModels.ts: hidden models stay out and the user's order applies;
  /// custom models and the current one always show.
  private func listed(_ provider: ProviderOption) -> [Row] {
    let own = preferences[provider.id]
    let hidden = Set((own?["hiddenModels"]?.array ?? []).compactMap(\.string))
    let order = Dictionary(
      (own?["modelOrder"]?.array ?? []).compactMap(\.string).enumerated().map { ($0.element, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    return provider.models.map { Row(provider: provider, model: $0) }
      .filter { $0.model.isCustom || !hidden.contains($0.model.id) || isCurrent($0) }
      .enumerated().sorted {
        (order[$0.element.model.id] ?? .max, $0.offset) < (order[$1.element.model.id] ?? .max, $1.offset)
      }.map(\.element)
  }

  func isCurrent(_ row: Row) -> Bool { row.provider.id == current.instanceId && row.model.id == current.model }

  /// The rows on screen, and how many older models are folded away.
  var shown: (rows: [Row], legacy: Int) {
    let needle = query.lowercased().split(whereSeparator: \.isWhitespace)
    if !needle.isEmpty {
      let matches = providers.filter(\.ready).flatMap(listed).compactMap { row -> (Int, Row)? in
        let name = row.model.name.lowercased()
        let text = "\(name) \(row.model.id.lowercased()) \(row.provider.name.lowercased()) \(row.provider.driver.lowercased())"
        guard needle.allSatisfy({ text.contains($0) }) else { return nil }
        return (name.hasPrefix(needle[0]) ? 0 : name.contains(needle[0]) ? 1 : 2, row)
      }
      return (matches.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1), 0)
    }
    if tab == Self.favorites { return (favoriteRows, 0) }
    guard let provider = providers.first(where: { $0.id == tab }) else { return ([], 0) }
    let all = listed(provider)
    let legacy = all.filter(\.model.isLegacy)
    let recent = all.filter { !$0.model.isLegacy }
    if showsLegacy || recent.isEmpty { return (recent + legacy, recent.isEmpty ? 0 : legacy.count) }
    return (recent + legacy.filter(isCurrent), legacy.count)
  }

  // MARK: Actions

  func pick(_ row: Row) {
    let next = current.switching(to: row.model, of: row.provider)
    if !isCurrent(row) { apply(next) }
    close()
  }

  func apply(_ selection: JSON) {
    current.modelSelection = selection
    select(selection)
  }

  func show(_ tab: String) {
    self.tab = tab
    query = ""
    (highlighted, showsLegacy) = (nil, false)
  }

  func toggleStar(_ row: Row) {
    let on = !starred.contains(row.id)
    if on { starred.append(row.id) } else { starred.removeAll { $0 == row.id } }
    star(row, on)
  }

  var efforts: [(id: String, label: String)] {
    current.descriptors(in: providers).first { $0.isReasoning && $0.choices != nil }?.pickable ?? []
  }

  func pickEffort(_ id: String) {
    guard let descriptor = current.descriptors(in: providers).first(where: { $0.isReasoning && $0.choices != nil }) else { return }
    apply(current.setting(option: descriptor.id, to: .string(id)))
  }

  /// Puts the keys on the current level, for the effort shortcut.
  func focusEffort() {
    guard let descriptor = current.descriptors(in: providers).first(where: { $0.isReasoning && $0.choices != nil }) else { return }
    let value = current.value(of: descriptor).string
    effort = descriptor.pickable.firstIndex { $0.id == value } ?? 0
  }

  func key(_ event: NSEvent) -> Bool {
    if let press = KeyStroke(event),
      let command = Keybindings.resolve(press, in: Shortcuts.shared.rules, context: { $0 == "modelPickerOpen" || Keybindings.isPlatform($0) })
    {
      switch command {
      case "modelPicker.toggle": close()
      case "modelPicker.previousProvider": step(-1)
      case "modelPicker.nextProvider": step(1)
      default:
        guard command.hasPrefix("modelPicker.jump."), let number = Int(command.dropFirst(17)) else { return false }
        let rows = shown.rows
        if rows.indices.contains(number - 1) { pick(rows[number - 1]) }
      }
      return true
    }
    guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
    switch event.keyCode {
    case 125: move(1)
    case 126: move(-1)
    case 36, 76:
      if let effort, efforts.indices.contains(effort) {
        pickEffort(efforts[effort].id)
        close()
      } else if let highlighted, shown.rows.indices.contains(highlighted) {
        pick(shown.rows[highlighted])
      }
    default: return false
    }
    return true
  }

  private func move(_ step: Int) {
    if let effort {
      self.effort = min(max(effort + step, 0), max(0, efforts.count - 1))
      return
    }
    let count = shown.rows.count
    guard count > 0 else { return }
    highlighted = highlighted.map { ($0 + step + count) % count } ?? (step > 0 ? 0 : count - 1)
  }

  private func step(_ direction: Int) {
    let tabs = [Self.favorites] + providers.filter(\.ready).map(\.id)
    guard let position = tabs.firstIndex(of: tab) else { return }
    show(tabs[(position + direction + tabs.count) % tabs.count])
  }
}

/// ProviderModelPicker.tsx docked over the composer: providers, models and effort in columns,
/// speed and permissions below.
struct ModelPicker: View {
  @Bindable var model: ModelPickerModel
  let runtimeMode: String
  let onRuntimeMode: (String) -> Void
  let onAddProvider: (() -> Void)?
  @FocusState private var searching: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        rail.frame(width: Zoom.px(44)).background(Theme.muted.opacity(0.3))
        models.frame(width: Zoom.px(317))
          .background(Theme.muted.opacity(0.4))
          .divider(.leading, Theme.border.opacity(0.7))
        effortColumn.frame(width: Zoom.px(191))
          .divider(.leading, Theme.border.opacity(0.7))
      }
      .frame(height: Zoom.px(346))
      footer
    }
    .foregroundStyle(Theme.popoverForeground)
    .clipShape(rounded(Zoom.px(8)))
    .padding(Theme.borderWidth)
    .background { WebPopupSurface() }
    .onAppear { searching = true }
    .accessibilityElement(children: .contain).accessibilityLabel("Choose model")
  }

  // MARK: Providers

  private var rail: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(spacing: Zoom.px(4)) {
          RailButton(label: "Favorites", selected: model.tab == ModelPickerModel.favorites && model.query.isEmpty) {
            Icon(.star, size: 20, filled: true)
          } action: { show(ModelPickerModel.favorites) }
          Rectangle().fill(Theme.border.opacity(0.7)).frame(height: Theme.borderWidth)
          ForEach(model.providers) { provider in
            RailButton(label: tooltip(provider), selected: model.tab == provider.id && model.query.isEmpty) {
              ProviderMarkView(driver: provider.driver).frame(width: Zoom.px(20), height: Zoom.px(20))
                .overlay(alignment: .topTrailing) {
                  if let alert = QuotaAlert(provider.limits, now: Date()), provider.ready {
                    Circle().fill(alert.tint).frame(width: Zoom.px(6), height: Zoom.px(6)).offset(x: Zoom.px(3), y: -Zoom.px(3))
                  }
                }
            } action: { show(provider.id) }
            .disabled(!provider.ready && provider.id != model.settings.instanceId)
          }
        }
        .padding(Zoom.px(4))
      }
      .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
      if let onAddProvider {
        RailButton(label: "Add provider", selected: false, muted: true) { Icon(.plus, size: 20) } action: {
          model.close()
          onAddProvider()
        }
        .padding([.horizontal, .bottom], Zoom.px(4))
      }
    }
  }

  private func show(_ tab: String) {
    model.show(tab)
    searching = true
  }

  private func tooltip(_ provider: ProviderOption) -> String {
    guard provider.ready else {
      return "\(provider.name): \(provider.status == "error" ? "Unavailable." : provider.status == "warning" ? "Limited." : "Not ready.")"
    }
    let now = Date()
    let quota = QuotaAlert(provider.limits, now: now)?.label(now: now)
      ?? QuotaAlert.tightest(provider.limits, now: now).map { "\($0.remaining)% left" }
    return provider.name + (quota.map { " · \($0)" } ?? "")
  }

  // MARK: Models

  private var models: some View {
    let (rows, legacy) = model.shown
    return VStack(spacing: 0) {
      HStack(spacing: Zoom.px(4)) {
        Icon(.search, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.55)).offset(y: 1.5)
        TextField("Search models", text: $model.query, prompt: Text("Search models...").foregroundStyle(Theme.placeholder))
          .textFieldStyle(.plain).textStyle(.sm).foregroundStyle(Theme.foreground)
          .focused($searching).tint(Theme.foreground).focusEffectDisabled()
          .onChange(of: searching) { if searching { model.effort = nil } }
      }
      .frame(height: Zoom.px(26))
      .padding(.bottom, Zoom.px(6))
      .overlay(alignment: .bottom) {
        Rectangle().fill(searching ? Theme.ring : Theme.border.opacity(0.7)).frame(height: 1).offset(y: 1)
      }
      .padding(.horizontal, Zoom.px(13))
      .padding(.top, Zoom.px(9)).padding(.bottom, Zoom.px(2))
      ScrollViewReader { scroll in
        ScrollView {
          LazyVStack(spacing: Zoom.px(2)) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
              ModelRow(
                row: row, current: model.isCurrent(row), favorite: model.starred.contains(row.id),
                hidesStar: model.tab == ModelPickerModel.favorites && model.query.isEmpty, highlighted: model.highlighted == index,
                shortcut: index < 9 ? Shortcuts.shared.label("modelPicker.jump.\(index + 1)", when: ["modelPickerOpen"]) : nil,
                hover: { model.highlighted = index }, star: { model.toggleStar(row) }
              ) { model.pick(row) }
              .id(index)
            }
            if legacy > 0 {
              Button { model.showsLegacy.toggle() } label: {
                Text(model.showsLegacy ? "Show less" : "Show more").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
                  .padding(.horizontal, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading).frame(height: Zoom.px(28))
                  .contentShape(Rectangle())
              }
              .buttonStyle(.webBare)
            }
            if rows.isEmpty {
              Text(model.query.isEmpty && model.tab == ModelPickerModel.favorites ? "No favorites yet" : "No models found")
                .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(24))
            }
          }
          .padding(.horizontal, Zoom.px(13)).padding(.top, Zoom.px(10)).padding(.bottom, Zoom.px(8))
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: model.highlighted) { _, index in if let index, NSApp.currentEvent?.type == .keyDown { scroll.scrollTo(index) } }
      }
      quota
    }
  }

  @ViewBuilder private var quota: some View {
    let limits = model.providers.first { $0.id == (model.tab == ModelPickerModel.favorites ? model.current.instanceId : model.tab) }?.limits
    if let window = QuotaAlert.tightest(limits, now: Date()) {
      HStack(spacing: Zoom.px(8)) {
        Capsule().fill(Theme.foreground.opacity(0.1)).frame(width: Zoom.px(32), height: Zoom.px(4))
          .overlay(alignment: .leading) {
            Capsule().fill(window.remaining <= 0 ? Theme.error : window.remaining <= QuotaAlert.lowPercent ? Theme.warning : Theme.mutedForeground)
              .frame(width: Zoom.px(32) * CGFloat(window.remaining) / 100)
          }
        Text(window.summary(now: Date())).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Zoom.px(13)).frame(height: Zoom.px(28))
      .divider(.top, Theme.border.opacity(0.7))
      .help(QuotaAlert.details(limits, now: Date()).joined(separator: "\n"))
    }
  }

  // MARK: Effort

  private var effortColumn: some View {
    let descriptors = model.current.descriptors(in: model.providers).filter { !["fastMode", "serviceTier"].contains($0.id) }
    let effort = descriptors.first { $0.isReasoning }
    let others = descriptors.filter { $0.id != effort?.id }
    return VStack(spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        Text(effort?.label ?? "Effort")
        Spacer(minLength: 0)
        Text(currentModel?.shortName ?? "")
      }
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      .padding(.top, Zoom.px(2)).frame(height: Zoom.px(42))
      .divider(.bottom, Theme.border.opacity(0.7))
      .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(1))
      ScrollView {
        VStack(spacing: Zoom.px(2)) {
          if let effort { levels(effort) }
          if effort != nil, !others.isEmpty {
            Rectangle().fill(Theme.border.opacity(0.7)).frame(height: Theme.borderWidth).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(2))
          }
          ForEach(others) { OptionRow(descriptor: $0, model: model) }
          if descriptors.isEmpty {
            Text("No effort levels").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading).frame(height: Zoom.px(32))
          }
        }
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(10))
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private var currentModel: ProviderOption.Model? {
    model.providers.first { $0.id == model.current.instanceId }?.models.first { $0.id == model.current.model }
  }

  @ViewBuilder private func levels(_ effort: ProviderOption.OptionDescriptor) -> some View {
    let value = model.current.value(of: effort)
    if effort.choices != nil {
      ForEach(Array(effort.pickable.enumerated()), id: \.element.id) { index, choice in
        LevelRow(
          label: choice.label, selected: choice.id == value.string, isDefault: choice.id == effort.defaultChoice,
          highlighted: model.effort == index
        ) { model.pickEffort(choice.id) }
        .webTooltip(effort.descriptions[choice.id], side: .trailing)
      }
    } else {
      ForEach([true, false], id: \.self) { on in
        LevelRow(label: on ? "On" : "Off", selected: (value.bool == true) == on, isDefault: false, highlighted: false) {
          model.apply(model.current.setting(option: effort.id, to: .bool(on)))
        }
      }
    }
  }

  // MARK: Footer

  private var footer: some View {
    HStack(spacing: Zoom.px(8)) {
      speed
      Spacer(minLength: 0)
      RuntimeModeControl(mode: runtimeMode, place: .picker, isOpen: $model.permissionsOpen, pick: onRuntimeMode)
    }
    .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(45))
    .background(Theme.muted.opacity(0.4))
    .divider(.top, Theme.border.opacity(0.7))
  }

  @ViewBuilder private var speed: some View {
    let descriptors = model.current.descriptors(in: model.providers)
    if let tier = descriptors.first(where: { $0.id == "serviceTier" && $0.choices != nil }) {
      SpeedSegments(
        options: tier.pickable.map { ($0.id, $0.label, ComposerSettings.isFast($0)) },
        selected: model.current.value(of: tier).string ?? ""
      ) { model.apply(model.current.setting(option: tier.id, to: .string($0))) }
    } else if let fast = descriptors.first(where: { $0.id == "fastMode" }) {
      SpeedSegments(
        options: [("off", "Standard", false), ("on", "Fast", true)], selected: model.current.value(of: fast).bool == true ? "on" : "off"
      ) { model.apply(model.current.setting(option: fast.id, to: .bool($0 == "on"))) }
    }
  }
}

private struct RailButton<Glyph: View>: View {
  let label: String
  let selected: Bool
  var muted = false
  @ViewBuilder let glyph: Glyph
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button(action: action) {
      glyph
        .foregroundStyle(muted && !hovering ? Theme.mutedForeground : Theme.foreground)
        .frame(width: Zoom.px(36), height: Zoom.px(36))
        .background(Theme.foreground.opacity(hovering && enabled ? 0.1 : 0), in: rounded(Zoom.px(6)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .opacity(enabled ? 1 : 0.5)
    .overlay(alignment: .trailing) {
      if selected { Capsule().fill(Theme.primary).frame(width: Zoom.px(3), height: Zoom.px(20)) }
    }
    .onHover { hovering = $0 }
    .webTooltip(label, side: .leading, offset: 8, describes: false)
    .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct ModelRow: View {
  let row: ModelPickerModel.Row
  let current: Bool
  let favorite: Bool
  /// In Favorites every star is on, so it shows only under the pointer.
  let hidesStar: Bool
  let highlighted: Bool
  let shortcut: String?
  let hover: () -> Void
  let star: () -> Void
  let pick: () -> Void

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      ProviderMarkView(driver: row.provider.driver).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(16), height: Zoom.px(16))
      Text(row.model.name).textStyle(.sm).lineLimit(1)
      if current { Icon(.check, size: 14).foregroundStyle(Theme.mutedForeground) }
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(6)) {
        Button(action: star) {
          Icon(.star, size: 12, filled: favorite).foregroundStyle(favorite ? Theme.warning : Theme.mutedForeground)
        }
        .buttonStyle(.web(.ghostMuted, size: .iconXs))
        .opacity(highlighted || favorite && !hidesStar ? 1 : 0)
        .accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
        if let shortcut { WebKbd(shortcut) }
      }
    }
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(32))
    .background(highlighted ? Theme.accent : .clear, in: rounded(Zoom.px(4)))
    .contentShape(Rectangle())
    .onTapGesture(perform: pick)
    .onContinuousHover { if case .active = $0, !highlighted { hover() } }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(row.model.name), \(row.provider.name)")
    .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, pick)
    .accessibilityAction(named: favorite ? "Remove from favorites" : "Add to favorites", star)
  }
}

private struct LevelRow: View {
  let label: String
  let selected: Bool
  let isDefault: Bool
  let highlighted: Bool
  let pick: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: pick) {
      HStack(spacing: Zoom.px(8)) {
        Text(label).textStyle(.sm).lineLimit(1)
        Spacer(minLength: 0)
        if selected {
          Icon(.check, size: 14)
        } else if isDefault {
          Text("Default").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7))
        }
      }
      .foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
      .background(Theme.foreground.opacity(hovering || highlighted ? 0.09 : 0), in: rounded(Zoom.px(4)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// An option besides the effort: its name over its value, with a side menu or a switch.
private struct OptionRow: View {
  let descriptor: ProviderOption.OptionDescriptor
  let model: ModelPickerModel
  @State private var hovering = false
  @State private var open = false

  var body: some View {
    let value = model.current.value(of: descriptor)
    if descriptor.choices != nil {
      Button { open.toggle() } label: {
        row(descriptor.choices?.first { $0.id == value.string }?.label ?? value.string ?? "") {
          Icon(.chevronRight, size: 14).foregroundStyle(Theme.mutedForeground).padding(.trailing, -Zoom.px(4))
        }
      }
      .buttonStyle(.webBare)
      .webMenu(isOpen: $open, placement: WebPopupPlacement(side: .trailing, align: .start, offset: 6), options: WebMenuOptions(maxWidth: 288)) {
        WebMenuPicker(
          selection: Binding(
            get: { value.string ?? "" }, set: { model.apply(model.current.setting(option: descriptor.id, to: .string($0))) }),
          options: descriptor.pickable.map {
            WebOption(
              $0.id, $0.label, detail: $0.id == descriptor.defaultChoice ? "Default" : nil, description: descriptor.descriptions[$0.id])
          }
        ).entries
      }
    } else {
      let on = Binding(
        get: { value.bool == true }, set: { model.apply(model.current.setting(option: descriptor.id, to: .bool($0))) })
      row(on.wrappedValue ? "On" : "Off") { WebSwitch(isOn: on, label: descriptor.label, size: .sm) }
        .onTapGesture { on.wrappedValue.toggle() }
    }
  }

  private func row(_ value: String, @ViewBuilder trailing: () -> some View) -> some View {
    HStack(spacing: Zoom.px(8)) {
      VStack(alignment: .leading, spacing: 0) {
        Text(descriptor.label).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        Text(value).textStyle(.sm).foregroundStyle(Theme.foreground)
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      trailing()
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
    .background(Theme.foreground.opacity(hovering || open ? 0.09 : 0), in: rounded(Zoom.px(4)))
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
  }
}

/// `SpeedControl`: Standard and Fast.
private struct SpeedSegments: View {
  let options: [(id: String, label: String, fast: Bool)]
  let selected: String
  let pick: (String) -> Void

  var body: some View {
    HStack(spacing: 0) {
      ForEach(options, id: \.id) { option in
        let on = option.id == selected
        Button { pick(option.id) } label: {
          HStack(spacing: Zoom.px(4)) {
            if option.fast { Icon(.zap, size: 12, filled: true).opacity(0.8) }
            Text(option.label).textStyle(.xs, .medium)
          }
          .foregroundStyle(on ? Theme.foreground : Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(24))
          .background(on ? Theme.input.opacity(0.72) : .clear, in: rounded(Zoom.px(6)))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(Zoom.px(2))
    .background(Theme.input.opacity(0.4), in: rounded(Zoom.px(8)))
  }
}
