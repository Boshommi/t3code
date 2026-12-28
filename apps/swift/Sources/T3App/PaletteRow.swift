import SwiftUI
import T3Core

/// One palette result (CommandPaletteResults.tsx `CommandPaletteResultRow`).
struct PaletteRow: View {
  let item: PaletteItem
  let highlighted: Bool
  let pending: Bool
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        if item.hasIcon { icon.foregroundStyle(Theme.iconMuted).frame(width: Zoom.px(16), height: Zoom.px(20)) }
        VStack(alignment: .leading, spacing: 0) {
          PaletteTitleLine {
            HStack(spacing: Zoom.px(6)) {
              if let status = item.status {
                Icon(status.icon, size: 14).foregroundStyle(status.color).webTooltip(status.label).accessibilityLabel(status.label)
              }
              title.textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
            }
            aside.textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7)).lineLimit(1)
          }
          .frame(height: Zoom.px(20))
          below
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      trailing
    }
    .padding(.horizontal, Zoom.px(8))
    .frame(height: Zoom.px(item.height))
    .background(highlighted ? (scheme == .dark ? Theme.foreground.opacity(0.08) : Theme.accent) : .clear, in: rounded(Theme.Radius.lg))
    .opacity(item.disabled ? 0.64 : 1)
    .contentShape(Rectangle())
    .onTapGesture { if !item.disabled { action() } }
    .accessibilityElement(children: .combine).accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { if !item.disabled { action() } }
  }

  private var title: Text {
    let base = Text(item.title)
    guard let emphasis = item.emphasis else { return base }
    return Text("\(base) \(Text(emphasis).fontWeight(.semibold))")
  }

  @ViewBuilder private var icon: some View {
    switch item.icon {
    case .none: EmptyView()
    case .symbol(let icon): Icon(icon, size: 16)
    case .project(let info): ProjectIconView(info: info)
    case .brand(let brand): BrandIcon(brand, size: 16)
    case .machine(let kind): MachineIcon(kind: kind, size: 16)
    }
  }

  /// Beside the title: the description, or for a message match where its thread is.
  private var aside: Text? {
    if item.contentMatch != nil, case .thread(let project, let environment, _, _, _, _) = item.subtitle {
      return Text([project?.title, environment].compactMap { $0 }.joined(separator: " · "))
    }
    if case .text(let text) = item.subtitle, !item.disabled, item.contentMatch == nil { return Text(text) }
    return nil
  }

  @ViewBuilder private var below: some View {
    if let match = item.contentMatch {
      excerpt(match)
    } else {
      switch item.subtitle {
      case .text(let text) where item.disabled: line(text)
      case .below(let text): line(text)
      case nil, .text: EmptyView()
      case .location, .thread: item.subtitle.map(PaletteSubtitleView.init)
      }
    }
  }

  private func line(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7)).lineLimit(1)
  }

  @ViewBuilder private var trailing: some View {
    let muted = Theme.mutedForeground.opacity(0.7)
    if let pr = item.pullRequest {
      HStack(spacing: Zoom.px(2)) {
        Icon(.gitPullRequestArrow, size: 12)
        Text(pr.text).textStyle(.xs).monospacedDigit()
      }
      .foregroundStyle(pr.color).fixedSize()
    }
    switch item.trailing {
    case nil: EmptyView()
    case .text(let text): Text(text).textStyle(.xs).foregroundStyle(muted).fixedSize()
    case .check: Icon(.check, size: 16).foregroundStyle(muted).accessibilityLabel("Current")
    case .chevron: chevron
    case .theme(let palette, let current):
      if current { Text("Current").textStyle(.xs).foregroundStyle(muted).fixedSize() }
      HStack(spacing: Zoom.px(4)) {
        if palette.onlyAppearance != "dark" { ThemePreviewCircle(palette: palette, dark: false, size: 12) }
        if palette.onlyAppearance != "light" { ThemePreviewCircle(palette: palette, dark: true, size: 12) }
      }
      .accessibilityHidden(true)
    case .setup(let hint):
      WebButton("Setup Required", variant: .warningOutline, size: .micro) {
        CommandPalettePresenter.shared.close()
        NotificationCenter.default.post(name: .showSettings, object: SettingsPage.sourceControl)
      }
      .webTooltip(hint, side: .leading)
    case .toggle(let on, let hosts, let pick):
      if hosts.count > 1, let host = hosts.first(where: { $0.brand == item.brand }) {
        WebSelect(
          "Host for the new repository", selection: Binding(get: { host.kind }, set: { kind in hosts.first { $0.kind == kind }.map(pick) }),
          options: hosts.map { .init($0.kind, $0.label) }, size: .xs, variant: .ghost, align: .end
        ).fixedSize()
      }
      WebCheckbox("", isOn: .constant(on)).allowsHitTesting(false).accessibilityHidden(true)
    }
    if pending { WebSpinner(size: 14, color: Theme.mutedForeground) }
    if let pin = item.pin { PalettePinButton(pin: pin, active: highlighted) }
    if let timestamp = item.timestamp {
      Text(timestamp).textStyle(.xs).monospacedDigit().foregroundStyle(muted).fixedSize().frame(minWidth: Zoom.px(48), alignment: .trailing)
    }
    if let command = item.shortcut, let label = Shortcuts.shared.label(command) { PaletteShortcut(label: label) }
    if item.isPage { chevron }
  }

  private var chevron: some View {
    Icon(.chevronRight, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.7)).padding(.trailing, -Zoom.px(2))
  }

  /// ThreadSearchMatch.tsx: who said it, then the snippet with the query in bold.
  private func excerpt(_ match: PaletteItem.ContentMatch) -> some View {
    var snippet = AttributedString(match.snippet)
    let needle = match.query.trimmingCharacters(in: .whitespaces)
    if !needle.isEmpty {
      var cursor = snippet.startIndex
      while let range = snippet[cursor...].range(of: needle, options: .caseInsensitive) {
        snippet[range].inlinePresentationIntent = .stronglyEmphasized
        snippet[range].foregroundColor = Theme.foreground
        cursor = range.upperBound
      }
    }
    return HStack(spacing: Zoom.px(4)) {
      Text(match.fromUser ? "You:" : "Agent:").foregroundStyle(match.fromUser ? Theme.infoForeground : Theme.successForeground).fixedSize()
      Text(snippet).lineLimit(1)
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.85))
  }
}

