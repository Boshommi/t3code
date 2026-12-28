import SwiftUI

/// The web's `ScrollArea`: thin scrollbars that show while the pointer is over it or it moves, and with `fade`
/// a soft edge where content continues.
struct WebScrollArea<Content: View>: View {
  var axes = Axis.Set.vertical
  var fade = false
  private let scroller: WebScroller?
  @ViewBuilder let content: Content
  @State private var model = WebScrollModel()
  @State private var position = ScrollPosition()

  init(_ axes: Axis.Set = .vertical, fade: Bool = false, scroller: WebScroller? = nil, @ViewBuilder content: () -> Content) {
    (self.axes, self.fade, self.scroller, self.content) = (axes, fade, scroller, content())
  }

  var body: some View {
    ScrollView(axes) { content }
      .scrollIndicators(.never)
      .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
      .scrollPosition($position)
      .onScrollGeometryChange(for: WebScrollModel.Extent.self) {
        .init(offset: $0.contentOffset, content: $0.contentSize, view: $0.containerSize)
      } action: { model.extent = $1 }
      .onScrollPhaseChange { model.moving = $1.isScrolling }
      .modifier(WebScrollFade(model: fade ? model : nil))
      .overlay {
        ZStack {
          if axes.contains(.vertical) { WebScrollbar(model: model, axis: .vertical, position: $position) }
          if axes.contains(.horizontal) { WebScrollbar(model: model, axis: .horizontal, position: $position) }
        }
      }
      .onHover { model.hovering = $0 }
      .onChange(of: scroller?.request) { _, request in
        guard let request else { return }
        let (top, height) = (model.extent.offset.y, model.extent.view.height)
        if request.from < top { position.scrollTo(y: max(0, request.from)) }
        if request.to > top + height { position.scrollTo(y: min(request.to - height, model.overflow(.vertical))) }
      }
  }
}

/// Scrolls a `WebScrollArea` just far enough to show part of its content.
@MainActor @Observable final class WebScroller {
  fileprivate struct Request: Equatable {
    let id: Int
    let from, to: CGFloat
  }

  fileprivate private(set) var request: Request?

  func show(from: CGFloat, to: CGFloat) { request = Request(id: (request?.id ?? 0) + 1, from: from, to: to) }
  func top() { show(from: 0, to: 0) }
}

@MainActor @Observable private final class WebScrollModel {
  struct Extent: Equatable {
    var offset = CGPoint.zero
    var content = CGSize.zero
    var view = CGSize.zero
  }

  /// Read by the bars and the fade only, so scrolling leaves the content alone.
  var extent = Extent()
  var hovering = false
  var moving = false

  func before(_ axis: Axis) -> CGFloat { max(0, axis == .vertical ? extent.offset.y : extent.offset.x) }
  func overflow(_ axis: Axis) -> CGFloat {
    max(0, axis == .vertical ? extent.content.height - extent.view.height : extent.content.width - extent.view.width)
  }
  func after(_ axis: Axis) -> CGFloat { max(0, overflow(axis) - before(axis)) }
}

private struct WebScrollbar: View {
  let model: WebScrollModel
  let axis: Axis
  @Binding var position: ScrollPosition
  @State private var hovering = false
  @State private var dragStart: CGFloat?

  var body: some View {
    let overflow = model.overflow(axis)
    // Fractions of a point are rounding, not content out of sight.
    if overflow > 1 {
      GeometryReader { box in
        let vertical = axis == .vertical
        let track = (vertical ? box.size.height : box.size.width) - Zoom.px(8)
        let view = vertical ? model.extent.view.height : model.extent.view.width
        let length = min(track, max(Zoom.px(16), track * view / (view + overflow)))
        let at = Zoom.px(4) + (track - length) * min(1, model.before(axis) / overflow)
        let thick = Zoom.px(6)
        rounded(thick / 2).fill(hovering || dragStart != nil ? Theme.scrollbarThumbHover : Theme.scrollbarThumb)
          .frame(width: vertical ? thick : length, height: vertical ? length : thick)
          .contentShape(Rectangle())
          .onHover { hovering = $0 }
          .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
              .onChanged { drag in
                let start = dragStart ?? model.before(axis)
                dragStart = start
                let moved = vertical ? drag.translation.height : drag.translation.width
                let to = min(max(0, start + moved * overflow / max(1, track - length)), overflow)
                vertical ? position.scrollTo(y: to) : position.scrollTo(x: to)
              }
              .onEnded { _ in dragStart = nil })
          .position(
            x: vertical ? box.size.width - 1 - thick / 2 : at + length / 2,
            y: vertical ? at + length / 2 : box.size.height - 1 - thick / 2)
      }
      .opacity(shown ? 1 : 0)
      .animation(shown ? .easeInOut(duration: 0.1) : .easeInOut(duration: 0.15).delay(0.3), value: shown)
      .accessibilityHidden(true)
    }
  }

  private var shown: Bool { model.hovering || model.moving || dragStart != nil }
}

private struct WebScrollFade: ViewModifier {
  let model: WebScrollModel?

  func body(content: Content) -> some View {
    if let model { content.mask { Edges(model: model) } } else { content }
  }

  private struct Edges: View {
    let model: WebScrollModel

    var body: some View {
      let size = Zoom.px(24)
      VStack(spacing: 0) {
        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
          .frame(height: min(size, model.before(.vertical)))
        Color.black
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: min(size, model.after(.vertical)))
      }
    }
  }
}
