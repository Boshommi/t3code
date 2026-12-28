import SwiftUI
import T3Core

/// Subscription limits, pooled by agent (UsageLimitsPooled.tsx).
struct UsageLimitsSection: View {
  let environments: [UsageEnvironmentStatus]
  let hiddenDrivers: Set<String>
  let now: Date

  var body: some View {
    let presentations = environments.map { LimitPresentation(id: $0.id, label: $0.label, config: Self.visible($0.model.config, hiddenDrivers)) }
    let pools = UsageLimits.pools(UsageLimits.accounts(presentations), now: now)
    let sources = UsageLimits.quotaSources(presentations)
    let notices = UsageLimits.notices(presentations)
    let links = UsageLimits.externalLinks(presentations)
    let models = Dictionary(environments.map { ($0.id, $0.model) }) { first, _ in first }
    VStack(alignment: .leading, spacing: Zoom.px(32)) {
      if pools.isEmpty, notices.isEmpty, links.isEmpty, sources.isEmpty {
        Text("No provider on the selected environments reports subscription limits.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      ForEach(pools, id: \.driver) { pool in
        LimitPoolSection(pool: pool, links: links.filter { $0.driver == pool.driver }, models: models, now: now)
      }
      ForEach(sources, id: \.id) { LimitQuotaSource(label: $0.label, accounts: $0.accounts, now: now) }
      ForEach(links.filter { link in !pools.contains { $0.driver == link.driver } }, content: ExternalUsageRow.init)
      if !notices.isEmpty { LimitNotices(notices: notices) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private static func visible(_ config: JSON, _ hidden: Set<String>) -> JSON {
    guard !hidden.isEmpty else { return config }
    let shown = { (entry: JSON) in !hidden.contains(entry["driver"]?.string ?? "") }
    return config
      .setting("providers", .array((config["providers"]?.array ?? []).filter(shown)))
      .setting("usageLimitSources", .array((config["usageLimitSources"]?.array ?? []).map {
        $0.setting("accounts", .array(($0["accounts"]?.array ?? []).filter(shown)))
      }))
  }
}

private struct LimitPoolSection: View {
  let pool: LimitPool
  let links: [ExternalUsageLink]
  let models: [String: AppModel]
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(8)) {
          ProviderMarkView(driver: pool.driver).frame(width: Zoom.px(16), height: Zoom.px(16)).opacity(0.8)
            .frame(width: Zoom.px(20), height: Zoom.px(20))
          Text(ProviderDriver.label(pool.driver) ?? pool.driver).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
            .accessibilityAddTraits(.isHeader)
        }
        ForEach(links, content: ExternalUsageInfo.init)
      }
      ForEach(UsageLimits.displayWindows(pool), id: \.key) { window in
        let details = UsageLimits.details(window, in: pool)
        LimitWindowCard(pool: window, label: details.label, description: details.description, driver: pool.driver, models: models, now: now)
      }
    }
  }
}

extension LimitPoolWindow {
  fileprivate var key: String { "\(kind):\(id)" }
}

private struct LimitWindowCard: View {
  let pool: LimitPoolWindow
  let label: String?
  let description: String?
  let driver: String
  let models: [String: AppModel]
  let now: Date
  @AppStorage("usageLimitsShowUsed") private var showUsed = false
  @State private var wide = true

  var body: some View {
    let layout = wide ? AnyLayout(HStackLayout(spacing: Zoom.px(24))) : AnyLayout(VStackLayout(alignment: .leading, spacing: Zoom.px(12)))
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      layout {
        summary.frame(width: wide ? Zoom.px(176) : nil, alignment: .leading)
        LimitPoolBar(pool: pool, driver: driver, models: models, now: now).frame(maxWidth: .infinity)
      }
      if let description { Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    }
    .padding(Zoom.px(16) + Theme.borderWidth)
    .frame(maxWidth: .infinity, alignment: .leading)
    .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
    .onGeometryChange(for: Bool.self) { $0.size.width >= Zoom.px(658) } action: { wide = $0 }
  }

