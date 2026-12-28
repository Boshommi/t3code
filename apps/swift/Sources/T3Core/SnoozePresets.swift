import Foundation

/// Port of threadSettled.ts `resolveSnoozePresets`: the server's `snoozePresets`
/// setting as menu rows, soonest first, then "Indefinitely".
public struct SnoozePreset: Equatable, Sendable, Identifiable {
  public let id: String
  public let label: String
  /// The wake time; empty for "Indefinitely".
  public let when: String
  public let until: Date

  /// 9999-12-31T23:59:59Z, `INDEFINITE_SNOOZE_UNTIL`.
  public static let indefinite = Date(timeIntervalSince1970: 253_402_300_799)

  public static func isIndefinite(_ ms: Double) -> Bool { ms >= indefinite.timeIntervalSince1970 * 1000 }

  static let defaults: [JSON] = [
    ["kind": "after", "minutes": 60], ["kind": "after", "minutes": 180],
    ["kind": "at", "day": "today", "time": "18:00"], ["kind": "at", "day": "tomorrow", "time": "09:00"],
    ["kind": "at", "day": "monday", "time": "09:00"],
  ]

  static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

  /// `settings` is ServerSettings `snoozePresets`; older servers lack it.
  public static func all(
    _ settings: JSON?, now: Date, calendar: Calendar = .current, time: ((Date) -> String)? = nil
  ) -> [SnoozePreset] {
    let minute = { (preset: SnoozePreset) in Int((preset.until.timeIntervalSince1970 / 60).rounded(.down)) }
    var seen = Set<Int>()
    return (settings?.array ?? defaults).compactMap { resolve($0, now: now, calendar: calendar, time: time) }
      .enumerated()
      .sorted { (minute($0.element), $0.offset) < (minute($1.element), $1.offset) }
      .map(\.element)
      .filter { seen.insert(minute($0)).inserted }
      + [SnoozePreset(id: "indefinite", label: "Indefinitely", when: "", until: indefinite)]
  }

  /// Nil for a "today" time already past, and for a kind this app does not know.
  public static func resolve(_ setting: JSON, now: Date, calendar: Calendar, time: ((Date) -> String)?) -> SnoozePreset? {
    let wake: Date
    let id: String
    let label: String
    var labelNamesDay = false
    if setting["kind"]?.string == "after", let minutes = setting["minutes"]?.int, minutes > 0 {
      wake = now.addingTimeInterval(Double(minutes) * 60)
      id = "after:\(minutes)"
      label = duration(minutes)
    } else if setting["kind"]?.string == "at", let day = setting["day"]?.string, let clock = setting["time"]?.string {
      let parts = clock.split(separator: ":").compactMap { Int($0) }
      guard parts.count == 2 else { return nil }
      let ahead: Int
      switch day {
      case "today": ahead = 0
      case "tomorrow": ahead = 1
      default:
        guard let index = weekdays.firstIndex(of: day) else { return nil }
        let gap = (index - (calendar.component(.weekday, from: now) - 1) + 7) % 7
        ahead = gap == 0 ? 7 : gap
      }
      guard let date = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now)),
        let at = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date), at > now
      else { return nil }
      wake = at
      id = "at:\(day):\(clock)"
      labelNamesDay = !(ahead > 1 && day == "monday")
      if ahead == 0 {
        label = parts[0] < 12 ? "This morning" : parts[0] < 17 ? "This afternoon" : "This evening"
      } else if ahead == 1 {
        label = "Tomorrow"
      } else if day == "monday" {
        label = "Next week"
      } else {
        label = (ahead == 7 ? "Next " : "") + day.capitalized
      }
    } else {
      return nil
    }
    let shown = time?(wake) ?? wake.formatted(date: .omitted, time: .shortened)
    if labelNamesDay || calendar.isDate(wake, inSameDayAs: now) {
      return SnoozePreset(id: id, label: label, when: shown, until: wake)
    }
    let weekOut = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: now)) ?? now
    var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    if wake < weekOut {
      style = style.weekday(.abbreviated)
    } else {
      style = style.month(.abbreviated).day()
      if calendar.component(.year, from: wake) != calendar.component(.year, from: now) { style = style.year() }
    }
    return SnoozePreset(id: id, label: label, when: "\(wake.formatted(style)) \(shown)", until: wake)
  }

  /// "In 3 hours", "In 90 minutes", "In 2 days": the largest unit that divides evenly.
  static func duration(_ minutes: Int) -> String {
    let (count, unit) =
      minutes % 1440 == 0 ? (minutes / 1440, "day") : minutes % 60 == 0 ? (minutes / 60, "hour") : (minutes, "minute")
    return "In \(count) \(unit)\(count == 1 ? "" : "s")"
  }

  /// A menu choice as picked: a duration counts from the click, not from when the menu opened.
  public func picked(at now: Date) -> Date {
    guard id.hasPrefix("after:"), let minutes = Double(id.dropFirst(6)) else { return until }
    return now.addingTimeInterval(minutes * 60)
  }

  /// `snoozeWakeLabel`: "∞", "49m", "6h", "3d".
  public static func wakeLabel(_ untilMs: Double?, now: Date) -> String {
    guard let untilMs else { return "" }
    if isIndefinite(untilMs) { return "∞" }
    let nowMs = now.timeIntervalSince1970 * 1000
    if untilMs <= nowMs { return "now" }
    let minutes = max(1, Int(untilMs / 60_000) - Int(nowMs / 60_000))
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 1440 { return "\((minutes + 59) / 60)h" }
    return "\((minutes + 1439) / 1440)d"
  }
}
