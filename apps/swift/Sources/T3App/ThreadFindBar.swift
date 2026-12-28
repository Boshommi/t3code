import SwiftUI

/// ThreadFindBar.tsx, over the canvas's top-right corner.
struct ThreadFindBar: View {
  @Binding var query: String
  let found: ThreadModel.FindResult
  /// Whether `found` is the answer to `query`.
  let settled: Bool
  var focus: FocusState<Bool>.Binding
  /// Moves to the next match (1) or the one before (-1).
  let step: (Int) -> Void
  let close: () -> Void

  var body: some View {
    let searched = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let none = searched && settled && found.total == 0
    HStack(spacing: Zoom.px(8)) {
      TextField("Find in thread", text: $query, prompt: Text("Find in thread").foregroundStyle(Theme.placeholder))
        .textFieldStyle(.plain).textStyle(.sm).foregroundStyle(Theme.foreground).tint(Theme.foreground)
        .focused(focus).focusEffectDisabled()
      HStack(spacing: Zoom.px(2)) {
        Text(!searched ? "" : !settled ? "Searching…" : found.total == 0 ? "0/0" : "\(found.index + 1)/\(found.total)")
          .textStyle(.xs).monospacedDigit().foregroundStyle(none ? Theme.destructive : Theme.mutedForeground)
          .frame(minWidth: Zoom.px(40)).fixedSize()
        WebButton(icon: .chevronUp, label: "Previous match", variant: .ghost, size: .iconXs) { step(-1) }.disabled(found.total == 0)
        WebButton(icon: .chevronDown, label: "Next match", variant: .ghost, size: .iconXs) { step(1) }.disabled(found.total == 0)
        WebButton(icon: .x, label: "Close find", variant: .ghost, size: .iconXs, action: close).keyboardShortcut(.cancelAction)
      }
    }
    .padding(.leading, Zoom.px(16)).padding(.trailing, Zoom.px(5))
    .frame(height: Zoom.px(36))
    .glass(.dropdown, radius: Theme.Radius.xl2)
    .overlay { if focus.wrappedValue { rounded(Theme.Radius.xl2).strokeBorder(Color.primary.opacity(0.18), lineWidth: Theme.borderWidth) } }
    .onTapGesture { focus.wrappedValue = true }
    .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
    .accessibilityElement(children: .contain).accessibilityLabel("Find in thread")
  }
}
