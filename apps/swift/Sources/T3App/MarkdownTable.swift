import SwiftUI
import T3Core

/// The web's chat table: semibold one-line headers, row rules
/// only, cells wrapping at 24rem. A table that fits fills the lane; a wider
/// one scrolls sideways at its natural width.
struct MarkdownTableView: View {
  let table: MarkdownBlock.Table
  /// At its own width and never scrolling, for an image of the whole table.
  var natural = false
  @Environment(\.findMark) private var findMark

  var body: some View {
    Group {
      if natural {
        grid(fill: false).fixedSize()
      } else {
        ViewThatFits(in: .horizontal) {
          grid(fill: true)
          ScrollView(.horizontal) { grid(fill: false) }
        }
      }
    }
    .textStyle(.sm.leading(times: TextStyle.relaxed))
  }

  private func grid(fill: Bool) -> some View {
    TableLayout(columns: table.header.count, fill: fill) {
      ForEach(table.header.indices, id: \.self) { column in
        cell(Text(MarkdownView.inline(table.header[column], marking: findMark)).fixedSize(), column: column)
          .fontWeight(.semibold)
          .foregroundStyle(Theme.foreground)
          .padding(.vertical, Zoom.px(8.5))
          .modifier(BottomRule())
      }
      ForEach(table.rows.indices, id: \.self) { row in
        ForEach(table.header.indices, id: \.self) { column in
          cell(Text(MarkdownView.inline(table.rows[row][column], marking: findMark)), column: column)
            .padding(.vertical, Zoom.px(7.2))
            .modifier(BottomRule())
        }
      }
    }
  }

  private func cell(_ text: some View, column: Int) -> some View {
    let alignment = table.alignments[column]
    return CappedWidth(width: Zoom.px(384)) {
      text.multilineTextAlignment(alignment == .center ? .center : alignment == .trailing ? .trailing : .leading)
    }
    .padding(.leading, column == 0 ? 0 : Zoom.px(12)).padding(.trailing, column == table.header.count - 1 ? Zoom.px(5.6) : Zoom.px(12))
    .frame(
      maxWidth: .infinity, maxHeight: .infinity,
      alignment: alignment == .center ? .top : alignment == .trailing ? .topTrailing : .topLeading)
  }
}

private struct BottomRule: ViewModifier {
  func body(content: Content) -> some View {
    content.overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
  }
}

/// Cells in row-major order. Each column is as wide as its widest cell and
/// each row as tall as its tallest cell at those widths, all decided in
/// `sizeThatFits`, so the transcript's one-shot row measurement holds.
/// `fill` spreads extra lane width over the columns by their share.
private struct TableLayout: Layout {
  let columns: Int
  let fill: Bool

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (widths, heights) = metrics(proposal, subviews)
    return CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (widths, heights) = metrics(proposal, subviews)
    var y = bounds.minY
    for row in heights.indices {
      var x = bounds.minX
      for column in widths.indices where row * columns + column < subviews.count {
        subviews[row * columns + column].place(
          at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: widths[column], height: heights[row]))
        x += widths[column]
      }
      y += heights[row]
    }
  }

  private func metrics(_ proposal: ProposedViewSize, _ subviews: Subviews) -> ([CGFloat], [CGFloat]) {
    var widths = [CGFloat](repeating: 0, count: columns)
    for (index, subview) in subviews.enumerated() {
      widths[index % columns] = max(widths[index % columns], subview.sizeThatFits(.unspecified).width.rounded(.up))
    }
    let natural = widths.reduce(0, +)
    if fill, let available = proposal.width, available.isFinite, available > natural, natural > 0 {
      widths = widths.map { $0 + ($0 * (available - natural) / natural).rounded(.down) }
    }
    var heights = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
    for (index, subview) in subviews.enumerated() {
      let size = subview.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil))
      heights[index / columns] = max(heights[index / columns], size.height.rounded(.up))
    }
    return (widths, heights)
  }
}

/// Proposes at most `width`, so a cell wraps there even in a horizontal
/// scroll view, whose width proposal is unbounded.
struct CappedWidth: Layout {
  let width: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: capped(proposal))
  }

  private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
    ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
  }
}
