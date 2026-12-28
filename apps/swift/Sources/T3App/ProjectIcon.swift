import AppKit
import SwiftUI
import Synchronization
import T3Core
import T3Net

/// projectIconColors.ts, by contracts `ProjectIconColor`.
enum ProjectIconColor {
  static let names = [
    "gray", "red", "orange", "amber", "yellow", "lime", "green", "emerald", "teal", "cyan", "sky", "blue", "indigo",
    "violet", "purple", "fuchsia", "pink", "rose",
  ]

  static func color(_ name: String?) -> Color {
    let name = name.flatMap { names.contains($0) ? $0 : nil } ?? "blue"
    return .tw("\(name)-600", dark: "\(name)-400")
  }

  static func swatch(_ name: String) -> Color { .tw("\(name)-500") }

  /// projectIdentity.ts `projectColor`.
  static func name(for project: String) -> String {
    let seed = project.precomposedStringWithCompatibilityMapping
      .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var index = 0
    for scalar in (seed.isEmpty ? "project" : seed).unicodeScalars {
      index = (index * 31 + Int(scalar.value)) % names.count
    }
    return names[index]
  }
}

/// ProjectMonogram.tsx: up to two letters on a tile tinted with their color.
struct ProjectMonogram: View {
  private let text: String
  private let color: Color
  private let size: CGFloat

  /// The letters and color the web derives from a project's name.
  init(name: String, size: CGFloat = 16) {
    self.init(text: Self.letters(name), color: ProjectIconColor.color(ProjectIconColor.name(for: name)), size: size)
  }

  init(text: String, color: Color, size: CGFloat = 16) {
    self.text = text
    self.color = color
    self.size = size
  }

  var body: some View {
    let side = Zoom.px(size)
    MonogramShape(text: text).fill(color)
      .frame(width: side, height: side)
      .background(color.opacity(0.14), in: rounded(side / 4))
      .accessibilityHidden(true)
  }

  /// packages/shared/src/projectMonogram.ts, with Swift's characters for its conjunct rules.
  static func letters(_ name: String) -> String {
    let words = name.precomposedStringWithCompatibilityMapping.split { !($0.isLetter || $0.isNumber) }.map(Array.init)
    guard let word = words.first, let first = word.first else { return "PR" }
    if let scalar = first.unicodeScalars.first, isIdeographic(scalar) { return String(first) }
    let second = word.dropFirst().first(where: \.isNumber) ?? (words.count > 1 ? words.last!.first : word.last) ?? first
    return [first, second].map { String($0.uppercased().prefix(1)) }.joined()
  }

  /// Han, kana and Hangul: one glyph fills the tile.
  private static func isIdeographic(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x1100...0x11FF, 0x3005...0x3007, 0x3041...0x30FF, 0x3130...0x318F, 0x31F0...0x31FF, 0x3400...0x4DBF,
      0x4E00...0x9FFF, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
    default: false
    }
  }
}

/// The letters as an outline: the web squeezes them to 12 of the tile's 16 units, which no font size does.
private struct MonogramShape: Shape {
  let text: String

