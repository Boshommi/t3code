import AppKit
import SwiftUI

/// The palette's borderless search field. It takes focus when shown and
/// reports the keys the palette navigates with instead of editing text.
struct PaletteSearchField: NSViewRepresentable {
  enum Key { case up, down, enter, escape, backspaceWhenEmpty }

  @Binding var text: String
  let placeholder: String
  /// ⌘Return.
  var onSubmit: (() -> Void)?
  /// Returns true to keep Tab from leaving the field.
  var onTab: (() -> Bool)?
  /// Returns true when the palette used the key.
  let onKey: (Key) -> Bool

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = TextStyle.sm.nsFont()
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.delegate = context.coordinator
    DispatchQueue.main.async {
      field.window?.makeFirstResponder(field)
      field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text {
      field.stringValue = text
      field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }
    field.textColor = Theme.ns(.foreground)
    if field.placeholderString != placeholder {
      field.placeholderAttributedString = NSAttributedString(
        string: placeholder, attributes: [.font: TextStyle.sm.nsFont(), .foregroundColor: Theme.ns(.placeholder)])
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: PaletteSearchField

    init(parent: PaletteSearchField) { self.parent = parent }

    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSTextField else { return }
      let changed = CACurrentMediaTime()
      parent.text = field.stringValue
      // Edit-to-updated-list time, for measuring the palette over the blur.
      if Debug.tracing {
        let text = field.stringValue
        DispatchQueue.main.async {
          Debug.trace("palette keystroke '\(text)' \(String(format: "%.1f", (CACurrentMediaTime() - changed) * 1000)) ms")
        }
      }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
      case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
      case #selector(NSResponder.insertNewline(_:)): return parent.onKey(.enter)
      case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
      case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty:
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return true }
        return parent.onKey(.backspaceWhenEmpty)
      case #selector(NSResponder.insertTab(_:)): return parent.onTab?() ?? false
      default:
        // AppKit has no command for ⌘Return.
        guard let onSubmit = parent.onSubmit, let event = NSApp.currentEvent, event.type == .keyDown,
          [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command)
        else { return false }
        onSubmit()
        return true
      }
    }
  }
}
