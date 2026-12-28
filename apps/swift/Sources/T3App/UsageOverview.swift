import AppKit
import SwiftUI
import T3Core

/// How many columns the page has, by the window's width as on the web.
private struct UsagePageSize: Equatable {
  /// `lg`, `md` and `sm`.
  var wide = true, medium = true, small = true

  init() {}
  init(_ frame: CGRect) {
    // The dialog's margins shrink from 40 to 24 below the first breakpoint.
    wide = frame.width >= Zoom.px(882) && frame.minX >= Zoom.px(63)
    (medium, small) = (frame.width >= Zoom.px(658), frame.width >= Zoom.px(530))
  }
}

struct UsageOverview: View {
  let usage: MergedUsage
  let window: UsageWindow
  let tokens: Bool
  let messages: [String]
  let loading: UsageLoading
  let sharesChatGpt: Bool
  let openModel: (String) -> Void
  @State private var byModel = true
  @State private var size = UsagePageSize()

  private func amount(_ cost: Double, _ count: Double) -> String { tokens ? UsageFormat.tokens(count) : UsageFormat.usd(cost) }

  var body: some View {
    let withData = usage.activeProviders
    let providers = UsageProvider.order.filter { withData.contains($0) || loading.providers.contains($0) }
    VStack(alignment: .leading, spacing: Zoom.px(24)) {
      ForEach(messages, id: \.self) {
        Text($0).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(16))
      }
      UsageColumns(wide: size.wide) {
        summary(providers, withData)
      } chart: {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          usageHeading("\(window.hourly ? "Hourly" : "Daily") \(tokens ? "processed tokens" : "cost")")
          UsageChart(usage: usage, window: window, tokens: tokens, providers: providers, loading: loading)
        }
      }
      UsageTotals(columns: size.medium ? 5 : 2, usage: usage, loading: loading.partial)
      if usage.totalTokens > 0 {
        shares
        .usageFigure(loading.partial)
      }
      breakdown(providers)
    }
    .onGeometryChange(for: UsagePageSize.self) { UsagePageSize($0.frame(in: .global)) } action: { size = $0 }
  }

  @ViewBuilder private var shares: some View {
    let types = UsageShareBar(
      label: tokens ? "Tokens by type" : "Cost by type",
      segments: tokens ? UsageShare.types(usage.split) : UsageShare.types(usage.categoryCost),
      format: { tokens ? UsageFormat.tokens($0) : UsageFormat.usd($0) })
    if size.wide {
      HStack(alignment: .top, spacing: Zoom.px(48)) {
        types.frame(maxWidth: .infinity)
        if hasSpeeds { speeds } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
      }
    } else {
      VStack(spacing: Zoom.px(32)) {
        types
        if hasSpeeds { speeds }
      }
    }
  }

  private var hasSpeeds: Bool { !tokens && usage.speedCost.fast + usage.speedCost.ultrafast > 0 }
  private var speeds: some View {
    UsageShareBar(
      label: "Cost by speed", segments: UsageShare.speeds(usage.speedCost), format: { UsageFormat.usd($0) }, premium: usage.speedCost.premium
    )
    .frame(maxWidth: .infinity)
  }

  private func summary(_ providers: [String], _ withData: [String]) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(20)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text(amount(usage.cost, usage.totalTokens)).textStyle(.xl4, .semibold).monospacedDigit().foregroundStyle(Theme.foreground)
          .lineLimit(1).usageFigure(loading.partial)
        HStack(spacing: Zoom.px(4)) {
          HStack(spacing: 0) {
            Text(sessions(usage.sessions)).usageFigure(loading.partial)
            if !tokens { Text(" · API estimate") }
          }
          if !tokens, usage.unpricedShare > 0 {
            Icon(.info, size: 12)
              .webTooltip("API estimate excludes \(UsageFormat.percent(usage.unpricedShare)) unpriced records.")
              .accessibilityLabel("Unpriced usage details")
          }
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      if sharesChatGpt {
        HStack(spacing: Zoom.px(8)) {
          Text("ChatGPT shared usage").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          Spacer(minLength: 0)
          UsageManageButton(url: chatGptUsageURL)
        }
      }
      ForEach(ranked(providers), id: \.self) { provider in
        let totals = usage.providers.first { $0.id == provider } ?? UsageProviderTotals(id: provider)
        let fading = loading.covers(provider)
        let waiting = fading && !withData.contains(provider)
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(8)) {
            Circle().fill(UsageProvider.color(provider)).frame(width: Zoom.px(8), height: Zoom.px(8))
            UsageProviderMark(provider: provider, size: 16)
            HStack(alignment: .firstTextBaseline, spacing: Zoom.px(6)) {
              Text(UsageProvider.label(provider)).textStyle(.sm).foregroundStyle(Theme.foreground)
              Text(sessions(totals.sessions)).textStyle(.xs2).monospacedDigit().foregroundStyle(Theme.mutedForeground).fixedSize()
                .usageFigure(fading).opacity(waiting ? 0 : 1)
            }
            Spacer(minLength: Zoom.px(8))
            Text(waiting ? "-" : amount(totals.cost, totals.tokens)).textStyle(.sm, .medium).monospacedDigit()
              .foregroundStyle(Theme.foreground).fixedSize().usageFigure(fading)
          }
          .lineLimit(1)
          Text(
            tokens
              ? "\(UsageFormat.percent(totals.tokenShare)) of tokens · \(UsageFormat.usd(totals.cost))"
              : "\(UsageFormat.percent(totals.costShare)) of cost · \(UsageFormat.tokens(totals.tokens)) \(totals.tokens.rounded() == 1 ? "token" : "tokens")"
          )
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).usageFigure(fading).opacity(waiting ? 0 : 1)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func sessions(_ count: Double) -> String { "\(UsageFormat.count(count)) \(count == 1 ? "session" : "sessions")" }

  /// By the metric on screen; those without figures keep their order.
  private func ranked(_ providers: [String]) -> [String] {
    let value = { (provider: String) in
      usage.providers.first { $0.id == provider }.map { tokens ? $0.tokens : $0.cost } ?? 0
    }
    return providers.enumerated().sorted { (value($0.element), $1.offset) > (value($1.element), $0.offset) }.map(\.element)
  }

  private func breakdown(_ providers: [String]) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(12)) {
        usageHeading("Breakdown")
        Spacer(minLength: 0)
        WebToggleGroup(selection: $byModel, options: [.init(true, "Model"), .init(false, window.hourly ? "Hour" : "Day")])
          .accessibilityElement(children: .contain).accessibilityLabel("Usage breakdown")
      }
      if byModel { modelTable } else { timeTable(providers) }
    }
  }

  private var modelTable: some View {
    let models = tokens
      ? usage.models.sorted { $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.cost > $1.cost } : usage.models
    let value = { (model: UsageModelTotals) in tokens ? model.tokens : model.cost }
    let peak = models.map(value).max() ?? 0
    return UsageTable(
      heads: ["#", "Model", "Cost"] + (size.small ? ["Share"] : []) + ["Tokens"], leading: 2, gap: 24, share: nil,
      rows: models.map(\.id), rowPadding: 10, open: openModel
    ) { index in
      let model = models[index]
      let bar = value(model) > 0 && peak > 0
      let fading = loading.covers(model.provider)
      Text("\(index + 1)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(12))
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        HStack(spacing: Zoom.px(8)) {
          UsageProviderMark(provider: model.provider, size: 14)
          Text(model.model).textStyle(.sm).foregroundStyle(Theme.foreground)
        }
        .padding(.vertical, bar ? 0 : Zoom.px(4))
        if bar {
          GeometryReader { box in
            Capsule(style: .circular).fill(UsageProvider.color(model.provider))
              .frame(width: max(Zoom.px(8), min(box.size.width, Zoom.px(192)) * value(model) / peak))
          }
          .frame(height: Zoom.px(2)).usageFigure(fading)
        }
      }
      Group {
        if model.costUnknown {
          Text("Unpriced").foregroundStyle(Theme.mutedForeground)
        } else {
          Text(UsageFormat.usd(model.cost)).foregroundStyle(Theme.foreground)
        }
      }
      .textStyle(.sm).monospacedDigit().usageFigure(fading)
      if size.small {
        Text(tokens ? UsageFormat.percent(model.tokenShare) : model.costUnknown ? "" : UsageFormat.percent(model.costShare))
          .textStyle(.sm).monospacedDigit().foregroundStyle(Theme.mutedForeground).usageFigure(fading)
      }
      Text(UsageFormat.tokens(model.tokens)).textStyle(.sm).monospacedDigit().foregroundStyle(Theme.mutedForeground).usageFigure(fading)
    }
  }

  private func timeTable(_ providers: [String]) -> some View {
    let periods = Array(usage.periods.reversed())
    let hours = window.hourly ? window.periods : []
    // A day the clocks go forward opens and closes on the same hour: those two rows are dated.
    let ends = hours.count > 1 && UsageFormat.hour(hours[0]) == UsageFormat.hour(hours[hours.count - 1]) ? [hours[0], hours[hours.count - 1]] : []
    return UsageTable(
      heads: [window.hourly ? "Hour" : "Day"] + providers.map(UsageProvider.label) + ["Total", "Tokens"], leading: 1, gap: 16, share: 0.4,
      rows: periods.map(\.id), rowPadding: 8
    ) { index in
      let period = periods[index]
      Text(ends.contains(period.date) ? UsageFormat.dayAndHour(period.date) : window.name(period.date))
        .textStyle(.sm).foregroundStyle(Theme.foreground)
      ForEach(providers, id: \.self) { provider in
        Text(UsageFormat.usd(period.byProvider[provider]?.cost ?? 0)).textStyle(.sm).monospacedDigit()
          .foregroundStyle(Theme.mutedForeground).usageFigure(loading.covers(provider))
      }
      Text(UsageFormat.usd(period.cost)).textStyle(.sm).monospacedDigit().foregroundStyle(Theme.foreground).usageFigure(loading.partial)
      Text(UsageFormat.tokens(period.tokens)).textStyle(.sm).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        .usageFigure(loading.partial)
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Usage breakdown by time")
  }
}