  func path(in rect: CGRect) -> Path {
    let scale = rect.width / 16
    // Browsers put a baseline on a whole screen pixel.
    let baseline = (10.8 * scale * 2).rounded() / 2
    return Path(Self.outline(text))
      .applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: rect.minX, ty: rect.minY + baseline))
  }

  private struct Outline: @unchecked Sendable { let path: CGPath }
  private static let outlines = Mutex<[String: Outline]>([:])

  /// In the web's 16-unit tile: 8.25 px bold code font, centered at 8, above a baseline at 0.
  private static func outline(_ text: String) -> CGPath {
    if let known = outlines.withLock({ $0[text] }) { return known.path }
    let font = FontSettings.shared.nsFont(8.25, weight: .bold, mono: true)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    let stretch = width > 0 ? (text.count == 1 ? 6 : 12) / width : 1
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
      let count = CTRunGetGlyphCount(run)
      var glyphs = [CGGlyph](repeating: 0, count: count)
      var positions = [CGPoint](repeating: .zero, count: count)
      CTRunGetGlyphs(run, CFRange(), &glyphs)
      CTRunGetPositions(run, CFRange(), &positions)
      let attributes = CTRunGetAttributes(run) as NSDictionary
      guard let used = attributes[kCTFontAttributeName] else { continue }
      for (glyph, position) in zip(glyphs, positions) {
        guard let letter = CTFontCreatePathForGlyph(used as! CTFont, glyph, nil) else { continue }
        path.addPath(
          letter,
          transform: CGAffineTransform(
            a: stretch, b: 0, c: 0, d: -1, tx: 8 + (position.x - width / 2) * stretch, ty: -position.y))
      }
    }
    let result = Outline(path: path)
    outlines.withLock { $0[text] = result }
    return result.path
  }
}

/// ProjectFavicon.tsx: the icon chosen for a project, else the one in its repository, else its letters.
struct ProjectFavicon: View {
  let title: String
  /// The project's `projectIcon`.
  var icon: JSON?
  var source: Source?
  var size: CGFloat = 14
  @State private var loaded: NSImage?

  var body: some View {
    let side = Zoom.px(size)
    Group {
      switch icon?["kind"]?.string {
      case "monogram":
        ProjectMonogram(text: icon?["text"]?.string ?? "", color: ProjectIconColor.color(icon?["color"]?.string), size: size)
      case "emoji":
        Text(icon?["emoji"]?.string ?? "").font(.system(size: side * 0.8)).fixedSize()
      case "lucide":
        Icon(icon?["name"]?.string.flatMap(Lucide.init(named:)) ?? .folderCode, size: size)
          .foregroundStyle(ProjectIconColor.color(icon?["color"]?.string))
      default:
        if let image = loaded ?? source.flatMap({ Self.cache[$0] ?? nil }) {
          Image(nsImage: image).resizable().interpolation(.high).scaledToFit().clipShape(rounded(side / 4))
        } else if title.allSatisfy(\.isWhitespace) {
          Icon(.folderCode, size: size).foregroundStyle(Theme.iconMuted)
        } else {
          ProjectMonogram(name: title, size: size)
        }
      }
    }
    .frame(width: side, height: side)
    .accessibilityHidden(true)
    .task(id: source) {
      guard icon?["kind"] == nil, let source else { return }
      loaded = await Self.image(source)
    }
  }

  /// Where the server looks for a repository's icon (`assets.createUrl` `project-favicon`).
  struct Source: Hashable {
    let connection: RpcConnection
    let root: String
    let path: String?

    static func == (a: Source, b: Source) -> Bool { a.connection === b.connection && a.root == b.root && a.path == b.path }
    func hash(into hasher: inout Hasher) {
      hasher.combine(ObjectIdentifier(connection))
      hasher.combine(root)
      hasher.combine(path)
    }
  }

  /// A project without an icon is kept as `nil`, so it is asked about once.
  private static var cache: [Source: NSImage?] = [:]

  static func image(_ source: Source) async -> NSImage? {
    if let hit = cache[source] { return hit }
    var resource: [String: JSON] = ["_tag": "project-favicon", "cwd": .string(source.root)]
    if let path = source.path { resource["path"] = .string(path) }
    guard let result = try? await source.connection.call("assets.createUrl", payload: ["resource": .object(resource)]),
      let relative = result["relativeUrl"]?.string, let url = source.connection.resolve(relative)
    else { return nil }
    // packages/shared/src/projectFavicon.ts: the server names a missing icon with this marker.
    guard url.lastPathComponent != "project-favicon-missing",
      let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data)
    else {
      cache[source] = .some(nil)
      return nil
    }
    cache[source] = image
    return image
  }
}
