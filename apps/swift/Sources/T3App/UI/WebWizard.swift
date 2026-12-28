import SwiftUI

// wizard.tsx

/// `WizardPanel`'s surface: a hairline above and below, drawn outside its box.
struct WebWizardSurface: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let line = scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
    (scheme == .dark ? Color.white.opacity(0.02) : Theme.background.opacity(0.8))
      .overlay(alignment: .top) { line.frame(height: Theme.borderWidth).offset(y: -Theme.borderWidth) }
      .overlay(alignment: .bottom) { line.frame(height: Theme.borderWidth).offset(y: Theme.borderWidth) }
  }
}

/// `WizardSteps`: the numbered steps, the finished ones with a check and what was picked in them.
struct WebWizardSteps: View {
  let steps: [String]
  let current: Int
  var summaries: [String?] = []
  var disabled: (Int) -> Bool = { _ in false }
  let select: (Int) -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: Zoom.px(4)) {
      ForEach(steps.indices, id: \.self) { index in
        let (done, active) = (index < current, index == current)
        let summary = done ? summaries.indices.contains(index) ? summaries[index] : nil : nil
        Button { select(index) } label: {
          HStack(spacing: Zoom.px(8)) {
            number(index, done: done, active: active)
            Text(steps[index] + (summary.map { ": \($0)" } ?? "")).textStyle(.sm, .medium).lineLimit(1)
              .foregroundStyle(active ? Theme.foreground : Theme.mutedForeground)
          }
          .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8))
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(rounded(Theme.Radius.lg))
        }
        .buttonStyle(StepStyle(active: active))
        .disabled(disabled(index))
        .accessibilityLabel("\(steps[index]), step \(index + 1)" + (summary.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(active ? .isSelected : [])
      }
    }
    .padding(Zoom.px(4))
    .background(dark ? Color.white.opacity(0.04) : Theme.background, in: rounded(Theme.Radius.xl))
    .overlay { rounded(Theme.Radius.xl).inset(by: -Theme.borderWidth).strokeBorder(Self.line(dark), lineWidth: Theme.borderWidth) }
  }

  private static func line(_ dark: Bool) -> Color { dark ? .white.opacity(0.05) : .black.opacity(0.05) }

  private func number(_ index: Int, done: Bool, active: Bool) -> some View {
    let dark = scheme == .dark
    let fill = done ? Theme.primary : active ? Theme.primary.opacity(0.1) : dark ? .white.opacity(0.05) : Theme.card
    let ring = done ? Theme.primary : active ? Theme.primary.opacity(0.3) : dark ? .white.opacity(0.1) : .black.opacity(0.1)
    return ZStack {
      if done { Icon(.check) } else { Text("\(index + 1)").font(Theme.Text.sm.weight(.medium)) }
    }
    .foregroundStyle(done ? Theme.primaryForeground : active ? Theme.primary : Theme.mutedForeground)
    .frame(width: Zoom.px(20), height: Zoom.px(20))
    .background(fill, in: Circle())
    .overlay { Circle().inset(by: -Theme.borderWidth).strokeBorder(ring, lineWidth: Theme.borderWidth) }
  }

  private struct StepStyle: ButtonStyle {
    let active: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
      let shape = rounded(Theme.Radius.lg)
      configuration.label
        .background {
          if active {
            shape.fill(Theme.card).boxShadow(.xs.opacity(scheme == .dark ? 0 : 1), radius: Theme.Radius.lg)
              .overlay { shape.strokeBorder(WebWizardSteps.line(scheme == .dark), lineWidth: Theme.borderWidth) }
          } else if hovering, isEnabled {
            shape.fill(Theme.card)
          }
        }
        .onHover { hovering = $0 }
        .webPointer()
    }
  }
}
