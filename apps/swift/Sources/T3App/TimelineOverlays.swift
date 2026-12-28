import SwiftUI

/// TimelineOverlays.tsx `ScrollToEndButton`, with what waits at the end of the timeline.
struct ScrollToEndButton: View {
  let summary: String?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(6)) {
        Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground)
        Text("Scroll to end")
        if let summary { Text("· \(summary)").foregroundStyle(Theme.mutedForeground) }
      }
    }
    .buttonStyle(.web(.glass, size: .xs))
    .padding(.vertical, Zoom.px(6)).padding(.bottom, Zoom.px(4))
    .frame(maxWidth: .infinity)
  }
}

/// `topbar-scroll-fade` as the background's color over the text: a mask would draw the whole
/// transcript offscreen on every scroll.
struct TranscriptTopFade: View {
  var body: some View {
    LinearGradient(
      stops: [(0, 1), (0.1, 0.9), (0.24, 0.7), (0.42, 0.42), (0.62, 0.18), (0.82, 0.04), (1, 0)]
        .map { .init(color: Theme.background.opacity($0.1), location: $0.0) },
      startPoint: .top, endPoint: .bottom
    )
    .frame(height: Zoom.px(25)).allowsHitTesting(false)
  }
}
