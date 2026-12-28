import SwiftUI

/// threadDetailsItems.ts: what the thread details card can show, in the card's order.
enum ThreadDetailsItem: String, CaseIterable, Identifiable {
  case environment, workspace, openIn, tools, branch, changes, servers, pinned, lineage, sideChats, tasks, usage, context
  case machineLoad

  var id: String { rawValue }

  var title: String {
    switch self {
    case .environment: "Environment"
    case .workspace: "Local checkout or worktree"
    case .openIn: "Open in editor"
    case .tools: "MCP servers and skills"
    case .branch: "Branch, pull requests and issues"
    case .changes: "Changes"
    case .servers: "Servers"
    case .pinned: "Pinned responses"
    case .lineage: "Lineage"
    case .sideChats: "Side chats"
    case .tasks: "Agent tasks"
    case .usage: "Usage limits"
    case .context: "Context window"
    case .machineLoad: "Machine load"
    }
  }

  fileprivate var shownByDefault: Bool { ![.tasks, .usage, .context, .machineLoad].contains(self) }
}

/// Which card items this Mac shows; only choices that differ from the defaults are kept.
@MainActor @Observable final class ThreadDetailsItems {
  static let shared = ThreadDetailsItems()
  private static let key = "threadDetailsItems"
  private var choices = UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:]

  subscript(item: ThreadDetailsItem) -> Bool {
    // `T3_DETAILS_ITEMS=all` shows every section, for scripted checks.
    get { Debug.environment["T3_DETAILS_ITEMS"] == "all" || choices[item.rawValue] ?? item.shownByDefault }
    set {
      choices[item.rawValue] = newValue == item.shownByDefault ? nil : newValue
      UserDefaults.standard.set(choices, forKey: Self.key)
    }
  }

  var customized: Bool { !choices.isEmpty }
  var count: Int { ThreadDetailsItem.allCases.filter { self[$0] }.count }

  func reset() {
    choices = [:]
    UserDefaults.standard.removeObject(forKey: Self.key)
  }

  func binding(_ item: ThreadDetailsItem) -> Binding<Bool> { Binding(get: { self[item] }, set: { self[item] = $0 }) }
}

/// The same checklist in the card's right-click menu and in Settings.
struct ThreadDetailsItemToggles: View {
  var body: some View {
    let items = ThreadDetailsItems.shared
    ForEach(ThreadDetailsItem.allCases) { Toggle($0.title, isOn: items.binding($0)) }
    Divider()
    Button("Show Defaults") { items.reset() }.disabled(!items.customized)
  }
}

struct ThreadDetailsSettingsSection: View {
  @AppStorage("sideThreadOpenTarget") private var openTarget = "panel"

  var body: some View {
    let items = ThreadDetailsItems.shared
    SettingsSection("Thread details") {
      SettingsRow("Details card", description: "Choose what the thread details card shows.") {
        Menu("\(items.count) of \(ThreadDetailsItem.allCases.count) on") { ThreadDetailsItemToggles() }.fixedSize()
      }
      SettingsRow(
        "Open subagents and side chats", description: "Also applies to linked threads. ⌘-click does the other."
      ) {
        Picker("Open subagents and side chats", selection: $openTarget) {
          Text("In the side panel").tag("panel")
          Text("In the main view").tag("main")
        }
        .settingsPicker()
      }
    }
  }
}
