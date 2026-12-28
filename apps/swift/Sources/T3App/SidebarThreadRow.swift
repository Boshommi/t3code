import SwiftUI
import T3Core

/// What a row shows about its surroundings, looked up by the list.
struct RowContext: Equatable {
  var project = ProjectIconInfo(title: "")
  var environment = ""
  var machine = "laptop"
  /// Drivers of `ThreadRow.providers`, for their marks.
  var drivers: [String] = []
  var connection = ConnectionPhase.live
  /// The machine's shortage this thread's agent takes part in.
  var pressure: String?
}

/// SidebarThreadRow.tsx, as a card, one line, or a member under its group's heading.
struct SidebarThreadRow: View, Equatable {
  let thread: ThreadRow
  let section: ThreadListSection
  let style: SidebarItem.Style
  let context: RowContext
  let layout: SidebarRowLayout
  /// The time or wake label, so the shared minute tick repaints only rows whose label changed.
  let time: String
  let active: Bool
  let picked: Bool
  let focused: Bool
  let renaming: Bool
  let jump: String?
  let state: AppState
  @State private var pointed = false
  @State private var menuOpen = false
  @State private var fileOver = false
  private var hovered: Bool { pointed || menuOpen }

  nonisolated static func == (a: Self, b: Self) -> Bool {
    a.thread == b.thread && a.section == b.section && a.style == b.style && a.context == b.context && a.layout == b.layout
      && a.time == b.time && a.active == b.active && a.picked == b.picked && a.focused == b.focused && a.renaming == b.renaming
      && a.jump == b.jump
  }

  private var badge: ThreadBadge? { ThreadBadge(thread, connection: context.connection) }
  private var parked: Bool { section == .settled || section == .snoozed }
  private var recedes: Bool { RowStatus.recedes(thread, active: active, picked: picked) }

  var body: some View {
    surface
      .contentShape(rounded(Theme.Radius.md))
      .onHover { pointed = $0 }
      .onDrop(of: [.fileURL], isTargeted: $fileOver) { _ in
        let (files, folders) = SidebarFolderDrop.dropped()
        if !files.isEmpty { ComposerInbox.attach(files, to: thread, state: state) }
        SidebarFolderDrop.add(folders, state: state)
        return true
      }
      .onAppear { if Debug.environment["T3_HOVER_ROW"] == thread.title { pointed = true } }
      .accessibilityElement(children: .combine)
      .accessibilityLabel([thread.title, badge?.label ?? time, context.project.title].joined(separator: ", "))
      .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
  }

