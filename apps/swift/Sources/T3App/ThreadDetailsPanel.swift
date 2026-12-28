import AppKit
import SwiftUI
import T3Core
import T3Net

/// What the thread view needs from its environment and project.
struct ThreadContext {
  /// `server.getConfig` `environment.environmentId`, for citations.
  var environmentId = ""
  var projectTitle = ""
  var environmentLabel = ""
  /// `server.getConfig` `availableEditors`.
  var editors: [String] = []
  /// The thread's worktree, else the project folder.
  var cwd: String?
  /// Why the environment is not live, while it reconnects.
  var connectionIssue: String?
  /// Another thread's title from the sidebar, for lineage labels.
  var threadTitle: (String) -> String? = { _ in nil }
  /// Another thread's shell from the server snapshot, for a subagent's live status.
  var threadShell: (String) -> JSON? = { _ in nil }
  /// `server.getConfig` with the live settings, for the transcript's cards.
  var config: JSON = .null
}

/// ThreadDetailsPanel.tsx in ThreadDetailsCard.tsx: where the thread or draft runs, its git state and
/// its other sections. A right click chooses what it shows; the grips change the order.
struct ThreadDetailsPanel: View {
  let app: AppModel
  /// Nil for a draft.
  let thread: ThreadModel?
  let projectId: String?
  let context: ThreadContext
  let git: SourceControlModel?
  /// Nil where the changes cannot be opened.
  var openChanges: (() -> Void)?
  var jump: (String) -> Void = { _ in }
  var runScript: ((ProjectScript) -> Void)?
  let maxHeight: CGFloat
  @State private var measured = Measured()
  @State private var drag: Drag?
  @State private var frames = Frames()
  @State private var branchOpen = false
  @State private var showingTools = Debug.environment["T3_OPEN_TOOLS"] != nil
  @State private var reviewing: PullRequestRef?
  @Environment(\.rpcConnection) private var connection

  static var width: CGFloat { Zoom.px(280) }
  static var rowWidth: CGFloat { 262 }

  fileprivate enum Density { case full, compact, essential }

  /// `resolveThreadDetailsCardDensity`: a height is known once its density has been drawn.
  private struct Measured: Equatable {
    var key: [String] = []
    var full: CGFloat = 0
    var compact: CGFloat = 0
    var content: CGFloat?
  }

  private struct Drag: Equatable {
    let block: ThreadDetailsBlock
    var offset: CGFloat = 0
    var target: ThreadDetailsBlock?
  }

  /// Where each block was drawn, for dropping; not observed.
  private final class Frames { var all: [ThreadDetailsBlock: CGRect] = [:] }

  private var items: ThreadDetailsItems { .shared }

  private var density: Density {
    guard measured.key == contentKey else { return .full }
    return measured.full <= maxHeight ? .full : measured.compact <= maxHeight ? .compact : .essential
  }

  private var contentKey: [String] {
    [thread?.threadId ?? "draft"] + items.order.map(\.rawValue) + ThreadDetailsItem.allCases.filter { items[$0] }.map(\.rawValue)
      + [showsChanges ? "changes" : ""]
  }

  // MARK: What shows

  private var run: ThreadRunContext { ThreadRunContext(app: app, thread: thread, projectId: projectId, cwd: context.cwd) }
  private var isRepo: Bool { git?.status?.isRepo == true }

  /// The shared folder of threads without a project must never get git.
  private var offersGit: Bool { context.cwd != nil && git != nil && projectId.flatMap(app.project) != nil && !run.isScratch }

  /// Until its new worktree exists, the folder is the project's checkout, whose changes the thread won't get.
  private var showsChanges: Bool { items[.changes] && !run.startsWorktree }

  private var tracksFolders: Bool { projectId.flatMap(app.project)?["trackedFolders"]?.array?.isEmpty == false }