/// One key cap for each key of "⇧⌘N".
struct PaletteShortcut: View {
  let label: String

  var body: some View {
    let modifiers = label.prefix { "⌃⌥⇧⌘".contains($0) }
    let keys = modifiers.map(String.init) + [String(label.dropFirst(modifiers.count))]
    HStack(spacing: Zoom.px(4)) { ForEach(keys.filter { !$0.isEmpty }, id: \.self) { WebKbd($0) } }
      .fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(label)
  }
}

/// ProjectPinButton.tsx: always there on a pinned row, else only on the highlighted one.
private struct PalettePinButton: View {
  let pin: PaletteItem.Pin
  let active: Bool
  @State private var hovered = false

  var body: some View {
    WebButton(
      icon: pin.pinned && hovered ? .pinOff : .pin, label: pin.pinned ? "Unpin \(pin.name)" : "Pin \(pin.name)", variant: .ghostMuted,
      size: .iconXs, action: pin.toggle
    )
    .onHover { hovered = $0 }
    .webTooltip(pin.pinned ? "Unpin \(pin.name)" : "Pin \(pin.name)", shortcut: Shortcuts.shared.label("thread.pin"), describes: false)
    .opacity(pin.pinned || active ? 1 : 0)
  }
}

/// The title, cut short to leave the text beside it up to 45% of the line.
private struct PaletteTitleLine: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let ideal = sizes.map(\.width).reduce(0, +) + gap(sizes)
    return CGSize(width: proposal.width ?? ideal, height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let title = subviews.first else { return }
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let aside = sizes.count > 1 ? min(sizes[1].width, bounds.width * 0.45) : 0
    let width = min(sizes[0].width, bounds.width - aside - gap(sizes))
    title.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
    if sizes.count > 1 {
      subviews[1].place(
        at: CGPoint(x: bounds.minX + width + gap(sizes), y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: aside, height: bounds.height))
    }
  }

  private func gap(_ sizes: [CGSize]) -> CGFloat { sizes.count > 1 && sizes[1].width > 0 ? Zoom.px(6) : 0 }
}

