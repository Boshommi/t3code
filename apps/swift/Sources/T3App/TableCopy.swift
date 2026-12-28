import AppKit
import SwiftUI
import T3Core

/// Copying a chat table, from the button under it and its context menu.
@MainActor enum TableCopy {
  static func items(_ table: MarkdownBlock.Table) -> [TranscriptMenuItem] {
    [
      TranscriptMenuItem(title: "Copy for Chat Apps") {
        let shown = TableExport.aligned(plain(table), alignments: table.alignments)
        write([(shown.text, .string), (shown.html, .html)])
      },
      TranscriptMenuItem(title: "Copy as HTML") {
        // Rich text for documents and mail, and the markup itself where only text goes.
        let html = TableExport.html(plain(table), alignments: table.alignments)
        write([(html, .html), (html, .string)])
      },
      TranscriptMenuItem(title: "Copy as Markdown") {
        write([(TableExport.markdown([table.header] + table.rows, alignments: table.alignments), .string)])
      },
      TranscriptMenuItem(title: "Copy as CSV") { write([(TableExport.csv(plain(table)), .string)]) },
      TranscriptMenuItem(title: "Copy as Image") { copyImage(table) },
    ]
  }

  /// The formats, under each table's first heading when a message has several.
  static func popUp(_ tables: [MarkdownBlock.Table]) {
    let menu = NSMenu()
    for (index, table) in tables.enumerated() {
      if tables.count > 1 {
        let heading = plain(table).first?.first { !$0.isEmpty } ?? ""
        menu.addItem(.sectionHeader(title: "Table \(index + 1)\(heading.isEmpty ? "" : " · \(heading)")"))
      }
      items(table).map(MenuAction.item).forEach(menu.addItem)
    }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  /// Cells as they read, without Markdown marks.
  private static func plain(_ table: MarkdownBlock.Table) -> [[String]] {
    ([table.header] + table.rows).map { $0.map { String(MarkdownCache.inline($0).characters) } }
  }

  private static func write(_ values: [(String, NSPasteboard.PasteboardType)]) {
    let board = NSPasteboard.general
    board.clearContents()
    for (value, type) in values { board.setString(value, forType: type) }
  }

  private static func copyImage(_ table: MarkdownBlock.Table) {
    let renderer = ImageRenderer(
      content: MarkdownTableView(table: table, natural: true).padding(Zoom.px(12)).background(Theme.background)
        .environment(\.transcriptSelectable, false)
        .environment(\.colorScheme, NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light))
    renderer.scale = 2
    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return NSSound.beep() }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setData(png, forType: .png)
  }
}

extension NSAttributedString.Key {
  /// The table a cell belongs to, for its context menu.
  static let transcriptTable = NSAttributedString.Key("t3.table")
  /// One inline code snippet, so a double-click takes all of it. The value tells neighbors apart.
  static let transcriptCode = NSAttributedString.Key("t3.code")
}

final class TableBox: NSObject {
  let table: MarkdownBlock.Table
  init(_ table: MarkdownBlock.Table) { self.table = table }
}
