import T3Core

/// Pinning an answer from its transcript row; the details card lists and jumps to the pins.
extension ThreadModel {
  func isPinned(_ row: TranscriptRow, environmentId: String) -> Bool {
    guard let id = row.messageId else { return false }
    return PinnedResponses.shared.isPinned(id, in: PinnedResponses.key(environmentId: environmentId, threadId: threadId))
  }

  func togglePin(_ row: TranscriptRow, environmentId: String) {
    guard let id = row.messageId else { return }
    let thread = PinnedResponses.key(environmentId: environmentId, threadId: threadId)
    if PinnedResponses.shared.isPinned(id, in: thread) { return PinnedResponses.shared.unpin(id, in: thread) }
    let opening = String(TranscriptRow.previewText(String(row.body.prefix(400))).prefix(160))
    PinnedResponses.shared.pin(
      .init(messageId: id, text: opening.isEmpty ? "Response" : opening, createdAt: row.startedAt ?? row.endedAt ?? ""), in: thread)
  }
}
