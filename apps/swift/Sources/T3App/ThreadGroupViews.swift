import SwiftUI
import T3Core

/// contracts `ProjectIconColor` and the glyphs `ThreadGroupIconEditor` suggests.
@MainActor enum GroupIcon {
  static let colors = ProjectIconColor.names
  static let suggested = [
    "folder-code", "bug", "git-pull-request", "git-branch", "terminal", "code-xml", "list-todo", "calendar", "kanban", "briefcase",
    "target", "flag", "star", "heart", "rocket", "sparkles", "zap", "bot", "database", "server", "globe", "cloud", "layers", "blocks",
    "message-square", "users", "mail", "book-open", "palette", "lightbulb",
  ]

  static func color(_ name: String?) -> Color {
    name.map(ProjectIconColor.color) ?? .secondary
  }

  static func glyph(_ name: String?) -> Lucide { name.flatMap(Lucide.init(named:)) ?? .layers }
}

struct GroupIconView: View {
  let icon: JSON?
  var size: CGFloat = 16

  var body: some View {
    let color = GroupIcon.color(icon?["color"]?.string)
    Group {
      switch icon?["kind"]?.string {
      case "emoji": Text(icon?["emoji"]?.string ?? "").font(.scaled(size * 0.85))
      case "monogram":
        ProjectMonogram(text: icon?["text"]?.string ?? "", color: color, size: size)
      default: Icon(GroupIcon.glyph(icon?["name"]?.string), size: size).foregroundStyle(color)
      }
    }
    .frame(width: Zoom.px(size), height: Zoom.px(size))
    .accessibilityHidden(true)
  }
}

/// SidebarThreadGroup.tsx's heading: a collapsible row over its members.
struct ThreadGroupHeading: View {
  let group: ThreadGroup
  let section: ThreadListSection
  let members: [ThreadRow]
  let collapsed: Bool
  /// Holds the open thread.
  let active: Bool
  let now: Date
  let state: AppState
  let toggle: () -> Void
  @State private var hovered = false

  private var actions: GroupActions { GroupActions(state: state, group: group, section: section, rows: members) }

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Icon(.chevronDown, size: 12).rotationEffect(.degrees(collapsed ? -90 : 0)).foregroundStyle(Theme.InSidebar.mutedForeground)
      GroupIconView(icon: group.icon)
      Text(group.name).lineLimit(1).textStyle(.sm, .medium)
        .foregroundStyle(Theme.InSidebar.foreground.opacity(active || hovered ? 1 : 0.75))
        .frame(maxWidth: .infinity, alignment: .leading)
      if hovered {
        Menu { ThreadMenu { actions.groups } } label: {
          Icon(.ellipsis, size: 14).foregroundStyle(Theme.InSidebar.mutedForeground)
            .frame(width: Zoom.px(24), height: Zoom.px(24)).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Group actions for \(group.name)").accessibilityLabel("Group actions for \(group.name)")
      } else {
        HStack(spacing: Zoom.px(6)) {
          if let wake = sharedWake {
            Icon(.alarmClock, size: 12)
            Text(SnoozePreset.wakeLabel(wake, now: now)).textStyle(.xs)
          }
          if collapsed, let badge = Self.urgent(members) { ThreadBadgeIcon(badge: badge) } else { Text("\(members.count)").monospacedDigit().textStyle(.xs) }
        }
        .font(.scaled(12)).foregroundStyle(SidebarTone.secondary).fixedSize()
      }
    }
    .padding(.leading, Zoom.px(6)).padding(.trailing, Zoom.px(10))
    .frame(maxHeight: .infinity)
    .background(hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
    .contentShape(Rectangle())
    .padding(.top, Zoom.px(4))
    .onHover { hovered = $0 }
    .onTapGesture(perform: toggle)
    .contextMenu { ThreadMenu { actions.groups } }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("\(group.name), \(members.count) threads")
    .accessibilityHint(collapsed ? "Expands the group" : "Collapses the group")
  }

