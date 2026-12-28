import AppKit
import SwiftUI
import T3Core

/// Messages waiting behind the active turn (QueuedRunsControl.tsx).
struct QueueView: View {
  let thread: ThreadModel
  var threadTitle: (String) -> String? = { _ in nil }
  @State private var editing: String?
  @State private var editText = ""

  var body: some View {
    let queue = thread.queue
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      HStack {
        Label("Queued", icon: .listPlus).foregroundStyle(Theme.mutedForeground)
        Text("\(queue.queued.count)").fontWeight(.medium).foregroundStyle(Theme.mutedForeground).monospacedDigit()
        Spacer()
        if queue.isHeld {
          Text("Paused").foregroundStyle(.orange).font(.ui(.caption))
          Button("Resume") { Task { await thread.resumeQueue() } }
        }
      }
      ForEach(Array(queue.queued.enumerated()), id: \.element.id) { index, entry in
        HStack(alignment: .top, spacing: Zoom.px(6)) {
          if editing == entry.runId {
            TextField("Message", text: $editText, axis: .vertical)
              .textFieldStyle(.roundedBorder)
              .lineLimit(1...6)
            Button("Save") {
              let text = editText
              editing = nil
              Task { await thread.editQueued(entry.runId, text: text) }
            }
            Button("Cancel") { editing = nil }
          } else {
            QueuedText(entry: entry, threadTitle: threadTitle)
            if queue.queued.count > 1 {
              Button { Task { await thread.moveQueued(entry.runId, before: index > 0 ? queue.queued[index - 1].runId : nil) } } label: {
                Icon(.arrowUp, size: 14)
              }
              .disabled(index == 0)
              .help("Move up")
              .accessibilityLabel("Move up")
              Button {
                Task { await thread.moveQueued(entry.runId, before: index + 2 < queue.queued.count ? queue.queued[index + 2].runId : nil) }
              } label: {
                Icon(.arrowDown, size: 14)
              }
              .disabled(index == queue.queued.count - 1)
              .help("Move down")
              .accessibilityLabel("Move down")
            }
            if queue.canSendNow {
              Button("Send now") { Task { await thread.startQueued(entry.runId) } }
            } else if queue.canPromote(entry) {
              Button("Steer now") { Task { await thread.promoteQueued(entry.runId) } }
            }
            Button("Edit") {
              editText = entry.text
              editing = entry.runId
            }
            Button(role: .destructive) { Task { await thread.cancelQueued(entry.runId) } } label: {
              Icon(.x, size: 14)
            }
            .help("Remove from queue")
            .accessibilityLabel("Remove from queue")
          }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.foreground.opacity(0.8))
      }
    }
    .font(Theme.Text.xs)
    .padding(.horizontal, Zoom.px(12))
    .padding(.vertical, Zoom.px(8))
    .background { Color.clear.glass(.composer, radius: Theme.Radius.xl2) }
    .shortcutHandlers([
      "thread.steerQueuedMessage": {
        guard let first = queue.queued.first, queue.canSendNow || queue.canPromote(first) else { return false }
        Task {
          if queue.canSendNow { await thread.startQueued(first.runId) } else { await thread.promoteQueued(first.runId) }
        }
        return true
      },
      // Only from the start of the prompt, so ⌥↑ still moves the caret otherwise.
      "thread.editQueuedMessage": {
        guard editing == nil, let last = queue.queued.last,
          (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().location == 0
        else { return false }
        editText = last.text
        editing = last.runId
        return true
      },
    ])
  }
}

