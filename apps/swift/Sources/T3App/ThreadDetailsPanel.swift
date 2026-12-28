import AppKit
import SwiftUI
import T3Core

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

/// The web's thread details card (ThreadDetailsPanel.tsx): workspace, version control, lineage
/// and the thread's other sections in one rounded card beside the transcript. Right-click
/// chooses what it shows.
struct ThreadDetailsPanel: View {
  let thread: ThreadModel
  let context: ThreadContext
  let sourceControl: () -> SourceControlModel?
  let openChanges: () -> Void
  var jump: (String) -> Void = { _ in }
  var maxHeight: CGFloat = .infinity
  @State private var git: SourceControlModel?
  @State private var showingGit = false
  @State private var showingTools = Debug.environment["T3_OPEN_TOOLS"] != nil
  @State private var showingAllPullRequests = false
  @State private var reviewing: PullRequestRef?
  @State private var contentHeight: CGFloat?
  @AppStorage("preferredEditor") private var preferredEditor = ""

  static var width: CGFloat { Zoom.px(280) }

  /// openPullRequestLink.ts: in the app's review view unless the setting is
  /// off or ⌘ is held; links the app cannot resolve open in the browser.
  private func open(_ link: PullRequestLink) {
    if ClientSettings.pullRequestLinksOpenInApp, !NSEvent.modifierFlags.contains(.command),
      let key = ThreadCommands.pullRequestKey(link.url), let projectId = thread.projectId
    {
      reviewing = PullRequestRef(projectId: projectId, host: key.host, repository: key.repository, number: key.number)
    } else if let url = URL(string: link.url) {
      NSWorkspace.shared.open(url)
    }
  }

  var body: some View {
    let items = ThreadDetailsItems.shared
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if items[.environment] || items[.workspace] || items[.openIn] || items[.tools] {
          DetailsSection(separated: false) { workspace(items) }
        }
        if items[.branch] || items[.changes] { DetailsSection { versionControl(items) } }
        if items[.servers] { ServersSection(thread: thread) }
        if items[.pinned] { PinnedSection(thread: thread, environmentId: context.environmentId, jump: jump) }
        if let app = thread.app {
          if items[.lineage] { LineageSection(thread: thread, app: app) }
          if items[.sideChats] { SideChatsSection(thread: thread, app: app) }
        }
        if items[.tasks] { TasksSection(steps: thread.details.steps) }
        if let app = thread.app, items[.usage] { ThreadUsageSection(thread: thread, app: app) }
        if items[.context], let usage = thread.details.context { ContextSection(usage: usage) }
        if let app = thread.app, items[.machineLoad] { DetailsSection { MachineLoadSection(app: app) } }
        if items.count == 0 {
          Menu("Choose what to show") { ThreadDetailsItemToggles() }.fixedSize().padding(Zoom.px(16))
        }
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollIndicators(.automatic)
    .frame(width: Self.width, height: contentHeight.map { min($0, max(maxHeight, Zoom.px(120))) })
    .clipShape(RoundedRectangle(cornerRadius: Zoom.px(24), style: .continuous))
    .glassCard(cornerRadius: Zoom.px(24))
    .contextMenu { ThreadDetailsItemToggles() }
    // One model for the row, the totals and the popover, following git status while the panel is shown.
    // The folder is known only once the thread loads, and a reconnect brings a new connection.
    .task(id: GitKey(cwd: context.cwd, connection: ObjectIdentifier(thread.connection))) {
      git = sourceControl()
      await git?.run()
    }
    .shortcutHandlers([
      // The web's branch picker sits under the composer; here it is this row's popover.
      "composer.branch": {
        showingGit = true
        return true
      }
    ])
    .sheet(item: $reviewing) { reviewing in
      PullRequestDetailView(ref: reviewing, connection: thread.connection, environment: thread.capabilities) { self.reviewing = nil }
    }
  }

