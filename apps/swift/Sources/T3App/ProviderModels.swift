import SwiftUI
import T3Core

/// ProviderModelsSection.tsx: which models the picker offers, in what order, and the user's own.
struct ProviderModelsSection: View {
  let model: AppModel
  let row: ProviderInstanceRow
  /// This session may change the provider, and with it the custom models.
  let canManage: Bool
  let upsert: (JSON) async -> Bool
  @State private var filter = ""
  @State private var showAll = false
  @State private var adding = false
  @State private var added = ""
  @State private var problem: String?
  @State private var saving = false
  @State private var savingAll = false
  @State private var editing: String?
  /// Whether a model toggled on its own was hidden before, which keeps it in its group.
  @State private var held: [String: Bool] = [:]
  @State private var kept: Set<String> = []
  @FocusState private var addFocused: Bool

  private var instanceId: String { row.id }
  private var canWrite: Bool { SessionAccess.shared.allows("settings:write", on: model) }
  /// Antigravity has no custom models.
  private var canAdd: Bool { canManage && row.driver != "antigravity" }
  private var custom: [JSON] { row.instance["config"]?["customModels"]?.array ?? [] }
  private var preferences: JSON? { model.serverSettings["providerModelPreferences"]?[instanceId] }
  private var hidden: [String] { (preferences?["hiddenModels"]?.array ?? []).compactMap(\.string) }
  private var order: [String] { (preferences?["modelOrder"]?.array ?? []).compactMap(\.string) }
  private var favorites: [String] {
    (model.serverSettings["favorites"]?.array ?? []).filter { $0["provider"]?.string == instanceId }.compactMap { $0["model"]?.string }
  }