  private var summary: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if let label { Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground) }
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text("\(limitPercent(pool.remainingPercent, used: showUsed))%").textStyle(.xl3, .semibold).monospacedDigit()
          .foregroundStyle(Theme.foreground)
        HStack(spacing: Zoom.px(8)) {
          Text(showUsed ? "used" : "left")
          if let pace = pool.pace { Icon(pace.icon, size: 14).webTooltip(pace.label).accessibilityLabel(pace.label) }
        }
        .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      if pool.columns.count > 1, let next = pool.resets.first(where: { $0.at > now && $0.restoresPercent > 0 }) {
        (Text("↻ +\(next.restoresPercent)%").fontWeight(.medium).foregroundStyle(Theme.foreground)
          + Text(" in \(UsageFormat.duration(next.at.timeIntervalSince(now)))"))
          .textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
      }
    }
  }
}

/// `usageLimitDisplayPercent`.
private func limitPercent(_ remaining: Int, used: Bool) -> Int { used ? 100 - remaining : remaining }

// MARK: - The bar

/// One segment for each account; a narrow bar numbers them and names them below.
private struct LimitPoolBar: View {
  let pool: LimitPoolWindow
  let driver: String
  let models: [String: AppModel]
  let now: Date
  @State private var roomy = true
  @State private var confirming: Redemption?
  @State private var busy: Redemption?
  @State private var status: [String: String] = [:]

  struct Redemption: Equatable {
    let account: LimitAccount
    let choice: ResetCreditChoice
  }