  private struct GitKey: Equatable {
    let cwd: String?
    let connection: ObjectIdentifier
  }

  private var editor: String? {
    context.editors.contains(preferredEditor) ? preferredEditor : context.editors.first { $0 != "file-manager" } ?? context.editors.first
  }

  @ViewBuilder private func workspace(_ items: ThreadDetailsItems) -> some View {
    if items[.environment] {
      DetailsRow(icon: "laptopcomputer", title: context.environmentLabel)
        .contextMenu {
          Button("Continue on Another Machine…") { Shortcuts.shared.menu(SideCommand.handoff) }.disabled(!thread.canHandOff)
        }
    }
    if items[.workspace], let cwd = context.cwd {
      DetailsRow(
        icon: thread.hasWorktree ? "folder.badge.gearshape" : "folder",
        title: thread.hasWorktree ? "Worktree · \(URL(fileURLWithPath: cwd).lastPathComponent)" : "Local checkout"
      ) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cwd, forType: .string)
      }
      .help("\(cwd)\nClick to copy the path")
    }
    if items[.openIn], let cwd = context.cwd, let editor {
      DetailsRow(icon: "arrow.up.forward.app", title: "Open in \(Self.editorLabel(editor))") {
        Task { try? await thread.connection.call("shell.openInEditor", payload: ["cwd": .string(cwd), "editor": .string(editor)]) }
      } menu: {
        ForEach(context.editors, id: \.self) { id in
          Button(Self.editorLabel(id)) { preferredEditor = id }
        }
      }
    }
    // Servers without T3's own MCP settings have no per-thread switches either.
    if items[.tools], thread.app?.serverSettings["mcpServers"] != nil {
      let own = thread.details.tools.mcpServers.count + thread.details.tools.skills.count
      DetailsRow(icon: "wrench.and.screwdriver", title: "MCP servers and skills") { showingTools = true } trailing: {
        if own > 0 { Text("\(own) changed").font(.scaled(11)).foregroundStyle(Theme.mutedForeground) }
      }
      .popover(isPresented: $showingTools, arrowEdge: .leading) { ThreadToolsView(thread: thread) }
    }
  }

  /// The current pull request first, then its stack (threadPullRequests.ts).
  private var pullRequests: [PullRequestLink] {
    let order = thread.details.pullRequests.compactMap { $0["url"]?.string }
    return thread.pullRequestLinks.sorted {
      (order.firstIndex(of: $0.url) ?? order.count) < (order.firstIndex(of: $1.url) ?? order.count)
    }
  }

  @ViewBuilder private func versionControl(_ items: ThreadDetailsItems) -> some View {
    if items[.branch] {
      // The checkout's live branch, as the web's branch picker shows it.
      DetailsRow(icon: "arrow.triangle.branch", title: git?.branch ?? thread.branch ?? "No branch") {
        showingGit = true
      }
      .popover(isPresented: $showingGit) {
        if let git { SourceControlView(model: git, thread: thread) }
      }
      let links = pullRequests
      ForEach(showingAllPullRequests ? links : Array(links.prefix(1))) { link in
        PullRequestDetailsRow(link: link) { open(link) }
      }
      if links.count > 1 {
        DetailsRow(icon: "ellipsis", title: showingAllPullRequests ? "Show fewer pull requests" : "\(links.count - 1) more pull requests") {
          showingAllPullRequests.toggle()
        }
      }
      ThreadIssueRows(thread: thread)
    }
    if items[.changes] {
      DetailsRow(icon: "doc.badge.plus", title: "Changes", action: openChanges, trailing: {
        if let totals = git?.changeTotals {
          HStack(spacing: Zoom.px(4)) {
            Text("+\(totals.insertions.formatted())").foregroundStyle(Theme.success)
            Text("−\(totals.deletions.formatted())").foregroundStyle(Theme.error)
          }
          .font(.scaled(12, design: .monospaced))
        }
      })
      .disabled(context.cwd == nil && thread.checkpoints.isEmpty)
    }
  }

  /// packages/contracts/src/editor.ts labels, for the ids most servers report.
  static func editorLabel(_ id: String) -> String {
    let labels = [
      "cursor": "Cursor", "vscode": "VS Code", "vscode-insiders": "VS Code Insiders", "zed": "Zed",
      "windsurf": "Windsurf", "file-manager": "Finder", "xcode": "Xcode", "sublime": "Sublime Text",
    ]
    return labels[id] ?? id.prefix(1).uppercased() + id.dropFirst()
  }
}

