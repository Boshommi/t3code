import SwiftUI

/// pinnedMessagesStore.ts: responses pinned in a thread, kept on this Mac as the web keeps
/// them in its browser.
@MainActor @Observable final class PinnedResponses {
  struct Pin: Codable, Equatable, Identifiable {
    let messageId: String
    /// The response's opening.
    let text: String
    /// ISO time of the response; pins list in thread order.
    let createdAt: String
    var id: String { messageId }
  }

  static let shared = PinnedResponses()
  private static let key = "pinnedMessages"
  private var pins: [String: [Pin]] =
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: [Pin]].self, from: $0) } ?? [:]

  static func key(environmentId: String, threadId: String) -> String { "\(environmentId):\(threadId)" }

  func pins(_ thread: String) -> [Pin] { pins[thread] ?? [] }
  func isPinned(_ messageId: String, in thread: String) -> Bool { pins(thread).contains { $0.messageId == messageId } }

  func pin(_ pin: Pin, in thread: String) {
    pins[thread] = (pins(thread).filter { $0.messageId != pin.messageId } + [pin]).sorted { $0.createdAt < $1.createdAt }
    save()
  }

  func unpin(_ messageId: String, in thread: String) {
    let left = pins(thread).filter { $0.messageId != messageId }
    pins[thread] = left.isEmpty ? nil : left
    save()
  }

  private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(pins), forKey: Self.key) }
}
