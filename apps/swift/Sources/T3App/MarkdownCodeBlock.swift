import AppKit
import SwiftUI
import T3Core

/// The web's `MarkdownCodeBlockFrame`: a language header with a copy button
/// over wrapped, highlighted code (the web wraps by default).
struct MarkdownCodeBlock: View {
  let language: String
  let code: String
  @State private var copied = false
  @Environment(\.findMark) private var findMark

  private var highlighted: AttributedString {
    let value = MarkdownCache.code(code, language: language)
    return findMark?.highlighting(value) ?? value
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(4)) {
        Text(language.isEmpty ? "text" : language)
          .font(.scaled(11, design: .monospaced))
          .lineLimit(1)
        Spacer(minLength: 0)
        if copied { Text("Copied").font(.scaled(11)) }
        Button(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .font(.scaled(11))
          .frame(width: Zoom.px(22), height: Zoom.px(22))
          .rowHelp(copied ? "Copied" : "Copy code")
      }
      .foregroundStyle(Theme.foreground.opacity(0.72))
      .padding(.leading, Zoom.px(12))
      .padding(.trailing, Zoom.px(6))
      .padding(.top, Zoom.px(4))
      .textSelection(.disabled)

      Text(highlighted)
        .font(Theme.Text.mono)
        .lineSpacing(Zoom.px(3))
        .foregroundStyle(Theme.foreground)
        .padding(.horizontal, Zoom.px(12))
        .padding(.top, Zoom.px(2))
        .padding(.bottom, Zoom.px(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Theme.accent, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
    .overlay { RoundedRectangle(cornerRadius: Zoom.px(8)).strokeBorder(Theme.border.opacity(0.7)) }
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.2))
      copied = false
    }
  }

  private func copy() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code, forType: .string)
    copied = true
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
    }
  }
}
