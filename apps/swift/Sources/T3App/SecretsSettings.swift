import SwiftUI
import T3Core

/// Settings → Secrets (SecretsSettings.tsx): the 1Password accounts the environment's settings can read from.
struct SecretsSettingsView: View {
  let scope: SettingsScope
  @State private var editing: SecretProviderDialog.Target?

  private var model: AppModel { scope.model }

  var body: some View {
    let project = scope.project != nil
    let editable = !project && SessionAccess.shared.allows("providers:manage", on: model) && SessionAccess.shared.allows("settings:write", on: model)
    let supported = model.config["secretProviderSettings"]?.bool == true
    let providers = (model.serverSettings["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }
    SettingsSection("Secret providers") {
      if model.phase == .live, supported, editable {
        WebButton("Add provider", icon: .plus, variant: .outline, size: .xs) { editing = .init(id: nil, config: .null) }
      }
    } content: {
      if model.phase != .live {
        notice("Connect an environment to manage the secret providers its provider variables read from.")
      } else if model.config.isNull {
        SettingsLoadingNotice().padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      } else if !supported {
        notice("Update T3 Code on \(scope.state.label(model)) to manage its secret providers.")
      } else {
        if project {
          Text("Environment-wide setting. Select All projects to change it.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        }
        if providers.isEmpty {
          SettingsRow(
            "No secret providers configured.", description: "Add a 1Password account, then pick it as the source of a provider variable.")
        }
        ForEach(providers, id: \.key) { id, config in row(id, config, editable) }
      }
    }
    .settingsTarget("Secret providers")
    .webDialog(item: $editing, width: 448) { SecretProviderDialog(model: model, environment: scope.state.label(model), target: $0) }
    .onAppear { if Debug.settingsSheet("secret-provider") { editing = .init(id: nil, config: .null) } }
  }

  private func notice(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private func row(_ id: String, _ config: JSON, _ editable: Bool) -> some View {
    let label = config["label"]?.string ?? id
    // Unknown kinds are shown but only removed.
    let account = config["kind"]?.string == "one_password" ? config["config"]?["account"]?.string : nil
    return HStack(spacing: Zoom.px(32)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(8)) {
          if account != nil { BrandIcon(.onePassword, size: 18).foregroundStyle(Theme.foreground.opacity(0.8)) }
          Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        }
        .frame(minHeight: Zoom.px(20))
        HStack(spacing: Zoom.px(4)) {
          if let account {
            Text("1Password ·")
            RedactedText(account, noun: "account")
          } else {
            Text("Unsupported provider (\(config["kind"]?.string ?? ""))")
          }
        }
        .textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if editable {
        HStack(spacing: Zoom.px(4)) {
          if account != nil { WebButton("Edit", variant: .ghost, size: .xs) { editing = .init(id: id, config: config) } }
          WebButton("Remove", variant: .ghost, size: .xs) { Task { await remove(id, label) } }
        }
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private func remove(_ id: String, _ label: String) async {
    let uses = SecretProviderUses.list(model.serverSettings, provider: id)
    let consequence =
      uses.isEmpty
      ? "Nothing reads from \(label). The secrets themselves are untouched."
      : "These read from \(label) and will be unset. The secrets themselves are untouched.\n\n" + uses.map { "• \($0)" }.joined(separator: "\n")
    guard await WebConfirm.ask("Remove \(label)?\n\(consequence)", variant: .destructive, confirm: "Remove provider") else { return }
    await model.saveSettings(SettingsPatch.set("secretProviders", [id: .null]))
  }
}

/// SecretProviderDialog.tsx.
struct SecretProviderDialog: View {
  struct Target {
    let id: String?
    let config: JSON
  }

  let model: AppModel
  let environment: String
  let target: Target
  @Environment(\.webDismiss) private var dismiss
  @State private var name: String
  @State private var account: String
  @State private var submitted = false
  @FocusState private var focused: Bool

  init(model: AppModel, environment: String, target: Target) {
    (self.model, self.environment, self.target) = (model, environment, target)
    _name = State(initialValue: target.config["label"]?.string ?? "")
    _account = State(initialValue: target.config["config"]?["account"]?.string ?? "")
  }

  var body: some View {
    let result = SettingsPatch.secretProvider(
      id: target.id, name: name, account: account, taken: Set((model.serverSettings["secretProviders"]?.object ?? [:]).keys))
    let problems: SecretProviderProblems? = if submitted, case .failure(let problems) = result { problems } else { nil }
    WebDialog(
      target.id == nil ? "Add a 1Password provider" : "Edit \(target.config["label"]?.string ?? "")",
      description:
        "Provider variables on \(environment) can read values from it by name. Values are read with the op CLI on that server when a provider starts.",
      footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        WebFormField(title: "Name", problem: problems?.name) {
          WebInput("Personal", text: $name, invalid: problems?.name != nil).focused($focused)
        }
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          WebFormField(title: "Account", problem: problems?.account) {
            WebInput("my.1password.com", text: $account, invalid: problems?.account != nil)
          }
          Text("The account shorthand, sign-in address without https://, or ID that op account list shows.")
            .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
      .onSubmit { save(result) }
      .onAppear { focused = true }
    } footer: {
      WebDialogClose("Cancel")
      WebButton(target.id == nil ? "Add provider" : "Save changes") { save(result) }.disabled(problems != nil)
    }
  }

  private func save(_ result: Result<JSON, SecretProviderProblems>) {
    submitted = true
    guard case .success(let patch) = result else { return }
    Task { await model.saveSettings(patch) }
    dismiss()
  }
}
