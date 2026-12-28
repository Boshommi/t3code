import SwiftUI
import T3Core

/// contracts `ProjectIconColor` and the glyphs `ThreadGroupIconEditor` suggests. SF Symbols
/// stand in for lucide's; a lucide name without one shows the default stack.
@MainActor enum GroupIcon {
  static let colors = [
    "gray", "red", "orange", "amber", "yellow", "lime", "green", "emerald", "teal", "cyan", "sky", "blue", "indigo", "violet",
    "purple", "fuchsia", "pink", "rose",
  ]
  static let symbols: KeyValuePairs = [
    "folder-code": "folder", "bug": "ladybug", "git-pull-request": "arrow.triangle.pull", "git-branch": "arrow.triangle.branch",
    "terminal": "terminal", "code-xml": "chevron.left.forwardslash.chevron.right", "list-todo": "checklist", "calendar": "calendar",
    "kanban": "rectangle.split.3x1", "briefcase": "briefcase", "target": "target", "flag": "flag", "star": "star",
    "heart": "heart", "rocket": "paperplane", "sparkles": "sparkles", "zap": "bolt", "bot": "cpu", "database": "cylinder.split.1x2",
    "server": "server.rack", "globe": "globe", "cloud": "cloud", "layers": "square.3.layers.3d", "blocks": "square.grid.2x2",
    "message-square": "bubble.left", "users": "person.2", "mail": "envelope", "book-open": "book", "palette": "paintpalette",
    "lightbulb": "lightbulb",
  ]

  static func color(_ name: String?) -> Color {
    guard let index = name.flatMap(colors.firstIndex) else { return .secondary }
    let (light, dark) = ProjectMonogram.colors[index]
    return Theme.adaptive(light: light, dark: dark)
  }

  static func symbol(_ name: String?) -> String { symbols.first { $0.key == name }?.value ?? "rectangle.stack" }
}

struct GroupIconView: View {
  let icon: JSON?
  var size: CGFloat = 14

  var body: some View {
    let color = GroupIcon.color(icon?["color"]?.string)
    Group {
      switch icon?["kind"]?.string {
      case "emoji": Text(icon?["emoji"]?.string ?? "").font(.scaled(size * 0.85))
      case "monogram":
        Text(icon?["text"]?.string ?? "").font(.scaled(size * 0.6, weight: .bold, design: .monospaced)).foregroundStyle(color)
          .frame(width: Zoom.px(size), height: Zoom.px(size))
          .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: Zoom.px(3)))
      default: Image(systemName: GroupIcon.symbol(icon?["name"]?.string)).font(.scaled(size * 0.8)).foregroundStyle(color)
      }
    }
    .frame(width: Zoom.px(size + 2), height: Zoom.px(size + 2))
    .accessibilityHidden(true)
  }
}

/// A group's heading in the thread list: a collapsible row over its members.
struct ThreadGroupHeading: View {
  let group: ThreadGroup
  let section: ThreadListSection
  let members: [ThreadRow]
  let collapsed: Bool
  let now: Date
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: Zoom.px(6)) {
        Image(systemName: "chevron.right").font(.scaled(9, weight: .semibold)).rotationEffect(.degrees(collapsed ? 0 : 90))
          .foregroundStyle(.secondary).frame(width: Zoom.px(10))
        GroupIconView(icon: group.icon)
        Text(group.name).font(.scaled(12, weight: .semibold)).lineLimit(1)
        Spacer(minLength: Zoom.px(4))
        HStack(spacing: Zoom.px(6)) {
          if let wake = sharedWake { Label(SnoozePreset.wakeLabel(wake, now: now), systemImage: "moon.zzz") }
          if collapsed, let status = Self.urgent(members) {
            Image(systemName: status.icon).foregroundStyle(status.color).help(status.label).accessibilityLabel(status.label)
          }
          Text("\(members.count)").monospacedDigit().accessibilityLabel("\(members.count) threads")
        }
        .font(.scaled(11)).foregroundStyle(.secondary).fixedSize()
      }
      .frame(minHeight: Zoom.px(24))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint(collapsed ? "Expands the group" : "Collapses the group")
  }

  /// Members that all wake together say so once, on the heading.
  private var sharedWake: Double? {
    guard section == .snoozed, let first = members.first?.wakesAt, members.allSatisfy({ $0.wakesAt == first }) else { return nil }
    return first
  }

  /// The member that needs the user most, as SidebarThreadGroup.tsx ranks them.
  static func urgent(_ members: [ThreadRow]) -> (icon: String, color: Color, label: String)? {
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
    return members.min { rank($0) < rank($1) }.flatMap(RowStatus.glyph)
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
      status.append(run("unpin", "Unpin Group", "pin.slash", .unpin, state.members(of: group.id).filter {
        state.environment($0.environment)?.shell($0.threadId)?["pinnedAt"].map { !$0.isNull } == true
      }))
    } else if section == .active || section == .working {
      status.append(run("pin", "Pin Group", "pin", .pin, rows))
    }
    if section == .settled {
      status.append(run("reopen", "Reopen Group", "arrow.uturn.backward", .unsettle, rows))
    } else {
      status.append(run("settle", "Settle Group", "checkmark.circle", .settle, rows))
      if section == .snoozed {
        status.append(run("wake", "Wake Group", "alarm", .unsnooze, rows))
      } else if let model = rows.first.flatMap({ state.environment($0.environment) }) {
        let able = rows.filter { row in
          state.environment(row.environment)?.shell(row.threadId).map { Sidebar.canSnooze($0, now: Date()) } == true
        }
        if !able.isEmpty {
          status.append(
            ThreadMenuItem(id: "snooze", title: "Snooze Group", icon: "moon.zzz", children: ThreadActions.snoozeItems(model) { until in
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
        ThreadMenuItem(id: "edit", title: "Edit Group…", icon: "pencil") { organiser.sheet = .editGroup(group) },
        ThreadMenuItem(id: "ungroup", title: "Ungroup Threads…", icon: "rectangle.stack.badge.minus") {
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
      return [ThreadMenuItem(id: "new", title: "New Thread in Group", icon: "square.and.pencil", children: targets)]
    }
    return [ThreadMenuItem(id: "new", title: "New Thread in Group", icon: "square.and.pencil", run: first.run)]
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
        Text("Change the group's name, icon, and color.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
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
          ForEach(GroupIcon.symbols.map(\.key), id: \.self) { name in
            let chosen = draft.symbol == name
            Button { draft.symbol = chosen ? nil : name } label: {
              Image(systemName: GroupIcon.symbol(name)).font(.scaled(13)).foregroundStyle(GroupIcon.color(draft.color))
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
                .overlay { Circle().strokeBorder(Theme.foreground.opacity(draft.color == name ? 0.8 : 0.1), lineWidth: draft.color == name ? 2 : 1) }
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
