import SwiftUI
import T3Core

/// One configured secret provider (secretRequest.ts `configuredSecretSources`).
struct SecretSource: Identifiable {
  let id: String
  let label: String
  static let placeholder = "op://vault/item/field"

  /// Sources a setting can pick. A saved reference whose provider is gone keeps its own entry.
  @MainActor static func available(_ model: AppModel, saved: JSON? = nil) -> [SecretSource] {
    var sources: [SecretSource] = []
    if model.config["featureFlags"]?["secretProviders"]?.bool == true, model.config["secretReferences"]?.bool == true {
      sources = (model.serverSettings["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { id, provider in
        guard provider["kind"]?.string == "one_password", provider["config"]?["account"]?.string != nil else { return nil }
        return SecretSource(id: id, label: provider["label"]?.string ?? id)
      }
    }
    if let id = saved?["provider"]?.string, !sources.contains(where: { $0.id == id }) {
      sources.append(SecretSource(id: id, label: id))
    }
    return sources
  }
}

/// A secret typed in here, or read from a secret provider when one is
/// configured (SecretSourceInput.tsx). A saved value never comes back, so the
/// field stays empty and shows that one is configured.
struct SecretSourceField: View {
  let model: AppModel
  let title: String
  var placeholder = ""
  let configured: Bool
  /// The saved `{provider, reference}`, if that is what the setting holds.
  var secret: JSON?
  var mono = false
  /// Offers the clear button; rows with their own remove button leave it out.
  var clearable = true
  /// An empty string removes the value.
  let commit: (String) async -> Void
  let commitSecret: (JSON) async -> Void
  @State private var pendingProvider: String?
  @State private var rejected = false
  @State private var check: (reference: JSON, text: String, failed: Bool)?

  var body: some View {
    let sources = SecretSource.available(model, saved: secret)
    let provider = pendingProvider ?? secret?["provider"]?.string
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if !sources.isEmpty {
          Picker("\(title) source", selection: Binding(get: { provider ?? "" }, set: choose)) {
            Text("Value").tag("")
            ForEach(sources) { Text($0.label).tag($0.id) }
          }
          .settingsPicker()
        }
        if let provider {
          let saved = secret?["provider"]?.string == provider ? secret : nil
          SettingsTextField(
            value: saved?["reference"]?.string ?? "", placeholder: SecretSource.placeholder, width: nil, mono: true
          ) { await commitReference($0, provider: provider) }
          if let saved, pendingProvider == nil { checkButton(saved) }
        } else {
          SettingsTextField(
            value: "", placeholder: configured ? "••••••••" : placeholder, width: nil, mono: mono, secure: true, commit: commit)
        }
        if clearable, configured || secret != nil {
          SettingsIconButton(icon: "xmark", label: "Clear \(title)", destructive: true) { Task { await commit("") } }
        }
      }
      if rejected {
        Text("Use a 1Password reference like op://vault/item/field.").font(Theme.Text.xs).foregroundStyle(Theme.error)
      }
      if let check, check.reference == secret {
        Text(check.text).font(Theme.Text.xs).foregroundStyle(check.failed ? Theme.error : Theme.mutedForeground)
      }
    }
  }

  private func choose(_ next: String) {
    rejected = false
    guard !next.isEmpty else {
      pendingProvider = nil
      if secret != nil { Task { await commit("") } }
      return
    }
    // A provider picked here applies once a reference for it is committed.
    pendingProvider = next == secret?["provider"]?.string ? nil : next
  }

  private func commitReference(_ text: String, provider: String) async {
    let reference = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if reference.isEmpty {
      rejected = false
      if pendingProvider == nil, secret != nil { await commit("") }
      return
    }
    rejected = !SettingsPatch.isOnePasswordReference(reference)
    guard !rejected else { return }
    await commitSecret(["provider": .string(provider), "reference": .string(reference)])
    pendingProvider = nil
  }

  @ViewBuilder private func checkButton(_ saved: JSON) -> some View {
    if model.capabilities["secretSourceCheck"]?.bool == true {
      SettingsIconButton(icon: "checkmark.shield", label: "Check that the secret resolves") {
        Task {
          do {
            let result = try await model.setupCall("server.checkSecretSource", ["source": saved])
            let failed = result["_tag"]?.string != "Resolved"
            check = (saved, failed ? result["detail"]?.string ?? "The secret did not resolve." : "Secret resolved", failed)
          } catch {
            check = (saved, "Could not reach the server", true)
          }
        }
      }
    }
  }
}