  @ViewBuilder private var surface: some View {
    switch style {
    case .card:
      card.padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8))
        .modifier(RowSurface(hovered: hovered || fileOver, filesOver: fileOver, active: active, picked: picked, focused: focused))
        .opacity(thread.running && recedes && !hovered ? 0.7 : 1)
        .padding(.vertical, Zoom.px(2))
    case .slim:
      slim.padding(.horizontal, Zoom.px(10)).frame(maxHeight: .infinity)
        .modifier(RowSurface(hovered: hovered || fileOver, filesOver: fileOver, active: active, picked: picked, focused: focused))
    case .member(let last, let activeGroup):
      member.padding(.leading, Zoom.px(12)).padding(.trailing, Zoom.px(10)).frame(maxHeight: .infinity)
        .modifier(RowSurface(hovered: hovered || fileOver, filesOver: fileOver, active: active, picked: picked, focused: focused))
        .opacity(thread.running && recedes && !hovered ? 0.7 : 1)
        .padding(.leading, Zoom.px(20))
        .background(alignment: .topLeading) { GroupRail(last: last, lit: activeGroup) }
    }
  }

  // MARK: - Card

  private var card: some View {
    let lines = RowLines(layout, thread)
    let agents = lines.middleFolds || lines.bottomFolds
    let titleTop = layout.top.contains { $0.item == .title }
    return VStack(alignment: .leading, spacing: 0) {
      line(layout.top, height: 20, lines, extraAgents: agents && titleTop)
      if !lines.middleFolds {
        line(layout.middle, height: layout.middle.contains(where: isWrapped) ? 40 : 20, lines, extraAgents: agents).padding(.top, Zoom.px(4))
      }
      if !lines.bottomFolds {
        let title = layout.bottom.contains { $0.item == .title }
        line(layout.bottom, height: title ? (layout.bottom.contains(where: isWrapped) ? 40 : 20) : 16, lines, extraAgents: agents && title)
          .padding(.top, Zoom.px(2))
      }
    }
  }

  private func isWrapped(_ token: SidebarRowLayout.Token) -> Bool { token.item == .title && token.form == "wrap" }

  private func line(
    _ tokens: [SidebarRowLayout.Token], height: CGFloat, _ lines: RowLines, extraAgents: Bool
  ) -> some View {
    let shown = tokens.filter { $0.item == .spacer || lines.has($0.item) }
    let holdsTitle = tokens.contains { $0.item == .title }
    let endsWithTime = shown.last?.item == .time
    return HStack(spacing: Zoom.px(6)) {
      ForEach(endsWithTime ? Array(shown.dropLast()) : shown) { item($0) }
      if tokens.first?.item != .projectIcon, tokens == layout.top, !tokens.contains(where: { $0.item == .projectIcon }) { markers }
      if !shown.contains(where: { $0.item == .spacer }), !holdsTitle { Spacer(minLength: 0) }
      if extraAgents, holdsTitle { ProviderStack(drivers: context.drivers) }
      if endsWithTime || tokens == layout.top { slot.padding(.leading, Zoom.px(2)) }
    }
    .font(.scaled(12)).foregroundStyle(secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: Zoom.px(height))
  }

  @ViewBuilder private func item(_ token: SidebarRowLayout.Token) -> some View {
    switch token.item {
    case .title: title(lines: token.form == "wrap" ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
    case .projectIcon:
      ProjectIconView(info: context.project)
      markers
    case .projectName: Text(context.project.title).lineLimit(1).textStyle(.xs)
    case .environment: named(context.environment, compact: token.form == "compact") { MachineIcon(kind: context.machine, size: 14) }
    case .branch:
      named(thread.branch ?? thread.worktreePath.map { ($0 as NSString).lastPathComponent } ?? "", compact: token.form == "compact") {
        Icon(thread.worktreePath == nil ? .gitBranch : .folderGit2, size: 14)
      }
    case .pullRequest: if let pull = thread.pullRequest { PullRequestMark(badge: pull) }
    case .issues: count(thread.issues, .circleDot, "linked issue")
    case .agents: ProviderStack(drivers: context.drivers)
    case .subagents: count(thread.subagents, .bot, thread.subagents == 1 ? "subagent running" : "subagents running")
    case .time: Text(badge?.label ?? time).lineLimit(1).textStyle(.xs)
    case .spacer: Spacer(minLength: 0)
    case .terminals: EmptyView()
    }
  }

  @ViewBuilder private var markers: some View {
    if section == .pinned || thread.section == .pinned { pin }
    if let pressure = context.pressure {
      Icon(.triangleAlert, size: 12).foregroundStyle(ThreadBadge.Tone.warningText).webTooltip(pressure, describes: false).accessibilityLabel(pressure)
    }
  }

  private var pin: some View {
    RowButton(label: "Unpin thread", icon: .pinOff, idle: .pin, size: 12) { run(.unpin) }
  }

  private func named(_ text: String, compact: Bool, @ViewBuilder icon: () -> some View) -> some View {
    HStack(spacing: Zoom.px(6)) {
      icon().foregroundStyle(SidebarTone.icon)
      if !compact { Text(text).lineLimit(1).truncationMode(.middle).textStyle(.xs) }
    }
    .webTooltip(compact ? text : nil)
  }

  private func count(_ value: Int, _ icon: Lucide, _ label: String) -> some View {
    HStack(spacing: Zoom.px(4)) {
      Icon(icon, size: 14).foregroundStyle(SidebarTone.icon)
      Text("\(value)").monospacedDigit().textStyle(.xs)
    }
    .fixedSize().webTooltip("\(value) \(label)")
  }

  // MARK: - Title

  private var secondary: Color { SidebarTone.secondary }

  private var titleColor: Color {
    let base = Theme.InSidebar.foreground
    if parked {
      if hovered || active || thread.woke || thread.needsAttention { return base }
      return recedes ? SidebarTone.secondary : thread.unread ? Theme.InSidebar.mutedForeground : base.opacity(0.7)
    }
    return hovered || !recedes ? base : base.opacity(0.75)
  }

  @ViewBuilder private func title(lines: Int = 1) -> some View {
    if renaming {
      RenameField(title: thread.title) { next in
        SidebarModel.shared.renaming = nil
        if let next, next != thread.title { run(.rename(next)) }
      }
    } else {
      Text(thread.title).lineLimit(lines).textStyle(.sm, recedes || (parked && !active) ? .regular : .medium)
        .foregroundStyle(titleColor)
    }
  }

  // MARK: - Status slot

  /// The status, time or number shortcut; hovering shows what the row can do instead.
  @ViewBuilder private var slot: some View {
    if let jump {
      JumpHint(label: jump)
    } else if hovered, !renaming {
      actions
    } else if let badge {
      HStack(spacing: Zoom.px(4)) {
        ThreadBadgeIcon(badge: badge)
        Text(badge.label).textStyle(.xs, .medium)
        if let since = badge.since { WorkingDuration(since: since).textStyle(.xs, .medium) }
      }
     .foregroundStyle(badge.color).fixedSize()
    } else {
      Text(time).monospacedDigit().textStyle(.xs).foregroundStyle(secondary).fixedSize()
    }
  }

  private var canSnooze: Bool {
    guard !parked, let shell = state.environment(thread.environment)?.shell(thread.threadId) else { return false }
    return Sidebar.canSnooze(shell, now: Date())
  }

  @ViewBuilder private var actions: some View {
    HStack(spacing: 0) {
      switch section {
      case .settled: RowButton(label: "Un-settle thread", icon: .undo2, size: 14, pad: 6) { run(.unsettle) }
      case .snoozed: RowButton(label: "Wake thread now", icon: .alarmClockOff, size: 12, pad: 6) { run(.unsnooze) }
      default:
        if canSnooze { SnoozeButton(thread: thread, state: state, isOpen: $menuOpen) }
        RowButton(label: "Settle thread", icon: .check, text: style == .card ? "Settle" : nil, size: 14, pad: 6) { run(.settle) }
      }
    }
    .padding(.trailing, Zoom.px(-4))
    .fixedSize()
  }

  private func run(_ action: ThreadAction) { ThreadOrganiser.shared.run(action, [thread], state: state) }

  // MARK: - One line

  private var slim: some View {
    let quiet = !(active && section == .snoozed) && !hovered
    return HStack(spacing: Zoom.px(10)) {
      ProjectIconView(info: context.project).saturation(quiet ? 0 : 1).opacity(quiet ? 0.4 : 1)
      title().frame(maxWidth: .infinity, alignment: .leading)
      if thread.section == .pinned { pin }
      if thread.issues > 0 { count(thread.issues, .circleDot, "linked issue") }
      Group {
        if jump == nil, !hovered || renaming {
          if section == .snoozed {
            HStack(spacing: Zoom.px(4)) {
              Icon(.alarmClock, size: 12)
              Text(time).monospacedDigit().textStyle(.xs)
            }
            .foregroundStyle(ThreadBadge.Tone.infoText)
          } else {
            Text(time).monospacedDigit().textStyle(.xs).foregroundStyle(secondary)
          }
        } else {
          slot
        }
      }
      .font(.scaled(12)).fixedSize().frame(minWidth: Zoom.px(32), alignment: .trailing)
    }
    .font(.scaled(12)).foregroundStyle(secondary)
  }

  // MARK: - Group member

  private var member: some View {
    let lines = RowLines(layout, thread)
    let meta = parked ? [] : lines.memberMeta
    return VStack(alignment: .leading, spacing: Zoom.px(2)) {
      HStack(spacing: Zoom.px(10)) {
        ProjectIconView(info: context.project)
        title().frame(maxWidth: .infinity, alignment: .leading)
        if jump != nil || hovered {
          slot
        } else if let badge {
          ThreadBadgeIcon(badge: badge)
        } else {
          Text(time).monospacedDigit().textStyle(.xs).foregroundStyle(secondary).fixedSize()
        }
      }
      .frame(height: Zoom.px(24))
      if !meta.isEmpty {
        let trailing: [SidebarRowLayout.Item] = [.pullRequest, .agents]
        HStack(spacing: Zoom.px(6)) {
          ForEach(meta.filter { !trailing.contains($0.item) }) { item($0) }
          Spacer(minLength: 0)
          ForEach(meta.filter { trailing.contains($0.item) }) { item($0) }
        }
        .padding(.leading, Zoom.px(26))
        .frame(height: Zoom.px(16))
      }
    }
    .font(.scaled(12)).foregroundStyle(secondary)
  }
}

