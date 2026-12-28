import SwiftUI
import T3Core

/// One configured secret provider (secretRequest.ts `configuredSecretSources`).
struct SecretSource: Identifiable {
  let id: String
  let label: String
  static let placeholder = "op://vault/item/field"

  /// Sources a setting can pick.
  @MainActor static func available(_ model: AppModel) -> [SecretSource] {
    guard model.config["featureFlags"]?["secretProviders"]?.bool == true, model.config["secretReferences"]?.bool == true else { return [] }
    return (model.serverSettings["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { id, provider in
      guard provider["kind"]?.string == "one_password", provider["config"]?["account"]?.string != nil else { return nil }
      return SecretSource(id: id, label: provider["label"]?.string ?? id)
    }
  }
}

/// What a dialog's secret field holds until the dialog saves.
enum SecretDraft: Equatable {
  case saved, cleared, new(JSON)
  /// A reference that can't be saved yet.
  case invalid
}

/// A secret typed in here, or read from a secret provider when one is configured (SecretSourceInput.tsx). A saved
/// value never comes back, so the field stays empty and shows that one is stored.
struct SecretSourceField: View {
  let model: AppModel
  let title: String
  var placeholder = ""
  let configured: Bool
  /// The saved `{provider, reference}`, if that is what the setting holds.
  var secret: JSON?
  var size = WebInputSize.sm
  var mono = false
  /// Offers the clear button; rows with their own remove button leave it out.
  var clearable = true
  var startsFocused = false
  /// An empty string removes the value.
  let commit: (String) async -> Void
  let commitSecret: (JSON) async -> Void
  /// Set by `init(draft:)`: every edit goes here at once, and nothing is committed.
  private var live: ((SecretDraft) -> Void)?
  @State private var pendingProvider: String?
  @State private var rejected: String?
  @State private var draft = ""
  @State private var committing = false
  @FocusState private var focused: Bool

  init(
    model: AppModel, title: String, placeholder: String = "", configured: Bool, secret: JSON? = nil, size: WebInputSize = .sm,
    mono: Bool = false, clearable: Bool = true, startsFocused: Bool = false, commit: @escaping (String) async -> Void,
    commitSecret: @escaping (JSON) async -> Void
  ) {
    (self.model, self.title, self.placeholder, self.configured, self.secret) = (model, title, placeholder, configured, secret)
    (self.size, self.mono, self.clearable, self.startsFocused) = (size, mono, clearable, startsFocused)
    (self.commit, self.commitSecret) = (commit, commitSecret)
  }

  /// For a dialog that saves everything at once. `saved` is the stored value: a reference, or text that arrives redacted.
  init(model: AppModel, title: String, placeholder: String = "", saved: JSON?, draft: Binding<SecretDraft>) {
    let kept = draft.wrappedValue == .saved
    self.init(
      model: model, title: title, placeholder: placeholder, configured: kept && saved?.string?.isEmpty == false,
      secret: kept && saved?.object != nil ? saved : nil, size: .default, commit: { _ in }, commitSecret: { _ in })
    let literal = saved?.string?.isEmpty == false
    live = { next in draft.wrappedValue = next == .saved && !literal ? .cleared : next }
  }

  var body: some View {
    let sources = SecretSource.available(model)
    let provider = pendingProvider ?? secret?["provider"]?.string
    HStack(alignment: .top, spacing: Zoom.px(8)) {
      HStack(alignment: .top, spacing: Zoom.px(6)) {
        if !sources.isEmpty || provider != nil { source(provider, sources) }
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          if let provider {
            let saved = secret?["provider"]?.string == provider ? secret : nil
            if live != nil {
              WebInput(SecretSource.placeholder, text: Binding { rejected ?? saved?["reference"]?.string ?? "" } set: { type($0, provider) }, size: size, mono: true)
                .accessibilityLabel("\(title) reference")
            } else {
              HStack(spacing: Zoom.px(6)) {
                WebDraftInput(SecretSource.placeholder, value: rejected ?? saved?["reference"]?.string ?? "", size: size, mono: true) { text in
                  Task { await commitReference(text, provider: provider) }
                }
                .accessibilityLabel("\(title) reference")
                if let saved, pendingProvider == nil, rejected == nil { SecretCheckButton(model: model, secret: saved, label: "Check \(title)") }
              }
            }
          } else {
            WebInput(configured ? "Saved, type to replace" : placeholder.isEmpty ? "Not set" : placeholder, text: typed, size: size, mono: mono, secure: true)
              .focused($focused).accessibilityLabel(title)
              .onSubmit(save)
              .onChange(of: focused) { if !focused { save() } }
              .onDisappear(perform: save)
              .onAppear { if startsFocused { focused = true } }
          }
          if let rejected, !rejected.isEmpty, !SettingsPatch.isOnePasswordReference(SettingsPatch.trimmed(rejected)) {
            Text("Use a 1Password reference like op://vault/item/field.").textStyle(.xs2).foregroundStyle(Theme.destructive)
          }
        }
        .frame(maxWidth: .infinity)
      }
      if clearable, configured || secret != nil || live != nil && (!draft.isEmpty || pendingProvider != nil) {
        SettingsIconButton(icon: .x, label: "Clear \(title)") {
          guard let live else {
            Task { await commit("") }
            return
          }
          (draft, rejected, pendingProvider) = ("", nil, nil)
          live(.cleared)
        }
      }
    }
  }

