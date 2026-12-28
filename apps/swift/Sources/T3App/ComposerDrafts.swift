import SwiftUI
import T3Core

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

  /// The drafts of new threads, newest first, for the sidebar.
  @Observable final class Rows {
    fileprivate(set) var shown: [DraftRow] = []
  }

  static let rows = Rows()
  private static var drafts: [String: Draft] = [:]

  static func draft(for key: String) -> Draft? { drafts[key] }

  static func keep(_ draft: Draft, for key: String) {
    let empty = draft.text.isEmpty && draft.images.isEmpty && draft.citations.isEmpty && draft.keys.isEmpty
    drafts[key] = empty ? nil : draft
    guard let mark = key.range(of: "new:") else { return }
    var shown = rows.shown
    if empty {
      shown.removeAll { $0.id == key }
    } else {
      let text = ComposerReferences.plain(draft.text).trimmingCharacters(in: .whitespacesAndNewlines)
      let images = draft.images.count
      let row = DraftRow(
        id: key, environment: String(key[..<mark.lowerBound]), projectId: String(key[mark.upperBound...]),
        preview: text.isEmpty ? (images == 1 ? "1 attachment" : images > 1 ? "\(images) attachments" : "New thread") : text)
      if let index = shown.firstIndex(where: { $0.id == key }) { shown[index] = row } else { shown.insert(row, at: 0) }
    }
    if shown != rows.shown { rows.shown = shown }
  }

  static func discard(_ key: String) {
    drafts[key] = nil
    rows.shown.removeAll { $0.id == key }
  }
}
