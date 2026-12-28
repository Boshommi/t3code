import Compression
import CryptoKit
import Foundation

/// packages/shared/src/openVsxThemes.ts: community color themes from Open VSX, which come as VS Code extensions.
public enum OpenVSX {
  public enum Sort: String, CaseIterable, Sendable {
    case downloads = "downloadCount"
    case rating, timestamp, relevance
  }

  public struct Extension: Identifiable, Hashable, Sendable {
    public let id, collectionId, name, publisher, description, version, license: String
    public let downloads: Int
    public let icon, source: URL?
    let manifest, checksum, package: URL
  }

  private static let packageLimit = 20 << 20
  private static let fileLimit = 256 << 10
  private static let themeLimit = 40
  private static let includeDepth = 8
  private static let licenses: Set<String> = [
    "0BSD", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "CC0-1.0", "ISC", "MIT", "MPL-2.0", "Unlicense",
  ]

  // MARK: Search

  public static func search(_ query: String, sort: Sort) async throws -> [Extension] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return [] }
    var url = URLComponents(string: "https://open-vsx.org/api/-/search")!
    url.queryItems = [
      .init(name: "query", value: query), .init(name: "category", value: "Themes"), .init(name: "sortBy", value: sort.rawValue),
      .init(name: "sortOrder", value: "desc"), .init(name: "size", value: "16"),
    ]
    let data = try await fetch(
      url.url!, limit: 512 << 10, timeout: 10, failure: "Open VSX search is unavailable right now.",
      tooLarge: "Open VSX returned an unexpectedly large response.")
    guard let found = (try? JSON.parse(String(decoding: data, as: UTF8.self)))?["extensions"]?.array
    else { throw ThemeFileError("Open VSX returned an unreadable search response.") }
    let names = found.prefix(16).compactMap { item -> (String, String)? in
      guard let namespace = item["namespace"]?.string, let name = item["name"]?.string, !namespace.isEmpty, !name.isEmpty else { return nil }
      return (namespace, name)
    }
    let details = await withTaskGroup(of: (Int, Result<Extension?, any Error>).self) { group in
      for (index, (namespace, name)) in names.enumerated() {
        group.addTask {
          do { return (index, .success(try await detail(namespace, name))) } catch { return (index, .failure(error)) }
        }
      }
      var results: [(Int, Result<Extension?, any Error>)] = []
      for await result in group { results.append(result) }
      return results.sorted { $0.0 < $1.0 }.compactMap { try? $0.1.get() as Extension?? }
    }
    try Task.checkCancellation()
    if !names.isEmpty, details.isEmpty { throw ThemeFileError("Open VSX theme details are unavailable right now.") }
    return Array(details.compactMap { $0 }.prefix(8))
  }

  /// Nil for extensions that cannot be imported: no themes, another license, or too large.
  private static func detail(_ namespace: String, _ name: String) async throws -> Extension? {
    let url = URL(string: "https://open-vsx.org/api")!.appending(components: namespace, name)
    let failure = "Open VSX theme details are unavailable."
    let data = try await fetch(url, limit: fileLimit, timeout: 10, failure: failure, tooLarge: failure)
    guard let found = try parse(JSON.parse(String(decoding: data, as: UTF8.self))) else { return nil }
    var head = URLRequest(url: found.package, timeoutInterval: 10)
    head.httpMethod = "HEAD"
    async let package = URLSession.shared.data(for: head).1
    let manifest = try json(await fetch(found.manifest, limit: fileLimit, timeout: 10, failure: failure, tooLarge: failure), "Extension manifest")
    guard let response = try await package as? HTTPURLResponse, response.statusCode == 200, response.expectedContentLength <= Int64(packageLimit),
      !themes(manifest).isEmpty, licensed(manifest, found.license)
    else { return nil }
    return found
  }

  static func parse(_ value: JSON) throws -> Extension? {
    let text = { (key: String) in value[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    let own = { (key: String) -> URL? in
      guard let url = value["files"]?[key]?.string.flatMap(URL.init(string:)), url.scheme == "https", url.host()?.lowercased() == "open-vsx.org"
      else { return nil }
      return url
    }
    let (namespace, name, version, license) = (text("namespace"), text("name"), text("version"), text("license"))
    guard !namespace.isEmpty, !name.isEmpty, !version.isEmpty, let manifest = own("manifest"), let checksum = own("sha256"),
      let package = own("download")
    else { throw ThemeFileError("Open VSX returned malformed theme details.") }
    guard licenses.contains(license) else { return nil }
    let source = ["repository", "homepage", "url"].lazy.compactMap { key -> URL? in
      guard let url = (value[key]?.string ?? value[key]?["url"]?.string).flatMap(URL.init(string:)), url.scheme == "https", url.user == nil,
        url.password == nil
      else { return nil }
      return url
    }.first
    let id = "\(namespace).\(name)"
    let collection = "open-vsx:\(id.lowercased())"
    return Extension(
      id: id, collectionId: collection.wholeMatch(of: /[a-z0-9][a-z0-9.:-]{0,127}/) != nil ? collection : "open-vsx:\(hash(id))",
      name: text("displayName").isEmpty ? name : text("displayName"), publisher: namespace, description: value["description"]?.string ?? "",
      version: version, license: license, downloads: value["downloadCount"]?.int ?? 0, icon: own("icon"), source: source, manifest: manifest,
      checksum: checksum, package: package)
  }

  // MARK: Import

  public static func themes(of found: Extension) async throws -> [ThemePalette] {
    let manifest = try await json(
      fetch(
        found.manifest, limit: fileLimit, failure: "That Open VSX extension has no readable manifest.",
        tooLarge: "That Open VSX extension manifest is too large."), "Extension manifest")
    try check(themes(manifest))
    let package = try await fetch(
      found.package, limit: packageLimit, failure: "That Open VSX theme could not be downloaded.",
      tooLarge: "That theme extension is too large to import safely.")
    let checksum = try await fetch(
      found.checksum, limit: 256, failure: "That Open VSX theme has no readable checksum.",
      tooLarge: "That Open VSX checksum response is invalid.")
    guard let expected = String(decoding: checksum, as: UTF8.self).split(whereSeparator: \.isWhitespace).first?.lowercased(),
      expected.wholeMatch(of: /[a-f\d]{64}/) != nil
    else { throw ThemeFileError("That Open VSX theme has an invalid checksum.") }
    guard SHA256.hash(data: package).map({ String(format: "%02x", $0) }).joined() == expected
    else { throw ThemeFileError("That Open VSX theme failed its integrity check.") }
    try Task.checkCancellation()
    return try themes(in: package, of: found)
  }

  static func themes(in package: Data, of found: Extension) throws -> [ThemePalette] {
    var reader = PackageReader(zip: try ZipArchive(package))
    let manifest = try json(reader.zip.read("extension/package.json", as: "Extension manifest", limit: fileLimit), "Extension manifest")
    guard let publisher = manifest["publisher"]?.string, let name = manifest["name"]?.string,
      "\(publisher).\(name)".lowercased() == found.id.lowercased(), manifest["version"]?.string == found.version
    else { throw ThemeFileError("That extension package does not match the selected Open VSX theme.") }
    guard licensed(manifest, found.license) else { throw ThemeFileError("That extension package does not match its advertised license.") }
    let contributions = themes(manifest)
    try check(contributions)

    var parsed: [(theme: ThemePalette, path: String)] = []
    for contribution in contributions {
      do {
        guard let stated = contribution["path"]?.string else { throw ThemeFileError("theme path is missing") }
        let path = try PackageReader.path(stated)
        var theme = try reader.theme(path)
        let label = contribution["label"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        theme["displayName"] = .string(label.isEmpty ? found.name : label)
        switch contribution["uiTheme"]?.string {
        case "vs": theme["type"] = "light"
        case "vs-dark": theme["type"] = "dark"
        case "hc-black": theme["type"] = "hc-black"
        case "hc-light": theme["type"] = "hc-light"
        default: break
        }
        parsed.append((try ThemePalette.vsCode(.object(theme)), path))
      } catch {
        throw ThemeFileError("One or more color themes in that extension could not be imported safely.")
      }
    }

    // Ids come from the file, so an update finds the themes it replaces.
    var uses: [String: Int] = [:]
    let sources = parsed.map { entry -> String in
      let use = uses[entry.path, default: 0]
      uses[entry.path] = use + 1
      return use == 0 ? entry.path : "\(entry.path)\0\(use)"
    }
    let themeId = { (source: String) in "ovx-theme-\(hash("\(found.id.lowercased()):\(source)"))" }
    let named = zip(ThemePalette.distinct(parsed.map { ($0.theme, $0.path.split(separator: "/").last.map(String.init)) }), sources)
      .map { $0.with(id: themeId($1)) }
    let paired = ThemePalette.paired(named) { themeId([$0.id, $1.id].sorted().joined(separator: ":")) }

    let labels = Set(paired.map { ThemePalette.id(name: $0.label) })
    var seen: Set<String> = []
    let fallback = String(found.collectionId.prefix(48))
    let title = ThemePalette.truncated(found.name).trimmingCharacters(in: .whitespaces)
    let collection = ThemePalette.Collection(id: found.collectionId, label: title.isEmpty ? fallback : title)
    return paired.map { theme in
      var theme = theme
      if !seen.insert(ThemePalette.id(name: theme.label)).inserted {
        for number in 2..<100 {
          let label = ThemePalette.numbered(theme.label, " \(number)")
          let id = ThemePalette.id(name: label)
          if !labels.contains(id), seen.insert(id).inserted {
            theme = theme.with(label: label)
            break
          }
        }
      }
      return theme.with(collection: collection)
    }
  }

  // MARK: Parts

  private static func check(_ contributions: [JSON]) throws {
    if contributions.isEmpty { throw ThemeFileError("That extension does not contain color themes.") }
    if contributions.count > themeLimit { throw ThemeFileError("That extension contains too many color themes to import safely.") }
  }

  private static func themes(_ manifest: JSON) -> [JSON] { manifest["contributes"]?["themes"]?.array?.filter { $0.object != nil } ?? [] }

  private static func licensed(_ manifest: JSON, _ license: String) -> Bool {
    manifest["license"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == license.lowercased()
  }

  private static func hash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
  }

  fileprivate static func json(_ data: Data, _ description: String) throws -> JSON {
    guard let object = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed), object is [String: Any]
    else { throw ThemeFileError("\(description) is not valid JSON.") }
    return JSON(foundation: object)
  }

  private static func fetch(_ url: URL, limit: Int, timeout: TimeInterval = 60, failure: String, tooLarge: String) async throws -> Data {
    do {
      let (bytes, response) = try await URLSession.shared.bytes(for: URLRequest(url: url, timeoutInterval: timeout))
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ThemeFileError(failure) }
      guard response.expectedContentLength <= Int64(limit) else { throw ThemeFileError(tooLarge) }
      var data = Data()
      data.reserveCapacity(max(0, Int(response.expectedContentLength)))
      for try await byte in bytes {
        data.append(byte)
        if data.count > limit { throw ThemeFileError(tooLarge) }
      }
      return data
    } catch let error as URLError where error.code == .timedOut {
      throw ThemeFileError("Open VSX took too long to respond.")
    } catch let error as URLError where error.code != .cancelled {
      throw ThemeFileError(failure)
    }
  }

  /// Theme files of one package, with what they include.
  private struct PackageReader {
    let zip: ZipArchive
    private var cache: [String: [String: JSON]] = [:]
    private var files = 0

    init(zip: ZipArchive) { self.zip = zip }

    mutating func theme(_ path: String, above: Set<String> = []) throws -> [String: JSON] {
      if above.count >= includeDepth { throw ThemeFileError("Theme includes are nested too deeply.") }
      if above.contains(path) { throw ThemeFileError("Theme includes contain a cycle.") }
      if let cached = cache[path] { return cached }
      let file = try json(read(path), path)
      var colors = file["colors"]?.object?.filter { ($0.value.string?.count ?? .max) <= 128 } ?? [:]
      var tokens = Array(file["tokenColors"]?.array?.prefix(2_000) ?? [])
      if let textMate = file["tokenColors"]?.string, !textMate.trimmingCharacters(in: .whitespaces).isEmpty {
        guard let list = try PropertyListSerialization.propertyList(from: read(Self.path(textMate, from: path)), format: nil) as? [String: Any],
          let settings = list["settings"] as? [Any], case .array(let rules) = Self.plain(settings)
        else { throw ThemeFileError("not a TextMate theme") }
        tokens = Array(rules.prefix(2_000))
        // VS Code turns a token file's unscoped rule into the editor foreground.
        if let foreground = tokens.last(where: { $0["scope"] == nil && $0["settings"] != nil })?["settings"]?["foreground"] {
          colors["editor.foreground"] = foreground
        }
      }
      if let include = file["include"]?.string {
        let base = try theme(Self.path(include, from: path), above: above.union([path]))
        colors = (base["colors"]?.object ?? [:]).merging(colors) { _, own in own }
        tokens = (base["tokenColors"]?.array ?? []) + tokens
      }
      let result: [String: JSON] = ["colors": .object(colors), "tokenColors": .array(tokens)]
      cache[path] = result
      return result
    }

    private mutating func read(_ path: String) throws -> Data {
      files += 1
      if files > themeLimit * includeDepth { throw ThemeFileError("That extension references too many theme files.") }
      return try zip.read(path, as: path, limit: fileLimit)
    }

    /// Property lists hold dates and data, which JSON does not and themes do not use.
    private static func plain(_ value: Any) -> JSON {
      switch value {
      case let text as String: .string(text)
      case let list as [Any]: .array(list.map(plain))
      case let items as [String: Any]: .object(items.mapValues(plain))
      default: .null
      }
    }

    static func path(_ path: String, from base: String = "extension/") throws -> String {
      guard path.utf16.count <= 1_024, !path.contains("\0"), !path.hasPrefix("/"), path.prefixMatch(of: /[a-zA-Z]:/) == nil
      else { throw ThemeFileError("Theme path is not a safe relative package path.") }
      var segments = base.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
      for segment in path.replacing("\\", with: "/").split(separator: "/") where segment != "." {
        if segment != ".." {
          segments.append(String(segment))
        } else if segments.count > 1 {
          segments.removeLast()
        } else {
          throw ThemeFileError("Theme path escapes the extension package.")
        }
      }
      return (segments.first == "extension" ? segments : ["extension"] + segments).joined(separator: "/")
    }
  }
}

