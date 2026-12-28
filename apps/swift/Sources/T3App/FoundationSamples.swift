import AppKit
import SwiftUI

/// `T3_FOUNDATION_SAMPLES=icons` opens a second window with every named icon, for comparing them
/// with the web's; the snapshot writes it as `-w1`.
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
        if wanted == "icons" { icons }
      }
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
