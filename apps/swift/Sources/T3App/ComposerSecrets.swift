import SwiftUI
import T3Core
import T3Net

/// A key kept out of the draft until it is saved or the user insists.
/// Its value never enters the prompt, its undo history or a saved prompt.
struct PastedKey: Identifiable, Equatable {
  let id = UUID()
  let value: String
  var name: String
  /// The whole pasted line, for "Paste as Is".
  let original: String
}

extension AppModel {
  /// Older servers keep no key files, so a paste stays a paste there.
  var storesPastedKeys: Bool { config["pastedSecretFiles"]?.bool == true && allows("orchestration:operate") }

  /// `secrets.storePasted`: the file on the server that holds the key for a day.
  func storeSecret(_ value: String, threadId: String) async throws -> String {
    guard let connection = viewConnection else { throw RpcError.closed("Not connected") }
    let result = try await connection.call(
      "secrets.storePasted", payload: ComposerPayloads.storeSecret(threadId: threadId, value: value))
    guard let file = result["file"]?.string else { throw RpcError.failure(result) }
    return file
  }
}

/// ChatComposer's pasted-key review: name, reveal, secure, or paste as is.
struct PastedKeysView: View {
  @Binding var keys: [PastedKey]
  /// Names the message already refers to.
  let taken: [String]
  let secure: ([PastedKey]) async -> Bool
  let pasteAsIs: (PastedKey) -> Void
  @State private var revealed: Set<UUID> = []
  @State private var confirming: PastedKey?
  @State private var saving = false
  @State private var failed = false

  private func problem(_ key: PastedKey) -> String? {
    switch PastedSecret.problem(name: key.name, taken: taken + keys.filter { $0.id != key.id }.map(\.name)) {
    case .invalid: "Use letters, digits and underscores, starting with a letter or underscore."
    case .taken: "This message already has a key with that name."
    case nil: nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      ForEach($keys) { $key in
        HStack(spacing: Zoom.px(8)) {
          Image(systemName: "key").foregroundStyle(Theme.warning)
          TextField("Name", text: $key.name).textFieldStyle(.roundedBorder).frame(width: Zoom.px(200))
            .accessibilityLabel("Key name")
          Text(revealed.contains(key.id) ? key.value : "••••" + key.value.suffix(4))
            .font(Theme.Text.mono).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.mutedForeground)
          Button { if revealed.remove(key.id) == nil { revealed.insert(key.id) } } label: {
            Image(systemName: revealed.contains(key.id) ? "eye.slash" : "eye")
          }
          .help(revealed.contains(key.id) ? "Hide key" : "Show key")
          .accessibilityLabel(revealed.contains(key.id) ? "Hide key" : "Show key")
          Spacer(minLength: 0)
          Button("Paste as Is…") { confirming = key }
          Button { keys.removeAll { $0.id == key.id } } label: { Image(systemName: "xmark") }
            .help("Remove").accessibilityLabel("Remove \(key.name)")
        }
        if let problem = problem(key) { Text(problem).foregroundStyle(Theme.error) }
      }
      HStack(spacing: Zoom.px(8)) {
        Button(keys.count == 1 ? "Secure Key" : "Secure All (\(keys.count))") {
          saving = true
          Task {
            failed = !(await secure(keys))
            saving = false
          }
        }
        .buttonStyle(.borderedProminent).controlSize(.small)
        .disabled(saving || keys.contains { problem($0) != nil })
        Text(
          failed
            ? "Could not secure all keys. Try again."
            : "Kept out of chat, in a private file this agent's commands can read for 24 hours."
        )
        .foregroundStyle(failed ? Theme.error : Theme.mutedForeground)
      }
    }
    .buttonStyle(.borderless)
    .font(Theme.Text.xs)
    .confirmationDialog("Paste this key as is?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
      Button("Paste as Is", role: .destructive) { if let confirming { pasteAsIs(confirming) } }
    } message: {
      Text("The full key will appear in your draft and chat history if you send it.")
    }
  }
}

/// AddSecretDialog.tsx: a key typed or pasted into a field that is not the prompt.
struct AddSecretSheet: View {
  let taken: [String]
  /// Answers an error, or nil once the key is saved and in the message.
  let add: (_ name: String, _ value: String) async -> String?
  @Environment(\.dismiss) private var dismiss
  @State private var value = ""
  @State private var name = ""
  @State private var error: String?
  @State private var saving = false

  private var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var guess: String { PastedSecret.uniqueName(PastedSecret.detect(trimmed)?.name ?? "API_KEY", taken: Set(taken)) }
  private var effectiveName: String { name.isEmpty ? guess : name }

  private var problem: String? {
    if trimmed.utf16.count > 4096 { return "This is too long to save as a secret." }
    switch PastedSecret.problem(name: effectiveName, taken: taken) {
    case .invalid: return "Use letters, digits and underscores, starting with a letter or underscore."
    case .taken: return "This message already has a key with that name."
    case nil: return nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("Add a Secret").font(.ui(.headline))
      Form {
        SecureField("Value", text: $value)
        TextField("Name", text: $name, prompt: Text(guess))
      }
      Text("Kept out of chat, in a private file this agent's commands can read for 24 hours.")
        .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      if let shown = error ?? problem { Text(shown).font(Theme.Text.xs).foregroundStyle(Theme.error) }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Add to Message") {
          saving = true
          let key = PastedSecret.detect(trimmed)?.value ?? trimmed
          Task {
            error = await add(effectiveName, key)
            saving = false
            if error == nil { dismiss() }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(trimmed.isEmpty || problem != nil || saving)
      }
    }
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(420))
  }
}
