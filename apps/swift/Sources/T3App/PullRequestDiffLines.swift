import SwiftUI
import T3Core

/// One side of a changed line as the web's diff viewer draws it: a change bar, the number, then the code.
struct PullRequestDiffLine: View {
  /// Nil is the empty half beside a change that has no counterpart.
  let row: ReviewDiffFile.Row?
  let pieces: [DiffPiece]?
  var old = false
  /// Digits of the file's longest line number.
  let digits: Int
  let wraps: Bool
  var offset: CGFloat = 0
  var selected = false

  static let height: CGFloat = 20
  static func gutter(_ digits: Int) -> CGFloat { CGFloat(max(2, digits)) * 7.8 + 16.4 }

  var body: some View {
    let kind = row?.kind ?? .note
    HStack(alignment: .top, spacing: 0) {
      Text((old ? row?.old : row?.new ?? row?.old).map(String.init) ?? "")
        .foregroundStyle(kind == .added ? Theme.diffAddition : kind == .removed ? Theme.diffDeletion : Theme.codeForeground.opacity(0.65))
        .padding(.trailing, Zoom.px(1))
        .frame(width: Zoom.px(Self.gutter(digits)), alignment: .trailing)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { background(kind, number: true) }
        .overlay(alignment: .leading) { bar(kind) }
        .accessibilityHidden(true)
      code
        .padding(.leading, Zoom.px(9)).padding(.trailing, Zoom.px(8))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { background(kind, number: false) }
        .clipped()
    }
    .font(.scaled(13, design: .monospaced)).monospacedDigit()
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityValue(kind == .added ? "Added" : kind == .removed ? "Removed" : "")
  }

  private var code: some View {
    Text(styled)
      .lineSpacing(Zoom.px(3.5))
      .lineLimit(wraps ? nil : 1)
      .fixedSize(horizontal: !wraps, vertical: true)
      .textSelection(.enabled)
      .padding(.top, Zoom.px(2))
      .offset(x: wraps ? 0 : -offset)
      .frame(minHeight: Zoom.px(Self.height), alignment: .top)
  }

  private var styled: AttributedString {
    guard let row, !row.text.isEmpty else { return AttributedString(" ") }
    guard let pieces, !pieces.isEmpty else { return AttributedString(row.text) }
    let emphasis = row.kind == .removed ? Theme.diffDeletionEmphasis : Theme.diffAdditionEmphasis
    return pieces.reduce(into: AttributedString()) { line, piece in
      var part = AttributedString(piece.text)
      part.foregroundColor = SyntaxColors.color(piece.kind) ?? Theme.codeForeground
      if piece.emphasized { part.backgroundColor = emphasis }
      line += part
    }
  }

  @ViewBuilder private func background(_ kind: ReviewDiffFile.Kind, number: Bool) -> some View {
    ZStack {
      switch kind {
      case .added: number ? Theme.diffAdditionNumber : Theme.diffAdditionRow
      case .removed: number ? Theme.diffDeletionNumber : Theme.diffDeletionRow
      default: row == nil ? Theme.diffContext : Color.clear
      }
      if selected { Theme.info.opacity(0.2) }
    }
  }

  @ViewBuilder private func bar(_ kind: ReviewDiffFile.Kind) -> some View {
    if selected {
      Theme.info.frame(width: Zoom.px(4))
    } else if kind == .added {
      Theme.diffAddition.frame(width: Zoom.px(4))
    } else if kind == .removed {
      PullRequestStripes().fill(Theme.diffDeletion).frame(width: Zoom.px(4))
    }
  }
}

private struct PullRequestStripes: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for y in stride(from: rect.minY, to: rect.maxY, by: 2) { path.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: 1)) }
    return path
  }
}

/// "7 unmodified lines", and the way to them.
struct PullRequestDiffGap: View {
  let title: String
  let icon: Lucide
  let digits: Int
  let expand: () -> Void

  var body: some View {
    PullRequestHovering { hovering in
      Button(action: expand) {
        HStack(spacing: Zoom.px(2)) {
          Icon(icon, size: 14)
            .frame(width: Zoom.px(PullRequestDiffLine.gutter(digits) - 1), height: Zoom.px(24))
            .background(surface(hovering), in: UnevenRoundedRectangle(topLeadingRadius: Zoom.px(6), bottomLeadingRadius: Zoom.px(6)))
          Text(title).textStyle(.xs2).lineLimit(1)
            .padding(.horizontal, Zoom.px(8))
            .frame(maxWidth: .infinity, minHeight: Zoom.px(24), alignment: .leading)
            .background(surface(hovering), in: UnevenRoundedRectangle(bottomTrailingRadius: Zoom.px(6), topTrailingRadius: Zoom.px(6)))
        }
        .foregroundStyle(hovering ? Theme.codeForeground : Theme.codeForeground.opacity(0.5))
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
    }
    .padding(.horizontal, Zoom.px(8))
  }

  private func surface(_ hovering: Bool) -> Color { hovering ? Theme.diffHover : Theme.diffContext }
}
