import SwiftUI

/// UsageProviderChart.tsx: each provider's own line from zero, since stacking would hide a small one under a large one.
struct UsageChart: View {
  let usage: MergedUsage
  let window: UsageWindow
  let tokens: Bool
  let providers: [String]
  var loading = UsageLoading()

  var body: some View {
    let plan = UsageChartPlan(usage: usage, window: window, tokens: tokens, providers: providers, loading: !loading.providers.isEmpty || loading.everyProvider)
    let height = Zoom.px(224)
    VStack(spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(8)) {
        ZStack(alignment: .topTrailing) {
          Color.clear
          if plan.labeled {
            ForEach(plan.ticks, id: \.self) { tick in
              Text(tick == 0 ? "0" : format(tick)).textStyle(.xs3).monospacedDigit().fixedSize()
                .offset(y: plan.y(tick) * height - Zoom.px(7))
            }
          }
        }
        .frame(width: Zoom.px(56), height: height)
        .foregroundStyle(Theme.mutedForeground)
        .accessibilityHidden(true)
        UsageChartPlot(plan: plan, window: window, loading: loading, format: format).frame(height: height)
      }
      HStack(spacing: 0) {
        ForEach(Array([0, plan.dates.count / 2, plan.dates.count - 1].enumerated()), id: \.offset) { place, index in
          if place > 0 { Spacer(minLength: 0) }
          Text(plan.dates.indices.contains(index) ? window.name(plan.dates[index]).uppercased() : "").textStyle(.xs3).fixedSize()
        }
      }
      .foregroundStyle(Theme.mutedForeground)
      .padding(.leading, Zoom.px(64))
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(window.hourly ? "Hourly" : "Daily") \(tokens ? "processed tokens" : "cost") by provider")
  }

  private func format(_ value: Double) -> String { tokens ? UsageFormat.tokens(value) : UsageFormat.usd(value) }
}

extension UsageWindow {
  func name(_ date: Date) -> String { hourly ? UsageFormat.hour(date) : UsageFormat.dayShort(Self.dayFormatter.string(from: date)) }
}

private struct UsageChartPlan {
  struct Series: Identifiable {
    let id: String
    let values: [Double]
    let total: Double
  }

  /// The web draws into 960 × 260 with 8 free at the top.
  static let top = 8.0 / 260

  let dates: [Date]
  let series: [Series]
  /// Largest first, so small ones are drawn over it.
  let drawn: [Series]
  var peak = 0.0
  var ticks: [Double] = [0]
  var labeled = true

