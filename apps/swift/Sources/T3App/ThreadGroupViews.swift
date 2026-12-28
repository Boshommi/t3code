import SwiftUI
import T3Core

/// contracts `ProjectIconColor` and a saved glyph.
@MainActor enum GroupIcon {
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
  @State private var menuOpen = false

  private var actions: GroupActions { GroupActions(state: state, group: group, section: section, rows: members) }

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Icon(.chevronDown, size: 12).rotationEffect(.degrees(collapsed ? -90 : 0)).foregroundStyle(Theme.InSidebar.mutedForeground)
      GroupIconView(icon: group.icon)
      Text(group.name).lineLimit(1).textStyle(.sm, .medium)
        .foregroundStyle(Theme.InSidebar.foreground.opacity(active || hovered ? 1 : 0.75))
        .frame(maxWidth: .infinity, alignment: .leading)
      if hovered || menuOpen {
        WebMenu(align: .end, isOpen: $menuOpen) { actions.groups } label: {
          Icon(.ellipsis, size: 14).foregroundStyle(Theme.InSidebar.mutedForeground)
            .frame(width: Zoom.px(24), height: Zoom.px(24)).contentShape(Rectangle())
        }
        .buttonStyle(.webBare).fixedSize()
        .webTooltip("Group actions for \(group.name)", describes: false).accessibilityLabel("Group actions for \(group.name)")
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
    .background(hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: rounded(Theme.Radius.md))
    .contentShape(Rectangle())
    .padding(.top, Zoom.px(4))
    .onHover { hovered = $0 }
    .onTapGesture(perform: toggle)
    .webContextMenu { actions.groups }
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
    let run = { (id: String, title: String, icon: Lucide, action: ThreadAction, rows: [ThreadRow]) in
      ThreadMenuItem(id: id, title: title, icon: icon) { organiser.run(action, rows, group: group, state: state) }
    }
    var status: [ThreadMenuItem] = []
    if section == .pinned {
      // Any pinned member, listed here or not, would bring the group back to Pinned.
      status.append(run("unpin", "Unpin group", .pinOff, .unpin, state.members(of: group.id).filter {
        state.environment($0.environment)?.shell($0.threadId)?["pinnedAt"].map { !$0.isNull } == true
      }))
    } else if section == .active || section == .working {
      status.append(run("pin", "Pin group", .pin, .pin, rows))
    }
    if section == .settled {
      status.append(run("reopen", "Reopen group", .circleCheck, .unsettle, rows))
    } else {
      status.append(run("settle", "Settle group", .circleCheck, .settle, rows))
      if section == .snoozed {
        status.append(run("wake", "Wake group", .clock, .unsnooze, rows))
      } else if let model = rows.first.flatMap({ state.environment($0.environment) }) {
        let able = rows.filter { row in
          state.environment(row.environment)?.shell(row.threadId).map { Sidebar.canSnooze($0, now: Date()) } == true
        }
        if !able.isEmpty {
          status.append(
            ThreadMenuItem(id: "snooze", title: "Snooze group", icon: .clock, children: ThreadActions.snoozeItems(model) { until in
              organiser.run(.snooze(until: until), able, state: state)
            } custom: {
              organiser.sheet = .snooze(able)
            }))
        }
      }
    }
    return [
      newThread, status,
      [
        ThreadMenuItem(id: "edit", title: "Edit group", icon: .pencil) { organiser.sheet = .editGroup(group) },
        ThreadMenuItem(id: "ungroup", title: "Ungroup threads", icon: .ungroup) {
          organiser.sheet = .ungroup(group)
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
        icon: .squarePen
      ) {
        model.startDraft(projectId: projectId)
        model.draftGroup = group
      }
    }
    guard let first = targets.first else { return [] }
    if targets.count > 1 {
      return [ThreadMenuItem(id: "new", title: "New thread in group", icon: .squarePen, children: targets)]
    }
    return [ThreadMenuItem(id: "new", title: "New thread in group", icon: .squarePen, run: first.run)]
  }
}
