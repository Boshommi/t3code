import Foundation

/// How the viewer shows a file (packages/shared/src/filePreview.ts `filePreviewKind`).
/// Kinds this app has no viewer for are `other`, which Quick Look previews.
public enum FileKind: String, Sendable {
  case text, markdown, html, image, pdf, audio, video, table, other

  public init(name: String, mimeType: String? = nil) {
    let ext = (name.lowercased() as NSString).pathExtension
    if let known = Self.extensions[ext] {
      self = known
      return
    }
    let mime = mimeType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    self =
      switch mime {
      case "application/pdf": .pdf
      case "text/html": .html
      case "text/markdown", "text/x-markdown": .markdown
      case "text/csv", "text/tab-separated-values": .table
      case _ where mime.hasPrefix("image/"): .image
      case _ where mime.hasPrefix("video/"): .video
      case _ where mime.hasPrefix("audio/"): .audio
      // An unknown extension can still be source; the read reports binary contents.
      default: .text
      }
  }

  private static let extensions: [String: FileKind] = {
    var kinds: [String: FileKind] = [:]
    let groups: [(FileKind, String)] = [
      (.markdown, "md markdown mdown mkd mdx"), (.html, "html htm"), (.pdf, "pdf"), (.table, "csv tsv"),
      (.image, "png jpg jpeg gif webp avif bmp ico icns tif tiff heic heif svg"),
      (.video, "mp4 m4v mov webm mkv avi"), (.audio, "mp3 m4a wav aac flac ogg oga opus aiff aif caf"),
      (.other, "zip jar tar gz tgz dmg sqlite sqlite3 db doc docx xls xlsx ppt pptx odt ods odp rtf epub ttf otf woff woff2 pages numbers key usdz"),
    ]
    for (kind, names) in groups { for name in names.split(separator: " ") { kinds[String(name)] = kind } }
    return kinds
  }()
}

/// A file named by a link in a message, an address or a search hit.
public struct FileReference: Equatable, Sendable {
  /// Relative to the workspace when inside it, else absolute.
  public var path: String
  public var line: Int?
  public var endLine: Int?

  public init(path: String, line: Int? = nil, endLine: Int? = nil) {
    self.path = path
    self.line = line
    self.endLine = endLine
  }

  /// A markdown link's destination, or nil when it is not a file: web links and
  /// other schemes, and in-page anchors (apps/web/src/markdown-links.ts).
  public init?(href: String, cwd: String) {
    var text = href.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.hasPrefix("#"), !text.hasPrefix("//"), !text.hasPrefix("?") else { return nil }
    if text.lowercased().hasPrefix("file://") {
      text = String(text.dropFirst(7))
      if text.lowercased().hasPrefix("localhost/") { text = String(text.dropFirst(9)) }
      guard text.hasPrefix("/") else { return nil }
    } else if let scheme = text.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) {
      // `main.ts:12` reads as a scheme too; only a line number may follow it there.
      let rest = text[scheme.upperBound...]
      guard rest.wholeMatch(of: #/\d+(?:[:-]\d+)?/#) != nil, text[..<scheme.upperBound].contains(".") else { return nil }
    }
    var fragment = ""
    if let hash = text.lastIndex(of: "#") {
      fragment = String(text[hash...])
      text = String(text[..<hash])
    }
    text = text.removingPercentEncoding ?? text
    let position = Self.position(of: text, fragment: fragment)
    guard !position.path.isEmpty else { return nil }
    self.init(path: Self.relative(Self.resolve(position.path, cwd: cwd), to: cwd), line: position.line, endLine: position.endLine)
  }

  /// `splitFilePathPosition`: `:12`, `:12:4`, `:12-20`, `#L12`, `#L12C5-L14C2`.
  public static func position(of path: String, fragment: String) -> FileReference {
    if let match = path.wholeMatch(of: #/(.*?):(\d+)(?::(\d+)|-(\d+))?/#.dotMatchesNewlines()) {
      return numbered(String(match.1), String(match.2), match.4.map(String.init))
    }
    if let match = fragment.wholeMatch(of: #/#[Ll](\d+)(?:[Cc]\d+)?(?:-[Ll]?(\d+)(?:[Cc]\d+)?)?/#) {
      return numbered(path, String(match.1), match.2.map(String.init))
    }
    return FileReference(path: path)
  }