  var body: some View {
    let several = pool.columns.count > 1
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(4)) {
        ForEach(Array(pool.columns.enumerated()), id: \.element.account.key) { index, column in
          if let member = column.member {
            segment(member) {
              LimitSegment(
                member: member, color: color(column.account), restores: restores(column.account) != nil, index: index + 1, named: several,
                roomy: roomy, now: now)
            }
          } else if pool.kind == "monthly", column.account.zeroSpendCap {
            HStack(spacing: Zoom.px(6)) {
              if roomy { LimitAccountName(account: column.account) }
              Text("$0 cap").fixedSize()
              if roomy { Spacer(minLength: 0) }
            }
            .textStyle(roomy ? .xs : .xs3).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, roomy ? Zoom.px(8) : 0)
            .frame(maxWidth: .infinity).frame(height: Zoom.px(roomy ? 32 : 20))
            .overlay {
              rounded(Theme.Radius.md).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: Theme.borderWidth, dash: [Zoom.px(3), Zoom.px(3)]))
            }
          } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
          }
        }
      }
      if !roomy {
        ForEach(Array(pool.columns.enumerated()), id: \.element.account.key) { index, column in
          if let member = column.member {
            segment(member) { LimitLegend(member: member, color: color(column.account), index: index + 1, now: now) }
          }
        }
      }
      ForEach(pool.columns, id: \.account.key) { column in
        if let text = busy?.account.key == column.account.key ? "Using reset credit…" : status[column.account.key] {
          HStack(spacing: Zoom.px(4)) {
            LimitAccountName(account: column.account).fontWeight(.medium).foregroundStyle(Theme.foreground)
            Text(text)
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
    }
    .onGeometryChange(for: Bool.self) { $0.size.width >= Zoom.px(672) } action: { roomy = $0 }
    .webAlert("Use a reset credit?", isPresented: $confirming.present(), message: confirming?.choice.confirmation) {
      WebButton("Use credit") {
        guard let redemption = confirming else { return }
        confirming = nil
        Task { await redeem(redemption) }
      }
    }
  }

  private func color(_ account: LimitAccount) -> Color { providerAccentColor(account.accentColor) ?? UsageProvider.color(driver: driver) }

  private func restores(_ account: LimitAccount) -> Int? {
    pool.resets.first { $0.member.account.key == account.key }?.restoresPercent
  }

  private func canRedeem(_ account: LimitAccount) -> Bool {
    account.redeem.flatMap { models[$0.environment] }.map { SessionAccess.shared.allows("providers:manage", on: $0) } ?? false
  }

  private func segment(_ member: LimitPoolMember, @ViewBuilder label: () -> some View) -> some View {
    let account = member.account
    return label()
      .contentShape(Rectangle()).webPointer()
      .webHoverCard(side: .top, align: .center, delay: 0.3, closeDelay: 0.1) {
        LimitDetails(
          member: member, restores: restores(account), now: now, busy: busy?.choice.id, canRedeem: busy == nil && canRedeem(account)
        ) { confirming = Redemption(account: account, choice: $0) }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(LimitSegment.summary(member, now: now))
      .accessibilityActions {
        if canRedeem(account) {
          ForEach(UsageLimits.creditChoices(account, now: now).filter { $0.available > 0 }) { choice in
            Button("\(choice.action): \(choice.summary)") { confirming = Redemption(account: account, choice: choice) }
          }
        }
      }
  }

  private func redeem(_ redemption: Redemption) async {
    let key = redemption.account.key
    guard canRedeem(redemption.account), let model = redemption.account.redeem.flatMap({ models[$0.environment] }) else { return }
    (busy, status[key]) = (redemption, nil)
    defer { busy = nil }
    do {
      let result = try await model.setupCall("provider.consumeResetCredit", redemption.choice.input)
      let outcomes = [
        "reset": "Reset applied. Your windows have cleared.", "nothingToReset": "Nothing to reset right now.",
        "noCredit": "No reset credit left.", "alreadyRedeemed": "That credit was already redeemed.",
      ]
      status[key] = result["warning"]?.string ?? outcomes[result["outcome"]?.string ?? ""]
    } catch {
      status[key] = setupErrorMessage(error, fallback: "Could not use the reset credit.")
    }
  }
}

private struct LimitSegment: View {
  let member: LimitPoolMember
  let color: Color
  /// Whether this window has a reset to refill at.
  let restores: Bool
  let index: Int
  let named: Bool
  let roomy: Bool
  let now: Date
  @AppStorage("usageLimitsShowUsed") private var showUsed = false

  static func summary(_ member: LimitPoolMember, now: Date) -> String {
    let (account, window) = (member.account, member.window)
    let used = UserDefaults.standard.bool(forKey: "usageLimitsShowUsed")
    let credits = account.credits
    return [
      "\(account.name): \(limitPercent(window.remaining, used: used))% \(used ? "used" : "left")", window.resetsIn(now),
      window.paceRemaining(now).map { "\($0)% of the window left" },
      credits > 0 ? "\(credits) reset \(credits == 1 ? "credit" : "credits") banked" : nil,
    ]
    .compactMap { $0 }.joined(separator: ", ")
  }

  var body: some View {
    let window = member.window
    let shown = limitPercent(window.remaining, used: showUsed)
    let pace = window.paceRemaining(now).map { limitPercent($0, used: showUsed) }
    let whole = !named && pace != nil
    let hatch = window.remaining < 100 && restores ? min(Double(100 - window.remaining), member.refillPercent) : 0
    Canvas { context, size in
      let fill = size.width * Double(shown) / 100
      context.drawLayer { layer in
        layer.clip(to: rounded(Theme.Radius.md).path(in: CGRect(x: 0, y: 0, width: fill, height: size.height)))
        layer.opacity = 0.35
        layer.fill(Path(CGRect(x: 0, y: 0, width: fill, height: size.height)), with: .color(color))
        if showUsed, hatch > 0 {
          layer.opacity = 1
          Self.hatch(&layer, CGRect(x: fill - size.width * hatch / 100, y: 0, width: size.width * hatch / 100, height: size.height), color)
        }
      }
      if !showUsed, hatch > 0 {
        Self.hatch(&context, CGRect(x: size.width * (1 - hatch / 100), y: 0, width: size.width * hatch / 100, height: size.height), color)
      }
      if let pace, size.width >= Zoom.px(6) {
        let (slot, tick, inset) = (Zoom.px(6), Zoom.px(2), Zoom.px(1))
        let x = min(max(size.width * Double(pace) / 100, slot / 2), size.width - slot / 2)
        let full = whole && roomy
        let stub = Zoom.px(roomy ? 6 : 4)
        // Each: the slot cut from the bar, and the line in it.
        let parts: [(CGFloat, CGFloat, CGFloat, CGFloat)] =
          full
          ? [(0, size.height, Zoom.px(2), Zoom.px(2))]
          : [(0, stub, roomy ? inset : 0, inset), (size.height - stub, stub, inset, roomy ? inset : 0)]
        for (y, height, top, bottom) in parts {
          context.fill(
            Path(roundedRect: CGRect(x: x - slot / 2, y: y, width: slot, height: height), cornerRadius: full ? 0 : Zoom.px(2)),
            with: .color(Theme.background))
          context.fill(
            Path(roundedRect: CGRect(x: x - tick / 2, y: y + top, width: tick, height: height - top - bottom), cornerRadius: tick / 2),
            with: .color(Theme.foreground))
        }
      }
    }
    .background(Theme.muted)
    .clipShape(rounded(Theme.Radius.md))
    .overlay {
      if roomy {
        GeometryReader { box in
          HStack(spacing: Zoom.px(6)) {
            if named {
              LimitAccountName(account: member.account).textStyle(.xs, .medium)
              Text("\(shown)%").textStyle(.xs, .semibold).monospacedDigit().fixedSize()
            }
            if !(whole && (pace ?? 0) > 50) { Spacer(minLength: 0) }
            LimitRefill(member: member, now: now, badge: true)
              .frame(maxWidth: whole ? max(0, (box.size.width - Zoom.px(16)) / 2 - Zoom.px(8)) : nil, alignment: (pace ?? 0) > 50 ? .leading : .trailing)
              .fixedSize(horizontal: !whole, vertical: false)
            if whole, (pace ?? 0) > 50 { Spacer(minLength: 0) }
          }
          .padding(.horizontal, Zoom.px(8))
          .frame(width: box.size.width, height: box.size.height)
          .foregroundStyle(Theme.foreground)
        }
        .clipShape(rounded(Theme.Radius.md))
      } else {
        Text("\(index)").textStyle(.xs3.leading(10), .semibold).monospacedDigit().foregroundStyle(Theme.foreground.opacity(0.8))
      }
    }
    .frame(maxWidth: .infinity).frame(height: Zoom.px(roomy ? 32 : 20))
  }

  /// 1 px stripes on a whole-pixel tile, so none of them draws thinner.
  private static func hatch(_ context: inout GraphicsContext, _ rect: CGRect, _ color: Color) {
    let step = Zoom.px(7)
    context.drawLayer { layer in
      layer.clip(to: Path(rect))
      layer.opacity = 0.2
      var lines = Path()
      var x = (((rect.minX - rect.height) / step).rounded(.down)) * step
      while x < rect.maxX {
        lines.move(to: CGPoint(x: x, y: rect.maxY))
        lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
        x += step
      }
      layer.stroke(lines, with: .color(color), lineWidth: Zoom.px(1))
    }
  }
}

/// "↻ 2h 5m · 2": when the account refills, and its banked resets.
private struct LimitRefill: View {
  let member: LimitPoolMember
  let now: Date
  let badge: Bool

  var body: some View {
    let refill = member.window.resetsIn(now, lead: "↻ ")
    let credits = member.account.credits
    if refill != nil || credits > 0 {
      let row = HStack(spacing: Zoom.px(6)) {
        if let refill { Text(refill).lineLimit(1) }
        if credits > 0 {
          if refill != nil { Text("·").foregroundStyle(Theme.mutedForeground) }
          HStack(spacing: Zoom.px(2)) {
            Icon(.ticket, size: 12)
            Text("\(credits)").textStyle(.xs2, .semibold)
          }
          .foregroundStyle(Theme.foreground)
        }
      }
      .textStyle(.xs2).monospacedDigit()
      if badge {
        row.foregroundStyle(Theme.foreground)
          .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2))
          .background(Theme.background.opacity(0.85), in: rounded(Theme.Radius.sm))
      } else {
        row.foregroundStyle(Theme.mutedForeground)
      }
    }
  }
}

