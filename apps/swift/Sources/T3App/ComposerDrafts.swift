/// What was typed in each composer and not sent, until the app quits. Held in
/// memory only, so a pasted key waiting for review never reaches the disk.
@MainActor enum ComposerDrafts {
  struct Draft {
    var text: String
    var images: [ImageDraft]
    var citations: [AssistantCitation]
    var tokens: [String: String]
    var keys: [PastedKey]
    var allowed: Set<String>
  }

  private static var drafts: [String: Draft] = [:]

  static func draft(for key: String) -> Draft? { drafts[key] }

  static func keep(_ draft: Draft, for key: String) {
    let empty = draft.text.isEmpty && draft.images.isEmpty && draft.citations.isEmpty && draft.keys.isEmpty
    drafts[key] = empty ? nil : draft
  }
}
