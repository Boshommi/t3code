import AppKit
import SwiftUI
import T3Core

/// The web's `MarkdownCodeBlockFrame`: a strip with the language, wrap and copy over highlighted code.
struct MarkdownCodeBlock: View {
  let language: String
  let code: String
  @State private var copied = false
  @State private var wraps = true
  @Environment(\.findMark) private var findMark
  @Environment(\.colorScheme) private var scheme

  private var highlighted: AttributedString {
    let value = MarkdownCache.code(code, language: language)
    return findMark?.highlighting(value) ?? value
  }

  var body: some View {
    let dark = scheme == .dark
    let size = FontSettings.shared.codeSize
    let text = Text(highlighted).textStyle(TextStyle(size: size, lineHeight: size * TextStyle.snug), mono: true)
      .foregroundStyle(Theme.foreground).padding(.horizontal, Zoom.px(14.4)).padding(.vertical, Zoom.px(12.8))
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(2)) {
        if let file = TranscriptTextBuilder.fileName(for: language) {
          FileTypeIcon(path: file, size: 14).rowHelp(language)
        } else {
          Text(language.isEmpty ? "text" : language).textStyle(.px(11), mono: true).foregroundStyle(Theme.foreground.opacity(0.72)).lineLimit(1)
        }
        Spacer(minLength: 0)
        WebButton(
          icon: .textWrap, label: wraps ? "Disable line wrap" : "Wrap lines", variant: .ghostMuted, size: .iconXs, iconSize: 12, pressed: wraps
        ) { wraps.toggle() }
        WebButton(icon: copied ? .check : .copy, label: copied ? "Copied" : "Copy code", variant: .ghostMuted, size: .iconXs, iconSize: 12) {
          Pasteboard.copy(code)
          copied = true
        }
      }
      .padding(.leading, Zoom.px(12)).padding(.trailing, Zoom.px(6))
      .frame(height: Zoom.px(30))
      .background(Theme.code)
      .textSelection(.disabled)
      if wraps {
        text.frame(maxWidth: .infinity, alignment: .leading)
      } else {
        ScrollView(.horizontal) { text.fixedSize() }
      }
    }
    .background(dark ? Theme.input.opacity(0.32) : Theme.secondary)
    .clipShape(rounded(Theme.Radius.lg))
    .overlay { if !dark { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.7)) } }
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.2))
      copied = false
    }
  }
}

/// The web's code colors (pierre-dark, and the darkened pierre-light it calls t3-light). Dynamic
/// colors, so a cached highlight follows an appearance change.
enum SyntaxColors {
  static func attributed(_ code: String, language: String) -> AttributedString {
    guard let spans = SyntaxHighlighter.highlight(code, language: language) else { return AttributedString(code) }
    let bytes = Array(code.utf8)
    var result = AttributedString()
    var start = 0
    for span in spans {
      var piece = AttributedString(String(decoding: bytes[start..<span.end], as: UTF8.self))
      if let color = color(span.kind) { piece.foregroundColor = color }
      if span.kind == .meta { piece.inlinePresentationIntent = .stronglyEmphasized }
      result.append(piece)
      start = span.end
    }
    return result
  }

  static func color(_ kind: SyntaxHighlighter.Kind) -> Color? {
    scope(kind).flatMap { colors[$0] }
  }

  private static let colors = Dictionary(
    uniqueKeysWithValues: SyntaxHighlighter.Kind.allCases.compactMap(scope).map { scope in
      let color = { (dark: Bool) in SyntaxPalette.color(scope, dark: dark)! }
      return (scope, Color(nsColor: NSColor(light: color(false), dark: color(true))))
    })

  private static func scope(_ kind: SyntaxHighlighter.Kind) -> String? {
    switch kind {
    case .plain, .meta: nil
    case .keyword: "keyword"
    case .string: "string"
    case .comment: "comment"
    case .number: "number"
    case .property: "property"
    case .type: "type"
    case .variable: "variable"
    case .function: "function"
    case .tag: "tag"
    case .added: "diff.plus"
    case .removed: "diff.minus"
    case .punctuation: "punctuation"
    case .operator: "operator"
    }
  }
}
