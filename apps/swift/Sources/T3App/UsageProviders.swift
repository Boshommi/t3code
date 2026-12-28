import SwiftUI
import T3Core

/// "Usage providers" on the Providers page (UsageProviderSettings.tsx): hubs and endpoints that report limits.
struct UsageProvidersSection: View {
  let model: AppModel
  let readOnly: Bool
  @State private var editing: Editing?

  struct Editing: Identifiable {
    let kind: String
    var id: String?
    var source: JSON?
  }

  var body: some View {
    let sources = model.serverSettings["usageLimitSources"]?.object ?? [:]
    let readings = model.config["usageLimits"]?["sources"]?.array
    SettingsSection("Usage providers", description: "Other places to read subscription limits from. They show in Usage → Limits.") {
      if !readOnly {
        WebMenu(align: .end) {
          WebMenuItem("CLIProxyAPI hub", icon: .server, description: "Limits of every account a hub pools") { editing = Editing(kind: "cliproxy") }
          WebMenuItem("HTTP quota source", icon: .globe, description: "Limits your own endpoint reports as JSON") { editing = Editing(kind: "http") }
        } label: {
          WebButtonLabel(title: "Add source", icon: .plus, variant: .outline, size: .xs)
        }
        .buttonStyle(.web(.outline, size: .xs))
      }
    } content: {
      if sources.isEmpty { SettingsRow("No usage sources yet") }
      ForEach(sources.sorted { $0.key < $1.key }, id: \.key) { id, source in
        let (kind, url) = (source["kind"]?.string ?? "cliproxy", source["url"]?.string ?? "")
        let name = UsageSource.name(label: source["label"]?.string, url: url)
        let on = source["enabled"]?.bool != false
        SettingsItemRow(
          name: name, problem: on ? readings?.first { $0["id"]?.string == id }?["error"]?.string : nil,
          isOn: Binding(get: { on }, set: { on in Task { await model.saveSettings(SettingsPatch.usageLimitSource(id: id, source.setting("enabled", .bool(on)))) } }),
          readOnly: readOnly
        ) {
          WebMenuItem("Edit") { editing = Editing(kind: kind, id: id, source: source) }
          WebMenuItem("Remove", role: .destructive) {
            removeSettingsItem(
              model, name, "Its limits no longer show in Usage. Any key stored on \(model.label) is deleted.", SettingsPatch.removeUsageLimitSource(id))
          }
        } mark: {
          Icon(kind == "http" ? .globe : .server)
        } detail: {
          Text("\(UsageSource.kindLabel(kind)) · \(url)")
        }
      }
    }
    .webDialog(item: $editing, width: 448) { UsageSourceDialog(model: model, target: $0) }
  }
}

/// `RemoveSettingsItemDialog`.
@MainActor func removeSettingsItem(_ model: AppModel, _ name: String, _ consequence: String, _ patch: JSON) {
  Task {
    guard await WebConfirm.ask("Remove \(name)?\n\(consequence)", variant: .destructive, confirm: "Remove") else { return }
    if await model.saveSettings(patch) { WebToasts.show(.success, "Removed \(name)") }
  }
}

/// Ends the field being edited, so that one that saves on blur hands over its text before a dialog reads it.
@MainActor func commitEditing() async {
  NSApp.keyWindow?.makeFirstResponder(nil)
  await Task.yield()
}

/// AddUsageLimitSourceDialog.tsx. The key is sent once and kept in the server's secret storage; settings carry only a
/// redaction marker for it afterwards.
private struct UsageSourceDialog: View {
  let model: AppModel
  let target: UsageProvidersSection.Editing
  @Environment(\.webDismiss) private var dismiss
  @State private var label: String
  @State private var url: String
  @State private var key: JSON
  @State private var attempted = false
  @State private var saving = false