  private var branchPullRequest: PullRequestLink? {
    guard let raw = git?.status?.pullRequest, let url = raw["url"]?.string, let key = ThreadCommands.pullRequestKey(url) else { return nil }
    return PullRequestLink(
      title: raw["title"]?.string ?? "", url: url, host: key.host, repository: key.repository, number: key.number, state: raw["state"]?.string)
  }

  private func shows(_ block: ThreadDetailsBlock, _ density: Density) -> Bool {
    switch block {
    case .environment: items[.environment]
    case .workspace: items[.workspace] && context.cwd != nil && !run.isScratch
    case .openIn: items[.openIn] && context.cwd != nil
    case .scripts: items[.scripts] && runScript != nil && projectId != nil
    case .tools: items[.tools] && thread != nil && app.serverSettings["mcpServers"] != nil
    case .branch:
      items[.branch]
        && ((offersGit && isRepo) || thread.map { !$0.pullRequestLinks.isEmpty || !$0.issueLinks.isEmpty } == true)
    case .git:
      offersGit && (isRepo || (!tracksFolders && git?.status != nil))
        && ((items[.gitActions] && (density == .full || git?.progress != nil || git?.success != nil || !isRepo)) || (showsChanges && isRepo))
    // The server has no list of a thread's repositories for this app yet.
    case .repositories: false
    case .servers: density == .full && thread != nil && items[.servers]
    case .pinned: density != .essential && thread != nil && items[.pinned]
    case .automations: density == .full && thread != nil && items[.automations]
    case .relationships: density == .full && thread != nil && (items[.lineage] || items[.sideChats])
    case .tasks: items[.tasks] && thread?.details.steps.isEmpty == false
    case .usage: items[.usage] && thread != nil
    case .context: items[.context] && thread?.details.context != nil
    case .machineLoad: items[.machineLoad]
    }
  }

  /// Neighbours of one group share a section.
  private func units(_ density: Density) -> [[ThreadDetailsBlock]] {
    items.order.filter { shows($0, density) }.reduce(into: []) { units, block in
      if let group = block.group, units.last?.last?.group == group { units[units.count - 1].append(block) } else { units.append([block]) }
    }
  }

  // MARK: Card