/// Colours the sidebar mixes from the theme's own.
enum SidebarTone {
  static var secondary: Color { Theme.InSidebar.secondaryLabel }
  static var icon: Color { Theme.InSidebar.iconMuted }
  /// Header and footer icons: `text-muted-foreground/85`.
  static var control: Color { Theme.InSidebar.mutedForeground.opacity(0.85) }
  /// `--sidebar-row-active`: under the pointer the open row keeps this.
  static var active: Color { Theme.InSidebar.sidebarRowSelected }
}

/// A row's fill, focus ring and the bar that marks the open thread.
private struct RowSurface: ViewModifier {
  let hovered: Bool
  let filesOver: Bool
  let active: Bool
  let picked: Bool
  let focused: Bool
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let shape = rounded(Theme.Radius.md)
    let picked = picked && !active
    content
      .background(picked ? Theme.InSidebar.sidebarRowSelected : hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: shape)
      .overlay { if picked, scheme == .light { shape.strokeBorder(Theme.InSidebar.sidebarBorder.opacity(0.7), lineWidth: 1) } }
      .overlay { if focused { shape.strokeBorder(Theme.InSidebar.primary, lineWidth: 2) } }
      .overlay { if filesOver { shape.strokeBorder(Theme.InSidebar.primary.opacity(0.7), lineWidth: 1) } }
      .overlay(alignment: .leading) {
        if active {
          UnevenRoundedRectangle(bottomTrailingRadius: Zoom.px(4), topTrailingRadius: Zoom.px(4))
            .fill(Theme.InSidebar.success).frame(width: Zoom.px(4), height: Zoom.px(20))
        }
      }
  }
}

