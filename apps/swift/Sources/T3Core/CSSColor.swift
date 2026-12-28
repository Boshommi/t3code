import Foundation

/// A CSS color as Chromium computes it: sRGB with gamma, not clamped, so wide-gamut `oklch()`
/// colors keep their full strength on a P3 display and clip per channel on sRGB.
public struct CSSColor: Hashable, Sendable {
  public var r, g, b, a: Double

  public init(r: Double, g: Double, b: Double, a: Double = 1) {
    (self.r, self.g, self.b, self.a) = (r, g, b, a)
  }

  public init(hex: UInt32) {
    self.init(r: Double(hex >> 16 & 0xFF) / 255, g: Double(hex >> 8 & 0xFF) / 255, b: Double(hex & 0xFF) / 255)
  }

  public static let clear = CSSColor(r: 0, g: 0, b: 0, a: 0)
  public static let black = CSSColor(hex: 0)
  public static let white = CSSColor(hex: 0xFFFFFF)

  public func opacity(_ factor: Double) -> CSSColor { CSSColor(r: r, g: g, b: b, a: a * factor) }

  /// For style sheets.
  public var css: String {
    let channel = { (value: Double) in String(format: "%.2f", min(1, max(0, value)) * 255) }
    return "rgb(\(channel(r)) \(channel(g)) \(channel(b)) / \(a))"
  }

  /// `color-mix(in srgb, self percent%, other)`.
  public func mix(_ percent: Double, _ other: CSSColor) -> CSSColor {
    let p = percent / 100
    let alpha = a * p + other.a * (1 - p)
    guard alpha > 0 else { return .clear }
    let channel = { (x: Double, y: Double) in (x * a * p + y * other.a * (1 - p)) / alpha }
    return CSSColor(r: channel(r, other.r), g: channel(g, other.g), b: channel(b, other.b), a: alpha)
  }

  /// `color-mix(in oklab, self percent%, other)`.
  public func mixOklab(_ percent: Double, _ other: CSSColor) -> CSSColor {
    if percent == 100 { return self }
    if percent == 0 { return other }
    let p = percent / 100
    let alpha = a * p + other.a * (1 - p)
    guard alpha > 0 else { return .clear }
    let (first, second) = (oklab, other.oklab)
    let channel = { (x: Double, y: Double) in (x * a * p + y * other.a * (1 - p)) / alpha }
    return CSSColor(
      oklab: channel(first.l, second.l), channel(first.a, second.a), channel(first.b, second.b), alpha: alpha)
  }

  /// `color-mix(in lab, self percent%, other)`.
  public func mixLab(_ percent: Double, _ other: CSSColor) -> CSSColor {
    let p = percent / 100
    let alpha = a * p + other.a * (1 - p)
    guard alpha > 0 else { return .clear }
    let (first, second) = (lab, other.lab)
    let channel = { (x: Double, y: Double) in (x * a * p + y * other.a * (1 - p)) / alpha }
    return CSSColor(lab: channel(first.l, second.l), channel(first.a, second.a), channel(first.b, second.b), alpha: alpha)
  }

  /// `color-mix(in oklch, self percent%, other)`, for opaque colors: hue takes the shorter way round.
  public func mixOklch(_ percent: Double, _ other: CSSColor) -> CSSColor {
    let p = percent / 100
    let (first, second) = (oklch, other.oklch)
    // A gray has no hue of its own, so the other color's counts alone.
    let from = first.c < 0.000004 ? second.h : first.h
    let to = second.c < 0.000004 ? first.h : second.h
    let turn = (to - from).truncatingRemainder(dividingBy: 360)
    let short = turn > 180 ? turn - 360 : turn < -180 ? turn + 360 : turn
    return CSSColor(
      oklch: first.l * p + second.l * (1 - p), first.c * p + second.c * (1 - p), from + short * (1 - p), alpha: a)
  }

  /// The color drawn over an opaque one.
  public func over(_ below: CSSColor) -> CSSColor {
    CSSColor(r: r * a + below.r * (1 - a), g: g * a + below.g * (1 - a), b: b * a + below.b * (1 - a))
  }
}

// MARK: - OKLab

extension CSSColor {
  public init(oklab l: Double, _ a: Double, _ b: Double, alpha: Double = 1) {
    let long = pow(l + 0.3963377773761749 * a + 0.2158037573099136 * b, 3)
    let medium = pow(l - 0.1055613458156586 * a - 0.0638541728258133 * b, 3)
    let short = pow(l - 0.0894841775298119 * a - 1.2914855480194092 * b, 3)
    self.init(
      r: Self.encode(4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short),
      g: Self.encode(-1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short),
      b: Self.encode(-0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short), a: alpha)
  }