  var body: some View {
    let list = ProviderModelList(
      models: ProviderModelList.models(reported: row.live?["models"]?.array ?? [], custom: custom), hidden: hidden, favorites: favorites,
      order: order, held: held, filter: filter)
    let visible = showAll ? list.shown : list.folded(kept: kept)
    let description: String? = list.rows.isEmpty ? "No models yet. They appear here once this provider is set up."
      : !canWrite ? "This connection lacks permission to change settings on the selected environment."
      : list.builtInCount > 0 ? "Turn a model off to hide it from the model picker." : nil
    SettingsSection("Models", description: description) {
      if !list.filterable { bulkButton(list) }
      if canAdd {
        WebButton("Add custom model", icon: .plus, variant: .outline, size: .xs) {
          adding = true
          addFocused = true
        }
        .accessibilityValue(adding ? "Expanded" : "Collapsed")
      }
    } content: {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        if canAdd, adding { addForm(list) }
        if list.filterable {
          HStack(spacing: Zoom.px(8)) {
            WebInput("Filter models", text: $filter, size: .sm).frame(width: Zoom.px(224))
              .onKeyPress(.escape) {
                guard !filter.isEmpty else { return .ignored }
                filter = ""
                return .handled
              }
            Text(list.counts).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            Spacer(minLength: 0)
            bulkButton(list)
          }
        }
        if list.filtering, list.shown.isEmpty {
          HStack(spacing: Zoom.px(12)) {
            Text("No models match.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
            WebButton("Clear filter", variant: .outline, size: .sm) { filter = "" }
          }
        }
        if !visible.isEmpty { rows(visible, list) }
        if visible.count < list.shown.count || showAll, list.shown.count > 25 {
          WebButton(
            showAll ? "Show less" : "Show all \(list.shown.count) \(list.filtering ? "matches" : "models")", variant: .outline, size: .sm, fill: true
          ) { showAll.toggle() }
        }
      }
      .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(12))
    }
  }

  private func rows(_ visible: [ProviderModelList.Row], _ list: ProviderModelList) -> some View {
    let place = Dictionary(uniqueKeysWithValues: list.rows.enumerated().map { ($1.id, $0) })
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
        let position = place[item.id] ?? 0
        if index == 0 || visible[index - 1].group != item.group, let label = label(item.group, list) {
          Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(8)).padding(.bottom, Zoom.px(4)).padding(.top, Zoom.px(index == 0 ? 4 : 16))
        }
        ProviderModelRow(
          row: item, labels: item.model.labels(flagMissingReasoning: list.flagMissingReasoning),
          canMoveUp: list.rows[safe: position - 1]?.group == item.group, canMoveDown: list.rows[safe: position + 1]?.group == item.group,
          canReorder: canWrite && !list.filtering, hasMenuColumn: !custom.isEmpty, canWrite: canWrite, canManage: canManage,
          favorite: { favorite(item) }, move: { move(item.id, $0, list) }, setHidden: { setHidden(item.id, $0) },
          edit: { editing = editing == item.id ? nil : item.id }, remove: { remove(item.model) })
        if canManage, item.model.isCustom, editing == item.id, let entry = custom.first(where: { Self.slug($0) == item.id }) {
          CustomModelEditor(
            driver: row.driver, entry: entry, sources: list.models.filter { !$0.isCustom && $0.capabilities["optionDescriptors"]?.array?.isEmpty == false }
          ) { next in
            if await saveCustom(custom.map { Self.slug($0) == item.id ? next : $0 }) { editing = nil }
          } cancel: { editing = nil }
        }
      }
    }
    .padding(.horizontal, -Zoom.px(8))
  }

  private func label(_ group: ProviderModelList.Group, _ list: ProviderModelList) -> String? {
    if group == .hidden { return "Hidden from picker" }
    return list.favoriteCount == 0 ? nil : group == .favorite ? "Favorites" : "All"
  }

  @ViewBuilder private func bulkButton(_ list: ProviderModelList) -> some View {
    let bulk = list.bulk
    let count = bulk.slugs.count
    if canWrite, list.builtInCount > 1, count > 0 {
      let verb = bulk.hidden ? "Hide" : "Show"
      WebButton(
        list.filtering ? "\(verb) \(count) match\(count == 1 ? "" : "es")" : "\(verb) all", variant: .outline, size: .xs, loading: savingAll
      ) { Task { await setAll(bulk.slugs, hidden: bulk.hidden) } }
      .disabled(savingAll)
    }
  }

  private func addForm(_ list: ProviderModelList) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Model ID").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        WebInput(CustomModelDraft.placeholder(row.driver), text: $added, size: .sm, invalid: problem != nil)
          .focused($addFocused).frame(maxWidth: Zoom.px(384)).disabled(saving)
          .onAppear { addFocused = true }
          .onChange(of: added) { problem = nil }
          .onSubmit { Task { await add(list) } }
          .onKeyPress(.escape) {
            closeAdd()
            return .handled
          }
        FieldProblem(problem)
      }
      HStack(spacing: Zoom.px(8)) {
        WebButton("Add", size: .sm, loading: saving) { Task { await add(list) } }.disabled(saving)
        WebButton("Cancel", variant: .ghost, size: .sm, action: closeAdd)
      }
    }
    .padding(Zoom.px(12) + Theme.borderWidth).frame(maxWidth: .infinity, alignment: .leading)
    .box(Theme.muted.opacity(0.2), border: Theme.border, radius: Theme.Radius.md)
  }

  // MARK: Actions

  private static func slug(_ entry: JSON) -> String { entry.string ?? entry["slug"]?.string ?? "" }

  private func saveCustom(_ models: [JSON]) async -> Bool { await upsert(SettingsPatch.withCustomModels(row.instance, models)) }

  private func closeAdd() { (added, problem, adding) = ("", nil, false) }

  private func add(_ list: ProviderModelList) async {
    problem = CustomModelDraft.slugProblem(added, models: list.models)
    guard problem == nil, !saving else { return }
    let slug = SettingsPatch.trimmed(added)
    saving = true
    let saved = await saveCustom(custom + [.string(slug)])
    saving = false
    guard saved else { return }
    kept.insert(slug)
    filter = ""
    closeAdd()
  }

  private func remove(_ item: ProviderModelList.Model) {
    Task {
      guard await WebConfirm.ask("Remove \(item.name)?\nThis also removes its options, favorite and place in the list.", variant: .destructive) else { return }
      if editing == item.slug { editing = nil }
      guard await saveCustom(custom.filter { Self.slug($0) != item.slug }), canWrite else { return }
      if order.contains(item.slug) { await model.saveSettings(SettingsPatch.modelOrder(provider: instanceId, order.filter { $0 != item.slug })) }
      if favorites.contains(item.slug) { await model.saveSettings(SettingsPatch.favorite(provider: instanceId, model: item.slug, false)) }
    }
  }

  private func favorite(_ item: ProviderModelList.Row) {
    kept.insert(item.id)
    Task { await model.saveSettings(SettingsPatch.favorite(provider: instanceId, model: item.id, item.group != .favorite)) }
  }

  private func move(_ slug: String, _ step: Int, _ list: ProviderModelList) {
    guard let next = list.moving(slug, by: step) else { return }
    kept.insert(slug)
    Task { await model.saveSettings(SettingsPatch.modelOrder(provider: instanceId, next)) }
  }

  private func setHidden(_ slug: String, _ hide: Bool) {
    let was = hidden.contains(slug)
    guard was != hide else { return }
    if held[slug] == nil { held[slug] = was }
    Task { await model.saveSettings(SettingsPatch.hidden(provider: instanceId, models: [slug], hide)) }
  }

  private func setAll(_ slugs: [String], hidden hide: Bool) async {
    held = [:]
    savingAll = true
    let saved = await model.saveSettings(SettingsPatch.hidden(provider: instanceId, models: slugs, hide))
    savingAll = false
    guard saved else { return }
    let (model, provider) = (model, instanceId)
    WebToasts.show(
      .success, "\(slugs.count) model\(slugs.count == 1 ? "" : "s") \(hide ? "hidden from" : "shown in") the model picker",
      actions: [.init("Undo") { Task { await model.saveSettings(SettingsPatch.hidden(provider: provider, models: slugs, !hide)) } }],
      stacked: true, timeout: 10)
  }
}