/// `THREAD_DETAILS_PANEL_ROW_CLASS`: 32pt tall, 13pt medium text at 80%,
/// a muted 16pt icon, and a soft fill on hover.
struct DetailsRow<Trailing: View, Menu: View>: View {
  let icon: String
  let title: String
  var action: (() -> Void)?
  @ViewBuilder var trailing: Trailing
  @ViewBuilder var menu: Menu
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 0) {
      Button { action?() } label: {
        HStack(spacing: Zoom.px(10)) {
          Image(systemName: icon).font(.scaled(13)).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(16))
          Text(title).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: Zoom.px(4))
          trailing
        }
        .padding(.horizontal, Zoom.px(10))
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .allowsHitTesting(action != nil)
      if Menu.self != EmptyView.self {
        Rectangle().fill(Theme.border.opacity(0.65)).frame(width: 1, height: Zoom.px(16))
        SwiftUI.Menu { menu } label: {
          Image(systemName: "chevron.down").font(.scaled(11)).foregroundStyle(Theme.mutedForeground)
        }
        .accessibilityLabel("More options for \(title)")
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: Zoom.px(32))
      }
    }
    .font(.scaled(13, weight: .medium))
    .foregroundStyle(Theme.foreground.opacity(0.8))
    .frame(height: Zoom.px(32))
    .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
    .onHover { hovering = $0 }
  }
}

extension DetailsRow where Trailing == EmptyView, Menu == EmptyView {
  init(icon: String, title: String, action: (() -> Void)? = nil) {
    self.init(icon: icon, title: title, action: action, trailing: { EmptyView() }, menu: { EmptyView() })
  }
}

extension DetailsRow where Menu == EmptyView {
  init(icon: String, title: String, action: (() -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
    self.init(icon: icon, title: title, action: action, trailing: trailing, menu: { EmptyView() })
  }
}

extension DetailsRow where Trailing == EmptyView {
  init(icon: String, title: String, action: (() -> Void)? = nil, @ViewBuilder menu: () -> Menu) {
    self.init(icon: icon, title: title, action: action, trailing: { EmptyView() }, menu: menu)
  }
}

/// ThreadDetailsPrRow: state-coloured icon, title, then number and checks.
private struct PullRequestDetailsRow: View {
  let link: PullRequestLink
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      HStack(alignment: .top, spacing: Zoom.px(10)) {
        Image(systemName: "arrow.triangle.pull").font(.scaled(13)).foregroundStyle(stateColor).frame(width: Zoom.px(16))
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(link.title).lineLimit(1)
          HStack(spacing: Zoom.px(10)) {
            Text(verbatim: "#\(link.number)")
            if let checks = link.checks {
              Label(checks.capitalized, systemImage: PullRequestDetailView.checkIcon(checks))
                .foregroundStyle(PullRequestDetailView.checkColor(checks))
            }
          }
          .font(.scaled(12)).foregroundStyle(Theme.mutedForeground)
        }
        Spacer(minLength: 0)
      }
      .font(.scaled(13, weight: .medium))
      .foregroundStyle(Theme.foreground.opacity(0.8))
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
    .onHover { hovering = $0 }
    .help(link.url)
  }

  private var stateColor: Color {
    switch link.state {
    case "merged": .purple
    case "closed": Theme.error
    default: Theme.success
    }
  }
}
