import AppKit
import SwiftUI
import T3Core

/// ContextChip.tsx: something a message refers to, as an icon and a colored label in the text.
/// The draft keeps the token's own characters; the first one makes room for the icon.
struct ComposerChip: Equatable {
  enum Kind: Equatable {
    case file(path: String, directory: Bool)
    case thread(project: String?)
    case model(driver: String)
    case skill, secret, quote
  }

  let kind: Kind
  /// Read by VoiceOver and shown on hover.
  let detail: String

  init(kind: Kind, detail: String) { (self.kind, self.detail) = (kind, detail) }

  /// The chip for a draft token, from what the message carries for it.
  @MainActor init?(token: String, serialized: String, app: AppModel?) {
    if token.hasPrefix("[") {
      self.init(kind: .secret, detail: String(token.dropFirst().dropLast()))
    } else if serialized.hasPrefix("[Assistant quote](") {
      let text = AssistantCitation.parts(of: serialized).lazy.compactMap { if case .citation(let citation) = $0 { citation.text } else { nil } }
      self.init(kind: .quote, detail: text.first ?? token)
    } else if serialized.hasPrefix("model:") {
      let instance = serialized.dropFirst(6).prefix { $0 != "/" }
      self.init(kind: .model(driver: app?.providers.first { $0.id == instance }?.driver ?? ""), detail: String(token.dropFirst()))
    } else if let record = ComposerMentions.records(in: serialized).first {
      let thread = record["threadId"]?.string.flatMap { app?.threadShell($0) }
      let project = thread?["projectId"]?.string.flatMap { app?.project($0)?["title"]?.string }
      self.init(kind: .thread(project: project), detail: record["title"]?.string ?? token)
    } else if serialized.contains("](") {
      let path = serialized.components(separatedBy: "](").last.map { String($0.dropLast()) }?.removingPercentEncoding ?? token
      let known = app?.snapshot?["projects"]?.array?.contains { $0["workspaceRoot"]?.string == path } == true
      self.init(kind: .file(path: path, directory: known || path.hasSuffix("/")), detail: path)
    } else {
      return nil
    }
  }

  private var accent: UInt32? {
    switch kind {
    case .file: 0x0096AF
    case .thread: 0x009C96
    case .skill: 0xB261BE
    case .secret: 0x009F6E
    case .quote: 0x8A70DD
    case .model: nil
    }
  }

  @MainActor private static var colors: [String: NSColor] = [:]

  /// The accent at a readable contrast on the page and on message bubbles.
  @MainActor func color(dark: Bool) -> NSColor {
    guard let accent else { return Theme.ns(.foreground) }
    let key = "\(accent) \(dark) \(ThemeStore.shared.selectedId)"
    if let known = Self.colors[key] { return known }
    var surfaces: [CSSColor] = []
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      let page = Theme.ns(.background).css
      surfaces = [page] + [Theme.ns(.message), Theme.ns(.composerSurface)].map { color in
        let css = color.css
        return CSSColor(r: css.r, g: css.g, b: css.b).mix(css.a * 100, page)
      }
    }
    let css = CSSColor.accent(accent, on: surfaces, minimum: 5, dark: dark)
    let color = NSColor(srgbRed: css.r, green: css.g, blue: css.b, alpha: 1)
    Self.colors[key] = color
    return color
  }

  /// `size` is the text size: the web's icons are 1em.
  @MainActor func icon(size: CGFloat, dark: Bool) -> NSImage {
    let color = color(dark: dark)
    switch kind {
    case .file(let path, let directory):
      return directory ? Icon.image(.folder, size: size, color: color) : FileTypeIcon.image(path, dark: dark)
    case .thread(let project?):
      return Self.monogram(project, size: size, dark: dark)
    case .thread: return Icon.image(.messagesSquare, size: size, color: color)
    case .model(let driver):
      return ProviderMark.image(driver, dark: dark) ?? Icon.image(.bot, size: size, color: color)
    case .skill: return Icon.image(.box, size: size, color: color, strokeWidth: 1.85)
    case .secret: return Icon.image(.lock, size: size, color: color)
    case .quote: return Icon.image(.messageCircle, size: size, color: color)
    }
  }

  @MainActor private static var monograms: [String: NSImage] = [:]

  @MainActor private static func monogram(_ project: String, size: CGFloat, dark: Bool) -> NSImage {
    let key = "\(project) \(size) \(dark)"
    if let known = monograms[key] { return known }
    let renderer = ImageRenderer(
      content: ProjectMonogram(name: project, size: size / Zoom.shared.factor).environment(\.colorScheme, dark ? .dark : .light))
    renderer.scale = 2
    let image = renderer.nsImage ?? NSImage()
    monograms[key] = image
    return image
  }
}

extension NSColor {
  fileprivate var css: CSSColor {
    guard let color = usingColorSpace(.extendedSRGB) else { return .black }
    return CSSColor(
      r: Double(color.redComponent), g: Double(color.greenComponent), b: Double(color.blueComponent),
      a: Double(color.alphaComponent))
  }
}