@MainActor private func usageHeading(_ text: String) -> some View {
  Text(text).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
}

/// `minmax(0,18rem) minmax(0,1fr)`, or one below the other.
private struct UsageColumns<Side: View, Chart: View>: View {
  let wide: Bool
  @ViewBuilder let side: Side
  @ViewBuilder let chart: Chart

  var body: some View {
    let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Zoom.px(24))) : AnyLayout(VStackLayout(alignment: .leading, spacing: Zoom.px(24)))
    layout {
      side.frame(width: wide ? Zoom.px(288) : nil, alignment: .leading)
      chart.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct UsageTotals: View {
  let columns: Int
  /// Nil while nothing is known yet.
  let usage: MergedUsage?
  let loading: Bool

  var body: some View {
    let items: [(String, String?)] = [
      ("Processed tokens", usage.map { UsageFormat.tokens($0.totalTokens) }), ("Cached input", usage.map { UsageFormat.tokens($0.split.cachedInput) }),
      ("Uncached input", usage.map { UsageFormat.tokens($0.split.uncachedInput) }), ("Output", usage.map { UsageFormat.tokens($0.split.output) }),
      ("Cache savings", usage?.cacheSavings.text),
    ]
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      usageHeading("Totals")
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(24), alignment: .leading), count: columns), alignment: .leading,
        spacing: Zoom.px(16)
      ) {
        ForEach(items, id: \.0) { label, value in
          VStack(alignment: .leading, spacing: Zoom.px(2)) {
            Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            if let value {
              Text(value).textStyle(.base, .medium).monospacedDigit().foregroundStyle(Theme.foreground).usageFigure(loading)
            } else {
              WebSkeleton().frame(width: Zoom.px(64), height: Zoom.px(24))
            }
          }
          .accessibilityElement(children: .combine)
        }
      }
      .padding(.vertical, Zoom.px(4))
    }
  }
}

