import AppKit
import SwiftUI

/// `T3_FOUNDATION_SAMPLES=icons` (or `text`, `boxes`) opens a second window with every named icon,
/// text size or surface, for comparing them with the web's; the snapshot writes it as `-w1`.
enum FoundationSamples {
  @MainActor static func open() {
    guard let wanted = Debug.environment["T3_FOUNDATION_SAMPLES"] else { return }
    // Windows made before the app has launched never show.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { show(wanted) }
  }

  @MainActor private static func show(_ wanted: String) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Samples(wanted: wanted).background(Theme.background))
    window.orderFront(nil)
  }

  private struct Samples: View {
    let wanted: String

    var body: some View {
      ZStack(alignment: .topLeading) {
        Color.clear
        switch wanted {
        case "text": text
        case "boxes": boxes
        default: icons
        }
      }
    }

    private static let styles: [(TextStyle, CGFloat)] = [
      (.xs4, 0), (.xs3, 30), (.xs2, 70), (.xs, 120), (.sm, 170), (.base, 230), (.lg, 300), (.xl, 380), (.xl2, 460),
      (.xl3, 550), (.xl4, 650), (.xs.leading(20), 760), (.sm.leading(times: TextStyle.relaxed), 820),
    ]
    private static let words = "Refactor settings storage, fix the login redirect and speed up the search index 0123456789"

    private var text: some View {
      ForEach(Array([(false, Font.Weight.regular), (false, .medium), (false, .semibold), (true, .regular)].enumerated()), id: \.offset) { column, look in
        ForEach(Self.styles, id: \.1) { style, y in
          Text(Self.words).textStyle(style, look.1, mono: look.0)
            .foregroundStyle(Theme.foreground)
            .frame(width: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .frame(height: style.lineHeight * 2, alignment: .top).clipped()
            .offset(x: 20 + CGFloat(column) * 340, y: 10 + y)
        }
      }
    }

    /// 200 × 80 boxes, 260 × 140 apart.
    private var boxes: some View {
      let radius = Theme.Radius.lg
      let shadows: [BoxShadow] = [.xs2, .xs, .xs.opacity(0.05), .sm, .md, .lg, .lg.opacity(0.05), .xl, .xl2]
      let glasses: [GlassSurface] = [.surface, .dropdown, .dialog, .composer, .alert(Theme.warning)]
      return ZStack(alignment: .topLeading) {
        ForEach(Array(shadows.enumerated()), id: \.offset) { index, shadow in
          Color.clear.frame(width: 200, height: 80).box(Theme.card, border: Theme.border, radius: radius, shadow: shadow)
            .offset(x: 40 + CGFloat(index % 5) * 260, y: 40 + CGFloat(index / 5) * 140)
        }
        ForEach(Array(glasses.enumerated()), id: \.offset) { index, glass in
          Color.clear.frame(width: 200, height: 80).glass(glass, radius: Theme.Radius.xl2)
            .offset(x: 40 + CGFloat(index) * 260, y: 340)
        }
        ForEach(Array(ProbeColors.all.enumerated()), id: \.offset) { index, color in
          color.frame(width: 40, height: 40).offset(x: 40 + CGFloat(index) * 50, y: 480)
        }
      }
    }

    private enum ProbeColors {
      static let all: [Color] = [
        Theme.primary, Theme.destructive, Theme.success, Theme.warning, Theme.info, Theme.accent, Theme.muted,
        Theme.message, Theme.code, Theme.border, .tw("emerald-500"), .tw("violet-400"), Theme.InSidebar.accent,
      ]
    }

    /// Rows of 40 px cells, each with the icon at 16, as the reference page lays them out.
    private var icons: some View {
      ForEach(Array(Lucide.named.enumerated()), id: \.offset) { index, glyph in
        Icon(glyph, size: 16)
          .foregroundStyle(Theme.foreground)
          .offset(x: CGFloat(index % 35) * 40, y: CGFloat(index / 35) * 40)
      }
    }
  }
}