  var body: some View {
    let density = density
    let units = units(density)
    WebHugHeight(limit: maxHeight) {
      WebScrollArea(fade: true) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(units, id: \.first) { unit in
            if unit[0].group == nil {
              row(unit[0], density: density, own: true)
            } else {
              DetailsSection { ForEach(unit) { row($0, density: density, own: false) } }
            }
          }
          if measured.content == 0 || units.isEmpty { chooser }
        }
        // The first section's own line falls outside the card.
        .padding(.top, -Theme.borderWidth)
        .frame(width: Self.width - 2 * Theme.borderWidth, alignment: .leading)
        .coordinateSpace(.named(Self.space))
        .overlay(alignment: .topLeading) { dragged }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .onPreferenceChange(DetailsGrowth.self) { value in MainActor.assumeIsolated { growth = value } }
      }
    }
    .padding(Theme.borderWidth)
    .frame(width: Self.width)
    .clipShape(rounded(Theme.Radius.xl2))
    .glass(.dropdown, radius: Theme.Radius.xl2)
    .onChange(of: [height, growth], initial: true) { measure(density, units) }
    .onChange(of: contentKey) { measure(density, units) }
    .webContextMenu { items.menu }
    .shortcutHandlers([
      "composer.branch": {
        guard thread != nil, offersGit, isRepo, items[.branch] else { return false }
        branchOpen = true
        return true
      }
    ])
    .sheet(item: $reviewing) { reviewing in
      if let connection = thread?.connection ?? connection {
        PullRequestDetailView(ref: reviewing, connection: connection, environment: app.capabilities) { self.reviewing = nil }
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Thread details")
  }

  @State private var height: CGFloat = 0
  @State private var growth: CGFloat = 0
  nonisolated private static let space = "thread-details"

  private func measure(_ density: Density, _ units: [[ThreadDetailsBlock]]) {
    guard height > 0 || units.isEmpty else { return }
    var next = measured.key == contentKey ? measured : Measured(key: contentKey)
    let fitting = height + 2 * Theme.borderWidth - growth
    switch density {
    case .full: next.full = fitting
    // They stay reachable by scrolling and do not make the card smaller still.
    case .compact: next.compact = fitting - Zoom.px(32) * CGFloat(units.joined().filter { $0 == .environment || $0 == .workspace }.count)
    case .essential: break
    }
    next.content = height
    if next != measured { measured = next }
  }

  /// Fills an emptied card again.
  private var chooser: some View {
    WebMenu { items.menu } label: {
      DetailsRowLabel(title: "Choose what to show") { Icon(.slidersHorizontal, size: 16) } trailing: { EmptyView() }
    }
    .buttonStyle(.details()).padding(Zoom.px(8))
  }

  // MARK: Blocks

  private func row(_ block: ThreadDetailsBlock, density: Density, own: Bool) -> some View {
    let target = drag?.target == block && drag?.block != block
    let order = items.order
    let down = drag.map { (order.firstIndex(of: $0.block) ?? 0) < (order.firstIndex(of: block) ?? 0) } ?? false
    return VStack(alignment: .leading, spacing: 0) { content(block, density: density) }
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(
        DetailsGrip(
          name: block.title, own: own, height: [.context, .machineLoad].contains(block) || (block == .tasks && density != .full) ? 24 : 32,
          dragging: drag != nil
        ) { value in
          follow(block, value)
        } drop: {
          if let drag, let target = drag.target { items.move(drag.block, to: target) }
          drag = nil
        })
      .opacity(drag?.block == block ? 0.4 : 1)
      .overlay(alignment: down ? .bottom : .top) {
        if target { rounded(1).fill(Theme.primary).frame(height: Zoom.px(2)).padding(.horizontal, Zoom.px(own ? 8 : 0)) }
      }
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.all[block] = $0 }
      .onDisappear { frames.all[block] = nil }
  }

  /// `closestCenter`, up and down only.
  private func follow(_ block: ThreadDetailsBlock, _ offset: CGFloat) {
    guard let own = frames.all[block] else { return }
    let center = own.midY + offset
    let nearest = frames.all.filter { $0.value.height > 0 }.min { abs($0.value.midY - center) < abs($1.value.midY - center) }?.key
    drag = Drag(block: block, offset: offset, target: nearest)
  }

  @ViewBuilder private var dragged: some View {
    if let drag, let frame = frames.all[drag.block] {
      HStack(spacing: Zoom.px(8)) {
        Icon(.gripVertical, size: 12).foregroundStyle(Theme.mutedForeground)
        Text(drag.block.title).lineLimit(1)
      }
      .textStyle(.px(13), .medium).foregroundStyle(Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(10))
      .frame(width: Zoom.px(Self.rowWidth), height: Zoom.px(32), alignment: .leading)
      .box(Theme.popover, border: Theme.border.opacity(0.65), radius: Theme.Radius.lg, shadow: .md)
      .offset(x: Zoom.px(8), y: frame.minY + drag.offset)
      .allowsHitTesting(false)
    }
  }

  @ViewBuilder private func content(_ block: ThreadDetailsBlock, density: Density) -> some View {
    switch block {
    case .environment:
      MachineRow(run: run, label: context.environmentLabel, badged: !shows(.workspace, density) && context.cwd != nil && !run.isScratch)
    case .workspace: WorkspaceRow(run: run, offersModes: isRepo)
    case .openIn: OpenInRow(editors: context.editors, cwd: context.cwd, connection: connection)
    case .scripts:
      if let projectId, let runScript {
        ProjectScriptRows(store: ProjectScriptStore(app: app, projectId: projectId), cwd: context.cwd, run: runScript)
      }
    case .tools:
      if let thread {
        let own = thread.details.tools.mcpServers.count + thread.details.tools.skills.count
        DetailsRow(icon: .plug, title: "MCP servers and skills") { showingTools = true } trailing: {
          if own > 0 { Text("\(own) changed").textStyle(.xs2).foregroundStyle(Theme.mutedForeground) }
        }
        .webPopover(isPresented: $showingTools, side: .leading, align: .start, padding: .none) { ThreadToolsView(thread: thread) }
      }
    case .branch:
      if let git, offersGit, isRepo { BranchRow(run: run, git: git, open: $branchOpen) }
      if let thread {
        ThreadPullRequestRows(thread: thread, branch: branchPullRequest) { reviewing = $0 }
        ThreadIssueRows(thread: thread)
      }
    case .git:
      if let git {
        GitActionRows(
          git: git, name: context.projectTitle, showActions: items[.gitActions], showChanges: showsChanges && isRepo,
          compact: density != .full, openChanges: openChanges)
      }
    case .repositories: EmptyView()
    case .servers: if let thread { ServersSection(thread: thread) }
    case .pinned: if let thread { PinnedSection(thread: thread, environmentId: context.environmentId, jump: jump) }
    case .automations: if let thread { AutomationsSection(thread: thread) }
    case .relationships:
      if let thread {
        if items[.lineage] { LineageSection(thread: thread, app: app) }
        if items[.sideChats] { SideChatsSection(thread: thread, app: app) }
      }
    case .tasks: if let thread { TasksSection(steps: thread.details.steps, compact: density != .full) }
    case .usage: if let thread { ThreadUsageSection(thread: thread, app: app) }
    case .context: if let usage = thread?.details.context { ContextSection(usage: usage) }
    case .machineLoad: MachineLoadSection(app: app)
    }
  }
}

