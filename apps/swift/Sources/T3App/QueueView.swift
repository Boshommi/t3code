import AppKit
import SwiftUI
import T3Core

/// QueuedRunsControl.tsx: the messages waiting behind the running turn, dashed bubbles at the end of the transcript.
struct QueueView: View {
  static let id = "thread-queue"
  let thread: ThreadModel
  var threadTitle: (String) -> String? = { _ in nil }
  @State private var showsAll = false

  var body: some View {
    let queue = thread.queue
    let folds = queue.queued.count > 3
    let shown = folds && !showsAll ? Array(queue.queued.prefix(2)) : queue.queued
    VStack(alignment: .trailing, spacing: Zoom.px(8)) {
      VStack(alignment: .trailing, spacing: Zoom.px(12)) {
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
          QueuedMessageRow(entry: entry, index: index, thread: thread, threadTitle: threadTitle)
        }
      }
      if folds {
        Button { showsAll.toggle() } label: {
          HStack(spacing: Zoom.px(4)) {
            Text(showsAll ? "Show fewer" : "Show all \(queue.queued.count) queued")
            Icon(.chevronDown, size: 14).rotationEffect(.degrees(showsAll ? 180 : 0))
          }
        }
        .buttonStyle(.webInline(.muted)).textStyle(.xs).padding(.trailing, Zoom.px(4))
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .padding(.bottom, Zoom.px(16))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(queue.queued.count == 1 ? "1 queued message" : "\(queue.queued.count) queued messages")
  }

  /// Work wherever the transcript is scrolled to, so the composer registers them.
  static func handlers(_ thread: ThreadModel) -> [String: () -> Bool] {
    [
      "thread.steerQueuedMessage": {
        guard let first = thread.queue.queued.first, thread.queue.canSendNow || thread.queue.canPromote(first) else { return false }
        Task { await sendNow(first, thread) }
        return true
      },
      // Only from the start of the prompt, so ⌥↑ still moves the caret otherwise.
      "thread.editQueuedMessage": {
        guard thread.editingQueued == nil, let last = thread.queue.queued.last,
          (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().location == 0
        else { return false }
        thread.editingQueued = last.runId
        return true
      },
    ]
  }

  fileprivate static func sendNow(_ entry: QueueState.Queued, _ thread: ThreadModel) async {
    if thread.queue.canSendNow { await thread.startQueued(entry.runId) } else { await thread.promoteQueued(entry.runId) }
  }
}

private struct QueuedMessageRow: View {
  let entry: QueueState.Queued
  let index: Int
  let thread: ThreadModel
  let threadTitle: (String) -> String?
  @State private var hovering = false
  @State private var busy = false
  @State private var expanded = false

  var body: some View {
    let queue = thread.queue
    let editing = thread.editingQueued == entry.runId
    VStack(alignment: .trailing, spacing: Zoom.px(4)) {
      QueuedBubbleWidth(fraction: 0.8) {
        VStack(alignment: .leading, spacing: 0) {
          if let fold { header(fold) }
          if fold == nil || expanded {
            Text(plain).textStyle(.sm).textSelection(.enabled)
              .frame(maxWidth: fold == nil ? nil : .infinity, alignment: .leading)
              .padding(.horizontal, Zoom.px(12)).padding(.top, fold == nil ? Zoom.px(8) : 0).padding(.bottom, Zoom.px(8))
          }
        }
        .padding(Theme.borderWidth)
        .foregroundStyle(editing ? Theme.foreground : Theme.mutedForeground)
        .overlay {
          rounded(Theme.Radius.xl2).strokeBorder(
            editing ? Theme.primary.opacity(0.6) : Theme.mutedForeground.opacity(0.4),
            style: StrokeStyle(lineWidth: Theme.borderWidth, dash: [Zoom.px(3), Zoom.px(3)]))
        }
      }
      HStack(spacing: Zoom.px(2)) {
        if editing {
          Text("Editing in the composer").foregroundStyle(Theme.foreground).padding(.horizontal, Zoom.px(4))
          WebButton("Cancel", variant: .ghost, size: .xs) { thread.editingQueued = nil }
            .accessibilityLabel("Cancel editing queued message")
        } else {
          if queue.queued.count > 1 { moves(queue).opacity(hovering ? 1 : 0) }
          if queue.canSendNow || queue.canPromote(entry) { sendNow(queue) }
          tool(.pencil, "Edit queued message", index == queue.queued.count - 1 ? shortcut("thread.editQueuedMessage") : nil, tip: "Edit in the composer") {
            thread.editingQueued = entry.runId
          }
          tool(.x, "Remove queued message", tip: "Remove from queue") { run { await thread.cancelQueued(entry.runId) } }
        }
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.trailing, Zoom.px(4)).disabled(busy)
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Queued message \(index + 1) of \(queue.queued.count), not sent")
  }

  private var plain: String { ComposerReferences.plain(AssistantCitation.plain(entry.text)) }

  /// What an agent or an automation queued folds into one line, as its sent form does.
  private var fold: (icon: Lucide, label: String)? {
    switch entry.author {
    case .automation: (.calendarClock, "Automation")
    case .agent(let threadId, let title): (.messagesSquare, threadId.flatMap(threadTitle) ?? title ?? "Agent")
    default: nil
    }
  }

  /// `FoldedMessageHeader`.
  private func header(_ fold: (icon: Lucide, label: String)) -> some View {
    Button { expanded.toggle() } label: {
      HStack(spacing: Zoom.px(6)) {
        Icon(fold.icon, size: 16, strokeWidth: 2).foregroundStyle(Theme.mutedForeground)
        Text(fold.label).foregroundStyle(Theme.mutedForeground).lineLimit(1).layoutPriority(1)
        Text(plain.split(whereSeparator: \.isNewline).first.map(String.init) ?? "").lineLimit(1)
          .frame(maxWidth: expanded ? .infinity : nil, alignment: .leading)
        Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(expanded ? 180 : 0))
      }
      .textStyle(.sm)
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
  }

  private func moves(_ queue: QueueState) -> some View {
    HStack(spacing: 0) {
      tool(.chevronUp, "Move up") { run { await thread.moveQueued(entry.runId, before: queue.queued[safe: index - 1]?.runId) } }
        .disabled(index == 0)
      tool(.chevronDown, "Move down") { run { await thread.moveQueued(entry.runId, before: queue.queued[safe: index + 2]?.runId) } }
        .disabled(index == queue.queued.count - 1)
    }
  }

  private func sendNow(_ queue: QueueState) -> some View {
    let keys = index == 0 ? shortcut("thread.steerQueuedMessage") : nil
    let help = queue.canSendNow ? "Start a turn with this message"
      : queue.promoteSkipsCompaction ? "Skip compaction and send this message" : "Send into the current turn"
    return Button { run { await QueueView.sendNow(entry, thread) } } label: {
      HStack(spacing: Zoom.px(4)) {
        Icon(.arrowUp, size: 14)
        Text("Send now")
        if let keys {
          let key = String(keys.drop { "⌃^⌥⇧⌘".contains($0) })
          HStack(spacing: Zoom.px(4)) {
            ForEach(keys.dropLast(key.count).map(String.init), id: \.self) { WebKbd($0) }
            WebKbd(key == "Enter" ? "↵" : key)
          }
        }
      }
    }
    .buttonStyle(.web(.ghostMuted, size: .xs))
    .webTooltip(help, shortcut: keys, describes: false)
  }

  private func tool(_ icon: Lucide, _ label: String, _ keys: String? = nil, tip: String? = nil, action: @escaping () -> Void) -> some View {
    WebButton(icon: icon, label: label, variant: .ghostMuted, size: .iconXs, action: action)
      .webTooltip(tip ?? label, shortcut: keys, describes: false)
  }

  private func shortcut(_ command: String) -> String? {
    Shortcuts.shared.label(command, when: ["composerFocus", "turnRunning"])
  }

  private func run(_ action: @escaping () async -> Void) {
    busy = true
    Task {
      await action()
      busy = false
    }
  }
}

/// `max-w-[80%]`: as wide as its text, up to a part of the row.
private struct QueuedBubbleWidth: Layout {
  let fraction: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    return view.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 * fraction }, height: nil))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
