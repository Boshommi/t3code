import Foundation

/// The defaults of every setting and what the Settings search finds, from `SettingsData`.
public enum SettingsCatalog {
  public static let server = parsed(SettingsData.server)
  public static let client = parsed(SettingsData.client)

  private static func parsed(_ text: String) -> JSON { (try? JSON.parse(text)) ?? .object([:]) }

  /// `isProjectScopedSettingKey`: whether a project can override the setting.
  public static func isProjectScoped(_ key: String) -> Bool { SettingsData.projectKeys.contains(key) }

  // MARK: Project overrides (projectSettings.ts, scopedSettings.ts)

  /// `field` of an object setting, or the value itself.
  public static func pick(_ value: JSON?, _ field: String?) -> JSON {
    guard let field, let object = value?.object else { return value ?? .null }
    return object[field] ?? .null
  }

  /// Whether a project's own entry sets `key`, or `field` of it to something else than its environment.
  public static func overrides(_ settings: JSON, projectId: String, key: String, field: String? = nil) -> Bool {
    guard isProjectScoped(key), let entry = settings["projectSettingsOverrides"]?[projectId]?.object, let value = entry[key] else { return false }
    return field == nil || pick(value, field) != pick(settings[key], field)
  }

  /// The value in effect for a project, or for the whole environment without one.
  public static func value(_ settings: JSON, projectId: String? = nil, key: String) -> JSON {
    if let projectId, isProjectScoped(key), let value = settings["projectSettingsOverrides"]?[projectId]?.object?[key] { return value }
    return settings[key] ?? .null
  }

  private static let modelKeys: Set = [
    "defaultModelSelection", "sourceControlWriterModelSelection", "reviewGuideModelSelection", "textGenerationModelSelection",
  ]

  /// `planScopedSettingsPatch` for projects: each project's whole entry with `fields` changed. An entry stores
  /// whole objects, so a part of one is completed from the value in effect.
  public static func projectPatch(_ settings: JSON, projectIds: [String], fields: [String: JSON]) -> JSON {
    var entries: [String: JSON] = [:]
    for id in projectIds {
      var entry = settings["projectSettingsOverrides"]?[id]?.object ?? [:]
      for (key, value) in fields {
        let base = Self.value(settings, projectId: id, key: key)
        if value.isNull, !SettingsData.nullableProjectKeys.contains(key) {
          entry[key] = nil
        } else if let change = value.object, let base = base.object {
          let whole = modelKeys.contains(key) ? base.filter { ["instanceId", "model"].contains($0.key) } : base
          entry[key] = .object(whole.merging(change) { $1 })
        } else {
          entry[key] = value
        }
      }
      entries[id] = .object(entry)
    }
    return SettingsPatch.set("projectSettingsOverrides", .object(entries))
  }

  /// `planScopedSettingsClear`: the projects inherit `keys` again, or only `field` of them.
  public static func clearPatch(_ settings: JSON, projectIds: [String], keys: [String], field: String? = nil) -> JSON {
    var entries: [String: JSON] = [:]
    for id in projectIds {
      guard var entry = settings["projectSettingsOverrides"]?[id]?.object else { continue }
      for key in keys {
        if let field, var value = entry[key]?.object {
          value[field] = pick(settings[key], field)
          entry[key] = JSON.object(value) == settings[key] ? nil : .object(value)
        } else {
          entry[key] = nil
        }
      }
      entries[id] = entry.isEmpty ? .null : .object(entry)
    }
    return SettingsPatch.set("projectSettingsOverrides", .object(entries))
  }

  // MARK: Search (settingsSearch.ts)

  public struct SearchItem: Identifiable, Sendable {
    public let page: String
    public let id: String
    public let title: String
    /// The title of the row to show: another one's for a row that is not always there.
    public let target: String
    let secondary: Bool
    let folded: String
    public let fields: [String]
  }

  public static let searchItems: [SearchItem] = {
    let lines = SettingsData.search.split(separator: "\n").map { $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init) }
    let titles = Dictionary(lines.map { ($0[1], $0[3]) }) { first, _ in first }
    return lines.map { line in
      SearchItem(
        page: line[0], id: line[1], title: line[3], target: line[2].isEmpty ? line[3] : titles[line[2]] ?? line[2],
        secondary: line[4] == "2", folded: fold(line[3]), fields: line[5].split(separator: "~").map { fold(String($0)) })
    }
  }()

  /// `pages` are the labels of the pages there are.
  public static func search(_ query: String, pages: [String: String], hidden: Set<String> = []) -> [SearchItem] {
    let query = fold(query)
    guard !query.isEmpty else { return [] }
    let words = query.split(separator: " ").map(String.init)
    let labels = pages.mapValues(fold)
    var found: [(item: SearchItem, rank: Int, index: Int)] = []
    for (index, item) in searchItems.enumerated() where !hidden.contains(item.id) {
      guard let label = labels[item.page] else { continue }
      let fields = [item.folded, label] + item.fields
      guard words.allSatisfy({ word in fields.contains { $0.contains(word) } }) else { continue }
      let rank =
        if item.folded == query { 5 } else if item.folded.hasPrefix(query) { 4 } else if item.folded.contains(query) { 3 }
        else if words.allSatisfy(item.folded.contains) { 2 } else if fields.contains(where: { $0.contains(query) }) { 1 } else { 0 }
      found.append((item, rank, index))
    }
    return found.sorted { ($0.item.secondary ? 1 : 0, -$0.rank, $0.index) < ($1.item.secondary ? 1 : 0, -$1.rank, $1.index) }.map(\.item)
  }

  private static func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