  init(usage: MergedUsage, window: UsageWindow, tokens: Bool, providers: [String], loading: Bool) {
    let dates = window.periods
    let byDate = Dictionary(usage.periods.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
    series = providers.map { provider in
      let values = dates.map { date in
        let split = byDate[date]?.byProvider[provider]
        return (tokens ? split?.tokens : split?.cost) ?? 0
      }
      return Series(id: provider, values: values, total: values.reduce(0, +))
    }
    self.dates = dates
    drawn = series.sorted { $0.total > $1.total }
    let highest = series.flatMap(\.values).max() ?? 0
    if highest == 0, loading, !providers.isEmpty {
      (peak, ticks, labeled) = (4, [0, 1, 2, 3, 4], false)
    } else if highest > 0 {
      // Labels show whole tokens or cents, so finer steps would repeat one.
      let raw = highest / 4
      let magnitude = pow(10, floor(log10(raw)))
      let normal = raw / magnitude
      let step = max((normal > 5 ? 10 : normal > 2 ? 5 : normal > 1 ? 2 : 1) * magnitude, tokens ? 1 : 0.01)
      let steps = (highest / step).rounded(.up)
      (peak, ticks) = (steps * step, (0...Int(steps)).map { Double($0) * step })
    }
  }

  /// From 0 at the top to 1 at the bottom.
  func y(_ value: Double) -> Double { peak == 0 ? 1 : 1 - value / peak * (1 - Self.top) }

  func line(_ series: Series, in size: CGSize) -> Path {
    let count = series.values.count
    guard count > 1 else { return Path() }
    let points = series.values.enumerated().map { index, value in
      CGPoint(x: size.width * Double(index) / Double(count - 1), y: size.height * y(value))
    }
    let tangents = Self.tangents(points)
    var path = Path()
    path.move(to: points[0])
    for index in 1..<count {
      let (from, to) = (points[index - 1], points[index])
      let third = (to.x - from.x) / 3
      path.addCurve(
        to: to, control1: CGPoint(x: from.x + third, y: from.y + tangents[index - 1] * third),
        control2: CGPoint(x: to.x - third, y: to.y - tangents[index] * third))
    }
    return path
  }

  /// Monotone cubic: never rises above or dips below the values it joins.
  private static func tangents(_ points: [CGPoint]) -> [Double] {
    let slopes = zip(points, points.dropFirst()).map { $1.x == $0.x ? 0 : ($1.y - $0.y) / ($1.x - $0.x) }
    var tangents = Array(repeating: 0.0, count: points.count)
    tangents[0] = slopes[0]
    tangents[points.count - 1] = slopes[slopes.count - 1]
    for index in 1..<max(1, points.count - 1) where slopes[index - 1] * slopes[index] > 0 {
      tangents[index] = (slopes[index - 1] + slopes[index]) / 2
    }
    for (index, slope) in slopes.enumerated() {
      guard slope != 0 else {
        (tangents[index], tangents[index + 1]) = (0, 0)
        continue
      }
      let (a, b) = (tangents[index] / slope, tangents[index + 1] / slope)
      let magnitude = a * a + b * b
      if magnitude > 9 {
        let scale = 3 / magnitude.squareRoot()
        (tangents[index], tangents[index + 1]) = (scale * a * slope, scale * b * slope)
      }
    }
    return tangents
  }
}

private struct UsageChartPlot: View {
  let plan: UsageChartPlan
  let window: UsageWindow
  let loading: UsageLoading
  let format: (Double) -> String
  @State private var pointer: CGPoint?

  var body: some View {
    GeometryReader { box in
      let hovered = pointer.flatMap { point in
        plan.dates.isEmpty || box.size.width == 0
          ? nil : min(plan.dates.count - 1, Int((point.x / box.size.width * Double(plan.dates.count - 1)).rounded()))
      }
      ZStack(alignment: .topLeading) {
        ZStack {
          Canvas { context, size in
            for tick in plan.ticks {
              let y = size.height * plan.y(tick)
              context.fill(Path(CGRect(x: 0, y: y - Theme.borderWidth / 2, width: size.width, height: Theme.borderWidth)), with: .color(Theme.border))
            }
          }
          ForEach(plan.drawn) { series in
            Canvas { context, size in
              var area = plan.line(series, in: size)
              guard !area.isEmpty else { return }
              area.addLine(to: CGPoint(x: size.width, y: size.height))
              area.addLine(to: CGPoint(x: 0, y: size.height))
              context.fill(area, with: .color(UsageProvider.color(series.id).opacity(0.12)))
            }
            .usageFigure(loading.covers(series.id))
          }
          ForEach(plan.drawn) { series in
            Canvas { context, size in
              context.stroke(
                plan.line(series, in: size), with: .color(UsageProvider.color(series.id)),
                style: StrokeStyle(lineWidth: Zoom.px(2), miterLimit: 4))
            }
            .usageFigure(loading.covers(series.id))
          }
        }
        .accessibilityHidden(true)
        if let hovered, let pointer {
          let x = plan.dates.count < 2 ? 0 : box.size.width * Double(hovered) / Double(plan.dates.count - 1)
          Theme.mutedForeground
            .frame(width: Theme.borderWidth, height: box.size.height * (1 - UsageChartPlan.top))
            .offset(x: x - Theme.borderWidth / 2, y: box.size.height * UsageChartPlan.top)
          UsageTooltipPlace(pointer: pointer) { tooltip(hovered) }
        }
      }
      .frame(width: box.size.width, height: box.size.height, alignment: .topLeading)
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        if case .active(let point) = phase {
          pointer = CGPoint(x: min(max(0, point.x), box.size.width), y: min(max(0, point.y), box.size.height))
        } else {
          pointer = nil
        }
      }
    }
    .accessibilityChildren {
      ForEach(Array(plan.dates.enumerated()), id: \.offset) { index, date in
        Text(name(date)).accessibilityValue(
          plan.series.map { "\(UsageProvider.label($0.id)) \(format($0.values[index]))" }.joined(separator: ", "))
      }
    }
  }