/// ThreadDetailsBlocks.tsx: a grip in the card's margin while the block is pointed at.
private struct DetailsGrip: ViewModifier {
  let name: String
  /// The block is a whole section, with the section's padding inside.
  let own: Bool
  let height: CGFloat
  let dragging: Bool
  let move: (CGFloat) -> Void
  let drop: () -> Void
  @State private var hovering = false
  @State private var over = false

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .topLeading) {
        Icon(.gripVertical, size: 12)
          .foregroundStyle(over ? Theme.foreground : Theme.mutedForeground.opacity(0.7))
          .frame(width: Zoom.px(10), height: Zoom.px(height))
          .contentShape(Rectangle())
          .onHover { over = $0 }
          .opacity(hovering && !dragging ? 1 : 0)
          .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { move($0.translation.height) }.onEnded { _ in drop() })
          .offset(x: own ? 0 : -Zoom.px(8), y: own ? Zoom.px(8) + Theme.borderWidth : 0)
          .accessibilityLabel("Move \(name)")
      }
      .onHover { hovering = $0 }
  }
}

/// The card where the chat has no room beside it: under the header, at the right edge.
struct DetailsPopover<Card: View>: ViewModifier {
  @Binding var isPresented: Bool
  @ViewBuilder let card: () -> Card

  func body(content: Content) -> some View {
    content.overlay(alignment: .topTrailing) {
      Color.clear.frame(width: 1, height: 1).padding(.trailing, Zoom.px(12))
        .background {
          if isPresented {
            WebPopupAnchor(
              kind: .popover, placement: WebPopupPlacement(side: .bottom, align: .end, offset: 0), takesKeys: true,
              content: AnyView(card().environment(\.webDismiss, WebDismissAction { isPresented = false })),
              close: { isPresented = false })
          }
        }
        .allowsHitTesting(false)
    }
  }
}

/// Git status for a folder, followed while its view is shown.
struct GitFollower: ViewModifier {
  let cwd: String?
  @Binding var git: SourceControlModel?
  let make: () -> SourceControlModel?
  @Environment(\.rpcConnection) private var connection

  private struct Key: Equatable {
    let cwd: String?
    let connection: ObjectIdentifier?
  }

  // The folder is known only once the thread loads, and a reconnect brings a new connection.
  func body(content: Content) -> some View {
    content.task(id: Key(cwd: cwd, connection: connection.map(ObjectIdentifier.init))) {
      git = make()
      await git?.run()
    }
  }
}
