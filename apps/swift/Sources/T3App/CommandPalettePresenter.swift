import AppKit
import OSLog
import SwiftUI

/// What opened the palette (CommandPalette.logic.ts `CommandPaletteOpenIntent`).
enum PaletteIntent {
  case root
  case newThreadIn
  case changeTheme
  /// ThreadProjectPicker.tsx.
  case moveThread(ThreadRow)
  /// Where the project goes; nil asks when there are several.
  case addProject(environment: String?)
}

/// The palette's query, page stack and highlight, kept outside the view so
/// shortcuts can retarget an open palette.
@MainActor @Observable final class PaletteSession {
  var query = ""
  /// Pushed pages, each with the query to restore on Back.
  var stack: [(page: PalettePage, parentQuery: String)] = []
  /// The row the keyboard or pointer chose; nil after typing, when the first row stands in.
  var highlighted: String?
  /// The row whose folder is loading.
  var pending: String?
  /// `orchestration.searchThreads` matches by "<environment>|<thread>", for `matchesQuery`.
  var matches: [String: AppModel.SearchMatch] = [:]
  var matchesQuery = ""
  @ObservationIgnored let scroller = WebScroller()

  var page: PalettePage? { stack.last?.page }

  func reset(_ page: PalettePage?) {
    query = ""
    stack = page.map { [($0, "")] } ?? []
    (highlighted, pending) = (nil, nil)
    (matches, matchesQuery) = ([:], "")
  }

  func push(_ page: PalettePage, query: String = "") {
    stack.append((page, self.query))
    self.query = query
    turned()
  }

  func pop() {
    guard let last = stack.popLast() else { return }
    query = last.parentQuery
    turned()
  }

  /// The new page starts at its first row, whatever now lies under the pointer.
  private func turned() {
    (highlighted, pending) = (nil, nil)
    scroller.top()
    PointerMoves.shared.reset()
  }
}

/// Opens the palette over the window. A panel costs nothing while closed, and typing in it
/// leaves the window behind alone.
@MainActor final class CommandPalettePresenter {
  static let shared = CommandPalettePresenter()
  let session = PaletteSession()
  private var overlay: WebOverlay?

  var isOpen: Bool { overlay != nil }

  /// `log show --predicate 'subsystem == "codes.t3.swift"'` reads these timings from a user's machine.
  private static let log = Logger(subsystem: "codes.t3.swift", category: "palette")

  func present(_ intent: PaletteIntent, state: AppState) {
    let start = CACurrentMediaTime()
    // How long the key press waited for the main thread before reaching here.
    let queued = NSApp.currentEvent.map { ProcessInfo.processInfo.systemUptime - $0.timestamp } ?? 0
    let catalog = PaletteCatalog(state: state)
    let page: PalettePage? =
      switch intent {
      case .root: nil
      case .newThreadIn: catalog.newThreadPage
      case .changeTheme: catalog.themePage
      case .moveThread(let row): catalog.movePage(row)
      case .addProject(let environment): catalog.addProjectPage(environment)
      }
    session.reset(page)
    guard !isOpen, let window = WebOverlay.front else { return }
    PointerMoves.shared.reset()
    overlay = WebOverlay(
      role: .command, width: nil, in: window,
      content: AnyView(CommandPaletteView(state: state, session: session) { [weak self] in self?.close() })
    ) { [weak self] in self?.close() }
    overlay?.model.onEscape = { [weak self] in
      self?.escape()
      return true
    }
    let built = CACurrentMediaTime()
    DispatchQueue.main.async {
      let ms = { (seconds: Double) in Int(seconds * 1000) }
      Self.log.notice("open: queued \(ms(queued)) ms, build \(ms(built - start)) ms, first layout \(ms(CACurrentMediaTime() - built)) ms")
    }
  }

  func toggle(state: AppState) {
    if isOpen { close() } else { present(.root, state: state) }
  }

  func close() {
    overlay?.close()
    overlay = nil
  }

  /// Leaves a page before it leaves the palette.
  private func escape() {
    if let page = session.page, !page.standsAlone { session.pop() } else { close() }
  }
}