  /// Members that all wake together say so once, on the heading.
  private var sharedWake: Double? {
    guard section == .snoozed, let first = members.first?.wakesAt, members.allSatisfy({ $0.wakesAt == first }) else { return nil }
    return first
  }

  /// The member that needs the user most, as SidebarThreadGroup.tsx ranks them.
  static func urgent(_ members: [ThreadRow]) -> ThreadBadge? {
    let rank = { (row: ThreadRow) -> Int in
      switch row.status {
      case "input": 0
      case "approval": 1
      case "action", "request", "limited": 2
      case "failed": 3
      case "preparing", "working": 4
      case "waiting": 5
      default: row.unread ? 6 : 7
      }
    }
    return members.min { rank($0) < rank($1) }.flatMap { ThreadBadge($0) }
  }
}

/// SidebarThreadGroup.tsx's heading menu.
@MainActor struct GroupActions {
  let state: AppState
  let group: ThreadGroup
  let section: ThreadListSection
  let rows: [ThreadRow]

  var groups: [[ThreadMenuItem]] {
    let organiser = ThreadOrganiser.shared
    let run = { (id: String, title: String, icon: String, action: ThreadAction, rows: [ThreadRow]) in
      ThreadMenuItem(id: id, title: title, icon: icon) { organiser.run(action, rows, state: state) }
    }
    var status: [ThreadMenuItem] = []
    if section == .pinned {
      // Any pinned member, listed here or not, would bring the group back to Pinned.
      status.append(run("unpin", "Unpin group", "pin.slash", .unpin, state.members(of: group.id).filter {
        state.environment($0.environment)?.shell($0.threadId)?["pinnedAt"].map { !$0.isNull } == true
      }))
    } else if section == .active || section == .working {
      status.append(run("pin", "Pin group", "pin", .pin, rows))
    }
    if section == .settled {
      status.append(run("reopen", "Reopen group", "arrow.uturn.backward", .unsettle, rows))
    } else {
      status.append(run("settle", "Settle group", "checkmark.circle", .settle, rows))
      if section == .snoozed {
        status.append(run("wake", "Wake group", "alarm", .unsnooze, rows))
      } else if let model = rows.first.flatMap({ state.environment($0.environment) }) {
        let able = rows.filter { row in
          state.environment(row.environment)?.shell(row.threadId).map { Sidebar.canSnooze($0, now: Date()) } == true
        }
        if !able.isEmpty {
          status.append(
            ThreadMenuItem(id: "snooze", title: "Snooze group", icon: "moon.zzz", children: ThreadActions.snoozeItems(model) { until in
              organiser.run(.snooze(until: until), able, state: state)
            } custom: {
              organiser.sheet = .snooze(able, title: group.name)
            }))
        }
      }
    }
    return [
      newThread, status,
      [
        ThreadMenuItem(id: "edit", title: "Edit group", icon: "pencil") { organiser.sheet = .editGroup(group) },
        ThreadMenuItem(id: "ungroup", title: "Ungroup threads", icon: "rectangle.stack.badge.minus") {
          organiser.ungroup(group, state: state)
        },
      ],
    ].filter { !$0.isEmpty }
  }

  /// "New thread in group": one item per project that holds a member.
  private var newThread: [ThreadMenuItem] {
    var seen = Set<ProjectRef>()
    let targets = rows.compactMap { row -> ThreadMenuItem? in
      guard let projectId = row.projectId, let model = state.environment(row.environment), model.phase == .live,
        let project = model.project(projectId), (project["archivedAt"] ?? .null).isNull,
        seen.insert(ProjectRef(environment: row.environment, projectId: projectId)).inserted
      else { return nil }
      let name = model.isScratch(project) ? "No project" : project["title"]?.string ?? "Project"
      return ThreadMenuItem(
        id: "new-\(row.environment)-\(projectId)", title: state.environments.count > 1 ? "\(name) on \(state.label(model))" : name,
        icon: "square.and.pencil"
      ) {
        model.startDraft(projectId: projectId)
        model.draftGroup = group
      }
    }
    guard let first = targets.first else { return [] }
    if targets.count > 1 {
      return [ThreadMenuItem(id: "new", title: "New thread in group", icon: "square.and.pencil", children: targets)]
    }
    return [ThreadMenuItem(id: "new", title: "New thread in group", icon: "square.and.pencil", run: first.run)]
  }
}

