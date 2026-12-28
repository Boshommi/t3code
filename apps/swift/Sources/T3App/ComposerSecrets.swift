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

let secretPrivacyNote = "Kept out of chat, in a private file this agent's commands can read for 24 hours"

/// PastedSecretChips.tsx: keys held back from the prompt, each with its name, value and ways out.
struct PastedKeyChips: View {
  @Binding var keys: [PastedKey]
  /// Names the message already refers to.
  let taken: [String]
  let busy: Bool
  let pasteAsIs: (PastedKey) -> Void
  @State private var open: UUID?

  static func duplicates(_ keys: [PastedKey], taken: [String]) -> Bool {
    Set(keys.map(\.name)).count < keys.count || keys.contains { taken.contains($0.name) }
  }

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
        let duplicate = taken.contains(key.name) || keys[..<index].contains { $0.name == key.name }
        Button { open = key.id } label: {
          HStack(spacing: Zoom.px(6)) {
            Icon(duplicate ? .triangleAlert : .keyRound, size: 14).foregroundStyle(Theme.warningForeground).webIconInset()
            Text(key.name).textStyle(.xs, .medium).lineLimit(1)
            Icon(.chevronDown, size: 14).webIconInset()
          }
        }
        .buttonStyle(.web(duplicate ? .warningOutline : .outline, size: .xs))
        .webPopover(
          isPresented: Binding(get: { open == key.id }, set: { if !$0 { open = nil } }), side: .top, align: .start, width: 320,
          padding: .compact
        ) {
          PastedKeyDetails(
            item: key, others: taken + keys.filter { $0.id != key.id }.map(\.name),
            rename: { name in if let at = keys.firstIndex(where: { $0.id == key.id }) { keys[at].name = name } },
            remove: { keys.removeAll { $0.id == key.id } }, pasteAsIs: { pasteAsIs(key) })
        }
      }
    }
    .disabled(busy)
  }
}

private struct PastedKeyDetails: View {
  let item: PastedKey
  let others: [String]
  let rename: (String) -> Void
  let remove: () -> Void
  let pasteAsIs: () -> Void
  @Environment(\.webDismiss) private var dismiss
  @State private var name = ""
  @State private var revealed = false
  @State private var confirming = false

  var body: some View {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if confirming {
        Text("The full key will appear in your draft and chat history if you send it.").fixedSize(horizontal: false, vertical: true)
        HStack(spacing: Zoom.px(4)) {
          Spacer(minLength: 0)
          WebButton("Cancel", variant: .ghost, size: .xs) { confirming = false }
          WebButton("Paste as is", variant: .destructive, size: .xs) {
            dismiss()
            pasteAsIs()
          }
        }
      } else {
        HStack(spacing: Zoom.px(4)) {
          WebInput("Key name", text: $name)
          if trimmed != item.name {
            WebButton("Rename", size: .xs) { rename(trimmed) }
              .disabled(PastedSecret.problem(name: trimmed, taken: others) != nil)
          }
        }
        HStack(spacing: Zoom.px(8)) {
          Text(revealed ? item.value : "•••• •••• " + item.value.suffix(4)).textStyle(.xs, mono: true)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          WebButton(icon: revealed ? .eyeOff : .eye, label: "Show \(item.name)", variant: .ghost, size: .iconXs) { revealed.toggle() }
        }
        if others.contains(item.name) { Text("Duplicate key name").foregroundStyle(Theme.warningForeground) }
        Text(secretPrivacyNote).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: Zoom.px(4)) {
          WebButton("Remove", variant: .ghostDestructive, size: .xs) {
            dismiss()
            remove()
          }
          Spacer(minLength: 0)
          WebButton("Paste as is", variant: .outline, size: .xs) { confirming = true }
        }
      }
    }
    .textStyle(.xs)
    .onAppear { name = item.name }
  }
}

/// AddSecretDialog.tsx: a key typed or pasted into a field that is not the prompt.
struct AddSecretSheet: View {
  let taken: [String]
  /// Answers an error, or nil once the key is saved and in the message.
  let add: (_ name: String, _ value: String) async -> String?
  @Environment(\.webDismiss) private var dismiss
  @State private var value = ""
  @State private var name = ""
  @State private var edited = false
  @State private var error: String?
  @State private var saving = false

  private var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var problem: (text: String, taken: Bool)? {
    if trimmed.utf16.count > 4096 { return ("This is too long to save as a secret.", true) }
    guard !name.isEmpty else { return nil }
    switch PastedSecret.problem(name: name, taken: taken) {
    case .invalid: return ("Use letters, digits and underscores, starting with a letter or underscore.", false)
    case .taken: return ("This message already has a key with that name.", true)
    case nil: return nil
    }
  }

  var body: some View {
    WebDialog("Add a secret", description: secretPrivacyNote) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          WebLabel("Value")
          WebInput("Paste the secret", text: $value, secure: true)
        }
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          WebLabel("Name")
          WebInput("API_KEY", text: Binding(get: { name }, set: { (name, edited) = ($0, true) }))
          if let shown = error ?? problem?.text {
            Text(shown).textStyle(.sm).fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(error != nil ? Theme.destructiveForeground : problem?.taken == true ? Theme.warningForeground : Theme.mutedForeground)
          }
        }
      }
      .onChange(of: value) {
        if !edited { name = PastedSecret.detect(trimmed).map { PastedSecret.uniqueName($0.name, taken: Set(taken)) } ?? "" }
      }
    } footer: {
      WebButton("Cancel", variant: .ghost) { dismiss() }
      WebDialogAction("Add to message", loading: saving) {
        saving = true
        let key = PastedSecret.detect(trimmed)?.value ?? trimmed
        Task {
          error = await add(name, key)
          saving = false
          if error == nil { dismiss() }
        }
      }
      .disabled(trimmed.isEmpty || name.isEmpty || problem != nil || saving)
    }
  }
}