/// The line from a group's heading down its members.
private struct GroupRail: View {
  let last: Bool
  let lit: Bool

  var body: some View {
    GeometryReader { row in
      let (x, elbow, radius) = (Zoom.px(12) + 0.5, Zoom.px(18), Zoom.px(6))
      Path { path in
        path.move(to: CGPoint(x: x, y: -Zoom.px(1)))
        path.addLine(to: CGPoint(x: x, y: elbow - radius))
        path.addQuadCurve(to: CGPoint(x: x + radius, y: elbow), control: CGPoint(x: x, y: elbow))
        path.addLine(to: CGPoint(x: x + Zoom.px(8), y: elbow))
        if !last {
          path.move(to: CGPoint(x: x, y: elbow - radius))
          path.addLine(to: CGPoint(x: x, y: row.size.height))
        }
      }
      .stroke(Theme.InSidebar.foreground.opacity(lit ? 0.4 : 0.2), lineWidth: 1)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The current provider's mark over up to two earlier ones. A one-colour mark takes the muted text colour, as `currentColor` does.
struct ProviderStack: View {
  let drivers: [String]

  var body: some View {
    HStack(spacing: -Zoom.px(6)) {
      ForEach(drivers.indices, id: \.self) { index in
        let current = index == drivers.count - 1
        ProviderMarkView(driver: drivers[index])
          .frame(width: Zoom.px(current ? 14 : 12), height: Zoom.px(current ? 14 : 12))
          .grayscale(current ? 0 : 1).opacity((current ? 0.6 : 0.35) * (drivers[index] == "codex" ? 0.67 : 1))
      }
    }
    .accessibilityHidden(true)
  }
}

/// ThreadPullRequestBadge: the linked pull request's number, or how many there are.
struct PullRequestMark: View {
  let badge: PullRequestBadge

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Icon(glyph, size: 14)
      Text(badge.text).monospacedDigit().textStyle(.xs)
    }
    .foregroundStyle(badge.color).fixedSize()
  }

  private var glyph: Lucide {
    if badge.kind == .stack { return .layers }
    return Self.glyph(badge.state)
  }

  static func glyph(_ state: String?) -> Lucide {
    switch state {
    case "merged": .gitMerge
    case "closed": .gitPullRequestClosed
    case "draft": .gitPullRequestDraft
    default: .gitPullRequestArrow
    }
  }
}

/// A row's own small control: it acts without opening the row.
struct RowButton: View {
  let label: String
  let icon: Lucide
  /// Shown until the pointer is on it.
  var idle: Lucide?
  var text: String?
  let size: CGFloat
  var pad: CGFloat = 0
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Zoom.px(4)) {
        Icon(hovered ? icon : idle ?? icon, size: size)
        if let text { Text(text).textStyle(.xs) }
      }
      .foregroundStyle(hovered ? Theme.InSidebar.foreground : Theme.InSidebar.mutedForeground.opacity(idle == nil ? 1 : 0.65))
      .padding(.horizontal, Zoom.px(pad))
      .frame(height: pad > 0 ? Zoom.px(20) : nil)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .webTooltip(label, describes: false)
    .accessibilityLabel(label)
  }
}