/// ThreadGroupDialog.tsx "Add to group": pick a group or type a new one's name.
struct ThreadGroupPicker: View {
  let state: AppState
  let rows: [ThreadRow]
  let close: () -> Void
  @State private var name = ""
  @State private var draft = GroupIconDraft(icon: nil)
  @State private var selected: String?

  private var groups: [ThreadGroup] {
    let current = rows.count == 1 ? rows[0].group?.id : nil
    return state.joinableGroups.filter { group in
      group.id != current && (name.isEmpty || group.name.localizedStandardContains(name.trimmingCharacters(in: .whitespaces)))
    }
  }

  /// A name an existing group has joins that group instead of making a second one.
  private var target: ThreadGroup? {
    if let selected, let group = state.joinableGroups.first(where: { $0.id == selected }) { return group }
    guard let name = ThreadGroups.name(name) else { return nil }
    if let match = state.joinableGroups.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return match }
    guard case .some(let icon) = draft.icon else { return nil }
    return ThreadGroup(id: UUID().uuidString.lowercased(), name: name, icon: icon)
  }

  var body: some View {
    let isNew = selected == nil && !name.isEmpty && target.map { group in !state.joinableGroups.contains { $0.id == group.id } } ?? true
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("Add to group").font(.ui(.headline))
      TextField("Find or create a group", text: $name).textFieldStyle(.roundedBorder)
        .onChange(of: name) { selected = nil }
        .onSubmit(save)
      if !groups.isEmpty {
        List(groups, selection: $selected) { group in
          HStack(spacing: Zoom.px(8)) {
            GroupIconView(icon: group.icon)
            Text(group.name).lineLimit(1)
          }
          .tag(group.id)
        }
        .listStyle(.bordered)
        .frame(height: min(Zoom.px(200), CGFloat(groups.count) * Zoom.px(28) + Zoom.px(12)))
      }
      if isNew, ThreadGroups.name(name) != nil {
        Text("New group “\(ThreadGroups.name(name) ?? "")”").font(Theme.Text.xs).foregroundStyle(.secondary)
        GroupIconEditor(draft: $draft)
      }
      DialogButtons(verb: isNew && !name.isEmpty ? "Create Group" : "Add", enabled: target != nil, cancel: close, save: save)
    }
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(380))
  }

  private func save() {
    guard let group = target else { return }
    close()
    Task { await state.setGroup(group, for: rows) }
  }
}

/// ThreadGroupDialog.tsx "Edit group": name, icon and color.
struct ThreadGroupEditor: View {
  let state: AppState
  let group: ThreadGroup
  let close: () -> Void
  @State private var name: String
  @State private var draft: GroupIconDraft

  init(state: AppState, group: ThreadGroup, close: @escaping () -> Void) {
    self.state = state
    self.group = group
    self.close = close
    _name = State(initialValue: group.name)
    _draft = State(initialValue: GroupIconDraft(icon: group.icon))
  }

  private var edited: ThreadGroup? {
    guard let name = ThreadGroups.name(name), case .some(let icon) = draft.icon else { return nil }
    return ThreadGroup(id: group.id, name: name, icon: icon)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Edit group").font(.ui(.headline))
        Text("Change the group's name, icon, and color.").font(Theme.Text.xs).foregroundStyle(Theme.InSidebar.mutedForeground)
      }
      TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
      GroupIconEditor(draft: $draft)
      DialogButtons(verb: "Save", enabled: edited != nil, cancel: close, save: save)
    }
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(380))
  }

  private func save() {
    guard let edited else { return }
    close()
    Task { await state.editGroup(group, to: edited) }
  }
}

