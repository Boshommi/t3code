import AppKit
import SwiftUI
import T3Core

/// One of the web's own icons, drawn from its SVG: `BrandIcon(.gitHub, size: 16)`. A drawing in
/// `currentColor` takes the foreground style, the rest keep their colors.
struct BrandIcon: View {
  @Environment(\.colorScheme) private var scheme
  private let brand: Brand
  private let size: CGFloat

  init(_ brand: Brand, size: CGFloat = 16) {
    self.brand = brand
    self.size = size
  }

  /// An editor from contracts `EditorId`.
  init?(editor id: String, size: CGFloat = 16) {
    guard let brand = Brand.editors[id] else { return nil }
    self.init(brand, size: size)
  }

  var body: some View {
    Image(nsImage: Self.image(brand, dark: scheme == .dark)).resizable().scaledToFit()
      .frame(width: Zoom.px(size), height: Zoom.px(size))
  }

  private struct Key: Hashable {
    let brand: Brand
    let dark: Bool
  }

  @MainActor private static var images: [Key: NSImage] = [:]

  /// The drawing itself, for menus and AppKit; set its `size`. A template when it is one color.
  @MainActor static func image(_ brand: Brand, dark: Bool) -> NSImage {
    let key = Key(brand: brand, dark: dark)
    if let known = images[key] { return known }
    let svg = brand.svg
    let source = dark ? svg.dark ?? svg.light : svg.light
    let image = NSImage(data: Data(source.utf8)) ?? NSImage()
    image.isTemplate = source.contains("currentColor")
    images[key] = image
    return image
  }
}

/// EnvironmentMachineIcon.tsx: a machine by contracts `EnvironmentMachineKind`.
struct MachineIcon: View {
  let kind: String
  var size: CGFloat = 16

  var body: some View {
    switch kind {
    case "cloud": Icon(.cloud, size: size)
    case "linux": BrandIcon(.linux, size: size)
    case "desktop": Icon(.monitor, size: size)
    case "laptop": Icon(.laptop, size: size)
    case "mac-mini": BrandIcon(.macMini, size: size)
    case "mac-studio": BrandIcon(.macStudio, size: size)
    default: Icon(.server, size: size)
    }
  }
}

/// PierreEntryIcon.tsx: a file's icon by its name, in the file type's color.
struct FileTypeIcon: View {
  let path: String
  var directory = false
  var size: CGFloat = 16

  var body: some View {
    if directory {
      Icon(.folder, size: size).foregroundStyle(Theme.iconMuted)
    } else {
      Named(icon: Self.icon(path), size: size)
    }
  }

  /// An icon of `FileIconData` itself.
  struct Named: View {
    @Environment(\.colorScheme) private var scheme
    let icon: String
    let size: CGFloat

    var body: some View {
      Image(nsImage: FileTypeIcon.image(named: icon, dark: scheme == .dark)).resizable().scaledToFit()
        .frame(width: Zoom.px(size), height: Zoom.px(size))
    }
  }

  private static let names = table(FileIconData.names)
  private static let extensions = table(FileIconData.extensions)
  @MainActor private static var images: [String: NSImage] = [:]

  private static func table(_ text: String) -> [Substring: Substring] {
    Dictionary(
      uniqueKeysWithValues: text.split(separator: "\n").map { line in
        let bar = line.lastIndex(of: "|")!
        return (line[..<bar], line[line.index(after: bar)...])
      })
  }

  /// The icon's name in `FileIconData`: a known file name first, then the longest known ending.
  static func icon(_ path: String) -> String {
    let name = (path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "").lowercased()
    if let known = names[name[...]] { return String(known) }
    var rest = name[...]
    while let dot = rest.firstIndex(of: ".") {
      rest = rest[rest.index(after: dot)...]
      if let known = extensions[rest] { return String(known) }
    }
    return "default"
  }

  /// For menus and AppKit.
  @MainActor static func image(_ path: String, dark: Bool) -> NSImage { image(named: icon(path), dark: dark) }

  @MainActor private static func image(named icon: String, dark: Bool) -> NSImage {
    let key = "\(icon)\(dark)"
    if let known = images[key] { return known }
    let looks = (FileIconData.svgs[icon] ?? "").split(separator: "\n")
    let image = (dark ? looks.last : looks.first).flatMap { NSImage(data: Data($0.utf8)) } ?? NSImage()
    images[key] = image
    return image
  }
}
