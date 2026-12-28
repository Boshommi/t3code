import Foundation

/// Text and attachments waiting for the next composer on screen: window
/// captures and `t3code://` prompt links. A composer that is already mounted
/// takes them on `.composerInbox`; one that mounts later takes them on appear.
@MainActor
enum ComposerInbox {
  private static var images: [ImageDraft] = []
  private static var text: String?
  private static var insertion: String?

  static func deliver(images more: [ImageDraft] = [], text: String? = nil) {
    images += more
    if let text { self.text = text }
    NotificationCenter.default.post(name: .composerInbox, object: nil)
  }

  /// Opens the thread with `files` attached to its draft.
  static func attach(_ files: [URL], to row: ThreadRow, state: AppState) {
    let drafts = files.map { ($0, ImageDraft(url: $0)) }
    let refused = drafts.filter { $0.1 == nil }.map(\.0.lastPathComponent)
    if !refused.isEmpty {
      WebToasts.show(.error, "\(refused.joined(separator: ", ")) is too large (images ≤10 MB, files ≤50 MB)", stacked: true)
    }
    images += drafts.compactMap(\.1)
    // Another thread's composer takes them as it appears; telling the one on screen would hand them to the wrong thread.
    if state.selectionTag == row.id {
      NotificationCenter.default.post(name: .composerInbox, object: nil)
    } else {
      state.open(row)
    }
  }

  /// Adds to the draft, where `deliver` replaces it.
  static func insert(_ more: String) {
    insertion = (insertion ?? "") + more
    NotificationCenter.default.post(name: .composerInbox, object: nil)
  }

  static func take() -> (images: [ImageDraft], text: String?, insertion: String?)? {
    guard !images.isEmpty || text != nil || insertion != nil else { return nil }
    defer {
      images = []
      text = nil
      insertion = nil
    }
    return (images, text, insertion)
  }
}

extension Notification.Name {
  static let composerInbox = Notification.Name("T3ComposerInbox")
}