private struct DialogButtons: View {
  let verb: String
  let enabled: Bool
  let cancel: () -> Void
  let save: () -> Void

  var body: some View {
    HStack {
      Spacer()
      Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
      Button(verb, action: save).keyboardShortcut(.defaultAction).disabled(!enabled)
    }
  }
}

struct GroupIconDraft {
  enum Kind: Hashable { case symbol, emoji, letters }
  var kind = Kind.symbol
  var color = "blue"
  var symbol: String?
  var emoji = ""
  var letters = ""
  private let original: JSON?

  init(icon: JSON?) {
    original = icon
    color = icon?["color"]?.string ?? "blue"
    switch icon?["kind"]?.string {
    case "emoji":
      kind = .emoji
      emoji = icon?["emoji"]?.string ?? ""
    case "monogram":
      kind = .letters
      letters = icon?["text"]?.string ?? ""
    default: symbol = icon?["name"]?.string
    }
  }

  /// `.some(nil)` is a group without an icon; nil means what was typed is not valid.
  var icon: JSON?? {
    switch kind {
    case .symbol:
      return .some(symbol.map { ["kind": "lucide", "name": .string($0), "color": .string(color)] })
    case .emoji:
      if original?["emoji"]?.string == emoji { return .some(original) }
      return ThreadGroups.emoji(emoji).map { .some(["kind": "emoji", "emoji": .string($0)]) }
    case .letters:
      return ThreadGroups.monogram(letters).map { .some(["kind": "monogram", "text": .string($0), "color": .string(color)]) }
    }
  }
}

private struct GroupIconEditor: View {
  @Binding var draft: GroupIconDraft

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      Picker("Icon", selection: $draft.kind) {
        Text("Icon").tag(GroupIconDraft.Kind.symbol)
        Text("Emoji").tag(GroupIconDraft.Kind.emoji)
        Text("Letters").tag(GroupIconDraft.Kind.letters)
      }
      .pickerStyle(.segmented).labelsHidden()
      switch draft.kind {
      case .symbol:
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(4)), count: 10), spacing: Zoom.px(4)) {
          ForEach(GroupIcon.suggested, id: \.self) { name in
            let chosen = draft.symbol == name
            Button { draft.symbol = chosen ? nil : name } label: {
              Icon(GroupIcon.glyph(name), size: 16).foregroundStyle(GroupIcon.color(draft.color))
                .frame(width: Zoom.px(28), height: Zoom.px(28))
                .background(chosen ? GroupIcon.color(draft.color).opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(6)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(name).accessibilityLabel(name)
            .accessibilityAddTraits(chosen ? .isSelected : [])
          }
        }
      case .emoji: TextField("One emoji", text: $draft.emoji).textFieldStyle(.roundedBorder)
      case .letters: TextField("One or two letters", text: $draft.letters).textFieldStyle(.roundedBorder)
      }
      if draft.kind != .emoji {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Zoom.px(4)), count: 9), spacing: Zoom.px(6)) {
          ForEach(GroupIcon.colors, id: \.self) { name in
            Button { draft.color = name } label: {
              Circle().fill(GroupIcon.color(name)).frame(width: Zoom.px(18), height: Zoom.px(18))
                .overlay { Circle().strokeBorder(Theme.InSidebar.foreground.opacity(draft.color == name ? 0.8 : 0.1), lineWidth: draft.color == name ? 2 : 1) }
                .contentShape(Circle())
            }
            .buttonStyle(.plain).help(name.capitalized).accessibilityLabel(name.capitalized)
            .accessibilityAddTraits(draft.color == name ? .isSelected : [])
          }
        }
      }
    }
  }
}