private struct ProviderModelRow: View {
  let row: ProviderModelList.Row
  let labels: [String]
  let canMoveUp: Bool
  let canMoveDown: Bool
  let canReorder: Bool
  /// Another row has a menu, so this one keeps the space and the columns line up.
  let hasMenuColumn: Bool
  let canWrite: Bool
  let canManage: Bool
  let favorite: () -> Void
  let move: (Int) -> Void
  let setHidden: (Bool) -> Void
  let edit: () -> Void
  let remove: () -> Void
  @State private var hovering = false

  var body: some View {
    let model = row.model
    let name = model.name
    let starred = row.group == .favorite
    HStack(spacing: Zoom.px(8)) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text(name).textStyle(.sm).foregroundStyle(row.hidden ? Theme.mutedForeground : Theme.foreground.opacity(0.9)).layoutPriority(1)
        if model.isCustom { muted("custom") }
        if !model.slugRepeatsName { Text(model.slug).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground) }
        if !labels.isEmpty { muted(labels.joined(separator: " · ")) }
      }
      .lineLimit(1).webTooltip(model.slug, align: .start, variant: .code)
      .frame(maxWidth: .infinity, alignment: .leading)
      if canReorder {
        HStack(spacing: 0) {
          icon(.arrowUp, "Move \(name) up", "Move up") { move(-1) }.disabled(!canMoveUp)
          icon(.arrowDown, "Move \(name) down", "Move down") { move(1) }.disabled(!canMoveDown)
        }
        .opacity(hovering && !row.hidden ? 1 : 0).allowsHitTesting(!row.hidden)
      }
      if model.isCustom, canManage {
        SettingsMoreMenu(name: name) {
          WebMenuItem("Edit name and options") { edit() }
          WebMenuItem("Remove", role: .destructive) { remove() }
        }
      } else if hasMenuColumn, canManage {
        Color.clear.frame(width: Zoom.px(28), height: Zoom.px(28))
      }
      Button(action: favorite) { Icon(.star, filled: starred).foregroundStyle(starred ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.foreground)) }
        .buttonStyle(.web(.ghostMuted, size: .iconXs)).disabled(!canWrite)
        .accessibilityLabel(starred ? "Remove \(name) from favorites" : "Add \(name) to favorites")
        .webTooltip(starred ? "Remove from favorites" : "Add to favorites", describes: false)
        .opacity(starred || (hovering && canWrite) ? 1 : 0)
      WebSwitch(isOn: Binding(get: { !row.hidden }, set: { setHidden(!$0) }), label: "Show \(name) in the model picker", size: .sm)
        .disabled(!canWrite || model.isCustom)
        .webTooltip(model.isCustom ? "Custom models are always shown in the picker" : row.hidden ? "Hidden from picker" : "Shown in picker")
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(2)).frame(minHeight: Zoom.px(32))
    .background(hovering ? Theme.muted.opacity(0.3) : .clear, in: rounded(Theme.Radius.md))
    .contentShape(Rectangle()).onHover { hovering = $0 }
  }

  private func muted(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize() }

  private func icon(_ icon: Lucide, _ label: String, _ tooltip: String, _ action: @escaping () -> Void) -> some View {
    SettingsIconButton(icon: icon, label: label, tooltip: tooltip, size: .iconXs, action: action)
  }
}

