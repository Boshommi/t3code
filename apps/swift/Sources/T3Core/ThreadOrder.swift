import Foundation

/// Port of the order-key helpers in packages/client-runtime/src/state/threadSort.ts
/// (`pinOrderKeyBetween`, `generateSpreadPinOrderKeys`, `planPinnedReorder`).
/// Keys are base-26 fractions over a–z; comparisons are plain string order.
public enum ThreadOrder {
  static let digits = Array("abcdefghijklmnopqrstuvwxyz")

  static func digitIndex(_ c: Character) -> Int { digits.firstIndex(of: c) ?? -1 }

  static func isValid(_ key: String) -> Bool {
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
  /// `keysById` also holds hidden rows' keys, which are reserved.
  public static func plan(orderedIds: [String], keysById: [(id: String, key: String?)], movedId: String)
    -> [(id: String, orderKey: String)]
  {
    let visible = Set(orderedIds)
    let keyOf = Dictionary(keysById.map { ($0.id, $0.key) }, uniquingKeysWith: { _, last in last })
    let reserved = Set(keysById.compactMap { visible.contains($0.id) ? nil : $0.key })
    guard let moved = orderedIds.firstIndex(of: movedId) else { return [] }
    let beforeId = moved > 0 ? orderedIds[moved - 1] : nil
    let afterId = moved < orderedIds.count - 1 ? orderedIds[moved + 1] : nil
    let beforeKey = beforeId.flatMap { keyOf[$0] ?? nil }
    let afterKey = afterId.flatMap { keyOf[$0] ?? nil }
    if (beforeId == nil || beforeKey != nil) && (afterId == nil || afterKey != nil) {
      var key = keyBetween(beforeKey, afterKey)
      while let current = key, reserved.contains(current) { key = keyBetween(current, afterKey) }
      if let key { return [(movedId, key)] }
    }
    let keys = Array(spreadKeys(orderedIds.count + reserved.count).filter { !reserved.contains($0) }.prefix(orderedIds.count))
    return orderedIds.enumerated().compactMap { index, id in
      (keyOf[id] ?? nil) == keys[index] ? nil : (id, keys[index])
    }
  }
}
