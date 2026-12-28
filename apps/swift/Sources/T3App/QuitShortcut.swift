import AppKit
import SwiftUI

/// apps/desktop/src/window/QuitHold.ts: ⌘Q quits only when held (default)
/// or pressed twice, so a stray ⌘Q does not end running agents' UI.
@MainActor
final class QuitShortcut {
  static let shared = QuitShortcut()
  static let modes = [("hold", "Hold ⌘Q"), ("double-click", "Press ⌘Q twice"), ("direct", "Quit at once")]
  static let holdDuration: TimeInterval = 1.2
  static let doublePressWindow: TimeInterval = 0.5

  static var mode: String {
    get { UserDefaults.standard.string(forKey: "quitConfirmationMode") ?? "hold" }
    set { UserDefaults.standard.set(newValue, forKey: "quitConfirmationMode") }
  }

  private var monitor: Any?
  private var holdStartedAt: Date?
  private var lastPressAt: Date?
  private var cancel: DispatchWorkItem?
  private var hint: (view: WebFloat, message: String)?
  /// The hold hint stays a moment after ⌘Q is let go.
  private static let hintLinger: TimeInterval = 1.2

  func install() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self,
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        event.charactersIgnoringModifiers?.lowercased() == "q"
      else { return event }
      return self.handle(event) ? nil : event
    }
  }

  /// Returns true when the press was consumed.
  private func handle(_ event: NSEvent) -> Bool {
    let now = Date()
    switch Self.mode {
    case "direct":
      return false
    case "double-click":
      guard !event.isARepeat else { return true }
      if let last = lastPressAt, now.timeIntervalSince(last) <= Self.doublePressWindow {
        reset()
        NSApplication.shared.terminate(nil)
      } else {
        lastPressAt = now
        show("Press ⌘Q again to quit")
        scheduleCancel(after: Self.doublePressWindow)
      }
      return true
    default:
      // A held key proves itself by auto-repeat; macOS drops the Q key-up while ⌘ is down.
      if !event.isARepeat || holdStartedAt == nil {
        if !event.isARepeat, let last = lastPressAt, now.timeIntervalSince(last) <= Self.doublePressWindow {
          reset()
          NSApplication.shared.terminate(nil)
          return true
        }
        if !event.isARepeat { lastPressAt = now }
        holdStartedAt = now
        show("Hold ⌘Q or press twice to quit")
        scheduleCancel(after: max(0.6, NSEvent.keyRepeatDelay + 0.15))
        return true
      }
      if now.timeIntervalSince(holdStartedAt!) >= Self.holdDuration {
        reset()
        NSApplication.shared.terminate(nil)
      } else {
        scheduleCancel(after: max(0.6, NSEvent.keyRepeatInterval * 2))
      }
      return true
    }
  }

  private func scheduleCancel(after delay: TimeInterval) {
    cancel?.cancel()
    let item = DispatchWorkItem { [weak self] in self?.reset(lingering: self?.holdStartedAt != nil) }
    cancel = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }

  private func reset(lingering: Bool = false) {
    cancel?.cancel()
    cancel = nil
    holdStartedAt = nil
    if !lingering { return hideHint() }
    let item = DispatchWorkItem { [weak self] in self?.hideHint() }
    cancel = item
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.hintLinger, execute: item)
  }

  private func hideHint() {
    lastPressAt = nil
    hint?.view.close()
    hint = nil
  }

  /// QuitHoldOverlay.tsx.
  private func show(_ message: String) {
    guard hint?.message != message else { return }
    hint?.view.close()
    hint = WebFloat(clickThrough: true) { QuitHint(message: message) }.map { ($0, message) }
  }
}

private struct QuitHint: View {
  let message: String

  var body: some View {
    GeometryReader { box in
      Text(message).textStyle(.xl2, .bold).foregroundStyle(Theme.background).fixedSize()
        .padding(.horizontal, Zoom.px(32)).padding(.vertical, Zoom.px(16))
        .background(Theme.foreground.opacity(0.95), in: Capsule())
        .background { Capsule().fill(.clear).boxShadow(.xl, radius: Zoom.px(32)) }
        .frame(maxWidth: .infinity)
        .padding(.top, box.size.height * 0.22)
    }
  }
}
