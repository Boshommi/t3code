import SwiftUI
import T3Core

/// SidebarProjectScopeMenu.tsx: which projects and machines the list shows, drawn under its button.
struct SidebarScopeMenu: View {
  let state: AppState
  private let model = SidebarModel.shared
  @State private var query = ""
  @State private var highlight = 1
  @State private var filteringEnvironments = false
  @FocusState private var focused: Bool

  init(state: AppState) { self.state = state }

  private enum Entry: Identifiable {
    case add, all
    case project(ProjectSection)

    var id: String {
      switch self {
      case .add: "add"
      case .all: "all"
      case .project(let section): section.id
      }
    }

    var title: String {
      switch self {
      case .add: "Add project"
      case .all: "All projects"
      case .project(let section): section.title
      }
    }
  }

  private var entries: [Entry] {
    let all = [Entry.add, .all] + state.sidebar.filter { !$0.isArchived }.map(Entry.project)
    let query = query.trimmingCharacters(in: .whitespaces)
    return query.isEmpty ? all : all.filter { $0.title.localizedStandardContains(query) }
  }

  var body: some View {
    let entries = entries
    ZStack(alignment: .topLeading) {
      Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
      VStack(alignment: .leading, spacing: 0) {
        field(entries)
        if entries.isEmpty {
          Text("No matching projects.").font(.scaled(14)).foregroundStyle(Theme.mutedForeground)
            .frame(maxWidth: .infinity).padding(Zoom.px(8))
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in row(entry, highlighted: index == highlight, index) }
            }
            .padding(.horizontal, Zoom.px(4)).padding(.top, Zoom.px(4) + 0.5).padding(.bottom, Zoom.px(4))
          }
          .frame(height: min(Zoom.px(352), CGFloat(entries.count) * Zoom.px(32) + Zoom.px(8)))
          .onChange(of: highlight) { _, index in if let id = entries[safe: index]?.id { proxy.scrollTo(id) } }
        }
        if state.environments.count > 1 || !model.excluded.isEmpty { environments }
      }
      .padding(1)
      .frame(width: Zoom.px(286) + 2)
      .modifier(PopoverSurface())
      .offset(x: origin, y: Zoom.px(94))
    }
    .onAppear { focused = true }
  }

  /// Under the button, which sits 36 px left of the sidebar's inner edge.
  private var origin: CGFloat { Zoom.px((model.narrow ? SidebarModel.defaultWidth : model.width) - 64) }

  private func close() { model.scopeMenuOpen = false }

  private func field(_ entries: [Entry]) -> some View {
    TextField("", text: $query, prompt: Text("Search projects...").foregroundStyle(Theme.placeholder))
      .textFieldStyle(.plain).font(.scaled(14))
      .focused($focused)
      .frame(height: Zoom.px(26)).padding(.leading, Zoom.px(20))
      .overlay(alignment: .leading) { Icon(.search, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.55)) }
      .padding(.bottom, Zoom.px(7))
      .overlay(alignment: .bottom) { Rectangle().fill(focused ? Theme.ring : Theme.border.opacity(0.7)).frame(height: 1) }
      .padding(.horizontal, Zoom.px(12)).padding(.top, Zoom.px(9))
      .onChange(of: query) { highlight = 0 }
      .onKeyPress(.downArrow) { move(1, entries) }
      .onKeyPress(.upArrow) { move(-1, entries) }
      .onKeyPress(.escape) {
        close()
        return .handled
      }
      .onSubmit { if let entry = entries[safe: highlight] { choose(entry) } }
  }

  private func move(_ step: Int, _ entries: [Entry]) -> KeyPress.Result {
    if !entries.isEmpty { highlight = (highlight + step + entries.count) % entries.count }
    return .handled
  }

  /// ⇧ adds or removes a project and keeps the menu open.
  private func choose(_ entry: Entry) {
    switch entry {
    case .add:
      close()
      NotificationCenter.default.post(name: .addProject, object: nil)
    case .all:
      model.setScope([])
      close()
    case .project(let section):
      if NSEvent.modifierFlags.contains(.shift) {
        model.setScope(model.scope.contains(section.id) ? model.scope.filter { $0 != section.id } : model.scope + [section.id])
      } else {
        model.setScope([section.id])
        close()
      }
    }
  }

  private func row(_ entry: Entry, highlighted: Bool, _ index: Int) -> some View {
    HStack(spacing: Zoom.px(8)) {
      switch entry {
      case .add: Icon(.folderPlus, size: 16)
      case .all: Icon(.folder, size: 16).overlay(alignment: .bottomTrailing) { if model.scope.isEmpty { ChosenMark() } }
      case .project(let section):
        ProjectIconView(info: SidebarLookup(state).icon(section.representative.environment, section.representative.projectId))
          .overlay(alignment: .bottomTrailing) { if model.scope.contains(section.id) { ChosenMark() } }
      }
      Text(entry.title).lineLimit(1)
      Spacer(minLength: 0)
      if case .project(let section) = entry {
        if !section.otherEnvironments.isEmpty {
          Icon(.server, size: 14).foregroundStyle(Theme.mutedForeground).help("Also on \(section.otherEnvironments.joined(separator: ", "))")
        }
        if highlighted || section.isPinned, state.owner(of: section)?.canOrganiseProjects == true {
          RowButton(label: section.isPinned ? "Unpin \(section.title)" : "Pin \(section.title)", icon: section.isPinned ? .pinOff : .pin, idle: .pin, size: 14) {
            Task { await state.setProject(section) { ThreadOrganise.setProject($0, pinned: !section.isPinned) } }
          }
          .frame(width: Zoom.px(24), height: Zoom.px(24))
        }
        if highlighted {
          RowButton(label: "Project settings for \(section.title)", icon: .settings, size: 14) { settings() }
            .frame(width: Zoom.px(24), height: Zoom.px(24))
        }
      }
    }
    .font(.scaled(14)).foregroundStyle(Theme.foreground)
    .padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(4))
    .frame(height: Zoom.px(32))
    .background(highlighted ? Theme.foreground.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
    .contentShape(Rectangle())
    .onHover { if $0 { highlight = index } }
    .onTapGesture { choose(entry) }
    .contextMenu { if case .project = entry { Button("Project settings", action: settings) } }
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
  }

  private func settings() {
    close()
    NotificationCenter.default.post(name: .showSettings, object: SettingsPage.projects)
  }

  // MARK: - Environments

  private var environments: some View {
    let shown = state.environments.filter { !model.excluded.contains($0.key) }
    let every = shown.count == state.environments.count
    let label = every ? "All environments" : shown.isEmpty ? "No environments" : shown.count == 1 ? state.label(shown[0]) : "\(shown.count) environments"
    return VStack(alignment: .leading, spacing: 0) {
      MenuLine(label: label, icon: { Icon(.server, size: 16).foregroundStyle(Theme.mutedForeground) }, trailing: {
        Icon(filteringEnvironments ? .chevronUp : .chevronDown, size: 14).foregroundStyle(Theme.mutedForeground)
      }) { filteringEnvironments.toggle() }
      if filteringEnvironments {
        MenuLine(label: "All environments", icon: { CheckMark(on: every, some: !shown.isEmpty) }, trailing: {}) {
          model.excluded = every ? state.environments.map(\.key) : []
        }
        ForEach(state.environments, id: \.key) { environment in
          MenuLine(label: state.label(environment), icon: {
            CheckMark(on: !model.excluded.contains(environment.key), some: false)
            MachineIcon(kind: environment.machineKind).foregroundStyle(Theme.mutedForeground)
          }, trailing: { if environment.serverIsLocal { Text("This machine").font(.scaled(12)).foregroundStyle(Theme.mutedForeground) } }) {
            if let index = model.excluded.firstIndex(of: environment.key) { model.excluded.remove(at: index) } else { model.excluded.append(environment.key) }
          }
        }
      }
    }
    .padding(Zoom.px(4))
    .overlay(alignment: .top) { Rectangle().fill(Theme.border.opacity(0.7)).frame(height: 1) }
  }
}

