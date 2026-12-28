import SwiftUI

/// Which sides of a control touch a neighbour in a `WebButtonGroup`, so those corners are square and unbordered.
enum WebJoin: Equatable {
  case none, leading, trailing, both

  var hasLeading: Bool { self == .leading || self == .both }
  var hasTrailing: Bool { self == .trailing || self == .both }

  init(_ index: Int, of count: Int) {
    self =
      switch (index > 0, index < count - 1) {
      case (true, true): .both
      case (true, false): .leading
      case (false, true): .trailing
      case (false, false): .none
      }
  }
}

extension EnvironmentValues {
  @Entry var webJoin = WebJoin.none
  /// Set by a `WebToggleGroup` whose options share its width.
  @Entry var webFill = false
  /// Set on a popup's trigger: whether it is open. A trigger keeps its hover look while open and does not shrink when pressed.
  @Entry var webPopupOpen: Bool?
  /// CSS `currentColor`, for views that cannot read the foreground style (`WebSpinner`).
  @Entry var webCurrentColor: Color?
}

/// CSS rounds with circular arcs, not with the system's continuous corners.
struct WebShape: InsettableShape {
  var radius: CGFloat
  var join = WebJoin.none
  var inset: CGFloat = 0

  func path(in rect: CGRect) -> Path {
    let rect = rect.insetBy(dx: inset, dy: inset)
    let round = max(0, min(radius - inset, min(rect.width, rect.height) / 2))
    let (leading, trailing) = (join.hasLeading ? 0 : round, join.hasTrailing ? 0 : round)
    return UnevenRoundedRectangle(
      topLeadingRadius: leading, bottomLeadingRadius: leading, bottomTrailingRadius: trailing,
      topTrailingRadius: trailing, style: .circular
    ).path(in: rect)
  }

  func inset(by amount: CGFloat) -> WebShape { WebShape(radius: radius, join: join, inset: inset + amount) }
}

/// A blurless box shadow moved by one pixel: `inset 0 1px` is a line inside the top border,
/// and `before:shadow-[0_1px…]` a line over the bottom one (over the top one for -1).
struct WebEdgeLine: Shape {
  let shape: WebShape
  let offset: CGFloat
  let inside: Bool

  func path(in rect: CGRect) -> Path {
    let box = shape.inset(by: 1).path(in: rect)
    let moved = box.offsetBy(dx: 0, dy: offset)
    return inside ? box.subtracting(moved) : moved.subtracting(box)
  }
}

/// A one-pixel border that leaves out the joined sides.
struct WebBorder: View {
  let shape: WebShape
  let color: Color

  var body: some View {
    if shape.join == .none {
      shape.strokeBorder(color)
    } else {
      shape.strokeBorder(color)
        .padding(.leading, shape.join.hasLeading ? -1 : 0)
        .padding(.trailing, shape.join.hasTrailing ? -1 : 0)
        .clipped()
    }
  }
}

/// The surface of bordered controls: outline buttons, inputs, selects, checkboxes.
/// Light has a white fill, a faint drop shadow and a darker bottom edge; dark a translucent fill and a lighter top edge.
struct WebControlSurface: View {
  let shape: WebShape
  var fill: Color?
  var border: Color?
  /// Off while pressed, focused, disabled or invalid.
  var raised = true
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    ZStack {
      shape.fill(fill ?? (dark ? Theme.input.opacity(0.32) : Theme.background))
        .shadow(color: .black.opacity(raised && !dark ? 0.05 : 0), radius: 1, y: 1)
      WebBorder(shape: shape, color: border ?? Theme.input)
      if raised {
        WebEdgeLine(shape: shape, offset: dark ? -1 : 1, inside: false)
          .fill(dark ? .white.opacity(0.06) : .black.opacity(0.04))
      }
    }
  }
}

/// `focus-visible:ring-2 ring-inset ring-offset-1`, drawn inside the border.
struct WebFocusRing: View {
  let shape: WebShape
  var color = Theme.ring
  var gap = Theme.background

  var body: some View {
    ZStack {
      shape.inset(by: 1).strokeBorder(gap, lineWidth: 1)
      shape.inset(by: 2).strokeBorder(color, lineWidth: 2)
    }
  }
}

extension EnvironmentValues {
  /// Undocumented, and the only way there is; the package links SwiftUI weakly, so a system without it still launches.
  @_silgen_name("$s7SwiftUI17EnvironmentValuesV13avoidsOrphansSbvs")
  private mutating func setAvoidsOrphans(_ avoids: Bool)

  /// Fills each line of text as the browser does. SwiftUI moves a second word down rather than end on a single one.
  mutating func webLineBreaks(pretty: Bool = false) {
    if webCanSetOrphans { setAvoidsOrphans(pretty) }
  }
}

private let webCanSetOrphans =
  dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s7SwiftUI17EnvironmentValuesV13avoidsOrphansSbvs") != nil

extension View {
  /// Breaks lines of text where the browser does. For the root of a window or hosting view; popups and dialogs have it.
  /// `pretty` is the web's `text-pretty`, which does avoid a last line of one word.
  func webLineBreaks(pretty: Bool = false) -> some View {
    transformEnvironment(\.self) { $0.webLineBreaks(pretty: pretty) }
  }

  /// A Lucide icon in a row of text: the web pulls in 2 px on both sides.
  func webIconInset() -> some View { padding(.horizontal, -Zoom.px(2)) }

  /// `disabled:opacity-64`, applied to the whole control rather than to each of its layers.
  @ViewBuilder func webDisabled(_ disabled: Bool) -> some View {
    compositingGroup().opacity(disabled ? 0.64 : 1)
  }

  /// The web's `cursor-pointer`.
  func webPointer() -> some View { pointerStyle(.link) }
}

extension TextStyle {
  /// The Tailwind text size of that many pixels.
  static func px(_ size: CGFloat) -> TextStyle {
    switch size {
    case 10: .xs3
    case 11: .xs2
    case 12: .xs
    case 13: TextStyle(size: 13, lineHeight: 19.5)
    case 16: .base
    default: .sm
    }
  }
}
