import SwiftUI
import T3Core

/// ProviderEnvironmentSection.tsx: an instance's variables, secret unless said otherwise.
struct ProviderEnvironmentEditor: View {
  let model: AppModel
  let environment: [JSON]
  let onChange: ([JSON]) async -> Bool
  @State private var rows: [Variable] = []
  @State private var published: [JSON]?
  @State private var added: UUID?
  @State private var save = SaveFeedback()

  struct Variable: Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var value = ""
    var sensitive = true
    var redacted: Bool?
    /// Read from a secret provider: `{provider, reference}`.
    var secret: JSON?

    /// Nothing typed yet: a row still waiting for a name.
    var blank: Bool { name.isEmpty && value.isEmpty && secret == nil }
    var blocks: Bool { !blank && !ProviderEnvironment.isName(name) }
    var stored: Bool { redacted == true }

    var json: JSON {
      secret.map { ProviderEnvironment.variable(name, secret: $0) }
        ?? ProviderEnvironment.variable(name, value: value, sensitive: sensitive, redacted: redacted)
    }
  }

  var body: some View {
    let blocked = rows.contains(where: \.blocks)
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow("Environment variables", description: "Set each time this provider starts, for example an API key or a base URL.") {
        WebButton("Add variable", icon: .plus, variant: .outline, size: .sm) {
          let variable = Variable()
          added = variable.id
          rows.append(variable)
        }
      }
      .saveMark(save) { publish(rows) }
      if !rows.isEmpty {
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, variable in
            VariableRow(
              model: model, variable: variable, number: index + 1, startsFocused: variable.id == added,
              duplicate: rows.contains { $0.id != variable.id && $0.name == variable.name }
            ) { next in
              publish(rows.map { $0.id == variable.id ? next : $0 })
            } remove: {
              publish(rows.filter { $0.id != variable.id })
            }
          }
          if blocked, rows.count > 1 { note("Changes to the other variables are saved once the marked one is fixed.") }
          if rows.contains(where: \.stored) { note("To rename a saved secret or make it plain text, enter its value again.") }
        }
        .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(20))
      }
    }
    .onAppear(perform: load)
    .onChange(of: environment) { load() }
  }

  private func note(_ text: String) -> some View { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }

  /// The server's list wins; rows still waiting for a name stay. A row keeps its id by name, so a save does not
  /// rebuild the field being edited.
  private func load() {
    let previous = rows
    rows = environment.map { item in
      let name = item["name"]?.string ?? ""
      return Variable(
        id: previous.first { !name.isEmpty && $0.name == name }?.id ?? UUID(), name: name, value: item["value"]?.string ?? "",
        sensitive: item["sensitive"]?.bool ?? true, redacted: item["valueRedacted"]?.bool, secret: item["secret"])
    } + previous.filter { $0.blank || $0.blocks }
  }

  /// The variables save as one list, so one that can't be saved holds back the others.
  private func publish(_ next: [Variable]) {
    rows = next
    guard !next.contains(where: \.blocks) else { return }
    let list = next.filter { !$0.blank }.map(\.json)
    guard list != environment else { return }
    Task { await save.track { await onChange(list) } }
  }
}

private struct VariableRow: View {
  let model: AppModel
  let variable: ProviderEnvironmentEditor.Variable
  let number: Int
  let startsFocused: Bool
  let duplicate: Bool
  let update: (ProviderEnvironmentEditor.Variable) -> Void
  let remove: () -> Void
  @FocusState private var naming: Bool

  private var hint: (text: String, problem: Bool)? {
    if variable.name.isEmpty { return ("Not saved yet. Enter a name.", variable.blocks) }
    if variable.blocks { return ("Use letters, numbers, and underscores for the name, and don't start with a number.", true) }
    return duplicate ? ("Another variable has this name. Only the last one is used.", false) : nil
  }