  public init(oklch l: Double, _ c: Double, _ h: Double, alpha: Double = 1) {
    self.init(oklab: l, c * cos(h * .pi / 180), c * sin(h * .pi / 180), alpha: alpha)
  }

  public var oklab: (l: Double, a: Double, b: Double) {
    let (r, g, b) = (Self.decode(r), Self.decode(g), Self.decode(b))
    let long = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let medium = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let short = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return (
      0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short,
      1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short,
      0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short
    )
  }

  /// CIE Lab as CSS has it, with the D50 white.
  private static let white50 = (x: 0.96430, y: 1.0, z: 0.82510)

  private init(lab l: Double, _ a: Double, _ b: Double, alpha: Double) {
    let y = (l + 16) / 116
    let linear = { (f: Double) in f > 6.0 / 29 ? f * f * f : (116 * f - 16) * 27 / 24389 }
    let (x, z) = (linear(y + a / 500) * Self.white50.x, linear(y - b / 200) * Self.white50.z)
    let light = linear(y)
    self.init(
      r: min(1, max(0, Self.encode(3.1341359 * x - 1.6173864 * light - 0.4906619 * z))),
      g: min(1, max(0, Self.encode(-0.9787955 * x + 1.9162544 * light + 0.0334427 * z))),
      b: min(1, max(0, Self.encode(0.0719554 * x - 0.2289768 * light + 1.4053860 * z))), a: alpha)
  }

  private var lab: (l: Double, a: Double, b: Double) {
    let (r, g, b) = (Self.decode(r), Self.decode(g), Self.decode(b))
    let root = { (t: Double) in t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
    let x = root((0.4360747 * r + 0.3850649 * g + 0.1430804 * b) / Self.white50.x)
    let y = root(0.2225045 * r + 0.7168786 * g + 0.0606169 * b)
    let z = root((0.0139322 * r + 0.0971045 * g + 0.7141733 * b) / Self.white50.z)
    return (116 * y - 16, 500 * (x - y), 200 * (y - z))
  }

  public var oklch: (l: Double, c: Double, h: Double) {
    let lab = oklab
    return (lab.l, hypot(lab.a, lab.b), atan2(lab.b, lab.a) * 180 / .pi)
  }

  private static func encode(_ linear: Double) -> Double {
    let size = abs(linear)
    return copysign(size <= 0.0031308 ? 12.92 * size : 1.055 * pow(size, 1 / 2.4) - 0.055, linear)
  }

  private static func decode(_ gamma: Double) -> Double {
    let size = abs(gamma)
    return copysign(size <= 0.04045 ? size / 12.92 : pow((size + 0.055) / 1.055, 2.4), gamma)
  }
}

// MARK: - Contrast (packages/shared/src/themeColors.ts)

extension CSSColor {
  /// Each channel on the 8-bit grid, as `themeOklchToRgb` rounds it.
  public var rounded: CSSColor {
    let channel = { (value: Double) in (min(1, max(0, value)) * 255).rounded() / 255 }
    return CSSColor(r: channel(r), g: channel(g), b: channel(b), a: a)
  }

  public var hex: UInt32 {
    let channel = { (value: Double) in UInt32((min(1, max(0, value)) * 255).rounded()) }
    return channel(r) << 16 | channel(g) << 8 | channel(b)
  }

