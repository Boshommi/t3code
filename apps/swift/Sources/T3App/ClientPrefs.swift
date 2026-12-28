import SwiftUI
import T3Core

/// This Mac's settings, under the names and defaults of the web's client settings (contracts `ClientSettingsSchema`).
@MainActor @Observable final class ClientPrefs {
  static let shared = ClientPrefs()
  private var revision = 0

  subscript(key: String) -> JSON {
    get {
      _ = revision
      return Self.value(key)
    }
    set {
      UserDefaults.standard.set(newValue == SettingsCatalog.client[key] ? nil : Self.stored(newValue), forKey: key)
      if let old = Self.renamed[key] { UserDefaults.standard.removeObject(forKey: old) }
      revision += 1
    }
  }

  func isDefault(_ key: String) -> Bool { self[key] == SettingsCatalog.client[key] }
  func reset(_ key: String) { self[key] = SettingsCatalog.client[key] ?? .null }

  func toggle(_ key: String) -> Binding<Bool> { Binding(get: { self[key].bool ?? false }, set: { self[key] = .bool($0) }) }
  func choice(_ key: String) -> Binding<String> { Binding(get: { self[key].string ?? "" }, set: { self[key] = .string($0) }) }

  // MARK: Reading without observing

  nonisolated static func json(_ key: String) -> JSON { value(key) }
  nonisolated static func bool(_ key: String) -> Bool { value(key).bool ?? false }
  nonisolated static func string(_ key: String) -> String { value(key).string ?? "" }
  nonisolated static func number(_ key: String) -> Double { value(key).number ?? 0 }

  /// Names this app used before it took the web's.
  private nonisolated static let renamed = [
    "sidebarWorkingShelfEnabled": "workingShelf", "sidebarProjectGroupingMode": "projectGrouping", "confirmQuit": "quitConfirmationMode",
    "snapShotEnabled": "snapShot.enabled", "snapShotIncludeAccessibility": "snapShot.accessibility", "snapShotPlaySound": "snapShot.sound",
  ]

  /// A value of another type than the default's counts as unset.
  private nonisolated static func value(_ key: String) -> JSON {
    let fallback = SettingsCatalog.client[key] ?? .null
    let defaults = UserDefaults.standard
    if key == "notificationMode", defaults.object(forKey: key) == nil, defaults.bool(forKey: "notifications") { return "notifications-and-sound" }
    guard let stored = defaults.object(forKey: key) ?? renamed[key].flatMap(defaults.object(forKey:)) else { return fallback }
    // A launch argument (`-key value`) is always a string.
    switch fallback {
    case .bool: return .bool((stored as? NSNumber)?.boolValue ?? (stored as? NSString)?.boolValue ?? false)
    case .number: return (stored as? NSNumber ?? (stored as? String).flatMap(Double.init).map(NSNumber.init)).map { .number($0.doubleValue) } ?? fallback
    case .string: return (stored as? String).map(JSON.string) ?? fallback
    default: return (stored as? String).flatMap { try? JSON.parse($0) } ?? fallback
    }
  }

  private static func stored(_ value: JSON) -> Any? {
    switch value {
    case .bool(let value): value
    case .number(let value): value
    case .string(let value): value
    case .null: nil
    default: value.serialized()
    }
  }
}

/// A switch row for one of this Mac's settings.
struct ClientToggleRow: View {
  let title: String
  let description: String
  let key: String
  var disabled = false
  var changed: () -> Void = {}

  var body: some View {
    let prefs = ClientPrefs.shared
    let reset = { prefs.reset(key); changed() }
    SettingsRow(title, description: description, reset: prefs.isDefault(key) ? nil : reset) {
      WebSwitch(isOn: prefs.toggle(key), label: title).disabled(disabled)
    }
    .onChange(of: prefs[key]) { changed() }
  }
}

/// A row that picks one value of one of this Mac's settings.
struct ClientChoiceRow: View {
  let title: String
  let description: String
  let key: String
  let options: [WebOption<String>]
  var width: CGFloat = 160
  var changed: () -> Void = {}

  var body: some View {
    let prefs = ClientPrefs.shared
    SettingsRow(title, description: description, reset: prefs.isDefault(key) ? nil : { prefs.reset(key) }) {
      SettingsSelect(title, selection: prefs.choice(key), options: options, width: width)
    }
    .onChange(of: prefs[key]) { changed() }
  }
}

/// A row's `Select`: as wide as given, or the whole row when the control sits below the text.
struct SettingsSelect<Value: Hashable>: View {
  let label: String
  @Binding var selection: Value
  let options: [WebOption<Value>]
  let width: CGFloat
  let placeholder: String

  init(_ label: String, selection: Binding<Value>, options: [WebOption<Value>], width: CGFloat = 160, placeholder: String = "") {
    (self.label, self.options, self.width, self.placeholder) = (label, options, width, placeholder)
    _selection = selection
  }

  var body: some View {
    WebSelect(label, selection: $selection, options: options, placeholder: placeholder, size: .sm, fill: true, align: .end)
      .frame(idealWidth: Zoom.px(width), maxWidth: .infinity)
  }
}

/// A row that picks one value of a server setting, for everything the page applies to.
struct ServerChoiceRow: View {
  let title: String
  var description: String?
  let key: String
  var field: String?
  /// What a setting nobody chose comes down to.
  var fallback = ""
  let options: [WebOption<String>]
  var width: CGFloat = 160
  @Environment(\.settingsScope) private var scope

  var body: some View {
    if let scope {
      let mixed = scope.isMixed(key, field)
      let choice = scope.choice(key, field)
      SettingsRow(title, description: description) {
        SettingsSelect(
          title, selection: Binding(get: { mixed ? "\u{0}" : choice.wrappedValue.isEmpty ? fallback : choice.wrappedValue }, set: { choice.wrappedValue = $0 }),
          options: options, width: width, placeholder: mixed ? "Mixed" : "")
      }
      .setting(key, field)
    }
  }
}
