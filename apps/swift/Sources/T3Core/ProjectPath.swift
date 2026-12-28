import Foundation

/// Paths typed or browsed when adding a project (client-runtime `state/projects.ts`, `operations/projects.ts`).
public enum ProjectPath {
  static func isWindows(_ value: String) -> Bool { value.wholeMatch(of: /([A-Za-z]:([\\\/].*)?|\\\\.*)/) != nil }

  private static func separators(_ value: String) -> Set<Character> { value.hasPrefix("/") ? ["/"] : ["/", "\\"] }

  public static func separator(_ value: String) -> String {
    if isWindows(value) { return "\\" }
    return value.hasPrefix("/") || !value.contains("\\") ? "/" : "\\"
  }

  public static func isDirectory(_ value: String) -> Bool { value.last.map(separators(value).contains) ?? false }

  /// Whether text in the palette is a path to browse. Bare folder names are not.
  public static func isBrowsable(_ value: String, windows: Bool = false) -> Bool {
    ["./", "../", ".\\", "..\\", "/", "~/"].contains(where: value.hasPrefix) || windows && isWindows(value)
  }

  public static func isRelative(_ value: String) -> Bool {
    value == "." || value == ".." || ["./", "../", ".\\", "..\\"].contains(where: value.hasPrefix)
  }

  /// The folder being listed: everything up to the last separator.
  public static func directory(_ value: String) -> String {
    let separators = separators(value)
    return value.lastIndex(where: separators.contains).map { String(value[...$0]) } ?? value
  }

  /// What is typed after the last separator.
  public static func leaf(_ value: String) -> String {
    let separators = separators(value)
    return value.lastIndex(where: separators.contains).map { String(value[value.index(after: $0)...]) } ?? value
  }

  public static func asDirectory(_ value: String) -> String {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty || isDirectory(value) ? value : value + separator(value)
  }

  public static func appending(_ folder: String, to value: String) -> String { directory(value) + folder + separator(value) }

  static func trimmed(_ value: String) -> String {
    var value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    while value.count > 1, isDirectory(value), value != "~/", value.wholeMatch(of: /[A-Za-z]:[\\\/]/) == nil { value.removeLast() }
    return value
  }

  /// The folder above, with its separator; nil at a root.
  public static func parent(_ value: String) -> String? {
    let path = trimmed(value)
    if path == "/" || path == "~/" || path == "~" || path.wholeMatch(of: /[A-Za-z]:[\\\/]?/) != nil { return nil }
    let up = directory(path)
    return up == path ? nil : up
  }

  public static func title(_ value: String) -> String {
    let path = trimmed(value)
    return path.split(whereSeparator: separators(path).contains).last.map(String.init) ?? path
  }

  /// `resolveProjectPathForDispatch`: `.` and `..` worked out, relative paths from `cwd`.
  public static func resolve(_ value: String, cwd: String? = nil) -> String {
    var path = trimmed(value)
    if isRelative(path), let cwd { path = asDirectory(cwd) + path }
    let root = path.hasPrefix("~/") ? "~/" : path.hasPrefix("/") ? "/" : isWindows(path) ? String(path.prefix(3)) : ""
    guard !root.isEmpty else { return path }
    let separator = separator(path)
    let parts = path.dropFirst(root.count).split(whereSeparator: separators(path).contains).map(String.init)
    guard parts.contains(where: { $0 == "." || $0 == ".." }) else { return path }
    var kept: [String] = []
    for part in parts where part != "." {
      if part != ".." {
        kept.append(part)
      } else if root == "~/", kept.last == nil || kept.last == ".." {
        // The server resolves the home folder's parent.
        kept.append(part)
      } else {
        _ = kept.popLast()
      }
    }
    return trimmed(root + kept.joined(separator: separator))
  }

  /// `getAddProjectInitialQuery`: where browsing starts, from "Add project starts in".
  public static func start(_ setting: String?) -> String {
    let base = setting?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if base.isEmpty { return "~/" }
    let anchored = base == "~" || base.hasPrefix("~/") || base.hasPrefix("/") || isWindows(base) || isRelative(base)
    return asDirectory(anchored ? base : "~/" + base)
  }

  /// `getCloneDestinationPath`.
  public static func destination(_ directory: String, _ name: String) -> String {
    name.isEmpty ? directory : asDirectory(directory) + name
  }

  /// `getCloneDirectoryName`: the folder `git clone` would make.
  public static func cloneFolder(_ repository: String) -> String {
    var path = repository.trimmingCharacters(in: .whitespacesAndNewlines)
    if let scheme = path.range(of: "://") {
      path = String(path[scheme.upperBound...].prefix { $0 != "?" && $0 != "#" })
      if !path.contains("/") { return "" }
    }
    var parts = path.split(whereSeparator: { "/\\:".contains($0) }).map(String.init)
    if parts.last == ".git", parts.count > 1 { parts.removeLast() }
    let name = parts.last ?? ""
    let folder = name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    return folder == "." || folder == ".." ? "" : folder
  }

  /// `normalizePastedCloneUrl`: `owner/name` means GitHub, and a page inside a repository its repository.
  public static func cloneURL(_ pasted: String) -> String {
    let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9._-]+/) != nil {
      return "https://github.com/\(text.hasSuffix(".git") ? text : text + ".git")"
    }
    if let page = text.wholeMatch(of: /https?:\/\/(?:www\.)?github\.com\/([^\/?#]+)\/([^\/?#]+)(?:[\/?#].*)?/) {
      let name = page.2.hasSuffix(".git") ? String(page.2) : page.2 + ".git"
      return "https://github.com/\(page.1)/\(name)"
    }
    return text
  }

  /// packages/shared/src/path.ts `newProjectFolderName`.
  public static func newFolder(_ name: String) -> String {
    let plain = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    var slug = String(plain.replacing(/[^a-z0-9]+/, with: "-").drop { $0 == "-" }.prefix(64))
    while slug.last == "-" { slug.removeLast() }
    if slug.isEmpty { return "project" }
    return slug.wholeMatch(of: /con|prn|aux|nul|com[0-9]|lpt[0-9]/) == nil ? slug : slug + "-project"
  }

  /// `filterFilesystemBrowseEntries`, without its fuzzy matches: names that begin with, then that hold, what is typed.
  public static func matches(_ names: [String], typed: String) -> [String] {
    let listed = typed.hasPrefix(".") ? names : names.filter { !$0.hasPrefix(".") }
    if typed.isEmpty { return listed }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let starts = listed.filter { $0.range(of: typed, options: options.union(.anchored)) != nil }
    return starts + listed.filter { name in name.range(of: typed, options: options).map { $0.lowerBound > name.startIndex } ?? false }
  }

  /// `getFilesystemBrowseTabCompletion`: the only match, or what several begin with alike.
  public static func completion(_ names: [String], typed: String) -> (name: String, whole: Bool)? {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
    let starts = names.filter { typed.isEmpty || $0.range(of: typed, options: options) != nil }
    guard let first = starts.first else { return nil }
    if starts.count == 1 { return (first, true) }
    let shared = starts.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .caseInsensitive) }
    return shared.count > typed.count ? (shared, false) : nil
  }
}