/// CustomModelEditor.tsx: a custom model's name and the options the composer shows for it.
private struct CustomModelEditor: View {
  let driver: String
  let sources: [ProviderModelList.Model]
  let save: (JSON) async -> Void
  let cancel: () -> Void
  @State private var draft: CustomModelDraft
  @State private var error: String?
  @State private var saving = false
  @FocusState private var naming: Bool

  init(driver: String, entry: JSON, sources: [ProviderModelList.Model], save: @escaping (JSON) async -> Void, cancel: @escaping () -> Void) {
    (self.driver, self.sources, self.save, self.cancel) = (driver, sources, save, cancel)
    _draft = State(initialValue: CustomModelDraft(entry: entry))
  }

  private var presets: [CustomModelDraft.Preset] { CustomModelDraft.presets(driver) }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        caption("Display name")
        WebInput(draft.slug, text: $draft.name, size: .sm).focused($naming).frame(width: Zoom.px(288)).onAppear { naming = true }
      }
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        HStack {
          caption("Options shown in the composer")
          Spacer(minLength: 0)
          if !sources.isEmpty {
            WebSelect(
              "Copy options from a built-in model", selection: Binding(get: { "" }, set: copy), options: sources.map { .init($0.slug, $0.name) },
              placeholder: "Copy from…", size: .compact, fill: true, align: .end
            )
            .frame(width: Zoom.px(176))
          }
        }
        if draft.options.isEmpty { caption("No custom options. The composer uses the provider's default options.") }
        ForEach(Array(draft.options.enumerated()), id: \.element.id) { index, option in
          if let binding = binding(option.id) { optionEditor(binding, number: index + 1) }
        }
        HStack(spacing: Zoom.px(8)) {
          ForEach(presets.filter { preset in !draft.options.contains { $0.key == preset.id } }) { preset in
            WebButton(preset.label, icon: .plus, variant: .outline, size: .xs) { draft.options.append(.init(preset)) }
          }
          WebButton("Custom option", icon: .plus, variant: .outline, size: .xs) { draft.options.append(.init()) }
        }
      }
      FieldProblem(error)
      HStack(spacing: Zoom.px(8)) {
        WebButton("Save", size: .sm, loading: saving, action: commit).disabled(saving)
        WebButton("Cancel", variant: .ghost, size: .sm, action: cancel)
      }
    }
    .padding(Zoom.px(12) + Theme.borderWidth)
    .box(Theme.muted.opacity(0.2), border: Theme.border, radius: Theme.Radius.md)
    .padding(.horizontal, Zoom.px(8)).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(8))
    .onSubmit(commit)
    .onKeyPress(.escape) {
      cancel()
      return .handled
    }
    .onChange(of: draft.options) { error = nil }
  }

  private func caption(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }

  private func binding(_ id: UUID) -> Binding<CustomModelDraft.Option>? {
    guard let option = draft.options.first(where: { $0.id == id }) else { return nil }
    return Binding(
      get: { draft.options.first { $0.id == id } ?? option },
      set: { next in if let index = draft.options.firstIndex(where: { $0.id == id }) { draft.options[index] = next } })
  }

  private func copy(_ slug: String) {
    guard let model = sources.first(where: { $0.slug == slug }) else { return }
    draft.copyOptions(model.capabilities, driver: driver)
  }

  private func commit() {
    guard !saving else { return }
    error = draft.problem
    guard error == nil else { return }
    saving = true
    Task {
      await save(draft.entry)
      saving = false
    }
  }

  private func optionEditor(_ option: Binding<CustomModelDraft.Option>, number: Int) -> some View {
    let known = presets.contains { $0.id == option.wrappedValue.key }
    let id = option.wrappedValue.id
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        Text("Option \(number)").textStyle(.xs2).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(56), alignment: .leading)
        if !presets.isEmpty {
          WebSelect(
            "Option id",
            selection: Binding(
              get: { known ? option.wrappedValue.key : "" }, set: { key in option.wrappedValue.apply(presets.first { $0.id == key }) }),
            options: presets.map { .init($0.id, $0.id, detail: $0.label) } + [.init("", "Custom…")], size: .compact, fill: true
          )
          .frame(width: Zoom.px(160))
        }
        if !known { WebInput("optionId", text: option.key, size: .compact, mono: true).frame(width: Zoom.px(144)).accessibilityLabel("Option id") }
        WebInput("Label", text: option.label, size: .compact).accessibilityLabel("Option label")
        WebSelect(
          "Option type", selection: option.isToggle, options: [.init(false, "Choices"), .init(true, "Toggle")], size: .compact, fill: true, align: .end
        )
        .frame(width: Zoom.px(96))
        SettingsIconButton(icon: .x, label: "Remove option \(number)", tooltip: "Remove option", size: .iconXs) { draft.options.removeAll { $0.id == id } }
      }
      if !option.wrappedValue.isToggle {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          ForEach(option.choices) { choice in
            HStack(spacing: Zoom.px(8)) {
              WebInput("value", text: choice.value, size: .compact, mono: true).frame(width: Zoom.px(112)).accessibilityLabel("Choice value")
              WebInput("Label", text: choice.label, size: .compact).accessibilityLabel("Choice label")
              HStack(spacing: Zoom.px(6)) {
                WebSwitch(
                  isOn: Binding(get: { choice.wrappedValue.isDefault }, set: { option.wrappedValue.setDefault(choice.wrappedValue.id, $0) }),
                  label: "Default choice", size: .sm)
                Text("Default").textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
              }
              SettingsIconButton(icon: .x, label: "Remove choice", size: .iconXs) {
                let choice = choice.wrappedValue.id
                option.wrappedValue.choices.removeAll { $0.id == choice }
              }
            }
          }
          WebButton("Add choice", icon: .plus, variant: .outline, size: .xs) { option.wrappedValue.choices.append(.init()) }
        }
        .padding(.leading, Zoom.px(64))
      }
    }
    .padding(Zoom.px(10) + Theme.borderWidth)
    .box(Theme.background.opacity(0.4), border: Theme.border.opacity(0.6), radius: Theme.Radius.md)
  }
}