private struct MenuLine<Leading: View, Trailing: View>: View {
  let label: String
  @ViewBuilder let icon: Leading
  @ViewBuilder let trailing: Trailing
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(8)) {
        icon
        Text(label).lineLimit(1)
        Spacer(minLength: 0)
        trailing
      }
      .font(.scaled(14)).foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(28))
      .background(hovered ? Theme.foreground.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(4)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

private struct CheckMark: View {
  let on: Bool
  let some: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Zoom.px(4))
    shape.fill(on || some ? Theme.primary : .clear).overlay { if !on, !some { shape.strokeBorder(Theme.input) } }
      .overlay { if on { Icon(.check, size: 12, strokeWidth: 3).foregroundStyle(.white) } else if some { Icon(.minus, size: 12, strokeWidth: 3).foregroundStyle(.white) } }
      .frame(width: Zoom.px(16), height: Zoom.px(16))
  }
}

/// A white check on a primary disc at the corner of a chosen project's icon.
private struct ChosenMark: View {
  var body: some View {
    Icon(.check, size: 8, strokeWidth: 4).foregroundStyle(.white)
      .frame(width: Zoom.px(12), height: Zoom.px(12))
      .background(Theme.primary, in: Circle())
      .background { Circle().fill(Theme.card).padding(-2) }
      .offset(x: Zoom.px(4), y: Zoom.px(4))
      .accessibilityLabel("Shown")
  }
}

/// `ComboboxPopup`: an opaque card with a hairline and a soft shadow.
struct PopoverSurface: ViewModifier {
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg)
    content.clipShape(shape).background(Theme.popover, in: shape).overlay { shape.strokeBorder(Theme.foreground.opacity(0.1)) }
      .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
  }
}
