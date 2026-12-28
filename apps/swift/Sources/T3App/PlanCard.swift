import AppKit
import SwiftUI
import T3Core

/// ProposedPlanCard.tsx.
struct PlanCard: View {
  let row: TranscriptRow
  let thread: ThreadModel
  let cwd: String?
  @State private var expanded = false
  @State private var saving = false
  @State private var path = ""
  @State private var busy = false

  private var heading: String? {
    row.body.split(whereSeparator: \.isNewline).first { $0.wholeMatch(of: /\s{0,3}#{1,6}\s+.+/) != nil }.map(String.init)
  }
  private var title: String { heading.map { TranscriptRow.previewText($0) } ?? "Proposed plan" }
  private var contents: String { row.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" }
  /// The plan without the heading the card already shows.
  private var shown: String {
    guard let heading, let range = row.body.range(of: heading) else { return row.body }
    return String(row.body[..<range.lowerBound] + row.body[range.upperBound...]).trimmingCharacters(in: .newlines)
  }
  private var filename: String {
    let name = title.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return (heading == nil || name.isEmpty ? "plan" : name) + ".md"
  }

  var body: some View {
    let folds = row.body.utf16.count > 900 || row.body.count(where: \.isNewline) >= 20
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      HStack(spacing: Zoom.px(8)) {
        WebBadge("Plan", variant: .secondary)
        Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
        Spacer(minLength: Zoom.px(12))
        menu
      }
      MarkdownView(text: shown)
        .frame(maxHeight: folds && !expanded ? Zoom.px(416) : nil, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
          if folds, !expanded {
            LinearGradient(colors: [Theme.card.opacity(0), Theme.card.opacity(0.8), Theme.card.opacity(0.95)], startPoint: .top, endPoint: .bottom)
              .frame(height: Zoom.px(96)).allowsHitTesting(false)
          }
        }
      if folds {
        WebButton(expanded ? "Collapse plan" : "Expand plan", variant: .outline, size: .sm) { expanded.toggle() }
          .frame(maxWidth: .infinity)
      }
      if !row.streaming, let plan = row.planId {
        HStack(spacing: Zoom.px(8)) {
          WebButton("Implement", size: .sm) { Task { await thread.implementPlan(planId: plan, markdown: row.body) } }
          WebButton("Implement in a new thread", variant: .outline, size: .sm) {
            Task {
              if let id = await thread.implementPlanInNewThread(planId: plan, markdown: row.body) { thread.app?.open(threadId: id) }
            }
          }
        }
      }
    }
    .padding(Zoom.px(20))
    .frame(maxWidth: .infinity, alignment: .leading)
    .box(Theme.card.opacity(0.7), border: Theme.border.opacity(0.8), radius: Theme.Radius.xl2)
    .webDialog(isPresented: $saving, width: 576, closable: !busy) {
      WebDialog("Save plan to workspace", description: "Enter a path relative to \(cwd ?? "the workspace").") {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          Text("Workspace path").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
          WebInput(filename, text: $path)
        }
      } footer: {
        WebDialogClose()
        WebDialogAction(busy ? "Saving..." : "Save", loading: busy) { save() }
      }
    }
  }

  private var menu: some View {
    WebMenu(align: .end) {
      WebMenuItem("Copy to clipboard") { Pasteboard.copy(contents) }
      WebMenuItem("Download as markdown") { download() }
      WebMenuItem("Save to workspace", disabled: cwd == nil) {
        if path.isEmpty { path = filename }
        saving = true
      }
    } label: {
      WebButtonLabel(icon: .ellipsis, size: .iconXs, iconSize: 16)
    }
    .buttonStyle(.web(.outline, size: .iconXs)).accessibilityLabel("Plan actions")
  }

  private func download() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = filename
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try contents.write(to: url, atomically: true, encoding: .utf8) } catch {
      WebToasts.show(.error, "Could not save plan", description: error.localizedDescription)
    }
  }

  private func save() {
    let path = path.trimmingCharacters(in: .whitespaces)
    guard let cwd, !busy else { return }
    if path.isEmpty {
      WebToasts.show(.warning, "Enter a workspace path")
      return
    }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await thread.connection.call(
          "projects.writeFile", payload: ["cwd": .string(cwd), "relativePath": .string(path), "contents": .string(contents)])
        saving = false
        WebToasts.show(.success, "Plan saved to workspace", description: path)
      } catch {
        WebToasts.show(.error, "Could not save plan", description: "\(error)")
      }
    }
  }
}