  init(model: AppModel, target: UsageProvidersSection.Editing) {
    (self.model, self.target) = (model, target)
    _label = State(initialValue: target.source?["label"]?.string ?? "")
    _url = State(initialValue: target.source?["url"]?.string ?? "")
    let saved = target.source?["managementKey"]
    _key = State(initialValue: saved?["reference"] == nil ? "" : saved ?? "")
  }

  private var sources: [String: JSON] { model.serverSettings["usageLimitSources"]?.object ?? [:] }
  /// The live entry: another client can change or remove it while this is open.
  private var current: JSON? { target.id.flatMap { sources[$0] } }
  private var address: String { SettingsPatch.trimmed(url) }
  private var secret: SecretForURL { .init(savedURL: current?["url"]?.string, saved: current?["managementKey"], url: address, entered: key) }
  private var urlProblem: String? {
    UsageSource.urlProblem(address) ?? UsageSource.duplicate(url: address, kind: target.kind, sources: sources, except: target.id)
  }
  private var keyProblem: String? { UsageSource.keyProblem(kind: target.kind, secret) }

  var body: some View {
    let http = target.kind == "http"
    let removed = target.id != nil && !saving && current == nil
    let title = target.source.map { "Edit \(UsageSource.name(label: $0["label"]?.string, url: $0["url"]?.string ?? ""))" }
      ?? (http ? "Add an HTTP quota source" : "Add a CLIProxyAPI hub")
    WebDialog(
      title,
      description: http ? "Shows the limits an endpoint reports. \(model.label) reads it and stores the token."
        : "Shows the limits of every Codex, Claude, and Grok account the hub pools. \(model.label) reads it and stores the key.",
      footerStyle: .bare
    ) {
      Group {
        WebFormField(title: http ? "Endpoint URL" : "Hub URL", problem: attempted ? urlProblem : nil) {
          WebInput(http ? "https://example.com/quota.json" : "https://hub.example.ts.net:8318", text: $url, invalid: attempted && urlProblem != nil)
            .onSubmit(save).webAutoFocus()
        }
        WebFormField(
          title: http ? "Bearer token (optional)" : "Management key", problem: attempted ? keyProblem : nil,
          note: secret.leftBehind && key.string == "" ? UsageSource.keyNote(target.kind) : nil
        ) {
          SecretSourceField(
            model: model, title: http ? "Bearer token (optional)" : "Management key", configured: secret.stored || key.string?.isEmpty == false,
            secret: key["reference"] == nil ? nil : key, size: .default, clearable: false, commit: { key = .string(SettingsPatch.trimmed($0)) },
            commitSecret: { key = $0 })
        }
        WebFormField(title: "Name (optional)") {
          WebInput(UsageSource.urlProblem(address) == nil ? UsageSource.name(label: nil, url: address) : "If empty, uses the host name", text: $label)
            .onSubmit(save)
        }
        if removed { FieldProblem("This usage source no longer exists.") }
      }
      .disabled(saving)
    } footer: {
      WebDialogClose(variant: .ghost)
      WebButton(target.id == nil ? saving ? "Adding" : "Add source" : saving ? "Saving" : "Save", loading: saving, action: save)
        .disabled(saving || removed)
    }
  }

  private func save() {
    Task {
      await commitEditing()
      attempted = true
      guard !saving, target.id == nil || current != nil, urlProblem == nil, keyProblem == nil else { return }
      let source = UsageSource.config(
        kind: target.kind, label: label, url: address, key: secret.value, enabled: current?["enabled"]?.bool ?? true)
      saving = true
      let id = target.id ?? UsageSource.id(url: address, kind: target.kind, sources: sources)
      let saved = await model.saveSettings(SettingsPatch.usageLimitSource(id: id, source))
      saving = false
      guard saved else { return }
      dismiss()
      let name = UsageSource.name(label: label, url: address)
      WebToasts.show(.success, target.id == nil ? "Added \(name)" : "Saved \(name)", description: target.id == nil ? "Its limits show in Usage → Limits." : nil)
    }
  }
}
