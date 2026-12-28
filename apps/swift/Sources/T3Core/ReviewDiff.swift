import Foundation

/// `PullRequestReviewPosition`: one line of a diff a comment can sit on.
public enum ReviewPosition: Codable, Equatable, Hashable, Sendable {
  case added(new: Int)
  case deleted(old: Int)
  case context(old: Int, new: Int)

  public var line: Int {
    switch self {
    case .added(let new), .context(_, let new): new
    case .deleted(let old): old
    }
  }

  public var payload: JSON {
    switch self {
    case .added(let new): ["kind": "added", "newLine": .number(Double(new))]
    case .deleted(let old): ["kind": "deleted", "oldLine": .number(Double(old))]
    case .context(let old, let new):
      ["kind": "context", "oldLine": .number(Double(old)), "newLine": .number(Double(new)), "side": "right"]
    }
  }
}

/// One file of a git patch with its line numbers, for reviews and the Diff pane.
public struct ReviewDiffFile: Identifiable, Equatable, Sendable {
  public enum Kind: Sendable { case context, added, removed, hunk, note }

  public struct Row: Identifiable, Equatable, Sendable {
    /// Unique within the file, in order.
    public let id: Int
    public let kind: Kind
    /// Without the leading marker.
    public let text: String
    public let old: Int?
    public let new: Int?
    public let hunk: Int
    /// Read from the file, not from the patch, so hosts take no comment on it.
    public var isExpanded = false

    public var position: ReviewPosition? {
      if isExpanded { return nil }
      return switch (kind, old, new) {
      case (.added, _, let new?): .added(new: new)
      case (.removed, let old?, _): .deleted(old: old)
      case (.context, let old?, let new?): .context(old: old, new: new)
      default: nil
      }
    }
  }

  public enum Change: String, Sendable { case added, deleted, renamed, modified }

  public var path: String
  /// Set when it differs from `path`.
  public var oldPath: String?
  public var change: Change = .modified
  public var isBinary = false
  /// The last line shown is the file's last one.
  public var isComplete = false
  /// The new side's blob, as `setFilesViewed` pins it.
  public var newObjectId: String?
  public var rows: [Row] = []
  public var additions = 0
  public var deletions = 0
  public var id: String { path }

  public init(path: String) { self.path = path }

  /// The row a review thread sits on; nil when this diff does not show that line.
  public func row(line: Int, left: Bool) -> Int? {
    rows.firstIndex { left ? $0.old == line && $0.kind != .hunk : $0.new == line && $0.kind != .hunk }
  }

  /// `resolveDiffReviewAnchor`: the last line of the selection, with its first line when the host
  /// takes ranges and both ends sit in one hunk. `to` is where the selection ended.
  public func anchor(from: Int, to: Int, ranged: Bool) -> (position: ReviewPosition, start: ReviewPosition?)? {
    guard rows.indices.contains(from), rows.indices.contains(to), let last = rows[to].position else { return nil }
    guard ranged, from != to, let first = rows[from].position, rows[from].hunk == rows[to].hunk else { return (last, nil) }
    return from < to ? (last, first) : (first, last)
  }

  /// `parse` on the concurrent pool: a large diff takes long enough to drop frames.
  @concurrent public static func parsed(_ patch: String) async -> [ReviewDiffFile] { parse(patch) }

