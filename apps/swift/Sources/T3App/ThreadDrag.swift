import SwiftUI
import T3Core
import UniformTypeIdentifiers

/// A thread row being dragged inside this window.
@MainActor enum ThreadDrag {
  /// Private to the app, so a row dropped on the composer or another app does nothing.
  static let type = UTType(exportedAs: "codes.t3.swift.thread-row")
  private(set) static var row: ThreadRow?

  static func provider(_ row: ThreadRow) -> NSItemProvider {
    self.row = row
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
      done(Data(row.id.utf8), nil)
      return nil
    }
    return provider
  }
}
