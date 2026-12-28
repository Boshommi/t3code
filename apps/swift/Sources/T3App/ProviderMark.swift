import AppKit
import SwiftUI
import T3Core

/// The provider registry's marks, decoded once by NSImage's SVG support.
@MainActor enum ProviderMark {
  private static var decoded: [String: NSImage] = [:]

  /// In the theme's light or dark drawing.
  static func image(_ driver: String, dark: Bool) -> NSImage? {
    let key = "\(driver)\(dark)"
    if let image = decoded[key] { return image }
    guard let definition = ProviderDefinition.find(driver), let source = dark ? definition.darkMark : definition.lightMark,
      let image = svg(source)
    else { return nil }
    decoded[key] = image
    return image
  }

  private static func svg(_ source: String) -> NSImage? {
    let png = "data:image/png;base64,"
    let data = source.hasPrefix(png) ? Data(base64Encoded: String(source.dropFirst(png.count))) : Data(source.utf8)
    return data.flatMap(NSImage.init(data:))
  }
}

/// A provider's logo, filling its frame; the generic agent where it has none. One-color logos take
/// the foreground style, as the web's `fill-current`.
struct ProviderMarkView: View {
  let driver: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if let image = image(dark: scheme == .dark) {
      Image(nsImage: image).resizable().scaledToFit()
    } else {
      LucideShape(glyph: .bot)
    }
  }

  private func image(dark: Bool) -> NSImage? {
    let brand: Brand? = switch driver {
    case "codex", "openai": .openAI
    case "claudeAgent": .claudeAI
    case "anthropic": .anthropic
    case "openrouter": .openRouter
    case "ollama": .ollama
    default: nil
    }
    return brand.map { BrandIcon.image($0, dark: dark) } ?? ProviderMark.image(driver, dark: dark)
  }
}
