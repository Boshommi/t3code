import Foundation

/// A project's action (`ProjectScript`), as the server stores it.
public struct ProjectScript: Equatable, Sendable, Identifiable {
  public var id: String
  public var name = ""
  public var command = ""
  public var icon = "play"
  public var runOnWorktreeCreate = false
  public var waitForSetup = false
  public var runOnSettle = false
  public var stopOnSettle = false
  public var previewUrl = ""
  public var autoOpenPreview = false

  public init(id: String = "") { self.id = id }

  /// Also reads a `t3.json` script, which has no id and defaults most fields.
  public init?(_ json: JSON) {
    guard let name = json["name"]?.string, let command = json["command"]?.string else { return nil }
    id = json["id"]?.string ?? ""
    (self.name, self.command, icon) = (name, command, json["icon"]?.string ?? "play")
    runOnWorktreeCreate = json["runOnWorktreeCreate"]?.bool == true
    waitForSetup = runOnWorktreeCreate && json["async"]?.bool == false
    runOnSettle = json["runOnSettle"]?.bool == true
    stopOnSettle = json["stopOnSettle"]?.bool == true
    previewUrl = json["previewUrl"]?.string ?? ""
    autoOpenPreview = !previewUrl.isEmpty && json["autoOpenPreview"]?.bool == true
  }

  /// `buildProjectScript`.
  public var json: JSON {
    var fields: [String: JSON] = [
      "id": .string(id), "name": .string(name), "command": .string(command), "icon": .string(icon),
      "runOnWorktreeCreate": .bool(runOnWorktreeCreate),
    ]
    if runOnWorktreeCreate, waitForSetup { fields["async"] = false }
    if runOnSettle { fields["runOnSettle"] = true }
    if stopOnSettle { fields["stopOnSettle"] = true }
    if !previewUrl.isEmpty { (fields["previewUrl"], fields["autoOpenPreview"]) = (.string(previewUrl), .bool(autoOpenPreview)) }
    return .object(fields)
  }

  public var keyCommand: String { "script.\(id).run" }

  /// `projectScriptMenuLabel`.
  public var menuLabel: String {
    switch (runOnWorktreeCreate, runOnSettle) {
    case (true, true): "\(name) (setup, on settle)"
    case (true, false): "\(name) (setup)"
    case (false, true): "\(name) (on settle)"
    case (false, false): name
    }
  }

  /// `projectScriptTerminalInput`: the space keeps it out of most shells' history.
  public var terminalInput: String {
    // Not a regex: Swift reads "\r\n" as one character, which `\n` doesn't match.
    " " + command.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r") + "\r"
  }
}

/// packages/shared projectScripts.ts and apps/web/src/projectScripts.ts.
public enum ProjectScripts {
  public static func resolve(settings: JSON, projectId: String, project: JSON?) -> [ProjectScript] {
    let read = { (list: JSON?) in (list?.array ?? []).compactMap(ProjectScript.init) }
    if let own = settings["projectSettingsOverrides"]?[projectId]?["defaultProjectScripts"], !own.isNull { return read(own) }
    let shared = read(settings["defaultProjectScripts"])
    if settings["projectSettingsFolded"]?.bool == true { return shared }
    if let legacy = settings["projectScriptOverrides"]?[projectId] { return legacy.isNull ? shared : read(legacy) }
    let own = read(project?["scripts"])
    return own.isEmpty ? shared : own
  }

  public static func primary(_ scripts: [ProjectScript]) -> ProjectScript? {
    scripts.first { !$0.runOnWorktreeCreate && !$0.runOnSettle } ?? scripts.first { !$0.runOnSettle }
  }

  public static func importable(_ file: [ProjectScript], given scripts: [ProjectScript]) -> [ProjectScript] {
    file.filter { candidate in
      !scripts.contains { $0.command == candidate.command || $0.name.lowercased() == candidate.name.lowercased() }
    }
  }

  /// `nextProjectScriptId`: shortcuts are keyed by it per environment, so it avoids every project's ids.
  public static func nextId(_ name: String, taken: Set<String>) -> String {
    let limit = 24
    let slug = name.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let cut = String(slug.prefix(limit)).replacing(/-+$/, with: "")
    let base = cut.isEmpty ? "script" : cut
    if !taken.contains(base) { return base }
    for suffix in 2..<10_000 {
      let candidate = "\(base.prefix(limit - String(suffix).count - 1))-\(suffix)"
      if !taken.contains(candidate) { return candidate }
    }
    return "\(base.prefix(8))-\(UUID().uuidString.prefix(8).lowercased())"
  }

  /// Every script id an environment's shortcuts can name.
  public static func ids(settings: JSON, projects: [JSON]) -> Set<String> {
    let lists =
      [settings["defaultProjectScripts"]]
      + (settings["projectSettingsOverrides"]?.object ?? [:]).values.map { $0["defaultProjectScripts"] }
      + (settings["projectScriptOverrides"]?.object ?? [:]).values.map { $0 } + projects.map { $0["scripts"] }
    return Set(lists.flatMap { $0?.array ?? [] }.compactMap { $0["id"]?.string })
  }

  /// The list with `saved` added or replaced; a role it takes is released by the others (`releaseClaimedRoles`).
  public static func saving(_ saved: ProjectScript, in scripts: [ProjectScript]) -> [ProjectScript] {
    var next = scripts.map { script in
      if script.id == saved.id { return saved }
      var script = script
      if saved.runOnWorktreeCreate, script.runOnWorktreeCreate { (script.runOnWorktreeCreate, script.waitForSetup) = (false, false) }
      if saved.runOnSettle { script.runOnSettle = false }
      return script
    }
    if !next.contains(where: { $0.id == saved.id }) { next.append(saved) }
    return next
  }

  public static func patch(_ scripts: [ProjectScript], projectId: String, settings: JSON, supportsOverrides: Bool) -> JSON {
    let list = JSON.array(scripts.map(\.json))
    guard supportsOverrides else { return SettingsPatch.set("projectScriptOverrides", [projectId: list]) }
    var entry = settings["projectSettingsOverrides"]?[projectId]?.object ?? [:]
    entry["defaultProjectScripts"] = list
    return SettingsPatch.set("projectSettingsOverrides", [projectId: .object(entry)])
  }

  /// `t3.json`'s scripts.
  public static func file(_ contents: String) -> [ProjectScript] {
    ((try? JSON.parse(contents))?["scripts"]?.array ?? []).compactMap(ProjectScript.init)
  }
}
