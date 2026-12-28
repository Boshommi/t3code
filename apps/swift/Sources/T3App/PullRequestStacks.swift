import SwiftUI
import T3Core

/// PullRequestStackPopover.tsx: a row's place in its stack; the layers are read when it opens.
struct PullRequestStackChip: View {
  let model: PullRequestListModel
  let ref: PullRequestRef
  let membership: JSON
  let open: (PullRequestRef) -> Void
  @State private var isOpen = false

  var body: some View {
    let (position, size, number) = (membership["position"]?.int ?? 0, membership["size"]?.int ?? 0, membership["number"]?.int ?? 0)
    WebMenu(align: .start, isOpen: $isOpen) {
      if let stack = model.stacks[ref] {
        PullRequestStackItems.layers(stack, current: ref.number) { open(ref.layer($0)) }
      } else {
        WebMenuLabel("Stack #\(number)")
        WebMenuLabel(model.stackErrors[ref] ?? "Loading stack…")
      }
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Icon(.layers, size: 12)
        Text(verbatim: "\(position)/\(size)")
      }
      .textStyle(.xs)
      .foregroundStyle(Theme.mutedForeground)
    }
    .buttonStyle(.webBare)
    .fixedSize()
    .accessibilityLabel("Stack \(number), layer \(position) of \(size)")
    .webTooltip("View stack #\(number), layer \(position) of \(size)")
    .task(id: isOpen) { if isOpen { await model.loadStack(ref) } }
  }
}

@MainActor enum PullRequestStackItems {
  /// PullRequestStackLayers.tsx: the top layer first.
  @WebMenuBuilder static func layers(_ stack: PullRequestStack, current: Int, open: @escaping (Int) -> Void) -> [WebMenuEntry] {
    WebMenuLabel("Stack #\(stack.number)")
    for layer in stack.layers.reversed() {
      let state = PullRequestLook.state(layer.state, draft: layer.isDraft)
      [
        WebMenuEntry(
          title: layer.title ?? layer.headBranch, image: AnyView(Icon(state.icon).foregroundStyle(state.color)),
          description: "#\(layer.number) · \(layer.headBranch) · \(state.label)",
          mark: layer.number == current ? .trailingCheck(true) : .none
        ) { open(layer.number) }
      ]
    }
    WebMenuLabel("↳ \(stack.base)")
  }
}
