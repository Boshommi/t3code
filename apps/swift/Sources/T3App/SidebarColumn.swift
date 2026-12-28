import SwiftUI
import T3Core

/// SidebarChrome.tsx: the header row, a page's own navigation, and the footer.
struct SidebarFrame<Content: View>: View {
  let state: AppState
  /// Settings and Issues offer one way back instead of the footer's links.
  let back: (() -> Void)?
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      SidebarTitleBar(state: state)
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
      if let model = state.current { SidebarProviderUpdatePill(model: model).id(model.key) }
      SidebarFooter(state: state, back: back)
    }
    .background(Theme.InSidebar.sidebar)
  }
}

/// The search row over the threads, or over what a search found.
struct SidebarColumn: View {
  let state: AppState
  private let model = SidebarModel.shared
  @State private var search = SidebarSearch()
  @FocusState private var searching: Bool

  init(state: AppState) { self.state = state }

  var body: some View {
    let scoped = model.scopedSections(state)
    let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: 0) {
          SidebarSearchField(model: model, search: search, state: state, focused: $searching)
          Spacer(minLength: Zoom.px(4))
          ScopeButton(state: state, model: model, scoped: scoped)
          SidebarIconButton(label: newThreadLabel, size: 28, icon: .squarePen) {
            _ = Shortcuts.shared.run(NSEvent.modifierFlags.contains(.shift) ? "chat.newLocal" : "chat.new", in: NSApp.mainWindow)
          }
        }
        .padding(.trailing, Zoom.px(0))
        if !scoped.isEmpty { ScopeChip(title: scoped.map(\.title).joined(separator: ", ")) { model.setScope([]) } }
      }
      .padding(Zoom.px(8))
      if !query.isEmpty {
        SidebarSearchResults(search: search, state: state, query: query)
      } else if searching, !RecentSearches.shared.queries.isEmpty {
        RecentSearchList(search: search) { model.query = $0 }
      } else {
        SidebarThreadList(state: state)
      }
    }
    .modifier(SidebarFolderDrop(state: state))
    .task(id: query) { await search.run(query, state: state) }
    .onChange(of: state.sidebar, initial: true) { model.dropStaleScope(state) }
  }

  private var newThreadLabel: String {
    let new = Shortcuts.shared.label("chat.new").map { "New thread (\($0))" } ?? "New thread"
    let local = Shortcuts.shared.label("chat.newLocal").map { " (\($0))" } ?? ""
    return "\(new)\nNew thread in current project: Shift+click\(local)"
  }
}

/// `SidebarProjectScopeMenu`'s trigger: the filter icon, or the icons of the chosen projects.
private struct ScopeButton: View {
  let state: AppState
  let model: SidebarModel
  let scoped: [ProjectSection]
  @State private var hovered = false

  var body: some View {
    Button { model.scopeMenuOpen.toggle() } label: {
      Group {
        if scoped.isEmpty {
          Icon(.listFilter, size: 16)
        } else {
          let lookup = SidebarLookup(state)
          HStack(spacing: -Zoom.px(4)) {
            ForEach(scoped.prefix(2)) { section in
              ProjectIconView(
                info: lookup.icon(section.representative.environment, section.representative.projectId), size: scoped.count == 1 ? 16 : 14)
            }
          }
        }
      }
      .foregroundStyle(hovered || model.scopeMenuOpen ? Theme.InSidebar.foreground : SidebarTone.control)
      .frame(width: Zoom.px(28), height: Zoom.px(28))
      .background(hovered || model.scopeMenuOpen ? Theme.InSidebar.sidebarRowHover : .clear, in: rounded(Zoom.px(8)))
      .overlay(alignment: .topTrailing) {
        if !model.excluded.isEmpty {
          Circle().fill(Theme.InSidebar.warning).frame(width: Zoom.px(6), height: Zoom.px(6)).padding(Zoom.px(3))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .webTooltip(label, describes: false).accessibilityLabel(label)
  }

  private var label: String { scoped.isEmpty ? "Projects" : "Projects: \(scoped.map(\.title).joined(separator: ", "))" }
}

/// The chosen projects under the search row; its button lists every project again.
private struct ScopeChip: View {
  let title: String
  let clear: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: clear) {
      HStack(spacing: Zoom.px(4)) {
        Icon(.listFilter, size: 12)
        Text(title).lineLimit(1)
        Icon(.x, size: 12)
      }
      .font(.scaled(12, weight: .medium)).foregroundStyle(hovered ? Theme.InSidebar.foreground : Theme.InSidebar.mutedForeground)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(24))
      .background(hovered ? Theme.InSidebar.accent : .clear, in: rounded(Theme.Radius.md))
      .overlay { rounded(Theme.Radius.md).strokeBorder(Theme.InSidebar.input) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .webTooltip("Show all projects", describes: false).accessibilityLabel("Show all projects")
  }
}