  public var luminance: Double {
    let linear = { (channel: Double) -> Double in
      channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
  }

  public func contrast(with other: CSSColor) -> Double {
    let (first, second) = (luminance, other.luminance)
    return (max(first, second) + 0.05) / (min(first, second) + 0.05)
  }

  /// The strongest chroma that sRGB can show at this lightness and hue.
  static func inGamut(_ l: Double, _ c: Double, _ h: Double) -> (l: Double, c: Double, h: Double) {
    let fits = { (chroma: Double) in
      let color = CSSColor(oklch: l, chroma, h)
      return [color.r, color.g, color.b].allSatisfy { (-0.0001...1.0001).contains(decode($0)) }
    }
    if fits(c) { return (l, c, h) }
    var (low, high) = (0.0, c)
    let steps = max(1, Int((log2(max(c, 0.000001)) - log2(0.000001)).rounded(.up)))
    for _ in 0..<steps {
      let middle = (low + high) / 2
      if fits(middle) { low = middle } else { high = middle }
    }
    return (l, low, h)
  }

  /// `themeOklchToRgb`.
  static func gamutMapped(_ color: (l: Double, c: Double, h: Double)) -> CSSColor {
    let mapped = inGamut(color.l, color.c, color.h)
    return CSSColor(oklch: mapped.l, mapped.c, mapped.h).rounded
  }

  /// `themeAccentWithContrast`: `hex` made as light or dark as it takes to read on every surface.
  public static func accent(_ hex: UInt32, on surfaces: [CSSColor], minimum: Double, dark: Bool) -> CSSColor {
    gamutMapped(solveLightness(CSSColor(hex: hex).oklch, against: surfaces, minimum: minimum, lighter: dark))
  }

  /// `contextChipVariables`: an accent made darker or lighter, whichever has more room, until it reads on every surface.
  public static func solved(
    oklch l: Double, _ c: Double, _ h: Double, against surfaces: [CSSColor], minimum: Double
  ) -> CSSColor {
    let least = { (color: CSSColor) in surfaces.map { color.contrast(with: $0) }.min() ?? .infinity }
    let (black, white) = (least(CSSColor(hex: 0)), least(CSSColor(hex: 0xFFFFFF)))
    return gamutMapped(
      solveLightness((l, c, h), against: surfaces, minimum: min(minimum, max(black, white)), lighter: white > black))
  }

  /// `solveOklchLightness`: moves only the lightness until the color reads on every surface.
  static func solveLightness(
    _ base: (l: Double, c: Double, h: Double), against surfaces: [CSSColor], minimum: Double, lighter: Bool
  ) -> (l: Double, c: Double, h: Double) {
    let contrast = { (l: Double) in
      let color = gamutMapped((l, base.c, base.h))
      return surfaces.map { color.contrast(with: $0) }.min() ?? .infinity
    }
    if contrast(base.l) >= minimum { return base }
    var (low, high) = lighter ? (base.l, 1) : (0, base.l)
    for _ in 0..<18 {
      let middle = (low + high) / 2
      if (contrast(middle) >= minimum) == lighter { high = middle } else { low = middle }
    }
    return (lighter ? high : low, base.c, base.h)
  }
}

// MARK: - Parsing

extension CSSColor {
  /// A literal CSS color: hex, `rgb()`, `hsl()`, `oklab()`, `oklch()`, `black`, `white` or `transparent`.
  public init?(css text: String) {
    let value = text.trimmingCharacters(in: .whitespaces).lowercased()
    switch value {
    case "black": self = .black
    case "white": self = .white
    case "transparent": self = .clear
    default:
      if value.hasPrefix("#") {
        self.init(hexDigits: value.dropFirst())
      } else {
        self.init(function: value)
      }
    }
  }

  private init?(hexDigits: Substring) {
    var digits = String(hexDigits)
    if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
    guard digits.count == 6 || digits.count == 8, let number = UInt32(digits, radix: 16) else { return nil }
    self.init(hex: digits.count == 8 ? number >> 8 : number)
    if digits.count == 8 { a = Double(number & 0xFF) / 255 }
  }

  private init?(function value: String) {
    guard let open = value.firstIndex(of: "("), value.hasSuffix(")") else { return nil }
    let name = value[..<open]
    let parts = value[value.index(after: open)...].dropLast()
      .split { $0 == " " || $0 == "," || $0 == "/" }.map(String.init)
    guard parts.count == 3 || parts.count == 4 else { return nil }
    /// A percentage counts as that share of `whole`.
    let number = { (text: String, whole: Double) -> Double? in
      if text == "none" { return 0 }
      if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 * whole } }
      return Double(text.hasSuffix("deg") ? String(text.dropLast(3)) : text)
    }
    guard let alpha = parts.count == 4 ? number(parts[3], 1) : 1 else { return nil }
    let wholes: [Double]
    switch name {
    case "rgb", "rgba": wholes = [255, 255, 255]
    case "hsl", "hsla": wholes = [360, 1, 1]
    case "oklab": wholes = [1, 0.4, 0.4]
    case "oklch": wholes = [1, 0.4, 360]
    default: return nil
    }
    let values = zip(parts, wholes).compactMap(number)
    guard values.count == 3 else { return nil }
    let (x, y, z) = (values[0], values[1], values[2])
    let opacity = min(1, max(0, alpha))
    switch name {
    case "rgb", "rgba": self.init(r: x / 255, g: y / 255, b: z / 255, a: opacity)
    case "oklab": self.init(oklab: x, y, z, alpha: opacity)
    case "oklch": self.init(oklch: min(1, max(0, x)), max(0, y), z, alpha: opacity)
    default:
      let channel = { (n: Double) -> Double in
        let k = (n + x / 30).truncatingRemainder(dividingBy: 12)
        return z - y * min(z, 1 - z) * max(-1, min(k - 3, 9 - k, 1))
      }
      self.init(r: channel(0), g: channel(8), b: channel(4), a: opacity)
    }
  }
}