/// The clock on a hovered row; its menu holds the server's snooze times.
private struct SnoozeButton: View {
  let thread: ThreadRow
  let state: AppState
  /// The row keeps its actions while the menu is open.
  @Binding var isOpen: Bool
  @State private var hovered = false

  var body: some View {
    // `align=end` flips at the window's edge, which the sidebar always is.
    WebMenu(align: .start, isOpen: $isOpen) {
      if thread.woke {
        WebMenuItem("Dismiss Woke notification") { ThreadOrganiser.shared.run(.visit, [thread], state: state) }
        WebMenuDivider()
      }
      if let model = state.environment(thread.environment) {
        for preset in SnoozePreset.all(model.serverSettings["snoozePresets"], now: Date(), time: ClientSettings.formatTime) {
          WebMenuItem(preset.label, detail: preset.when.isEmpty ? nil : preset.when) {
            ThreadOrganiser.shared.run(.snooze(until: preset.picked(at: Date())), [thread], state: state)
          }
        }
        WebMenuDivider()
        WebMenuItem("Custom…") { ThreadOrganiser.shared.sheet = .snooze([thread]) }
      }
    } label: {
      Icon(.clock, size: 12).foregroundStyle(hovered || isOpen ? Theme.InSidebar.foreground : Theme.InSidebar.mutedForeground)
        .frame(width: Zoom.px(24), height: Zoom.px(20)).contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovered = $0 }
    .fixedSize()
    .webTooltip("Snooze thread", describes: false)
    .accessibilityLabel("Snooze thread")
  }
}

/// "⌘1" while ⌘ is held (`Kbd`).
private struct JumpHint: View {
  let label: String

  var body: some View {
    Text(label).textStyle(.xs, .medium).foregroundStyle(Theme.InSidebar.mutedForeground)
      .padding(.horizontal, Zoom.px(4)).frame(minWidth: Zoom.px(20)).frame(height: Zoom.px(20))
      .background(Theme.InSidebar.foreground.opacity(0.07), in: rounded(Zoom.px(4)))
      .fixedSize()
  }
}

/// The title being edited in its row: Return or leaving it saves, Escape does not.
private struct RenameField: View {
  let title: String
  let done: (String?) -> Void
  @State private var text = ""
  @State private var finished = false
  @FocusState private var focused: Bool

  var body: some View {
    TextField("Thread title", text: $text)
      .textFieldStyle(.plain).labelsHidden()
      .font(.scaled(14, weight: .medium)).foregroundStyle(Theme.InSidebar.cardForeground)
      .padding(.horizontal, Zoom.px(4)).frame(height: Zoom.px(20))
      .background(Theme.InSidebar.card, in: rounded(Theme.Radius.sm))
      .overlay { rounded(Theme.Radius.sm).strokeBorder(focused ? Theme.InSidebar.foreground : Theme.InSidebar.input) }
      .focused($focused)
      .onAppear {
        text = title
        focused = true
      }
      .onSubmit { finish(text) }
      .onExitCommand { finish(nil) }
      .onChange(of: focused) { was, now in if was, !now { finish(text) } }
  }

  private func finish(_ next: String?) {
    guard !finished else { return }
    finished = true
    let trimmed = next?.trimmingCharacters(in: .whitespacesAndNewlines)
    done(trimmed?.isEmpty == false ? trimmed : nil)
  }
}
