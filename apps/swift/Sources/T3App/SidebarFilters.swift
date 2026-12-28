import SwiftUI
import T3Core

/// Text lists kept in `@AppStorage`, one entry a line.
enum StoredList {
  static func decode(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }
  static func encode(_ list: [String]) -> String { list.joined(separator: "\n") }

  static func toggle(_ text: String, _ entry: String) -> String {
    let list = decode(text)
    return encode(list.contains(entry) ? list.filter { $0 != entry } : list + [entry])
  }
}

/// The filter menu's servers, projects and tags (SidebarEnvironmentFilter, SidebarProjectScopeMenu).
struct SidebarFilterItems: View {
  let state: AppState
  @Binding var source: String
  @AppStorage("sidebar.excludedEnvironments") private var excluded = ""

  var body: some View {
    if state.environments.count > 1 {
      Menu("Servers") {
        ForEach(state.environments, id: \.key) { model in
          Toggle(
            state.label(model),
            isOn: Binding(
              get: { !StoredList.decode(excluded).contains(model.key) }, set: { _ in excluded = StoredList.toggle(excluded, model.key) }))
        }
      }
    }
    let projects = state.sidebar.filter { !$0.isArchived }
    if projects.count > 1 {
      Menu("Projects") {
        let chosen = SidebarSource(raw: source).projectIds
        Button("All Projects") { source = SidebarSource.all.raw }.disabled(chosen.isEmpty)
        Divider()
        ForEach(projects) { section in
          Toggle(
            section.title,
            isOn: Binding(
              get: { chosen.contains(section.id) },
              set: { on in source = SidebarSource(projects: on ? chosen + [section.id] : chosen.filter { $0 != section.id }).raw }))
        }
      }
    }
    let tagging = state.environments.filter { !$0.hiddenTags.isEmpty }
    if !tagging.isEmpty {
      Toggle(
        "Hide Tagged Threads",
        isOn: Binding(
          get: { tagging.allSatisfy(\.hidesTaggedThreads) },
          set: { hide in
            for model in tagging { Task { await model.updateSettings(SettingsPatch.set("hideTaggedThreads", .bool(hide))) } }
          }))
    }
  }
}

/// Searches kept on this Mac, newest first (searchQueryHistoryStore.ts), shared by the
/// thread list's field and the command palette.
@MainActor @Observable final class RecentSearches {
  static let shared = RecentSearches()
  private(set) var queries = UserDefaults.standard.stringArray(forKey: "threadSearchHistory") ?? []

  func remember(_ query: String) { save(SearchHistory.remember(queries, query)) }
  func clear() { save([]) }

  private func save(_ next: [String]) {
    guard next != queries else { return }
    queries = next
    UserDefaults.standard.set(next, forKey: "threadSearchHistory")
  }
}

/// Under the empty, focused search field.
struct RecentSearchList: View {
  let choose: (String) -> Void
  private let searches = RecentSearches.shared

  init(choose: @escaping (String) -> Void) { self.choose = choose }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Recent searches").font(.scaled(11, weight: .semibold)).foregroundStyle(.secondary)
        Spacer()
        Button("Clear") { searches.clear() }.buttonStyle(.plain).font(.scaled(11)).foregroundStyle(.secondary)
      }
      .padding(.vertical, Zoom.px(4))
      ForEach(searches.queries.prefix(5), id: \.self) { query in
        Button { choose(query) } label: {
          Label(query, systemImage: "clock").lineLimit(1).font(.scaled(12))
            .frame(maxWidth: .infinity, minHeight: Zoom.px(24), alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, Zoom.px(16))
    .padding(.bottom, Zoom.px(6))
  }
}
