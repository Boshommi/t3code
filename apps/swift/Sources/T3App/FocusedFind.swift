import AppKit
import SwiftUI

/// The find bars of the file viewer and the terminal, both `NSTextFinder` clients.
@MainActor enum FocusedFind {
  /// Shows the bar of the file or terminal with the focus. `chat.find` asks here first.
  static func show() -> Bool {
    guard let view = focused(in: NSApp.keyWindow) else { return false }
    perform(.showFindInterface, on: view)
    return true
  }

  /// Focuses the terminal or file inside the region `anchor` names, then shows its bar.
  static func show(in anchor: String) {
    guard let window = NSApp.keyWindow, let region = Shortcuts.shared.anchor(anchor, in: window) else { return }
    let frame = region.convert(region.bounds, to: nil)
    if focused(in: window) == nil {
      var queue = [window.contentView].compactMap { $0 }
      while let view = queue.popLast() {
        if view is T3TerminalView, frame.intersects(view.convert(view.bounds, to: nil)) {
          window.makeFirstResponder(view)
          break
        }
        queue += view.subviews
      }
    }
    _ = show()
  }

  /// The file or terminal holding the first responder, which may be its find field.
  static func focused(in window: NSWindow?) -> NSView? {
    var view = window?.firstResponder as? NSView
    while let current = view {
      if current is T3TerminalView || current is SourceTextView { return current }
      if let source = (current as? NSScrollView)?.documentView as? SourceTextView { return source }
      view = current.superview
    }
    return nil
  }

  static func perform(_ action: NSTextFinder.Action, on view: NSView) {
    let item = NSMenuItem()
    item.tag = action.rawValue
    (view as NSResponder).performTextFinderAction(item)
  }
}

extension ClientSettings {
  static var confirmTerminalClose: Bool { UserDefaults.standard.object(forKey: "confirmTerminalClose") as? Bool ?? true }
  static var terminalShell: String {
    (UserDefaults.standard.string(forKey: "terminalShell") ?? "").trimmingCharacters(in: .whitespaces)
  }
}

struct TerminalSettingsSection: View {
  @AppStorage("terminalShell") private var shell = ""

  var body: some View {
    SettingsSection("Terminal") {
      SettingsRow("Shell", description: "An executable name or full path for new terminals. Leave empty for the server’s default.") {
        TextField("Default", text: $shell).textFieldStyle(.roundedBorder).frame(width: 200).accessibilityLabel("Shell")
      }
    }
  }
}