/// Reads files out of a zip in memory, within limits that keep a hostile package harmless.
struct ZipArchive {
  private struct Entry { let method, compressed, size, offset: Int }

  private let bytes: [UInt8]
  private var entries: [String: Entry] = [:]

  init(_ data: Data) throws {
    let bytes = [UInt8](data)
    let int = { (at: Int, count: Int) in (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
    let last = bytes.count - 22
    guard last >= 0,
      let end = stride(from: last, through: max(0, bytes.count - 65_557), by: -1)
        .first(where: { int($0, 4) == 0x0605_4B50 && $0 + 22 + int($0 + 20, 2) == bytes.count })
    else { throw ThemeFileError("That extension package has no ZIP directory.") }
    let invalid = ThemeFileError("That extension package has an invalid ZIP directory.")
    var at = int(end + 16, 4)
    guard at + int(end + 12, 4) == end else { throw invalid }
    var (count, total) = (0, 0)
    while at < end {
      guard at + 46 <= end, int(at, 4) == 0x0201_4B50 else { throw invalid }
      count += 1
      if count > 5_000 { throw ThemeFileError("That extension package has too many files.") }
      let (compressed, size, name) = (int(at + 20, 4), int(at + 24, 4), int(at + 28, 2))
      if compressed == 0xFFFF_FFFF || size == 0xFFFF_FFFF { throw ThemeFileError("That extension package has unsupported ZIP64 metadata.") }
      total += size
      if total > 100 << 20 { throw ThemeFileError("That extension package expands beyond the safe import limit.") }
      if size > 0, compressed == 0 || size / compressed > 200 { throw ThemeFileError("That extension package has an unsafe compression ratio.") }
      guard at + 46 + name <= end else { throw invalid }
      entries[String(decoding: bytes[(at + 46)..<(at + 46 + name)], as: UTF8.self)] = Entry(
        method: int(at + 10, 2), compressed: compressed, size: size, offset: int(at + 42, 4))
      at += 46 + name + int(at + 30, 2) + int(at + 32, 2)
    }
    guard at == end else { throw invalid }
    self.bytes = bytes
  }

  func read(_ path: String, as description: String, limit: Int) throws -> Data {
    guard let entry = entries[path] else { throw ThemeFileError("\(description) is missing from the extension package.") }
    guard entry.size <= limit else { throw ThemeFileError("\(description) is too large.") }
    let broken = ThemeFileError("That Open VSX extension package could not be opened.")
    let header = entry.offset
    guard header + 30 <= bytes.count else { throw broken }
    let int = { (at: Int) in Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    let start = header + 30 + int(header + 26) + int(header + 28)
    guard start + entry.compressed <= bytes.count else { throw broken }
    let body = bytes[start..<(start + entry.compressed)]
    if entry.method == 0 { return Data(body) }
    guard entry.method == 8 else { throw broken }
    if entry.size == 0 { return Data() }
    var output = [UInt8](repeating: 0, count: entry.size)
    let written = body.withUnsafeBufferPointer {
      compression_decode_buffer(&output, entry.size, $0.baseAddress!, $0.count, nil, COMPRESSION_ZLIB)
    }
    guard written == entry.size else { throw broken }
    return Data(output)
  }
}
