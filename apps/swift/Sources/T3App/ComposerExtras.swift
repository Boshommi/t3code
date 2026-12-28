import SwiftUI
import T3Core
import T3Net

/// MessagesTimeline.tsx `WorkingTimelineRow`: "Working for 12s" under the
/// transcript while a run is active. The label ticks once a second, only
/// while this row is on screen, which is the web's cadence too.
struct WorkingRow: View {
  static let id = "working-indicator-row"
  /// Work start in ms since 1970 (`ThreadModel.runStartedAt`).
  let startedAt: Double?
  /// What the provider is doing before it can work ("Starting Codex").
  var starting: String?

  var body: some View {
    HStack {
      if let starting {
        Text("\(starting)…")
      } else if let startedAt {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text("Working for \(Self.elapsed(from: startedAt, to: context.date))")
        }
      } else {
        Text("Working...")
      }
      Spacer()
    }
    .font(Theme.Text.base)
    .monospacedDigit()
    .foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(4))
    .frame(height: Zoom.px(24))
    .padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(8))
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
  }

  /// `formatWorkingTimer`: whole seconds under a minute, then `formatDuration`.
  static func elapsed(from start: Double, to now: Date) -> String {
    let seconds = max(0, Int((now.timeIntervalSince1970 * 1000 - start) / 1000))
    return seconds < 60 ? "\(seconds)s" : TimelineItem.duration(Double(seconds) * 1000)
  }
}

/// Saved prompts (`promptStash.*`): the environment's list, newest first.
/// The server pushes the whole list on every change.
@MainActor @Observable final class PromptStash {
  struct Entry: Identifiable, Equatable {
    let id: String
    let prompt: String
    let createdAt: Double?
    let imageCount: Int
    let fileCount: Int
    /// Images too large to keep with the prompt.
    let missingCount: Int
  }

  var entries: [Entry] = []
  var error: String?

  func run(_ connection: RpcConnection) async {
    do {
      for try await batch in connection.stream("promptStash.subscribe", payload: [:]) {
        guard let list = batch.last?.array else { continue }
        let next = list.compactMap { item -> Entry? in
          guard let id = item["id"]?.string else { return nil }
          return Entry(
            id: id, prompt: item["prompt"]?.string ?? "", createdAt: item["createdAt"]?.string.flatMap(Sidebar.parse),
            imageCount: Int(item["imageCount"]?.number ?? 0), fileCount: item["files"]?.array?.count ?? 0,
            missingCount: (item["droppedImageNames"]?.array?.count ?? 0) + (item["unreadableImageNames"]?.array?.count ?? 0))
        }
        if next != entries { entries = next }
        Debug.trace("prompt stash entries \(entries.count)")
      }
    } catch {
      // Servers without the stash capability reject the subscription; the badge stays hidden.
      Debug.trace("prompt stash unavailable: \(error)")
    }
  }

  func delete(_ id: String, connection: RpcConnection) async {
    do {
      _ = try await connection.call("promptStash.delete", payload: ["id": .string(id)])
    } catch {
      self.error = "Could not delete the saved prompt: \(error)"
    }
  }

  /// ComposerStashMenu.tsx `stashEntrySnippet`.
  static func snippet(_ entry: Entry) -> String {
    let text = entry.prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if !text.isEmpty { return text.count > 90 ? String(text.prefix(90)) + "…" : text }
    let images = entry.imageCount + entry.missingCount
    let count = images + entry.fileCount
    if count == 0 { return "(empty)" }
    let noun = images == 0 ? "file" : entry.fileCount == 0 ? "image" : "attachment"
    return "(\(count) \(noun)\(count == 1 ? "" : "s"))"
  }
}
