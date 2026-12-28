import SwiftUI
import T3Core
import T3Net

extension AppModel {
  /// `server.updateSettings`; the reply is the full ServerSettings. The change
  /// applies at once so controls move under the pointer; the reply replaces
  /// it, and a failure puts the old settings back.
  @discardableResult func updateSettings(_ payload: JSON) async -> Bool {
    guard let connection = viewConnection else { return false }
    let previous = serverSettings
    let optimistic = Self.applying(payload, to: previous)
    serverSettings = optimistic
    do {
      serverSettings = try await connection.call("server.updateSettings", payload: payload)
      actionError = nil
      return true
    } catch {
      // A settings push that landed meanwhile is the server's truth; keep it.
      if serverSettings == optimistic { serverSettings = previous }
      actionError = setupErrorMessage(error, fallback: "\(error)")
      return false
    }
  }

  /// A local stand-in for the server's `applyServerSettingsPatch`: objects
  /// merge, `null` removes, and an instance mutation replaces that instance.
  private static func applying(_ payload: JSON, to settings: JSON) -> JSON {
    var result = merge(settings, payload["patch"] ?? [:])
    // A nullable setting stays present as null, or its row would vanish until the reply.
    for (key, value) in payload["patch"]?.object ?? [:] where value.isNull { result = result.setting(key, .null) }
    result = applyingModels(payload["patch"] ?? [:], to: result)
    if let mutation = payload["providerInstanceMutation"], let id = mutation["instanceId"]?.string {
      var instances = result["providerInstances"]?.object ?? [:]
      instances[id] = mutation["operation"]?.string == "remove" ? nil : mutation["instance"] ?? instances[id]
      result = result.setting("providerInstances", .object(instances))
    }
    return result
  }

  /// The patches that change one model of a list.
  private static func applyingModels(_ patch: JSON, to settings: JSON) -> JSON {
    var fields = settings.object ?? [:]
    for key in ["setModelFavorites", "setModelsHidden", "setProviderModelOrder"] where patch[key] != nil { fields[key] = nil }
    for change in patch["setModelFavorites"]?.array ?? [] {
      var favorites = (fields["favorites"]?.array ?? []).filter { $0["provider"] != change["provider"] || $0["model"] != change["model"] }
      if change["favorite"]?.bool == true { favorites.append(["provider": change["provider"] ?? .null, "model": change["model"] ?? .null]) }
      fields["favorites"] = .array(favorites)
    }
    var preferences = fields["providerModelPreferences"]?.object ?? [:]
    for change in patch["setModelsHidden"]?.array ?? [] {
      guard let provider = change["provider"]?.string, let model = change["model"] else { continue }
      let hidden = (preferences[provider]?["hiddenModels"]?.array ?? []).filter { $0 != model }
      preferences[provider] = (preferences[provider] ?? ["modelOrder": []])
        .setting("hiddenModels", .array(change["hidden"]?.bool == true ? hidden + [model] : hidden))
    }
    if let change = patch["setProviderModelOrder"], let provider = change["provider"]?.string {
      preferences[provider] = (preferences[provider] ?? ["hiddenModels": []]).setting("modelOrder", change["modelOrder"])
    }
    if !preferences.isEmpty { fields["providerModelPreferences"] = .object(preferences) }
    return .object(fields)
  }

  private static func merge(_ base: JSON, _ patch: JSON) -> JSON {
    guard case .object(let fields) = patch else { return patch }
    var object = base.object ?? [:]
    for (key, value) in fields {
      object[key] = value.isNull ? nil : merge(object[key] ?? .null, value)
    }
    return .object(object)
  }

  func settingToggle(_ key: String) -> Binding<Bool> {
    Binding(
      get: { self.serverSettings[key]?.bool ?? false },
      set: { value in Task { await self.updateSettings(SettingsPatch.set(key, .bool(value))) } })
  }
}

extension AppModel {
  /// Older servers report no value for a setting they don't have.
  func hasSetting(_ key: String) -> Bool { serverSettings[key] != nil }
}

/// Server values are Effect `Option`s on the wire: `{_tag: "Some", value}`.
func someValue(_ value: JSON?) -> JSON? { value?["_tag"]?.string == "Some" ? value?["value"] : nil }