/// `ChatGptUsageButton` and `ManageUsageButton`.
struct UsageManageButton: View {
  let url: String

  var body: some View {
    WebButton("Manage usage", trailingIcon: .externalLink, variant: .ghostMuted, size: .xs) {
      if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
  }
}

// MARK: - Tables

/// A bare table: small muted heads, hairlines, and rows that light up under the pointer.
private struct UsageTable<Cells: View>: View {
  let heads: [String]
  /// How many columns are aligned left; the rest are figures.
  let leading: Int
  let gap: CGFloat
  /// The first column's part of the width. Without one the last of the left columns takes what is free.
  let share: Double?
  let rows: [String]
  let rowPadding: CGFloat
  var open: ((String) -> Void)?
  @ViewBuilder let cells: (Int) -> Cells
  @State private var hovered: String?

  var body: some View {
    VStack(spacing: 0) {
      UsageTableLayout(columns: heads.count, leading: leading, gap: Zoom.px(gap), share: share) {
        line(Theme.border)
        ForEach(Array(heads.enumerated()), id: \.offset) { index, head in
          Text(head).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize()
            .padding(.trailing, share == nil && index == 0 ? Zoom.px(12) : 0)
            .padding(.vertical, Zoom.px(8))
        }
        ForEach(Array(rows.enumerated()), id: \.element) { index, row in
          background(row)
          Group(subviews: cells(index)) { views in
            ForEach(views) { $0.lineLimit(1).padding(.vertical, Zoom.px(rowPadding)).allowsHitTesting(false) }
          }
        }
      }
      if rows.isEmpty {
        Text("No activity in this window.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(24))
      }
    }
  }

  private func line(_ color: Color) -> some View { Color.clear.overlay(alignment: .bottom) { color.frame(height: Theme.borderWidth) } }

  @ViewBuilder private func background(_ row: String) -> some View {
    let look = (hovered == row ? Theme.muted.opacity(0.5) : .clear).overlay { line(Theme.border.opacity(0.5)) }
      .contentShape(Rectangle())
      .onHover { if $0 { hovered = row } else if hovered == row { hovered = nil } }
    if let open {
      Button { open(row) } label: { look }.buttonStyle(.webBare)
        .accessibilityLabel(row.split(separator: ":", maxSplits: 1).last.map(String.init) ?? row)
    } else {
      look
    }
  }
}

/// Each row is its background and then its cells.
private struct UsageTableLayout: Layout {
  let columns: Int
  let leading: Int
  let gap: CGFloat
  let share: Double?