  var body: some View {
    let label = variable.name.isEmpty ? "\(number)" : variable.name
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      VariableLayout {
        WebDraftInput("VARIABLE_NAME", value: variable.name, size: .sm, mono: true) { set(\.name, SettingsPatch.trimmed($0)) }
          .focused($naming).disabled(variable.stored)
          .accessibilityLabel("Environment variable name \(number)")
          .onAppear { if startsFocused { naming = true } }
        value
        HStack(spacing: Zoom.px(6)) {
          lock(label).opacity(variable.secret == nil ? 1 : 0).allowsHitTesting(variable.secret == nil)
          SettingsIconButton(icon: .x, label: "Remove environment variable \(label)", tooltip: "Remove variable", destructive: true, action: remove)
        }
      }
      if let hint {
        Text(hint.text).textStyle(.xs2).foregroundStyle(hint.problem ? Theme.destructive : Theme.mutedForeground)
      }
    }
  }

  @ViewBuilder private var value: some View {
    if variable.sensitive {
      SecretSourceField(
        model: model, title: "Environment variable value \(number)", placeholder: "value", configured: variable.stored,
        secret: variable.secret, mono: true, clearable: false,
        commit: { text in
          var next = variable
          (next.value, next.redacted, next.secret) = (text, false, nil)
          update(next)
        },
        commitSecret: { secret in
          var next = variable
          (next.value, next.redacted, next.secret) = ("", nil, secret)
          update(next)
        })
    } else {
      WebDraftInput("value", value: variable.value, size: .sm, mono: true) { set(\.value, $0) }
        .accessibilityLabel("Environment variable value \(number)")
    }
  }

  private func lock(_ label: String) -> some View {
    WebButton(icon: variable.sensitive ? .lock : .lockOpen, label: "Mark environment variable \(label) as sensitive", variant: .ghostMuted, size: .iconSm, iconSize: 14) {
      var next = variable
      next.sensitive.toggle()
      if !next.sensitive || next.redacted != nil { next.redacted = false }
      update(next)
    }
    .disabled(variable.stored)
    .webTooltip(
      variable.stored ? "Saved as a secret. Enter a new value to make it plain text."
        : variable.sensitive ? "Secret. Click to make it plain text that stays visible."
        : "Plain text. Click to make it a secret that is hidden once saved.")
  }

  private func set(_ path: WritableKeyPath<ProviderEnvironmentEditor.Variable, String>, _ text: String) {
    var next = variable
    next[keyPath: path] = text
    update(next)
  }
}

/// The name takes two fifths of the row, the value the rest.
private struct VariableLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? Zoom.px(512)
    return CGSize(width: width, height: widths(width, subviews).enumerated().map { subviews[$0].sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    for (index, width) in widths(bounds.width, subviews).enumerated() {
      subviews[index].place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: nil))
      x += width + Zoom.px(6)
    }
  }

  private func widths(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
    let (name, actions) = (width * 0.4, subviews[2].sizeThatFits(.unspecified).width)
    return [name, max(0, width - name - actions - Zoom.px(12)), actions]
  }
}

/// The key used in place of signing in (`ProviderSignInKeyRow`): an environment variable with a row of its own.
struct ProviderSignInKeyRow: View {
  let model: AppModel
  let key: ProviderDefinition.SignInKey
  let environment: [JSON]
  let onChange: ([JSON]) async -> Bool
  let onClose: () -> Void
  @State private var save = SaveFeedback()

  var body: some View {
    let variable = environment.first { $0["name"]?.string == key.name }
    SettingsRow(key.label, description: key.description) {
      SecretSourceField(
        model: model, title: key.label, placeholder: key.placeholder, configured: variable?["valueRedacted"]?.bool == true,
        secret: variable?["secret"], clearable: variable != nil, startsFocused: variable == nil,
        commit: { value in
          let trimmed = SettingsPatch.trimmed(value)
          await set(trimmed.isEmpty ? nil : ProviderEnvironment.variable(key.name, value: trimmed, sensitive: true))
          if trimmed.isEmpty { onClose() }
        },
        commitSecret: { await set(ProviderEnvironment.variable(key.name, secret: $0)) })
      if variable == nil { WebButton("Cancel", variant: .ghost, size: .sm, action: onClose) }
    }
    .saveMark(save).wideControl()
  }

  private func set(_ variable: JSON?) async {
    await save.track { await onChange(ProviderEnvironment.setting(environment, key.name, to: variable)) }
  }
}
