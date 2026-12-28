import SwiftUI
import T3Core

/// "Text generators" on the Providers page (TextGeneratorsSettings.tsx).
struct TextGeneratorsSection: View {
  let model: AppModel
  let readOnly: Bool
  @State private var editing: Editing?
  @State private var viewing: Editing?

  /// Without an id, a new one.
  struct Editing: Identifiable {
    var id: String
    var config: JSON?
  }

  var body: some View {
    let generators = (model.serverSettings["textGenerators"]?.object ?? [:]).sorted { $0.key < $1.key }
    SettingsSection(
      "Text generators",
      description: "Model APIs that write thread titles, commit messages, and other short text without starting a coding agent."
    ) {
      if !readOnly { WebButton("Add generator", icon: .plus, variant: .outline, size: .xs) { editing = Editing(id: "") } }
    } content: {
      if generators.isEmpty { SettingsRow("No text generators yet") }
      ForEach(generators, id: \.key) { id, config in
        let name = TextGenerator.name(config)
        let on = config["enabled"]?.bool != false
        SettingsItemRow(
          name: name,
          isOn: Binding(get: { on }, set: { on in
            let patch = SettingsPatch.textGenerator(id: id, config.setting("enabled", .bool(on)), update: model.acceptsGeneratorUpdates)
            Task { await model.saveSettings(patch) }
          }),
          readOnly: readOnly
        ) {
          if on { WebMenuItem("Show models") { viewing = Editing(id: id, config: config) } }
          WebMenuItem("Edit") { editing = Editing(id: id, config: config) }
          WebMenuItem("Remove", role: .destructive) {
            removeSettingsItem(
              model, name, "Anything set to use it falls back to the text generation model. Any key stored on \(model.label) is deleted.",
              SettingsPatch.textGenerator(id: id, nil))
          }
        } mark: {
          TextGeneratorMark(kind: config["kind"]?.string ?? "", baseURL: config["baseUrl"]?.string ?? "")
        } detail: {
          Text((config["baseUrl"]?.string ?? "").replacing(/^https?:\/\//, with: ""))
        }
      }
    }
    .webDialog(item: $editing, width: 576) { TextGeneratorWizard(model: model, editing: $0) }
    .webDialog(item: $viewing, width: 448) { TextGeneratorModelsDialog(model: model, id: $0.id, config: $0.config ?? .null) }
  }
}

extension AppModel {
  fileprivate var acceptsGeneratorUpdates: Bool { capabilities["textGeneratorUpdates"]?.bool == true }
}

private struct TextGeneratorMark: View {
  let kind: String
  let baseURL: String

  var body: some View {
    let brand: BrandIcon? = switch TextGenerator.brand(kind: kind, baseURL: baseURL) {
    case "anthropic": BrandIcon(.anthropic, size: 20)
    case "openai": BrandIcon(.openAI, size: 20)
    case "openrouter": BrandIcon(.openRouter, size: 20)
    case "ollama": BrandIcon(.ollama, size: 20)
    default: nil
    }
    if let brand { brand } else { Icon(.server, size: 20) }
  }
}

/// Connect checks the settings by listing the service's models and saves the generator; Use it then shows each text
/// task's model, so any of them can switch to it.
private struct TextGeneratorWizard: View {
  let model: AppModel
  let existing: JSON?
  @Environment(\.webDismiss) private var dismiss
  @State private var step = 0
  @State private var preset = TextGenerator.presets[0]
  @State private var baseURL: String
  @State private var label: String
  @State private var key: JSON
  @State private var attempted = false
  @State private var checking = false
  @State private var checkError: String?
  @State private var models: [JSON] = []
  /// Fixed once saved, so editing the form again after Back updates the same generator.
  @State private var savedId: String?

  init(model: AppModel, editing: TextGeneratorsSection.Editing) {
    self.model = model
    existing = editing.config
    _baseURL = State(initialValue: editing.config?["baseUrl"]?.string ?? TextGenerator.presets[0].baseURL)
    _label = State(initialValue: editing.config?["label"]?.string ?? "")
    let saved = editing.config?["apiKey"]
    _key = State(initialValue: saved?["reference"] == nil ? "" : saved ?? "")
    _savedId = State(initialValue: editing.config == nil ? nil : editing.id)
  }

  /// The live entry, which also covers one this wizard just added and Back returned to.
  private var current: JSON? { savedId.flatMap { model.serverSettings["textGenerators"]?[$0] } }
  private var address: String { SettingsPatch.trimmed(baseURL) }
  private var secret: SecretForURL { .init(savedURL: current?["baseUrl"]?.string, saved: current?["apiKey"], url: address, entered: key) }
  private var kind: String { existing?["kind"]?.string ?? preset.kind }
  private var enabled: Bool { (current ?? existing)?["enabled"]?.bool != false }
  private var config: JSON { TextGenerator.config(kind: kind, label: label, baseURL: address, key: secret.value, enabled: enabled) }
  private var keyRequired: Bool { existing == nil && preset.id != "custom" }
  /// Presets know their URL; only a custom endpoint, or one already saved as such, asks for it.
  private var showsURL: Bool {
    existing.map { ["ollama", "openaiCompatible"].contains(TextGenerator.brand(kind: kind, baseURL: $0["baseUrl"]?.string ?? "")) } ?? (preset.id == "custom")
  }
  private var urlProblem: String? { TextGenerator.isBaseURL(address) ? nil : "Enter an http:// or https:// address." }
  private var keyProblem: String? { TextGenerator.keyProblem(secret, required: keyRequired) }
  private var removed: Bool { savedId != nil && current == nil && !checking }

  var body: some View {
    let dialog = WebDialog(
      existing.map { "Edit \(TextGenerator.name($0))" } ?? "Add a text generator",
      description: "Writes thread titles, commit messages, and other short text without starting a coding agent. Your API key is stored on this environment.",
      footerStyle: .bare
    ) {
      if step == 0 { connectForm } else { useIt }
    } footer: {
      if step == 0 {
        WebDialogClose(variant: .ghost)
        WebButton(checking ? "Connecting" : existing == nil ? "Connect" : enabled ? "Save and continue" : "Save", loading: checking, action: connect)
          .disabled(checking || removed)
      } else {
        WebButton("Back", variant: .ghost) { step = 0 }
        Spacer(minLength: 0)
        WebDialogAction("Done") { dismiss() }
      }
    }
    if existing != nil, !enabled {
      dialog.wizard()
    } else {
      dialog.wizard { WebWizardSteps(steps: ["Connect", "Use it"], current: step, disabled: { $0 > step }) { step = $0 } }
    }
  }

  @ViewBuilder private var connectForm: some View {
    Group {
      if existing == nil {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          Text("Service").textStyle(.sm, .medium)
          HStack(spacing: Zoom.px(8)) {
            ForEach(TextGenerator.presets) { candidate in
              ServiceTile(preset: candidate, selected: candidate.id == preset.id) {
                (preset, baseURL, checkError, attempted) = (candidate, candidate.baseURL, nil, false)
              }
            }
          }
        }
      }
      if showsURL {
        WebFormField(title: "Base URL", problem: attempted ? urlProblem : nil) {
          WebInput("http://localhost:11434/v1", text: $baseURL, invalid: attempted && urlProblem != nil).onSubmit(connect)
            .onChange(of: baseURL) { checkError = nil }
        }
      }
      WebFormField(
        title: keyRequired ? "API key" : "API key (optional)", problem: attempted ? keyProblem : nil,
        note: secret.leftBehind && key.string == "" ? TextGenerator.keyNote : nil
      ) {
        SecretSourceField(
          model: model, title: "API key", configured: secret.stored || key.string?.isEmpty == false, secret: key["reference"] == nil ? nil : key,
          size: .default, clearable: false, startsFocused: existing == nil && preset.id != "custom",
          commit: { (key, checkError) = (.string(SettingsPatch.trimmed($0)), nil) }, commitSecret: { (key, checkError) = ($0, nil) })
      }
      WebFormField(title: "Name (optional)") {
        WebInput(existing.map(TextGenerator.name) ?? (preset.id == "custom" ? "e.g. My local model" : preset.label), text: $label).onSubmit(connect)
      }
      FieldProblem(removed ? "This text generator no longer exists." : checkError)
    }
    .disabled(checking)
  }

  private var useIt: some View {
    let count = models.count
    return VStack(alignment: .leading, spacing: Zoom.px(16)) {
      Text("\(TextGenerator.name(config)) is connected and lists \(count) model\(count == 1 ? "" : "s"). Switch any of these to it, or keep what they use now.")
        .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      TextTaskRow(
        model: model, key: "textGenerationModelSelection", label: "Thread titles and other generated text", generator: savedId ?? "", models: models)
      TextTaskRow(
        model: model, key: "sourceControlWriterModelSelection", label: "Commit messages, pull requests, and branch names", generator: savedId ?? "",
        models: models)
    }
  }

  private func connect() {
    Task {
      await commitEditing()
      attempted = true
      guard urlProblem == nil, keyProblem == nil, !checking, !removed else { return }
      let config = config
      let id = savedId ?? TextGenerator.newId(preset.id, settings: model.serverSettings, live: model.config["providers"]?.array ?? [])
      checking = true
      defer { checking = false }
      checkError = nil
      do {
        models = try await model.setupCall("server.listTextGeneratorModels", ["id": .string(id), "config": config])["models"]?.array ?? []
      } catch {
        checkError = setupErrorMessage(error, fallback: "The service did not answer.")
        return
      }
      // A removal can land during the check.
      guard savedId == nil || current != nil else { return }
      guard await model.saveSettings(SettingsPatch.textGenerator(id: id, config, update: savedId != nil && model.acceptsGeneratorUpdates)) else { return }
      if config["enabled"]?.bool == false {
        // Pickers leave out a generator that is off, so there is nothing to switch to it.
        dismiss()
        WebToasts.show(.success, "Saved \(TextGenerator.name(config))")
        return
      }
      (savedId, step) = (id, 1)
    }
  }
}

private struct ServiceTile: View {
  let preset: TextGenerator.Preset
  let selected: Bool
  let select: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: select) {
      VStack(spacing: Zoom.px(8)) {
        TextGeneratorMark(kind: preset.kind, baseURL: preset.baseURL).frame(width: Zoom.px(20), height: Zoom.px(20))
        Text(preset.id == "custom" ? "Custom" : preset.label).textStyle(.sm, selected ? .medium : .regular)
      }
      .foregroundStyle(selected || hovering ? Theme.foreground : Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(12)).padding(Theme.borderWidth)
      .frame(maxWidth: .infinity)
      .background(selected ? Theme.primary.opacity(0.05) : hovering ? Theme.accent.opacity(0.5) : Theme.background, in: rounded(Theme.Radius.lg))
      .overlay { rounded(Theme.Radius.lg).strokeBorder(selected ? Theme.primary : Theme.border, lineWidth: (selected ? 2 : 1) * Theme.borderWidth) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// One text task's model, saved as it changes, with the generator's models among those to pick from.
private struct TextTaskRow: View {
  let model: AppModel
  let key: String
  let label: String
  let generator: String
  let models: [JSON]
  @State private var testing = false
  @State private var result: (selection: String, error: String?)?

  private struct Choice: Hashable { var instanceId = "", model = "" }

  var body: some View {
    let settings = model.serverSettings
    let own = settings[key].flatMap { $0.isNull ? nil : $0 }
    // Source control follows the text generation model until it gets its own.
    let selection = own ?? settings["textGenerationModelSelection"] ?? .null
    let chosen = Choice(instanceId: selection["instanceId"]?.string ?? "", model: selection["model"]?.string ?? "")
    let shown = result?.selection == "\(chosen.instanceId):\(chosen.model)" ? result : nil
    let config = settings["textGenerators"]?[chosen.instanceId]
    let provider = model.providers.first { $0.id == chosen.instanceId }
    HStack(spacing: Zoom.px(8)) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(label).textStyle(.sm).foregroundStyle(Theme.foreground)
        if let error = shown?.error { FieldProblem(error) }
        else if shown != nil { note("\(chosen.model) answered. It works.") }
        else if own == nil { note("Follows the text generation model") }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebCombobox(search: "Search models…", empty: "No models found.", width: 280, align: .end) {
        let pick = Binding(get: { chosen }, set: { next in
          Task { await model.saveSettings(SettingsPatch.set(key, SettingsPatch.selection(instanceId: next.instanceId, model: next.model))) }
        })
        if let added = settings["textGenerators"]?[generator] {
          WebMenuSection(TextGenerator.name(added)) {
            WebMenuPicker(selection: pick, options: models.map {
              let id = $0["id"]?.string ?? ""
              return WebOption(Choice(instanceId: generator, model: id), $0["name"]?.string ?? id)
            })
          }
        }
        for provider in model.providers where !provider.models.isEmpty {
          WebMenuSection(provider.name) {
            WebMenuPicker(selection: pick, options: provider.models.map { WebOption(Choice(instanceId: provider.id, model: $0.id), $0.name) })
          }
        }
      } label: {
        HStack(spacing: Zoom.px(6)) {
          if let config {
            TextGeneratorMark(kind: config["kind"]?.string ?? "", baseURL: config["baseUrl"]?.string ?? "")
              .scaleEffect(0.8).frame(width: Zoom.px(16), height: Zoom.px(16))
          } else if let driver = provider?.driver {
            ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16))
          }
          Text(provider?.models.first { $0.id == chosen.model }?.name ?? models.first { $0["id"]?.string == chosen.model }?["name"]?.string ?? chosen.model)
            .foregroundStyle(Theme.foreground).lineLimit(1)
        }
      }
      .buttonStyle(.web(.outline, size: .sm)).frame(maxWidth: Zoom.px(224)).fixedSize()
      .accessibilityLabel(label)
      // Only a text generator's model can be tried cheaply; agents start a whole session.
      if config != nil {
        WebButton("Test", variant: .outline, size: .xs, loading: testing) { Task { await test(chosen) } }.disabled(testing)
      }
    }
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }

