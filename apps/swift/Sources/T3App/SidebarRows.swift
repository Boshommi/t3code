import SwiftUI
import T3Core

/// The arrangement of thread rows: the web's `sidebarRowLayout` client setting, kept here as
/// JSON text. Empty means the standard row.
@MainActor @Observable final class SidebarRows {
  static let shared = SidebarRows()
  private(set) var stored: JSON
  private(set) var layout: SidebarRowLayout
  var customized: Bool { stored != [:] }

  private init() {
    let text = UserDefaults.standard.string(forKey: "sidebarRowLayout") ?? "{}"
    let saved = (try? JSON.parse(Data(text.utf8))) ?? [:]
    (stored, layout) = (saved, SidebarRowLayout(stored: saved) ?? .standard)
  }

  /// Settings → Appearance calls this; `{}` restores the standard row.
  func set(_ stored: JSON, at date: String = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))) {
    self.stored = stored
    layout = SidebarRowLayout(stored: stored) ?? .standard
    UserDefaults.standard.set(stored.serialized(), forKey: "sidebarRowLayout")
    UserDefaults.standard.set(date, forKey: "sidebarRowLayoutSetAt")
  }

  /// An agent's `defaultSidebarRowLayout` applies once, when it is newer than the last change here.
  func adoptDefault(settings: JSON) {
    guard let setAt = settings["defaultSidebarRowLayoutSetAt"]?.string, let at = Sidebar.parse(setAt),
      let layout = settings["defaultSidebarRowLayout"]
    else { return }
    let last = UserDefaults.standard.string(forKey: "sidebarRowLayoutSetAt").flatMap(Sidebar.parse) ?? -.infinity
    if at > last { set(layout, at: setAt) }
  }
}
