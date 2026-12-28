import AppKit
import SwiftUI

/// A colour as the pickers edit it; every part is 0...1.
struct WebHSV: Equatable {
  var h = 0.0
  var s = 0.0
  var v = 0.0

  init(h: Double, s: Double, v: Double) { (self.h, self.s, self.v) = (h, s, v) }

  /// `#rrggbb`.
  init?(hex: String) {
    guard hex.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil, let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
    let channel = { (shift: UInt32) in Double((rgb >> shift) & 0xFF) / 255 }
    let (r, g, b) = (channel(16), channel(8), channel(0))
    let (high, low) = (max(r, g, b), min(r, g, b))
    let span = high - low
    v = high
    s = high == 0 ? 0 : span / high
    guard span > 0 else { return }
    let turn = high == r ? (g - b) / span : high == g ? (b - r) / span + 2 : (r - g) / span + 4
    h = (turn < 0 ? turn + 6 : turn) / 6
  }

  var hex: String {
    let channel = { (offset: Double) -> Int in
      let k = (offset + h * 6).truncatingRemainder(dividingBy: 6)
      return Int(((v - v * s * max(0, min(k, 4 - k, 1))) * 255).rounded())
    }
    return String(format: "#%02x%02x%02x", channel(5), channel(3), channel(1))
  }

  static func hue(_ h: Double) -> Color { Color(.sRGB, WebHSV(h: h, s: 1, v: 1)) }
  var color: Color { Color(.sRGB, self) }
}

extension Color {
  fileprivate init(_ space: RGBColorSpace, _ hsv: WebHSV) {
    let rgb = UInt32(hsv.hex.dropFirst(), radix: 16) ?? 0
    self.init(space, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
  }
}

/// `ColorSaturationValuePlane`, `variant="edge"`.
struct WebColorPlane: View {
  @Binding var value: WebHSV
  let label: String
  var ended: () -> Void = {}

  var body: some View {
    GeometryReader { box in
      let (size, thumb) = (box.size, Zoom.px(12))
      Rectangle().fill(WebHSV.hue(value.h))
        .overlay { LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing) }
        .overlay { LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .bottom, endPoint: .top) }
        .overlay {
          WebColorThumb(color: value.color, size: thumb)
            .position(x: value.s * (size.width - thumb) + thumb / 2, y: (1 - value.v) * (size.height - thumb) + thumb / 2)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
          value.s = min(max(drag.location.x / size.width, 0), 1)
          value.v = 1 - min(max(drag.location.y / size.height, 0), 1)
        }.onEnded { _ in ended() })
    }
    .focusable()
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
      let step = press.modifiers.contains(.shift) ? 0.1 : 0.02
      let move = { (part: Double, by: Double) in min(max(part + by, 0), 1) }
      switch press.key {
      case .leftArrow: value.s = move(value.s, -step)
      case .rightArrow: value.s = move(value.s, step)
      case .upArrow: value.v = move(value.v, step)
      default: value.v = move(value.v, -step)
      }
      ended()
      return .handled
    }
    .accessibilityLabel("\(label) saturation and brightness")
    .accessibilityValue("Saturation \(Int((value.s * 100).rounded()))%, Brightness \(Int((value.v * 100).rounded()))%")
  }
}

/// `ColorHueSlider`.
struct WebHueSlider: View {
  @Binding var value: WebHSV
  let label: String
  var ended: () -> Void = {}

  var body: some View {
    GeometryReader { box in
      let (width, thumb) = (box.size.width, Zoom.px(16))
      Capsule()
        .fill(LinearGradient(colors: (0...6).map { WebHSV.hue(Double($0) / 6) }, startPoint: .leading, endPoint: .trailing))
        .overlay { Capsule().strokeBorder(.black.opacity(0.12), lineWidth: 1) }
        .frame(height: Zoom.px(10)).frame(maxHeight: .infinity)
        .overlay {
          WebColorThumb(color: WebHSV.hue(value.h), size: thumb).position(x: value.h * (width - thumb) + thumb / 2, y: box.size.height / 2)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value.h = min(max($0.location.x / width, 0), 1) }.onEnded { _ in ended() })
    }
    .frame(height: Zoom.px(16))
    .focusable()
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
      let step = (press.modifiers.contains(.shift) ? 10.0 : 1) / 360 * (press.key == .leftArrow ? -1 : 1)
      value.h = (value.h + step + 1).truncatingRemainder(dividingBy: 1)
      ended()
      return .handled
    }
    .accessibilityLabel("\(label) hue").accessibilityValue("\(Int((value.h * 360).rounded()))°")
  }
}

private struct WebColorThumb: View {
  let color: Color
  let size: CGFloat

  var body: some View {
    Circle().fill(color).strokeBorder(.white, lineWidth: 2)
      .background { Circle().fill(.black.opacity(0.4)).padding(-1) }
      .frame(width: size, height: size)
  }
}
