import AppKit
import SwiftUI

/// Content over everything in the window, dialogs included, that leaves the focus where it was:
/// the recent-thread list and the quit hint.
@MainActor final class WebFloat {
  private let host: Host

  init?(clickThrough: Bool, @ViewBuilder content: () -> some View) {
    guard let frame = WebOverlay.front?.contentView?.superview else { return nil }
    host = Host(rootView: AnyView(content().webLineBreaks()))
    host.clickThrough = clickThrough
    host.safeAreaRegions = []
    host.sizingOptions = []
    host.frame = frame.bounds
    host.autoresizingMask = [.width, .height]
    frame.addSubview(host, positioned: .above, relativeTo: nil)
  }

  func close() {
    host.rootView = AnyView(EmptyView())
    host.removeFromSuperview()
  }

  private final class Host: NSHostingView<AnyView> {
    var clickThrough = false

    override func hitTest(_ point: NSPoint) -> NSView? { clickThrough ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
}