  /// What someone typed into "Go to file": a path, maybe with `:40`.
  public static func position(typed text: String) -> FileReference {
    position(of: text.trimmingCharacters(in: .whitespacesAndNewlines), fragment: "")
  }

  private static func numbered(_ path: String, _ line: String, _ end: String?) -> FileReference {
    let line = Int(line).flatMap { $0 > 0 ? $0 : nil }
    let end = end.flatMap { Int($0) }.flatMap { end in line.map { end > $0 } == true ? end : nil }
    return FileReference(path: path, line: line, endLine: end)
  }

  /// `resolveMarkdownLinkPath` on a POSIX host: `~/` from the home the folder sits in.
  public static func resolve(_ path: String, cwd: String) -> String {
    if path.hasPrefix("~/") {
      let home = cwd.range(of: "^/((Users|home)/[^/]+|root(?=/|$))", options: .regularExpression).map { String(cwd[$0]) }
      return home.map { $0 + path.dropFirst() } ?? path
    }
    if path.hasPrefix("/") { return path }
    var segments = cwd.split(separator: "/").map(String.init)
    for segment in path.split(separator: "/") {
      if segment == ".." { _ = segments.popLast() } else if segment != "." { segments.append(String(segment)) }
    }
    return "/" + segments.joined(separator: "/")
  }

  public static func relative(_ path: String, to cwd: String) -> String {
    let root = cwd.hasSuffix("/") ? cwd : cwd + "/"
    return path.hasPrefix(root) && path.count > root.count ? String(path.dropFirst(root.count)) : path
  }

  /// The selected lines as markdown for the composer: a link to them, then the code.
  public static func quote(path: String, lines: ClosedRange<Int>, code: String) -> String {
    let runs = code.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count)
    let fence = String(repeating: "`", count: max(3, (runs.max() ?? 0) + 1))
    let ext = (path as NSString).pathExtension.lowercased()
    let range = lines.count == 1 ? "L\(lines.lowerBound)" : "L\(lines.lowerBound)-L\(lines.upperBound)"
    let name = (path as NSString).lastPathComponent
    return "\(link(path, label: "\(name) \(range)", fragment: "#\(range)"))\n\(fence)\(ext)\n\(code)\n\(fence)\n"
  }

  /// composerTrigger.ts `serializeComposerFileLink`.
  public static func link(_ path: String, label: String? = nil, fragment: String = "") -> String {
    var label = label ?? (path as NSString).lastPathComponent
    for character in ["\\", "[", "]"] { label = label.replacingOccurrences(of: character, with: "\\" + character) }
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "()#?%:")
    return "[\(label)](\(path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)\(fragment))"
  }
}

/// A delimited file's rows (RFC 4180: quoted fields, doubled quotes, any newline).
public enum DelimitedText {
  public static func parse(_ text: String, separator: Character, maxRows: Int = .max) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field: [UInt8] = []
    var quoted = false
    let separator = separator.asciiValue ?? UInt8(ascii: ",")
    let bytes = Array(text.utf8)
    var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    var fieldStarted = false
    func endField() {
      row.append(String(decoding: field, as: UTF8.self))
      field.removeAll(keepingCapacity: true)
      fieldStarted = false
    }
    while index < bytes.count, rows.count < maxRows {
      let byte = bytes[index]
      if quoted {
        if byte == UInt8(ascii: "\"") {
          if index + 1 < bytes.count, bytes[index + 1] == byte {
            field.append(byte)
            index += 1
          } else {
            quoted = false
          }
        } else {
          field.append(byte)
        }
      } else if byte == UInt8(ascii: "\""), field.isEmpty, !fieldStarted {
        quoted = true
        fieldStarted = true
      } else if byte == separator {
        endField()
      } else if byte == 0x0A || byte == 0x0D {
        if byte == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A { index += 1 }
        endField()
        rows.append(row)
        row = []
      } else {
        field.append(byte)
        fieldStarted = true
      }
      index += 1
    }
    if rows.count < maxRows, !field.isEmpty || fieldStarted || !row.isEmpty {
      endField()
      rows.append(row)
    }
    return rows
  }
}