/// The muted line under a title: a location, or a thread's project and branch.
struct PaletteSubtitleView: View {
  let subtitle: PaletteItem.Subtitle

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      switch subtitle {
      case .text(let text), .below(let text): Text(text)
      case .location(let machine, let label, let path, let current):
        if current {
          Text("Current").fixedSize()
          dot
        }
        if let machine { MachineIcon(kind: machine, size: 12).accessibilityHidden(true) }
        Text(label).fixedSize()
        if !path.isEmpty {
          dot
          Text(path)
        }
      case .thread(let project, let environment, let branch, let worktree, let driver, let current):
        if let project {
          ProjectIconView(info: project, size: 12)
          Text(project.title)
          dot
        }
        Text(environment)
        if let branch, !branch.isEmpty {
          dot
          Icon(worktree ? .folderGit2 : .folder, size: 12).accessibilityHidden(true)
          Text(branch).truncationMode(.middle)
        }
        if let driver, !driver.isEmpty {
          dot
          ProviderMarkView(driver: driver).frame(width: Zoom.px(12), height: Zoom.px(12)).opacity(0.7).accessibilityHidden(true)
        }
        if current {
          dot
          Text("Current thread").layoutPriority(1)
        }
      }
    }
    .textStyle(.xs).lineLimit(1)
    .foregroundStyle(Theme.mutedForeground.opacity(0.7))
    .frame(height: Zoom.px(isThread ? 18 : 16))
  }

  private var isThread: Bool { if case .thread = subtitle { true } else { false } }
  private var dot: some View { Text("·").foregroundStyle(Theme.mutedForeground.opacity(0.5)).fixedSize() }
}

/// ThemePreviewCircles.tsx `ThemePreviewCircle`: a theme's canvas with its accent and message colors glowing in it.
struct ThemePreviewCircle: View {
  let palette: ThemePalette
  let dark: Bool
  var size: CGFloat = 56

  var body: some View {
    let side = Zoom.px(size)
    let (canvas, accent, action) = colors
    let base = canvas.mix(with: dark ? Color(red: 9 / 255, green: 9 / 255, blue: 11 / 255) : .white, by: 0.2, in: .perceptual)
    // The web blurs the disc itself, so at small sizes it fades towards its rim.
    Canvas { context, box in
      context.addFilter(.blur(radius: Zoom.px(3)))
      context.drawLayer { layer in
        let frame = CGRect(origin: .zero, size: box).insetBy(dx: -box.width * 0.05, dy: -box.height * 0.05)
        let at = { (x: CGFloat, y: CGFloat) in CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y) }
        let reach = frame.width * 1.07
        let disc = Path(ellipseIn: frame)
        layer.fill(disc, with: .color(base))
        layer.fill(
          disc,
          with: .radialGradient(
            Gradient(colors: [action.opacity(0.45), action.opacity(0)]), center: dark ? at(0.82, 0.18) : at(0.18, 0.82), startRadius: 0,
            endRadius: reach * 0.55))
        layer.fill(
          disc,
          with: .radialGradient(
            Gradient(stops: [
              .init(color: accent, location: 0), .init(color: accent.opacity(dark ? 0.62 : 0.72), location: 0.28),
              .init(color: accent.opacity(0), location: 0.58),
            ]), center: dark ? at(0.28, 0.78) : at(0.72, 0.22), startRadius: 0, endRadius: reach))
      }
    }
    .frame(width: side, height: side)
    .clipShape(Circle())
    .overlay { Circle().strokeBorder(dark ? Color.white.opacity(0.14) : .black.opacity(0.1), lineWidth: 1) }
  }

  private var colors: (canvas: Color, accent: Color, action: Color) {
    func color(_ name: String, _ standard: UInt32) -> Color {
      if let color = palette.colors(dark: dark)?[name] { return Color(nsColor: NSColor(color)) }
      return Color(red: Double(standard >> 16 & 255) / 255, green: Double(standard >> 8 & 255) / 255, blue: Double(standard & 255) / 255)
    }
    return dark
      ? (color("canvas", 0x0A0A0A), color("accent", 0x1C1C1F), color("messageAction", 0x8B9CFF))
      : (color("canvas", 0xFCFCFC), color("accent", 0xF4F4F5), color("messageAction", 0x4F46E5))
  }
}