  struct Plan {
    var ideal: [CGFloat] = []
    var heights: [CGFloat] = []
  }

  func makeCache(subviews: Subviews) -> Plan {
    let stride = columns + 1
    var plan = Plan(ideal: Array(repeating: 0, count: columns))
    for row in 0..<(subviews.count / stride) {
      var height: CGFloat = 0
      for column in 0..<columns {
        let size = subviews[row * stride + column + 1].sizeThatFits(.unspecified)
        plan.ideal[column] = max(plan.ideal[column], size.width)
        height = max(height, size.height)
      }
      plan.heights.append(height + Theme.borderWidth)
    }
    return plan
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) -> CGSize {
    let ideal = cache.ideal.reduce(0, +)
    let width = proposal.width.map { $0.isFinite ? $0 : ideal } ?? ideal
    return CGSize(width: width, height: cache.heights.reduce(0, +))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) {
    let edge = Zoom.px(8)
    // Widths with their padding: 8 at both ends, the gap before each column of figures.
    var widths = cache.ideal.enumerated().map { index, width in
      width + (index == 0 ? edge : index >= leading ? gap : 0) + (index == columns - 1 ? edge : 0)
    }
    if let share {
      widths[0] = max(widths[0], bounds.width * share)
      let rest = widths.dropFirst().reduce(0, +)
      if rest > 0 { for index in 1..<columns { widths[index] *= (bounds.width - widths[0]) / rest } }
    } else {
      widths[leading - 1] += bounds.width - widths.reduce(0, +)
    }
    var y = bounds.minY
    for (row, height) in cache.heights.enumerated() {
      let first = row * (columns + 1)
      subviews[first].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
      var x = bounds.minX
      for column in 0..<columns {
        let middle = y + (height - Theme.borderWidth) / 2
        if column < leading {
          let inset = column == 0 ? edge : 0
          subviews[first + column + 1].place(
            at: CGPoint(x: x + inset, y: middle), anchor: .leading, proposal: .init(width: max(0, widths[column] - inset), height: nil))
        } else {
          subviews[first + column + 1].place(
            at: CGPoint(x: x + widths[column] - (column == columns - 1 ? edge : 0), y: middle), anchor: .trailing, proposal: .unspecified)
        }
        x += widths[column]
      }
      y += height
    }
  }
}

// MARK: - Skeleton

struct UsageSkeleton: View {
  @State private var size = UsagePageSize()

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(24)) {
      UsageColumns(wide: size.wide) {
        VStack(alignment: .leading, spacing: Zoom.px(20)) {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            bar(144, 40)
            bar(128, 16)
          }
          ForEach(UsageProvider.order, id: \.self) { _ in
            VStack(alignment: .leading, spacing: Zoom.px(4)) {
              HStack(spacing: Zoom.px(8)) {
                WebSkeleton(.pill).frame(width: Zoom.px(8), height: Zoom.px(8))
                WebSkeleton(.pill).frame(width: Zoom.px(16), height: Zoom.px(16))
                bar(80, 14)
                Spacer(minLength: 0)
                bar(56, 14)
              }
              .frame(minHeight: Zoom.px(20))
              bar(144, 16)
            }
          }
        }
      } chart: {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          bar(96, 20)
          VStack(spacing: Zoom.px(4)) {
            bar(nil, 224)
            bar(nil, 16)
          }
          .padding(.leading, Zoom.px(64))
        }
      }
      UsageTotals(columns: size.medium ? 5 : 2, usage: nil, loading: false)
      HStack(spacing: Zoom.px(48)) {
        VStack(alignment: .leading, spacing: Zoom.px(10)) {
          bar(112, 20)
          bar(nil, 8)
          bar(288, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if size.wide { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
      }
      VStack(spacing: Zoom.px(12)) {
        HStack(spacing: 0) {
          usageHeading("Breakdown")
          Spacer(minLength: 0)
          WebSkeleton(.card).frame(width: Zoom.px(112), height: Zoom.px(28))
        }
        bar(nil, 176)
      }
    }
    .onGeometryChange(for: UsagePageSize.self) { UsagePageSize($0.frame(in: .global)) } action: { size = $0 }
    .accessibilityElement(children: .ignore).accessibilityLabel("Loading usage")
  }

  private func bar(_ width: CGFloat?, _ height: CGFloat) -> some View {
    WebSkeleton().frame(width: width.map(Zoom.px), height: Zoom.px(height)).frame(maxWidth: width == nil ? .infinity : nil)
  }
}

// MARK: - One model (UsageModelDialog.tsx)

struct UsageModelDialog: View {
  let model: UsageModelTotals
  let usage: MergedUsage
  let window: UsageWindow
  let tokens: Bool
  let setPrice: () -> Void

