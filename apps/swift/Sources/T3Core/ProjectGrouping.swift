import Foundation

/// A project on one environment.
public struct ProjectRef: Hashable, Sendable {
  public let environment: String
  public let projectId: String

  public init(environment: String, projectId: String) {
    self.environment = environment
    self.projectId = projectId
  }
}

/// One sidebar project: every project, on any environment, that shares a
/// repository identity (or path inside it, or folder, depending on the mode).
public struct ProjectGroup: Equatable, Sendable {
  public let key: String
  public let label: String
  public let representative: ProjectRef
  public let representativeProject: JSON
  /// Every project in the group, including duplicates of one folder.
  public let members: [ProjectRef]
  /// Any member is pinned; every member is archived.
  public var pinned = false
  public var archived = false
}

/// Port of packages/client-runtime/src/state/projectGrouping.ts
/// `buildProjectGroups` (scratch projects are never grouped in the sidebar).
public enum ProjectGrouping {
  /// `repository`, `repository_path` or `separate` (SidebarProjectGroupingMode).
  /// `overrides` has a mode of their own for some checkouts, by `physicalKey`.
  public static func groups(
    _ projects: [(environment: String, project: JSON)], mode: String, overrides: [String: String] = [:], preferredEnvironment: String? = nil
  ) -> [ProjectGroup] {
    var physicalOrder: [String] = []
    var byPhysical: [String: [(environment: String, project: JSON)]] = [:]
    for entry in projects {
      let key = physicalKey(entry.environment, entry.project)
      if byPhysical[key] == nil { physicalOrder.append(key) }
      byPhysical[key, default: []].append(entry)
    }

    var logicalByPhysical: [String: String] = [:]
    var groupOrder: [String] = []
    var winners: [String: [Member]] = [:]
    for physical in physicalOrder {
      let candidates = byPhysical[physical]!
      let winner = candidates.dropFirst().reduce(candidates[0]) { current, candidate in
        replaces(current.project, candidate.project) ? candidate : current
      }
      let identity = identitySource(candidates.map(\.project), winner: winner.project)
      let logical = logicalKey(identity, environment: winner.environment, mode: overrides[physical] ?? mode)
      logicalByPhysical[physical] = logical
      if winners[logical] == nil { groupOrder.append(logical) }
      winners[logical, default: []].append(
        Member(environment: winner.environment, project: winner.project, identity: present(identity["repositoryIdentity"])))
    }

    var membersByLogical: [String: [ProjectRef]] = [:]
    var seen = Set<ProjectRef>()
    for entry in projects {
      let ref = ProjectRef(environment: entry.environment, projectId: entry.project.id ?? "")
      guard seen.insert(ref).inserted else { continue }
      membersByLogical[logicalByPhysical[physicalKey(entry.environment, entry.project)]!, default: []].append(ref)
    }

    return groupOrder.map { key in
      let members = winners[key]!
      let open = members.filter { present($0.project["archivedAt"]) == nil }
      let candidates = open.isEmpty ? members : open
      let preferred = candidates.filter { preferredEnvironment != nil && $0.environment == preferredEnvironment }
      let representative = groupDefault(preferred) ?? groupDefault(candidates)!
      let title = representative.title
      return ProjectGroup(
        key: key,
        label: scratchLabel(representative.project)
          ?? (members.count > 1 ? label(key: key, representative: representative, members: members) : title),
        representative: ProjectRef(environment: representative.environment, projectId: representative.project.id ?? ""),
        representativeProject: representative.project,
        members: membersByLogical[key] ?? [],
        pinned: members.contains { present($0.project["pinnedAt"]) != nil }, archived: open.isEmpty)
    }
  }

  /// One folder's freshest project, with the repository identity its duplicates resolved to.
  struct Member {
    let environment: String
    let project: JSON
    let identity: JSON?
    var title: String { project["title"]?.string ?? "" }
    var renamed: Bool { project["hasCustomTitle"]?.bool == true }
  }

  static func present(_ value: JSON?) -> JSON? { value?.isNull == false ? value : nil }

  /// `selectGroupDefaultProject`: the repository root, else the first member.
  static func groupDefault(_ members: [Member]) -> Member? {
    if members.count < 2 { return members.first }
    return members.first { member in
      present(member.project["repositoryIdentity"]).flatMap { relativePath(member.project, identity: $0) } == ""
    } ?? members.first
  }

  /// `scratchProjectDefaultLabel`.
  static func scratchLabel(_ project: JSON) -> String? {
    guard project["isScratch"]?.bool == true else { return nil }
    return project["hasCustomTitle"]?.bool != true || project["title"]?.string == "No project" ? "No project" : nil
  }

  public static func physicalKey(_ environment: String, _ project: JSON) -> String {
    "\(environment):\(normalizePath(project["workspaceRoot"]?.string ?? ""))"
  }

  static func logicalKey(_ project: JSON, environment: String, mode: String) -> String {
    if mode != "separate", let key = repositoryScopedKey(project, mode: mode) { return key }
    return physicalKey(environment, project)
  }

  static func groupingKey(_ identity: JSON) -> String? {
    identity["origin"]?["canonicalKey"]?.string ?? identity["canonicalKey"]?.string
  }

  static func displayName(_ identity: JSON) -> String? {
    if let origin = identity["origin"], !origin.isNull {
      return origin["displayName"]?.string ?? origin["canonicalKey"]?.string
    }
    return identity["displayName"]?.string
  }