private struct LimitLegend: View {
  let member: LimitPoolMember
  let color: Color
  let index: Int
  let now: Date
  @AppStorage("usageLimitsShowUsed") private var showUsed = false
  @State private var hovered = false

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Text("\(index)").textStyle(.xs3.leading(10), .semibold).monospacedDigit().foregroundStyle(Theme.foreground.opacity(0.8))
        .frame(width: Zoom.px(16), height: Zoom.px(16))
        .background(color.opacity(0.35), in: rounded(Theme.Radius.sm))
      LimitAccountName(account: member.account).textStyle(.xs, .medium)
      Text("\(limitPercent(member.window.remaining, used: showUsed))%").textStyle(.xs, .semibold).monospacedDigit().fixedSize()
      Spacer(minLength: 0)
      LimitRefill(member: member, now: now, badge: false).fixedSize()
    }
    .foregroundStyle(Theme.foreground)
    .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28))
    .background(hovered ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
    .onHover { hovered = $0 }
  }
}

// MARK: - Accounts

private struct LimitAccountName: View {
  let account: LimitAccount

  var body: some View {
    if let name = account.displayName {
      Text(name).lineLimit(1)
    } else if let email = account.email {
      LimitAccountChip(email: email)
    } else {
      Text(ProviderDriver.label(account.driver) ?? account.driver).lineLimit(1)
    }
  }
}