  private func test(_ choice: Choice) async {
    testing = true
    defer { testing = false }
    var error: String?
    do {
      _ = try await model.setupCall(
        "server.listTextGeneratorModels", ["id": .string(choice.instanceId), "test": true, "model": .string(choice.model)])
    } catch let failure { error = setupErrorMessage(failure, fallback: "The service did not answer.") }
    result = ("\(choice.instanceId):\(choice.model)", error)
  }
}

/// A saved generator's models, with a refresh that asks the API again.
private struct TextGeneratorModelsDialog: View {
  let model: AppModel
  let id: String
  let config: JSON
  @Environment(\.webDismiss) private var dismiss
  @State private var models: [JSON]?
  @State private var error: String?
  @State private var refreshing = false
  @State private var query = ""

  var body: some View {
    let count = models?.count ?? 0
    WebDialog(
      "\(TextGenerator.name(config)) models",
      description: models != nil ? "\(count) model\(count == 1 ? "" : "s") available. Pick one in a text generation model picker."
        : error != nil ? "The model list couldn't load." : "Loading the model list.",
      footerStyle: .bare
    ) {
      if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
      else if let models { list(models) }
      else { WebSpinner(size: 16, color: Theme.mutedForeground) }
    } footer: {
      Button { Task { await load(refresh: true) } } label: {
        HStack(spacing: Zoom.px(8)) {
          WebRefreshIcon(refreshing: refreshing)
          Text("Refresh")
        }
      }
      .buttonStyle(.web(.outline)).disabled(refreshing)
      WebDialogAction("Done") { dismiss() }
    }
    .task { await load() }
  }

