import SwiftUI
import T3Core

/// One tab of the right panel (rightPanelStore.ts `RightPanelSurface`).
enum PanelTab: Hashable {
  /// A browser tab's id on the server.
  case browser(String)
  /// The id of a group of terminals.
  case terminal(String)
  case files
  case file(FileSource)
  case diff
  case subagents
  /// A side chat, or a subagent's thread.
  case thread(String)
  case pullRequest(PullRequestRef)
}

/// The surfaces a thread has open beside it, kept until the app quits.
@MainActor @Observable
final class RightPanelModel {
  private(set) var tabs: [PanelTab] = []
  private(set) var active: PanelTab?
  private(set) var shown = false
  var maximized = false
  /// Beside the chat rather than over it, as in a wide window.
  var isBeside = true
  /// The file tab a click in the tree reuses, its title in italics.
  private(set) var preview: PanelTab?
  /// Tabs picked with ⇧-click, for closing or moving together.
  private(set) var marked: Set<PanelTab> = []
  /// What the diff surface was asked to show; its own controls take over from there.
  var diffTarget = DiffTarget()
  /// Threads opened from the subagents tab, which their header leads back to.
  @ObservationIgnored private(set) var fromAgents: Set<String> = []
  @ObservationIgnored private var closed: [PanelTab] = []

  private static var models: [String: RightPanelModel] = [:]

  static func of(environment: String, threadId: String) -> RightPanelModel {
    let key = "\(environment)|\(threadId)"
    if let model = models[key] { return model }
    let model = RightPanelModel()
    models[key] = model
    return model
  }

  func show() { shown = true }

  func hide() {
    shown = false
    maximized = false
  }

  func toggle() { if shown { hide() } else { show() } }

  func open(_ tab: PanelTab, asPreview: Bool = false) {
    if case .file = tab { tabs.removeAll { $0 == .files } }
    if !tabs.contains(tab) {
      if asPreview, let preview, let index = tabs.firstIndex(of: preview) { tabs[index] = tab } else { tabs.append(tab) }
      if asPreview { preview = tab }
    } else if !asPreview {
      keep(tab)
    }
    activate(tab)
  }

  /// A tab that joins behind the others without showing itself.
  func add(_ tab: PanelTab) {
    guard !tabs.contains(tab) else { return }
    tabs.append(tab)
    if active == nil { active = tab }
  }

  func activate(_ tab: PanelTab) {
    marked = []
    active = tab
    shown = true
  }

  func keep(_ tab: PanelTab) { if preview == tab { preview = nil } }

  func markSubagent(_ threadId: String, _ marked: Bool) {
    if marked { fromAgents.insert(threadId) } else { fromAgents.remove(threadId) }
  }

  /// The next tab takes the closed one's place; without any left the panel offers its surfaces.
  func remove(_ closing: Set<PanelTab>) {
    let removed = tabs.filter(closing.contains)
    guard !removed.isEmpty else { return }
    let index = active.flatMap(tabs.firstIndex) ?? 0
    let before = tabs[..<index].filter { !closing.contains($0) }.count
    tabs.removeAll(where: closing.contains)
    closed = (closed + removed).suffix(20)
    marked.subtract(closing)
    if let preview, closing.contains(preview) { self.preview = nil }
    if let current = active, closing.contains(current) { active = tabs.isEmpty ? nil : tabs[min(before, tabs.count - 1)] }
    if tabs.isEmpty { hide() }
  }

  /// `view.reopenClosed`: the tab closed last.
  func takeClosed() -> PanelTab? { closed.popLast() }

  func mark(to tab: PanelTab) {
    guard let from = active.flatMap(tabs.firstIndex), let to = tabs.firstIndex(of: tab) else { return activate(tab) }
    marked = from == to ? [] : Set(tabs[min(from, to)...max(from, to)])
  }

  func move(_ tab: PanelTab, before target: Int) {
    guard let index = tabs.firstIndex(of: tab), index != target, tabs.indices.contains(target) else { return }
    tabs.remove(at: index)
    tabs.insert(tab, at: target)
  }
}

/// What a thread has open beside it, for views that only open or close side threads.
enum SideSurface: Equatable {
  case agents
  case thread(String, fromAgents: Bool)
}

extension ThreadModel {
  var panel: RightPanelModel { RightPanelModel.of(environment: environment, threadId: threadId) }

  var side: SideSurface? {
    get {
      guard panel.shown else { return nil }
      switch panel.active {
      case .subagents: return .agents
      case .thread(let id): return .thread(id, fromAgents: panel.fromAgents.contains(id))
      default: return nil
      }
    }
    set {
      switch newValue {
      case .agents: panel.open(.subagents)
      case .thread(let id, let fromAgents):
        panel.markSubagent(id, fromAgents)
        panel.open(.thread(id))
      case nil:
        switch side {
        case .agents: panel.remove([.subagents])
        case .thread(let id, _): panel.remove([.thread(id)])
        case nil: break
        }
      }
    }
  }
}