  private func name(_ date: Date) -> String {
    window.until.map { UsageFormat.relativeHour(date, to: $0) } ?? window.name(date)
  }

  private func tooltip(_ index: Int) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(name(plan.dates[index])).foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(4))
      ForEach(plan.series) { series in
        row(format(series.values[index]), muted: loading.covers(series.id)) {
          UsageProviderMark(provider: series.id, size: 12)
          Text(UsageProvider.label(series.id))
        }
      }
      row(format(plan.series.map { $0.values[index] }.reduce(0, +)), muted: plan.series.contains { loading.covers($0.id) }) { Text("Total") }
        .padding(.top, Zoom.px(4) + Theme.borderWidth).divider(.top).padding(.top, Zoom.px(4))
    }
    .textStyle(.xs)
    .padding(.horizontal, Zoom.px(10) + Theme.borderWidth).padding(.vertical, Zoom.px(8) + Theme.borderWidth)
    .frame(minWidth: Zoom.px(144))
    .background { Color.clear.glass(.surface, radius: Theme.Radius.xl).outline(Theme.border.opacity(0.5), radius: Theme.Radius.xl) }
    .boxShadow(.lg, radius: Theme.Radius.xl)
    .fixedSize()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func row(_ value: String, muted: Bool, @ViewBuilder label: () -> some View) -> some View {
    HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(6)) { label() }.foregroundStyle(Theme.mutedForeground)
      Spacer(minLength: 0)
      Text(value).monospacedDigit().foregroundStyle(muted ? Theme.mutedForeground : Theme.foreground)
    }
  }
}

/// 12 pixels from the pointer, on the side where it fits.
private struct UsageTooltipPlace: Layout {
  let pointer: CGPoint

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let tooltip = subviews.first else { return }
    let size = tooltip.sizeThatFits(.unspecified)
    let gap = Zoom.px(12)
    let place = { (at: CGFloat, length: CGFloat, room: CGFloat) in
      min(max(0, at + gap + length <= room ? at + gap : at - gap - length), max(0, room - length))
    }
    tooltip.place(
      at: CGPoint(
        x: bounds.minX + place(pointer.x, size.width, bounds.width), y: bounds.minY + place(pointer.y, size.height, bounds.height)),
      proposal: .unspecified)
  }
}

extension View {
  /// Figures fade while newer ones are read, unless that takes a moment only.
  func usageFigure(_ loading: Bool) -> some View {
    opacity(loading ? 0.4 : 1).animation(.easeInOut(duration: 0.15).delay(loading ? 0.15 : 0), value: loading)
  }
}

// MARK: - Shares

struct UsageShare: Identifiable {
  let label: String
  let value: Double
  /// Percent of the foreground over the background.
  let ink: Double

  var id: String { label }
  @MainActor var color: Color { Theme.background.mix(with: Theme.foreground, by: ink, in: .perceptual) }

  static func types(_ cost: UsageCategoryCost) -> [UsageShare] {
    [
      .init(label: "Input", value: cost.input, ink: 0.6), .init(label: "Cache read", value: cost.cacheRead, ink: 0.3),
      .init(label: "Cache write", value: cost.cacheWrite, ink: 0.72), .init(label: "Output", value: cost.output, ink: 1),
      .init(label: "Other", value: cost.unsplit >= 0.005 ? cost.unsplit : 0, ink: 0.44),
    ]
  }