  var body: some View {
    if model.unpricedTokens > 0 {
      WebDialog(nil, footerStyle: .bare) {
        panel
      } footer: {
        Text("\(UsageFormat.tokens(model.unpricedTokens)) \(model.unpricedTokens.rounded() == 1 ? "token has" : "tokens have") no known price")
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        Spacer(minLength: 0)
        WebButton("Set price", action: setPrice)
      }
    } else {
      WebDialog(nil) { panel }
    }
  }

  @ViewBuilder private var panel: some View {
    let unknown = model.costUnknown
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        UsageProviderMark(provider: model.provider, size: 20)
        Text(model.model).textStyle(.xl.leading(times: TextStyle.snug), .semibold).accessibilityAddTraits(.isHeader)
      }
      Text(UsageProvider.label(model.provider) + (unknown ? "" : " · \(UsageFormat.percent(model.costShare)) of cost"))
        .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
    }
    VStack(alignment: .leading, spacing: Zoom.px(32)) {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(24), alignment: .leading), count: 4), alignment: .leading) {
        ForEach(stats, id: \.0) { label, value in
          VStack(alignment: .leading, spacing: Zoom.px(2)) {
            Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            Text(value).textStyle(.xl2, .semibold).foregroundStyle(Theme.foreground)
          }
          .accessibilityElement(children: .combine)
        }
      }
      UsageChart(usage: usage, window: window, tokens: unknown || tokens, providers: [model.provider])
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(40), alignment: .topLeading), count: 2), alignment: .leading,
        spacing: Zoom.px(32)
      ) {
        if !unknown { UsageShareBar(label: "Cost by type", segments: UsageShare.types(usage.categoryCost), format: { UsageFormat.usd($0) }) }
        UsageShareBar(label: "Tokens by type", segments: UsageShare.types(model.split), format: { UsageFormat.tokens($0) })
        if usage.speedCost.fast + usage.speedCost.ultrafast > 0 {
          UsageShareBar(
            label: "Cost by speed", segments: UsageShare.speeds(usage.speedCost), format: { UsageFormat.usd($0) }, premium: usage.speedCost.premium)
        }
      }
    }
  }

  private var stats: [(String, String)] {
    var stats = [("Cost", model.costUnknown ? "Unpriced" : UsageFormat.usd(model.cost)), ("Tokens", UsageFormat.tokens(model.tokens))]
    if let price = model.costPerMillion { stats.append(("Per 1M tokens", UsageFormat.usd(price))) }
    if let rate = model.cacheHitRate { stats.append(("Cache hit", UsageFormat.percent(rate))) }
    return stats
  }
}