/// Settings → Providers → "Secret providers" (SecretsSettings.tsx): 1Password
/// accounts that provider variables can read from.
struct SecretProvidersSection: View {
  let model: AppModel
  @State private var editing: Draft?
  @State private var removing: (id: String, label: String)?

  private struct Draft: Identifiable {
    var id: String?
    var name = ""
    var account = ""
    var identity: String { id ?? "new" }
  }

  var body: some View {
    let providers = (model.serverSettings["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }
    if model.config["secretProviderSettings"]?.bool == true {
      SettingsSection("Secret providers") {
        SettingsGhostButton(icon: "plus", action: { editing = Draft() }) { Text("Add provider") }
      } content: {
        if providers.isEmpty {
          SettingsRow(
            "No secret providers configured.",
            description: "Add a 1Password account, then pick it as the source of a provider variable.")
        }
        ForEach(providers, id: \.key) { id, provider in
          let account = provider["kind"]?.string == "one_password" ? provider["config"]?["account"]?.string : nil
          let label = provider["label"]?.string ?? id
          SettingsRow(label, status: {
            if let account {
              HStack(spacing: 4) {
                Text("1Password ·")
                RedactedEmail(value: account)
              }
            } else {
              Text("Unsupported provider (\(provider["kind"]?.string ?? "unknown"))")
            }
          }) {
            if let account {
              Button("Edit") { editing = Draft(id: id, name: label, account: account) }.buttonStyle(.borderless).controlSize(.small)
            }
            Button("Remove") { removing = (id, label) }.buttonStyle(.borderless).controlSize(.small)
          }
        }
      }
      .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
        if let draft = editing {
          SecretProviderSheet(model: model, id: draft.id, name: draft.name, account: draft.account) { editing = nil }
        }
      }
      .alert(
        "Remove \(removing?.label ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { item in
        Button("Cancel", role: .cancel) {}
        Button("Remove provider", role: .destructive) {
          Task { await model.updateSettings(SettingsPatch.set("secretProviders", [item.id: .null])) }
        }
      } message: { item in
        Text("Settings that read from \(item.label) will be unset. The secrets themselves are untouched.")
      }
    }
  }
}

private struct SecretProviderSheet: View {
  let model: AppModel
  let id: String?
  @State var name: String
  @State var account: String
  let done: () -> Void
  @State private var error: String?

  init(model: AppModel, id: String?, name: String, account: String, done: @escaping () -> Void) {
    self.model = model
    self.id = id
    _name = State(initialValue: name)
    _account = State(initialValue: account)
    self.done = done
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(id == nil ? "Add 1Password account" : "Edit 1Password account").font(.headline)
      VStack(alignment: .leading, spacing: 6) {
        Text("Name").font(Theme.Text.sm.weight(.medium))
        TextField("", text: $name, prompt: Text("e.g. Work")).textFieldStyle(.roundedBorder)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("1Password account").font(Theme.Text.sm.weight(.medium))
        TextField("", text: $account, prompt: Text("my.1password.com")).textFieldStyle(.roundedBorder)
        Text("Its shorthand, sign-in address or ID, as `op account list` shows it on \(model.label).")
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      HStack {
        Spacer()
        Button("Cancel", action: done).keyboardShortcut(.cancelAction)
        Button(id == nil ? "Add" : "Save") { Task { await save() } }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 420)
  }

  private func save() async {
    let taken = Set((model.serverSettings["secretProviders"]?.object ?? [:]).keys)
    switch SettingsPatch.secretProvider(id: id, name: name, account: account, taken: taken) {
    case .failure(let problem): error = problem.message
    case .success(let payload):
      if await model.updateSettings(payload) { done() } else { error = model.actionError }
    }
  }
}