  @ViewBuilder private func list(_ models: [JSON]) -> some View {
    let needle = SettingsPatch.trimmed(query)
    let shown = needle.isEmpty ? models : models.filter { model in
      ["id", "name"].contains { model[$0]?.string?.localizedStandardContains(needle) == true }
    }
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if models.count > 8 { WebInput("Search models", text: $query).webAutoFocus() }
      WebScrollArea {
        LazyVStack(alignment: .leading, spacing: 0) {
          if shown.isEmpty { Text("No models match.").textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8)) }
          ForEach(shown, id: \.id) { model in
            let (id, name) = (model["id"]?.string ?? "", model["name"]?.string ?? "")
            VStack(alignment: .leading, spacing: 0) {
              Text(name).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
              if name != id { Text(id).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
            }
            .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: Zoom.px(320)).fixedSize(horizontal: false, vertical: true)
      .padding(Theme.borderWidth).outline(Theme.border, radius: Theme.Radius.lg)
    }
  }

  private func load(refresh: Bool = false) async {
    refreshing = refresh
    defer { refreshing = false }
    do {
      models = try await model.setupCall("server.listTextGeneratorModels", refresh ? ["id": .string(id), "refresh": true] : ["id": .string(id)])["models"]?.array ?? []
      error = nil
    } catch let failure {
      let message = setupErrorMessage(failure, fallback: "The service did not answer.")
      if refresh { WebToasts.show(.error, "Couldn't load \(TextGenerator.name(config)) models", description: message) } else { error = message }
    }
  }
}
