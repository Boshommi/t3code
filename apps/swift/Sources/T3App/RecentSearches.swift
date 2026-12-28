import SwiftUI
import T3Core

/// Text lists kept in `@AppStorage`, one entry a line.
enum StoredList {
  static func decode(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }
  static func encode(_ list: [String]) -> String { list.joined(separator: "\n") }

  static func toggle(_ text: String, _ entry: String) -> String {
    let list = decode(text)
    return encode(list.contains(entry) ? list.filter { $0 != entry } : list + [entry])
  }
}

/// Searches kept on this Mac, newest first (searchQueryHistoryStore.ts), shared by the
/// thread list's field and the command palette.
@MainActor @Observable final class RecentSearches {
  static let shared = RecentSearches()
  private(set) var queries = UserDefaults.standard.stringArray(forKey: "threadSearchHistory") ?? []

  func remember(_ query: String) { save(SearchHistory.remember(queries, query)) }
  func clear() { save([]) }

  private func save(_ next: [String]) {
    guard next != queries else { return }
    queries = next
    UserDefaults.standard.set(next, forKey: "threadSearchHistory")
  }
}