  static func types(_ tokens: UsageTokenSplit) -> [UsageShare] {
    let thinking = min(tokens.output, tokens.reasoning)
    return [
      .init(label: "Input", value: tokens.uncachedInput, ink: 0.6), .init(label: "Cache read", value: tokens.cachedInput, ink: 0.3),
      .init(label: "Cache write", value: tokens.cacheCreation, ink: 0.72), .init(label: "Thinking", value: thinking, ink: 0.44),
      .init(label: thinking > 0 ? "Other output" : "Output", value: tokens.output - thinking, ink: 1),
    ]
  }

  static func speeds(_ cost: UsageSpeedCost) -> [UsageShare] {
    [
      .init(label: "Standard", value: cost.standard, ink: 0.34), .init(label: "Fast", value: cost.fast, ink: 0.66),
      .init(label: "Ultrafast", value: cost.ultrafast, ink: 1),
    ]
  }
}

/// UsageShareBar.tsx.
struct UsageShareBar: View {
  let label: String
  let segments: [UsageShare]
  let format: (Double) -> String
  var premium: Double?

  var body: some View {
    let visible = segments.filter { $0.value > 0 }
    let total = visible.map(\.value).reduce(0, +)
    if total > 0 {
      VStack(alignment: .leading, spacing: Zoom.px(10)) {
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(12)) {
          Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          Spacer(minLength: 0)
          if let premium {
            (Text("Premium ") + Text(UsageFormat.usd(premium)).foregroundStyle(Theme.foreground).monospacedDigit())
              .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
        }
        UsageShareTrack(shares: visible.map { $0.value / total }) {
          ForEach(Array(visible.enumerated()), id: \.element.id) { index, segment in
            let (first, last) = (index == 0 ? Zoom.px(4) : Theme.Radius.xs, index == visible.count - 1 ? Zoom.px(4) : Theme.Radius.xs)
            UnevenRoundedRectangle(
              topLeadingRadius: first, bottomLeadingRadius: first, bottomTrailingRadius: last, topTrailingRadius: last, style: .circular
            )
            .fill(segment.color)
            .webTooltip("\(segment.label) · \(format(segment.value)) · \(UsageFormat.percent(segment.value / total))", describes: false)
          }
        }
        .frame(height: Zoom.px(8))
        .accessibilityHidden(true)
        IssueFlow(spacing: Zoom.px(16), lineSpacing: Zoom.px(4)) {
          ForEach(visible) { segment in
            HStack(spacing: Zoom.px(6)) {
              rounded(Theme.Radius.xs).fill(segment.color).frame(width: Zoom.px(8), height: Zoom.px(8))
              Text(segment.label).foregroundStyle(Theme.mutedForeground)
              Text(format(segment.value)).foregroundStyle(Theme.foreground).monospacedDigit()
            }
            .textStyle(.xs)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(segment.label) \(format(segment.value)), \(UsageFormat.percent(segment.value / total))")
          }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(label)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// `flex: <share> 1 0` with a least width of 4.
private struct UsageShareTrack: Layout {
  let shares: [Double]

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (gap, least) = (Zoom.px(2), Zoom.px(4))
    var room = bounds.width - gap * CGFloat(max(0, shares.count - 1))
    var small = Set<Int>()
    // Each segment held at the least width leaves less for the others.
    while true {
      let rest = shares.enumerated().filter { !small.contains($0.offset) }
      let total = rest.map(\.element).reduce(0, +)
      let next = rest.filter { room * $0.element / max(total, .leastNonzeroMagnitude) < least }.map(\.offset)
      if next.isEmpty || next.count == rest.count { break }
      small.formUnion(next)
      room -= least * CGFloat(next.count)
    }
    let total = shares.enumerated().filter { !small.contains($0.offset) }.map(\.element).reduce(0, +)
    var x = bounds.minX
    for (index, view) in subviews.enumerated() where shares.indices.contains(index) {
      let width = small.contains(index) ? least : max(0, room * shares[index] / max(total, .leastNonzeroMagnitude))
      view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
      x += width + gap
    }
  }
}
