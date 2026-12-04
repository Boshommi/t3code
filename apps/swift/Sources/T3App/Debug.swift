import AppKit

/// Env-gated hooks for scripted verification and measurement runs.
enum Debug {
  static let environment = ProcessInfo.processInfo.environment
  static let tracing = environment["T3_TRACE"] != nil

  static func trace(_ message: @autoclosure () -> String) {
    guard tracing else { return }
    FileHandle.standardError.write(Data("[t3] \(message())\n".utf8))
  }

  /// `T3_HIDE_AFTER=N` hides the app after N seconds, to measure background cost.
  @MainActor static func scheduleHide() {
    guard let delay = Double(environment["T3_HIDE_AFTER"] ?? "") else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { NSApplication.shared.hide(nil) }
    if let show = Double(environment["T3_SHOW_AFTER"] ?? "") {
      DispatchQueue.main.asyncAfter(deadline: .now() + show) { NSApplication.shared.unhide(nil) }
    }
  }

  /// Logs window visibility so measurement runs can prove the window was on screen.
  @MainActor static func traceOcclusion() {
    guard tracing else { return }
    for (name, label) in [
      (NSApplication.didBecomeActiveNotification, "active"),
      (NSApplication.didResignActiveNotification, "inactive"),
    ] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        trace("app \(label)")
      }
    }
    NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
    ) { note in
      let visible = (note.object as? NSWindow)?.occlusionState.contains(.visible) == true
      trace("window \(visible ? "visible" : "occluded")")
    }
  }

  /// Renders the key window into a PNG after `delay`, without screen-recording access.
  @MainActor static func scheduleSnapshot() {
    guard let path = environment["T3_SNAPSHOT_PATH"] else { return }
    let delay = Double(environment["T3_SNAPSHOT_DELAY"] ?? "6") ?? 6
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      guard let view = NSApplication.shared.windows.first(where: \.isVisible)?.contentView?.superview,
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else { return }
      view.cacheDisplay(in: view.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
      trace("snapshot written to \(path)")
    }
  }
}