/// The initials of an e-mail on a color made from it.
private struct LimitAccountChip: View {
  let email: String

  var body: some View {
    let hue = Double(abs(Int(email.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) })) % 360)
    Text(LimitAccount.initials(email)).textStyle(.xs3.leading(10), .semibold).foregroundStyle(Self.color(0.35, 0.1, hue))
      .frame(width: Zoom.px(16), height: Zoom.px(16))
      .background(Self.color(0.85, 0.08, hue), in: Circle())
      .fixedSize()
      .accessibilityLabel("Account \(LimitAccount.initials(email))")
  }

  /// `oklch(…)`.
  private static func color(_ lightness: Double, _ chroma: Double, _ hue: Double) -> Color {
    let (a, b) = (chroma * cos(hue * .pi / 180), chroma * sin(hue * .pi / 180))
    let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
    let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
    let s = pow(lightness - 0.0894841775 * a - 1.291485548 * b, 3)
    return Color(
      .sRGBLinear, red: 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      green: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, blue: -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s)
  }
}

private struct LimitDetails: View {
  let member: LimitPoolMember
  let restores: Int?
  let now: Date
  let busy: String?
  let canRedeem: Bool
  let redeem: (ResetCreditChoice) -> Void
  @AppStorage("usageLimitsShowUsed") private var showUsed = false
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let (account, window) = (member.account, member.window)
    let place = account.environments.isEmpty ? account.sourceLabel : account.environments.joined(separator: ", ")
    let choices = UsageLimits.creditChoices(account, now: now)
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(spacing: Zoom.px(8)) {
          if account.redeem != nil {
            ProviderMarkView(driver: account.driver).frame(width: Zoom.px(16), height: Zoom.px(16)).opacity(0.8)
              .frame(width: Zoom.px(20), height: Zoom.px(20))
              .overlay(alignment: .bottomTrailing) {
                if let name = account.displayName, let accent = account.accentColor { ProviderAccentBadge(name: name, hex: accent) }
              }
          } else if let email = account.email {
            LimitAccountChip(email: email)
          }
          Text(account.displayName ?? ProviderDriver.label(account.driver) ?? account.driver).textStyle(.sm, .medium).lineLimit(1)
        }
        .foregroundStyle(Theme.foreground)
        if let email = account.email { RedactedEmail(value: email) }
      }
      if account.plan != nil || place != nil {
        group {
          if let plan = account.plan { row("Plan", plan) }
          if let place { row(account.environments.isEmpty ? "Via" : "Signed in", place) }
        }
      }
      group {
        row(showUsed ? "Used" : "Left", "\(limitPercent(window.remaining, used: showUsed))%")
        if let at = window.resetsAt {
          row("Resets", UsageFormat.upcoming(at, now: now) + (window.resetsIn(now, lead: "in ").map { " · \($0)" } ?? ""))
        }
        if let left = window.paceRemaining(now) {
          row("Even pace", showUsed ? "\(100 - left)% used by now" : "\(left)% left by now")
        }
        if let restores, restores > 0 { row("Restores", "+\(restores)% of pool") }
      }
      if !choices.isEmpty {
        group(spacing: 6) {
          ForEach(choices) { choice in
            HStack(spacing: Zoom.px(12)) {
              Text(choice.summary).monospacedDigit().foregroundStyle(Theme.mutedForeground)
              Spacer(minLength: 0)
              if choice.available > 0 {
                WebButton(busy == choice.id ? "Using…" : choice.action, variant: .outline, size: .xs) {
                  dismiss()
                  redeem(choice)
                }
                .disabled(!canRedeem)
              }
            }
          }
        }
      }
    }
    .textStyle(.xs)
    .frame(width: Zoom.px(288), alignment: .leading)
    .padding(Zoom.px(16))
  }

  private func group(spacing: CGFloat = 4, @ViewBuilder _ rows: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(spacing), content: rows)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, Zoom.px(10) + Theme.borderWidth)
      .divider(.top, Theme.border.opacity(0.6))
  }

  private func row(_ label: String, _ value: String) -> some View {
    HStack(alignment: .top, spacing: Zoom.px(12)) {
      Text(label).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(72), alignment: .leading)
      Text(value).monospacedDigit().foregroundStyle(Theme.foreground).frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Other sources

private struct ExternalUsageMessage: View {
  let link: ExternalUsageLink

  var body: some View {
    if let text = link.url == chatGptUsageURL
      ? "T3 Code cannot show limits for ChatGPT connections. View your usage in ChatGPT, or use a Codex CLI subscription login to see limits here."
      : link.message
    { Text(text) }
  }
}

/// A provider with bars keeps its external usage note behind an info button.
private struct ExternalUsageInfo: View {
  let link: ExternalUsageLink
  @State private var open = false

  var body: some View {
    WebButton(icon: .info, label: link.label, variant: .ghostMuted, size: .iconMicro) { open.toggle() }
      .webPopover(isPresented: $open, side: .bottom, align: .start, width: 320, padding: .compact) {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          ExternalUsageMessage(link: link).foregroundStyle(Theme.foreground)
          Text(link.accounts.joined(separator: ", ")).foregroundStyle(Theme.mutedForeground)
          UsageManageButton(url: link.url).padding(.leading, -Zoom.px(8))
        }
        .textStyle(.xs)
      }
  }
}