  static func repositoryScopedKey(_ project: JSON, mode: String) -> String? {
    guard let identity = project["repositoryIdentity"], !identity.isNull, let canonical = groupingKey(identity),
      !canonical.isEmpty, !canonical.contains("\0")
    else { return nil }
    if mode == "repository" { return canonical }
    guard let relative = relativePath(project, identity: identity), !relative.isEmpty else { return canonical }
    return "\(canonical)::\(relative)"
  }

  static func relativePath(_ project: JSON, identity: JSON) -> String? {
    guard let root = identity["rootPath"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty
    else { return nil }
    let path = normalizePath(project["workspaceRoot"]?.string ?? "")
    // Git for Windows reports UNC roots as `//server/share`.
    let isShare = path.hasPrefix("\\\\") && root.range(of: #"^//[^/\\]+/[^/\\]+"#, options: .regularExpression) != nil
    let rootPath = normalizePath(isShare ? "\\\\" + root.dropFirst(2) : root)
    if path.isEmpty || rootPath.isEmpty { return nil }
    if path == rootPath { return "" }
    let isWindows = rootPath.hasPrefix("\\\\") || isDrivePath(rootPath)
    let separator = isWindows || (!rootPath.hasPrefix("/") && rootPath.contains("\\")) ? "\\" : "/"
    let prefix = rootPath.hasSuffix(separator) ? rootPath : rootPath + separator
    guard path.hasPrefix(prefix) else { return nil }
    let relative = String(path.dropFirst(prefix.count))
    return separator == "\\" ? relative.replacingOccurrences(of: "\\", with: "/") : relative
  }

  static func isDrivePath(_ value: String) -> Bool {
    value.range(of: #"^[a-zA-Z]:([/\\]|$)"#, options: .regularExpression) != nil
  }

  /// packages/shared/src/path.ts `normalizeProjectPathForComparison`.
  static func normalizePath(_ value: String) -> String {
    let trimmed = trimTrailingSeparators(value.trimmingCharacters(in: .whitespacesAndNewlines))
    if isDrivePath(trimmed) || trimmed.hasPrefix("\\\\") { return trimmed.replacingOccurrences(of: "/", with: "\\").lowercased() }
    return trimmed
  }

  static func trimTrailingSeparators(_ value: String) -> String {
    if value.isEmpty || value == "/" || value == "\\"
      || value.range(of: #"^[a-zA-Z]:[/\\]?$"#, options: .regularExpression) != nil
    {
      return value
    }
    let pattern = value.hasPrefix("/") ? #"/+$"# : #"[\\/]+$"#
    let trimmed = value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    if trimmed.isEmpty { return value }
    return trimmed.range(of: #"^[a-zA-Z]:$"#, options: .regularExpression) != nil ? trimmed + "\\" : trimmed
  }

  static func freshness(_ project: JSON) -> Double {
    Sidebar.ms(project["updatedAt"]) ?? Sidebar.ms(project["createdAt"]) ?? 0
  }

  static func replaces(_ existing: JSON, _ candidate: JSON) -> Bool {
    let delta = freshness(candidate) - freshness(existing)
    return delta > 0 || (delta == 0 && (existing.id ?? "").utf16.lexicographicallyPrecedes((candidate.id ?? "").utf16))
  }

  static func identitySource(_ projects: [JSON], winner: JSON) -> JSON {
    if let identity = winner["repositoryIdentity"], !identity.isNull { return winner }
    var freshest: JSON?
    for project in projects {
      guard let identity = project["repositoryIdentity"], !identity.isNull else { continue }
      if freshest == nil || replaces(freshest!, project) { freshest = project }
    }
    return freshest ?? winner
  }

  static func unique(_ values: [String?]) -> [String] {
    var seen = Set<String>()
    return values.compactMap { value in
      guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
        seen.insert(trimmed).inserted
      else { return nil }
      return trimmed
    }
  }

  /// `isSubfolderOfRepositoryGroup`.
  static func isSubfolder(_ member: Member, ofGroup key: String) -> Bool {
    guard let identity = member.identity, groupingKey(identity) == key else { return false }
    return relativePath(member.project, identity: identity)?.isEmpty == false
  }

  /// `deriveProjectGroupLabel`.
  static func label(key: String, representative: Member, members: [Member]) -> String {
    let renamed = unique(members.filter { $0.renamed && !isSubfolder($0, ofGroup: key) }.map(\.title))
    if renamed.count == 1 { return renamed[0] }
    let identities = members.map(\.identity)
    if identities.contains(where: { $0.flatMap(groupingKey).map { key.hasPrefix("\($0)::") } == true }) {
      return representative.title
    }
    let titles = unique(members.map(\.title))
    let displayNames = unique(identities.map { $0.flatMap(displayName) })
    let names = unique(identities.map { $0?["name"]?.string })
    if titles.count == 1,
      members.contains(where: \.renamed) || (!displayNames.contains(titles[0]) && !names.contains(titles[0]))
    {
      return titles[0]
    }
    if displayNames.count == 1 { return displayNames[0] }
    if names.count == 1 { return names[0] }
    if let identity = present(representative.project["repositoryIdentity"]), groupingKey(identity) == key {
      return displayName(identity) ?? identity["name"]?.string ?? representative.title
    }
    return representative.title
  }
}
