import AppKit
import SwiftUI
import T3Core
import T3Net

/// What links in answers do: files open in the files panel or an editor and copy, threads open here.
@MainActor struct ChatLinkActions {
  let connection: RpcConnection
  let cwd: String?
  let editors: [String]
  let environmentId: String
  let openThread: (String) -> Void
  let report: (String?) -> Void

  /// False leaves the link to the system, which opens web pages.
  func open(_ href: String) -> Bool {
    if let thread = ThreadLink.parse(href) {
      guard thread.environmentId == nil || thread.environmentId == environmentId else {
        if href.hasPrefix("http") { return false }
        report("That thread is on another server.")
        return true
      }
      openThread(thread.threadId)
      return true
    }
    return URL(string: href).map(FileLinks.open) ?? false
  }

  func menu(_ href: String) -> [TranscriptMenuItem] {
    guard let file = ChatFileLink(href, cwd: cwd ?? "") else { return [] }
    var items = editors.map { editor in
      TranscriptMenuItem(title: editor == "file-manager" ? "Show in Finder" : "Open in \(ThreadDetailsPanel.editorLabel(editor))") {
        open(file, in: editor)
      }
    }
    items.append(TranscriptMenuItem(title: "Copy Path") { copy(file.path) })
    if let relative = file.relativePath { items.append(TranscriptMenuItem(title: "Copy Relative Path") { copy(relative) }) }
    items.append(TranscriptMenuItem(title: "Copy Contents") { Task { await copyContents(file) } })
    return items
  }

  private func open(_ file: ChatFileLink, in editor: String) {
    Task {
      do {
        _ = try await connection.call("shell.openInEditor", payload: ["cwd": .string(editor == "file-manager" ? file.path : file.target), "editor": .string(editor)])
        report(nil)
      } catch { report("Could not open the file: \(SendFailure.describe(error))") }
    }
  }

  private func copyContents(_ file: ChatFileLink) async {
    do {
      let result = try await connection.call(
        "projects.readFile", payload: TimelinePayload.readFile(cwd: cwd ?? "/", path: file.relativePath ?? file.path))
      guard let contents = result["contents"]?.string else { return report("Failed to copy file contents.") }
      copy(contents)
      let name = (file.path as NSString).lastPathComponent
      report(result["truncated"]?.bool == true ? "Copied part of the file: only the beginning of \(name) fits on the clipboard." : nil)
    } catch {
      report("Failed to copy file contents.")
    }
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