private struct ExternalUsageRow: View {
  let link: ExternalUsageLink

  init(_ link: ExternalUsageLink) { self.link = link }

  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      if link.url == chatGptUsageURL { ProviderMarkView(driver: "codex").frame(width: Zoom.px(20), height: Zoom.px(20)) }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text(link.label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(link.accounts.joined(separator: ", "))
        ExternalUsageMessage(link: link).frame(maxWidth: Zoom.px(576), alignment: .leading)
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      .frame(maxWidth: .infinity, alignment: .leading)
      UsageManageButton(url: link.url)
    }
    .padding(Zoom.px(16) + Theme.borderWidth)
    .outline(Theme.border, radius: Theme.Radius.xl)
  }
}

private struct LimitQuotaSource: View {
  let label: String
  let accounts: [JSON]
  let now: Date
  @AppStorage("usageLimitsShowUsed") private var showUsed = false

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      ForEach(Array(accounts.enumerated()), id: \.offset) { _, account in
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(account["label"]?.string ?? "").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          ForEach((account["windows"]?.array ?? []).map(LimitWindow.init), id: \.id) { window in
            HStack(spacing: Zoom.px(12)) {
              Text(window.label)
              Spacer(minLength: 0)
              Text(
                "\(limitPercent(window.remaining, used: showUsed))% \(showUsed ? "used" : "left")"
                  + (window.resetsIn(now).map { " · \($0)" } ?? ""))
            }
            .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          }
        }
      }
    }
    .padding(Zoom.px(16) + Theme.borderWidth)
    .frame(maxWidth: .infinity, alignment: .leading)
    .outline(Theme.border, radius: Theme.Radius.xl)
  }
}

/// `Alert` with a title for each notice, the icon on the first one's line.
private struct LimitNotices: View {
  let notices: [String]

  var body: some View {
    HStack(alignment: .top, spacing: Zoom.px(8)) {
      Icon(.triangleAlert).foregroundStyle(Theme.warning).frame(height: Zoom.px(20))
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        ForEach(notices, id: \.self) { Text($0).textStyle(.sm, .medium).foregroundStyle(Theme.warningForeground) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Zoom.px(14) + Theme.borderWidth).padding(.vertical, Zoom.px(12) + Theme.borderWidth)
    .box(Theme.warningSurface, border: Theme.warning.opacity(0.32), radius: Theme.Radius.xl)
  }
}
