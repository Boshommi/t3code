import Foundation

/// Port of recentThreadSwitcher.logic.ts and recentThreadVisits.logic.ts: the
/// list held open with Ctrl, most recently visited thread first.
public struct RecentThreads: Equatable, Sendable {
  public static let limit = 10

  public let order: [String]
  public private(set) var highlight: Int
  public private(set) var shown = false
  /// The window is not on the first thread (a draft or Settings covers it), so it can be chosen.
  public let covered: Bool

  /// Nil when there is nowhere to switch to.
  public init?(order: [String], ownCount: Int, covered: Bool, backwards: Bool) {
    if order.isEmpty || (order.count == 1 && !covered) { return nil }
    self.order = order
    self.covered = covered
    highlight = covered ? 0 : backwards ? (ownCount >= 2 ? ownCount - 1 : order.count - 1) : 1
  }

  public mutating func tab(backwards: Bool) {
    highlight = (highlight + (backwards ? -1 : 1) + order.count) % order.count
    shown = true
  }

  public mutating func show() { shown = true }

  /// The thread at `index`, or the highlighted one; nil when that is the open thread.
  public func choice(_ index: Int? = nil) -> String? {
    let index = index ?? highlight
    guard order.indices.contains(index), index != 0 || covered else { return nil }
    return order[index]
  }

  /// `recentThreadList`: visited threads, filled up to the limit by recent use.
  public static func list(visits: [String], fill: [(key: String, recentUse: Double)]) -> (order: [String], ownCount: Int) {
    let visible = Set(fill.map(\.key))
    var order = visits.filter(visible.contains)
    let own = order.count
    var seen = Set(order)
    for candidate in fill.sorted(by: { $0.recentUse > $1.recentUse }) where order.count < limit {
      if seen.insert(candidate.key).inserted { order.append(candidate.key) }
    }
    return (order, own)
  }

  /// `recordThreadVisit`: newest first, each thread once.
  public static func visit(_ visits: [String], _ key: String) -> [String] {
    Array(([key] + visits.filter { $0 != key }).prefix(limit))
  }
}