  private var typed: Binding<String> {
    Binding { draft } set: {
      guard $0 != draft else { return }
      draft = $0
      live?($0.isEmpty ? .saved : .new(.string($0)))
    }
  }

  private func source(_ provider: String?, _ sources: [SecretSource]) -> some View {
    let known = provider == nil || sources.contains { $0.id == provider }
    let label = provider.map { id in sources.first { $0.id == id }?.label ?? id }
    return WebMenu(align: .start) {
      WebMenuItem("Value", icon: .type) { choose(nil) }
      for source in sources { WebMenuItem(source.label) { choose(source.id) }.image { BrandIcon(.onePassword, size: 14) } }
      if !known, let provider { WebMenuItem(provider, icon: .keyRound) { choose(provider) } }
    } label: {
      if provider == nil { Icon(.type, size: 14) } else if known { BrandIcon(.onePassword, size: 14) } else { Icon(.keyRound, size: 14) }
    }
    .buttonStyle(WebSelectTriggerStyle(size: .sm, minWidth: 0))
    .fixedSize()
    .accessibilityLabel("\(title) source")
    .webTooltip(label.map { "Read from \($0). Click to change." } ?? "Typed in here. Click to read it from a secret provider.")
  }

  private func save() {
    guard live == nil, !draft.isEmpty, !committing else { return }
    let text = draft
    committing = true
    Task {
      await commit(text)
      (draft, committing) = ("", false)
    }
  }

  private func choose(_ next: String?) {
    rejected = nil
    if let live {
      (draft, pendingProvider) = ("", next)
      return live(next == nil ? .cleared : .invalid)
    }
    guard let next else {
      pendingProvider = nil
      if secret != nil { Task { await commit("") } }
      return
    }
    // A provider picked here applies once a reference for it is committed.
    pendingProvider = next == secret?["provider"]?.string ? nil : next
  }

  private func type(_ text: String, _ provider: String) {
    (rejected, pendingProvider) = (text, provider)
    let reference = SettingsPatch.trimmed(text)
    live?(SettingsPatch.isOnePasswordReference(reference) ? .new(["provider": .string(provider), "reference": .string(reference)]) : .invalid)
  }

  private func commitReference(_ text: String, provider: String) async {
    let reference = SettingsPatch.trimmed(text)
    rejected = nil
    if reference.isEmpty {
      if pendingProvider == nil, secret != nil { await commit("") }
      return
    }
    guard SettingsPatch.isOnePasswordReference(reference) else { return rejected = text }
    await commitSecret(["provider": .string(provider), "reference": .string(reference)])
    pendingProvider = nil
  }
}

/// `SecretCheckButton`: asks the server to resolve the saved reference.
private struct SecretCheckButton: View {
  let model: AppModel
  let secret: JSON
  let label: String
  @State private var check: (secret: JSON, state: State)?

  private enum State: Equatable { case checking, resolved, failed(String) }

  var body: some View {
    if model.capabilities["secretSourceCheck"]?.bool == true {
      let allowed = SessionAccess.shared.allows("settings:write", on: model)
      let state = check?.secret == secret ? check?.state : nil
      Button { Task { await run() } } label: {
        switch state {
        case nil: Icon(.refreshCw)
        case .checking: WebSpinner(size: 12)
        case .resolved: Icon(.check).foregroundStyle(Theme.successForeground)
        case .failed: Icon(.triangleAlert).foregroundStyle(Theme.destructive)
        }
      }
      .buttonStyle(.web(.ghostMuted, size: .iconMicro))
      .disabled(!allowed || state == .checking)
      .accessibilityLabel(label)
      .webTooltip(tooltip(state, allowed))
    }
  }

  private func tooltip(_ state: State?, _ allowed: Bool) -> String {
    guard allowed else { return "You cannot check secrets on this environment" }
    return switch state {
    case nil: "Check that the secret resolves"
    case .checking: "Checking the secret"
    case .resolved: "Secret resolved"
    case .failed(let detail): detail
    }
  }

  private func run() async {
    let asked = secret
    check = (asked, .checking)
    do {
      let result = try await model.setupCall("server.checkSecretSource", ["source": asked])
      check = (asked, result["_tag"]?.string == "Resolved" ? .resolved : .failed(result["detail"]?.string ?? "The secret did not resolve."))
    } catch {
      check = (asked, .failed("Could not reach the server"))
    }
  }
}