  public static func parse(_ patch: String) -> [ReviewDiffFile] {
    var files: [ReviewDiffFile] = []
    var file: ReviewDiffFile?
    var (oldLine, newLine, oldLeft, newLeft, hunk) = (0, 0, 0, 0, -1)
    func flush() {
      if let file { files.append(file) }
      file = nil
    }
    func add(_ kind: Kind, _ text: String, old: Int? = nil, new: Int? = nil) {
      let id = file?.rows.count ?? 0
      file?.rows.append(Row(id: id, kind: kind, text: text, old: old, new: new, hunk: hunk))
    }
    // Split on bytes: "\r\n" is one Character, and "+" joins a combining mark that follows it.
    for bytes in patch.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
      var bytes = bytes
      if bytes.last == 0x0D { bytes = bytes.dropLast() }
      if oldLeft > 0 || newLeft > 0 {
        let text = String(Substring(bytes.dropFirst()))
        switch bytes.first {
        case 0x2B:
          add(.added, text, new: newLine)
          file?.additions += 1
          newLine += 1
          newLeft -= 1
          continue
        case 0x2D:
          add(.removed, text, old: oldLine)
          file?.deletions += 1
          oldLine += 1
          oldLeft -= 1
          continue
        case 0x5C:
          add(.note, text.trimmingCharacters(in: .whitespaces))
          continue
        case 0x20, nil:
          add(.context, text, old: oldLine, new: newLine)
          oldLine += 1
          newLine += 1
          oldLeft -= 1
          newLeft -= 1
          continue
        default:
          // The counts promised more lines than the patch holds.
          (oldLeft, newLeft) = (0, 0)
        }
      }
      let line = String(Substring(bytes))
      if line.hasPrefix("diff --git ") {
        flush()
        hunk = -1
        file = ReviewDiffFile(path: headerPath(String(line.dropFirst(11))))
      } else if line.hasPrefix("@@ "), let ranges = hunkRanges(line) {
        if file == nil { file = ReviewDiffFile(path: "") }
        hunk += 1
        (oldLine, oldLeft, newLine, newLeft) = ranges
        add(.hunk, line, old: oldLine, new: newLine)
      } else if line.hasPrefix("\\ ") {
        add(.note, String(line.dropFirst(2)))
      } else if line.hasPrefix("--- ") {
        // Patches without a git header start at their old name.
        if file == nil || hunk >= 0 {
          flush()
          hunk = -1
          file = ReviewDiffFile(path: "")
        }
        if let path = namePath(String(line.dropFirst(4))) {
          if file?.path.isEmpty == true || file?.change == .deleted { file?.path = path }
          file?.oldPath = path
        }
      } else if line.hasPrefix("+++ ") {
        if let path = namePath(String(line.dropFirst(4))) { file?.path = path }
      } else if line.hasPrefix("rename from ") || line.hasPrefix("copy from ") {
        file?.change = .renamed
        file?.oldPath = unquoted(String(line[line.index(after: line.range(of: "from")!.upperBound)...]))
      } else if line.hasPrefix("rename to ") || line.hasPrefix("copy to ") {
        file?.path = unquoted(String(line[line.index(after: line.range(of: " to")!.upperBound)...]))
      } else if line.hasPrefix("new file") {
        file?.change = .added
      } else if line.hasPrefix("deleted file") {
        file?.change = .deleted
      } else if line.hasPrefix("index ") {
        let ids = line.dropFirst(6).prefix { $0 != " " }
        if let range = ids.range(of: "..") { file?.newObjectId = String(ids[range.upperBound...]) }
      } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
        file?.isBinary = true
      }
    }
    flush()
    return files.map { file in
      var file = file
      if file.oldPath == file.path { file.oldPath = nil }
      return file
    }
  }

  private static func hunkRanges(_ line: String) -> (Int, Int, Int, Int)? {
    let parts = line.split(separator: " ")
    guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
    let range = { (part: Substring) -> (Int, Int)? in
      let numbers = part.dropFirst().split(separator: ",").map { Int($0) }
      guard let start = numbers.first ?? nil else { return nil }
      return (start, numbers.count > 1 ? numbers[1] ?? 1 : 1)
    }
    guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
    return (old.0, old.1, new.0, new.1)
  }

  /// The name in `a/x b/x`. Later lines give the exact one; only mode changes and binaries lack them.
  private static func headerPath(_ header: String) -> String {
    if header.hasPrefix("\""), let end = header.dropFirst().range(of: "\" ")?.lowerBound {
      return namePath(String(header[...end])) ?? header
    }
    let half = (header.count - 1) / 2
    let (left, right) = (header.prefix(half), header.suffix(half))
    if left.dropFirst(2) == right.dropFirst(2) { return String(right.dropFirst(2)) }
    return header.components(separatedBy: " b/").last ?? header
  }

  private static func namePath(_ raw: String) -> String? {
    let name = unquoted(raw.hasPrefix("\"") ? raw : raw.components(separatedBy: "\t")[0])
    if name == "/dev/null" { return nil }
    return name.hasPrefix("a/") || name.hasPrefix("b/") ? String(name.dropFirst(2)) : name
  }

  /// Git's C-style quoting: `"caf\303\251.txt"`.
  private static func unquoted(_ raw: String) -> String {
    guard raw.hasPrefix("\""), let end = raw.dropFirst().lastIndex(of: "\"") else { return raw }
    var bytes: [UInt8] = []
    var rest = Array(raw[raw.index(after: raw.startIndex)..<end].utf8)[...]
    let escapes: [UInt8: UInt8] = [0x6E: 0x0A, 0x74: 0x09, 0x72: 0x0D, 0x61: 0x07, 0x62: 0x08, 0x66: 0x0C, 0x76: 0x0B]
    while let byte = rest.popFirst() {
      guard byte == 0x5C, let next = rest.first else {
        bytes.append(byte)
        continue
      }
      if (0x30...0x37).contains(next) {
        bytes.append(rest.prefix(3).reduce(0) { $0 &* 8 &+ ($1 &- 0x30) })
        rest = rest.dropFirst(3)
      } else {
        bytes.append(escapes[next] ?? next)
        rest = rest.dropFirst()
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}
