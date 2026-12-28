import SwiftUI

/// threadDetailsItems.ts: what the thread details card can show.
enum ThreadDetailsItem: String, CaseIterable, Identifiable {
  case environment, workspace, openIn, scripts, branch, gitActions, repositories, changes, servers, pinned, automations
  case lineage, sideChats, tasks, usage, context, machineLoad
  /// Only here: the web has no per-thread switches for these.
  case tools

  var id: String { rawValue }

  var title: String {
    switch self {
    case .environment: "Environment"
    case .workspace: "Local checkout or worktree"
    case .openIn: "Open in editor"
    case .scripts: "Project scripts"
    case .branch: "Branch and pull request"
    case .gitActions: "Git actions"
    case .repositories: "Repositories"
    case .changes: "Changes"
    case .servers: "Servers"
    case .pinned: "Pinned responses"
    case .automations: "Automations"
    case .lineage: "Lineage"
    case .sideChats: "Side chats"
    case .tasks: "Agent tasks"
    case .usage: "Usage limits"
    case .context: "Context window"
    case .machineLoad: "Machine load"
    case .tools: "MCP servers and skills"
    }
  }

  fileprivate var shownByDefault: Bool { ![.gitActions, .tasks, .usage, .context, .machineLoad, .tools].contains(self) }
}

/// `THREAD_DETAILS_BLOCKS`: what the card's grips move. Neighbours of one group share a section.
enum ThreadDetailsBlock: String, CaseIterable, Identifiable {
  case environment, workspace, openIn, scripts, tools, branch, git, repositories, servers, pinned, automations, relationships
  case tasks, usage, context, machineLoad

  enum Group { case workspace, versionControl }

  var id: String { rawValue }

  var group: Group? {
    switch self {
    case .environment, .workspace, .openIn, .scripts, .tools: .workspace
    case .branch, .git, .repositories: .versionControl
    default: nil
    }
  }

  var title: String {
    switch self {
    case .git: ThreadDetailsItem.gitActions.title
    case .relationships: "Lineage and side chats"
    default: ThreadDetailsItem(rawValue: rawValue)?.title ?? rawValue
    }
  }
}

/// Which card items this Mac shows and in what order; only choices that differ from the defaults are kept.
@MainActor @Observable final class ThreadDetailsItems {
  static let shared = ThreadDetailsItems()
  private static let (key, orderKey) = ("threadDetailsItems", "threadDetailsOrder")
  private var choices = UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:]
  private var saved = UserDefaults.standard.stringArray(forKey: orderKey) ?? []

  subscript(item: ThreadDetailsItem) -> Bool {
    // `T3_DETAILS_ITEMS=all` shows every section and `none` hides them, for scripted checks.
    get {
      switch Debug.environment["T3_DETAILS_ITEMS"] {
      case "all": item != .tools
      case "none": false
      default: choices[item.rawValue] ?? item.shownByDefault
      }
    }
    set {
      choices[item.rawValue] = newValue == item.shownByDefault ? nil : newValue
      UserDefaults.standard.set(choices, forKey: Self.key)
    }
  }

  var customized: Bool { !choices.isEmpty || !saved.isEmpty }
  var count: Int { ThreadDetailsItem.allCases.filter { self[$0] }.count }

  /// `resolveThreadDetailsOrder`: a block the saved order never mentions keeps its default neighbour.
  var order: [ThreadDetailsBlock] {
    var order = saved.compactMap(ThreadDetailsBlock.init(rawValue:))
    for (index, block) in ThreadDetailsBlock.allCases.enumerated() where !order.contains(block) {
      let previous = index == 0 ? nil : order.firstIndex(of: ThreadDetailsBlock.allCases[index - 1])
      order.insert(block, at: previous.map { $0 + 1 } ?? 0)
    }
    return order
  }

  /// Moves a block to where `target` is.
  func move(_ block: ThreadDetailsBlock, to target: ThreadDetailsBlock) {
    var next = order
    guard let from = next.firstIndex(of: block), let to = next.firstIndex(of: target), from != to else { return }
    next.insert(next.remove(at: from), at: to)
    saved = next == ThreadDetailsBlock.allCases ? [] : next.map(\.rawValue)
    UserDefaults.standard.set(saved, forKey: Self.orderKey)
  }

  func reset() {
    (choices, saved) = ([:], [])
    UserDefaults.standard.removeObject(forKey: Self.key)
    UserDefaults.standard.removeObject(forKey: Self.orderKey)
  }

  func binding(_ item: ThreadDetailsItem) -> Binding<Bool> { Binding(get: { self[item] }, set: { self[item] = $0 }) }

  /// ThreadDetailsItemsMenu.tsx, for the card's right-click menu and Settings.
  @WebMenuBuilder var menu: [WebMenuEntry] {
    WebMenuSection("Show in thread details") {
      for item in ThreadDetailsItem.allCases { WebMenuToggle(item.title, isOn: binding(item)) }
    }
    WebMenuDivider()
    WebMenuItem("Reset to default", disabled: !customized) { self.reset() }
  }
}

struct ThreadDetailsSettingsSection: View {
  @AppStorage("sideThreadOpenTarget") private var openTarget = "panel"

  var body: some View {
    let items = ThreadDetailsItems.shared
    SettingsSection("Thread details") {
      SettingsRow("Details card", description: "Choose what the thread details card shows.") {
        WebMenu(align: .end) { items.menu } label: {
          WebButtonLabel(title: "\(items.count) of \(ThreadDetailsItem.allCases.count) on", trailingIcon: .chevronDown, size: .sm)
        }
        .buttonStyle(.web(.outline, size: .sm))
      }
      SettingsRow(
        "Open subagents and side chats", description: "Also applies to linked threads. ⌘-click does the other."
      ) {
        WebSelect(
          "Open subagents and side chats", selection: $openTarget,
          options: [.init("panel", "In the side panel"), .init("main", "In the main view")])
      }
    }
  }
}
