import Foundation

/// Port of the order-key helpers in packages/shared/src/pinOrderKey.ts
/// (`pinOrderKeyBetween`, `generateSpreadPinOrderKeys`) and `planPinnedReorder` in
/// packages/client-runtime/src/state/threadSort.ts.
/// Keys are base-26 fractions over a–z; comparisons are plain string order.
public enum ThreadOrder {
  static let digits = Array("abcdefghijklmnopqrstuvwxyz")

  static func digitIndex(_ c: Character) -> Int { digits.firstIndex(of: c) ?? -1 }

  /// Prefix of a tier that sorts before every plain key (see `Sidebar.orderKey(at:)`).
  static let leadingTier = "0"

  static func isValid(_ key: String) -> Bool {
    let key = key.hasPrefix(leadingTier) ? String(key.dropFirst()) : key
    guard !key.isEmpty, key.allSatisfy({ digits.contains($0) }) else { return false }
    return key.last != digits[0]
  }

  static func less(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }

  static func midpoint(_ a: String, _ b: String) -> String {
    let a = Array(a), b = Array(b)
    if !b.isEmpty {
      var n = 0
      while (n < a.count ? a[n] : digits[0]) == (n < b.count ? b[n] : nil) { n += 1 }
      if n > 0 { return String(b[0..<n]) + midpoint(String(a.dropFirst(n)), String(b.dropFirst(n))) }
    }
    let digitA = a.isEmpty ? 0 : digitIndex(a[0])
    let digitB = b.isEmpty ? digits.count : digitIndex(b[0])
    if digitB - digitA > 1 {
      return String(digits[Int((Double(digitA + digitB) / 2).rounded(.toNearestOrAwayFromZero))])
    }
    if b.count > 1 { return String(b[0]) }
    return String(digits[digitA]) + midpoint(String(a.dropFirst()), "")
  }

  public static func keyBetween(_ before: String?, _ after: String?) -> String? {
    let a = before ?? "", b = after ?? ""
    if !a.isEmpty, !isValid(a) { return nil }
    if !b.isEmpty, !isValid(b) { return nil }
    if !b.isEmpty, !less(a, b) { return nil }
    if b.hasPrefix(leadingTier) { return leadingTier + midpoint(String(a.dropFirst()), String(b.dropFirst())) }
    if a.hasPrefix(leadingTier) { return leadingTier + midpoint(String(a.dropFirst()), "") }
    return midpoint(a, b)
  }

  public static func spreadKeys(_ count: Int) -> [String] {
    var width = 2
    var space = Double(digits.count * digits.count)
    while space <= Double((count + 1) * 2) {
      width += 1
      space *= Double(digits.count)
    }
    let step = space / Double(count + 1)
    return (0..<count).map { i in
      var value = Int((step * Double(i + 1)).rounded(.toNearestOrAwayFromZero))
      if value % digits.count == 0 { value += 1 }
      var key = ""
      for _ in 0..<width {
        key = String(digits[value % digits.count]) + key
        value /= digits.count
      }
      return key
    }
  }

  /// Order-key writes that place `movedId` where it sits in `orderedIds`.
  /// `keysById` also holds hidden rows' keys, which are reserved. `topKey` leaves room above the
  /// first row for later arrivals; `writableIds` lets a tie be split on one side only.
  public static func plan(
    orderedIds: [String], keysById: [(id: String, key: String?)], movedId: String, writableIds: Set<String>? = nil,
    topKey: String? = nil
  ) -> [(id: String, orderKey: String)] {
    let visible = Set(orderedIds)
    let keyOf = Dictionary(keysById.map { ($0.id, $0.key) }, uniquingKeysWith: { _, last in last })
    let reserved = Set(keysById.compactMap { visible.contains($0.id) ? nil : $0.key })
    guard let moved = orderedIds.firstIndex(of: movedId) else { return [] }
    let beforeId = moved > 0 ? orderedIds[moved - 1] : nil
    let afterId = moved < orderedIds.count - 1 ? orderedIds[moved + 1] : nil
    let beforeKey = beforeId.flatMap { keyOf[$0] ?? nil }
    let afterKey = afterId.flatMap { keyOf[$0] ?? nil }
    func between(_ before: String?, _ after: String?) -> String? {
      var lower = before
      if before == nil, let topKey, after.map({ less(topKey, $0) }) ?? true { lower = topKey }
      var key = keyBetween(lower, after)
      while let current = key, reserved.contains(current) { key = keyBetween(current, after) }
      return key
    }
    if (beforeId == nil || beforeKey != nil) && (afterId == nil || afterKey != nil) {
      if let key = between(beforeKey, afterKey) { return [(movedId, key)] }
    }
    // Two environments can give their pins the same key: split the smaller writable side of the tie.
    if let writableIds, let tied = beforeKey, tied == afterKey {
      let at = { (index: Int) in keyOf[orderedIds[index]] ?? nil }
      var (left, right) = (moved - 1, moved + 1)
      while left > 0, at(left - 1) == tied { left -= 1 }
      while right + 1 < orderedIds.count, at(right + 1) == tied { right += 1 }
      var sides = [left...moved, moved...right]
      if right - moved < moved - left { sides.reverse() }
      for side in sides {
        var lower = side.lowerBound == 0 ? nil : at(side.lowerBound - 1)
        let upper = side.upperBound + 1 == orderedIds.count ? nil : at(side.upperBound + 1)
        var writes: [(id: String, orderKey: String)] = []
        for index in side {
          guard writableIds.contains(orderedIds[index]), let key = between(lower, upper) else { break }
          writes.append((orderedIds[index], key))
          lower = key
        }
        if writes.count == side.count { return writes }
      }
    }
    let keys = Array(spreadKeys(orderedIds.count + reserved.count).filter { !reserved.contains($0) }.prefix(orderedIds.count))
    return orderedIds.enumerated().compactMap { index, id in
      (keyOf[id] ?? nil) == keys[index] ? nil : (id, keys[index])
    }
  }
}
