import SwiftUI
import T3Core
import T3Net

/// What this app's session may do on each server (`GET /api/auth/session`). Until a server has
/// answered, or when it cannot, everything is offered and the server itself refuses.
@MainActor @Observable
final class SessionScopes {
  static let shared = SessionScopes()
  private var sessions: [URL: JSON] = [:]

  func load(_ connection: RpcConnection) async {
    guard let session = try? await connection.get("/api/auth/session") else { return }
    if sessions[connection.server.httpBase] != session { sessions[connection.server.httpBase] = session }
  }

  func allows(_ scope: String, on connection: RpcConnection) -> Bool {
    sessions[connection.server.httpBase].map { SessionGrant.allows($0, scope: scope) } ?? true
  }

  /// This app's session there, which its answers to workflow questions are signed with.
  func sessionId(_ connection: RpcConnection) -> String? { sessions[connection.server.httpBase]?["sessionId"]?.string }
}

/// The issue RPCs fail with tagged errors that carry `detail` or `reason` instead of a message.
enum IssueFailure {
  static func describe(_ error: Error) -> String {
    switch error {
    case RpcError.closed: "Not connected to the server."
    case RpcError.failure(let cause): text(in: cause) ?? "The server refused it."
    default: error.localizedDescription
    }
  }

  private static let reasons = [
    "tool-missing": "The tool this tracker is read through is not installed or set up.",
    "unauthenticated": "This tracker has no working credentials.",
    "tracker-unsupported": "Issues cannot be browsed for this project yet.",
  ]

  private static func text(in json: JSON) -> String? {
    if let detail = json["detail"]?.string, !detail.isEmpty { return detail }
    if let reason = json["reason"]?.string, let text = reasons[reason] { return text }
    if let message = json["message"]?.string, !message.isEmpty { return message }
    for child in json.array ?? json.object.map({ Array($0.values) }) ?? [] {
      if let text = text(in: child) { return text }
    }
    return nil
  }
}

/// Whether the window shows the issues page, and the issues open beside its list (the web's right panel store).
@MainActor @Observable
final class IssuesPresenter {
  struct Tab: Identifiable, Equatable {
    let environment: String
    let ref: IssueRef
    /// Shown until the issue is read: its list row, or what its last read said.
    var entry: JSON?
    var id: String { Self.id(environment, ref) }

    static func id(_ environment: String, _ ref: IssueRef) -> String {
      [environment, ref.tracker, ref.host ?? "", ref.scope, ref.key].joined(separator: "|").lowercased()
    }

    static func == (left: Tab, right: Tab) -> Bool { left.id == right.id && left.entry == right.entry }
  }

  static let shared = IssuesPresenter()
  private(set) var isOpen = false
  /// The Workflows page takes the same place, and Back leaves it the same way.
  private(set) var showsWorkflows = false
  /// The run Workflows opens on, until it has.
  var workflowRun: (environment: String, id: String)?
  private(set) var tabs: [Tab] = []
  private(set) var selected: String?
  var showsPanel = false
  /// Asks the page for its new-issue dialog.
  var creating = false
  /// Kept while the tab is open, so switching back shows it at once.
  @ObservationIgnored private var models: [String: IssueModel] = [:]
  @ObservationIgnored private var before: (tag: String?, environment: String?, draft: String?)?

  var tab: Tab? { tabs.first { $0.id == selected } }

  func open(_ state: AppState, target: (environment: String, ref: IssueRef)? = nil, workflows: Bool = false) {
    if let target { show(Tab(environment: target.environment, ref: target.ref)) }
    showsWorkflows = workflows
    guard !isOpen else { return }
    before = (state.selectionTag, state.selectedKey, state.current?.draftProjectId)
    // Nothing stays selected behind the page, so picking the same thread again leaves it.
    state.current?.open(threadId: nil)
    state.current?.draftProjectId = nil
    isOpen = true
  }

  func open(_ state: AppState, run: (environment: String, id: String)) {
    workflowRun = run
    open(state, workflows: true)
  }

  func show(_ tab: Tab) {
    if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
      if let entry = tab.entry { tabs[index].entry = entry }
    } else {
      tabs.append(tab)
    }
    selected = tab.id
    showsPanel = true
  }

  /// The tab at the same place takes over from a closed one that was in front.
  func close(_ ids: Set<String>) {
    let index = tabs.firstIndex { $0.id == selected } ?? 0
    tabs.removeAll { ids.contains($0.id) }
    ids.forEach { models[$0] = nil }
    if selected.map(ids.contains) == true { selected = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id }
    if tabs.isEmpty { showsPanel = false }
  }

  func model(_ tab: Tab, environment: AppModel, changed: @escaping (JSON) -> Void) -> IssueModel {
    if let model = models[tab.id], model.environment === environment { return model }
    let model = IssueModel(environment: environment, ref: tab.ref) { [weak self] detail in
      if let self, let index = tabs.firstIndex(where: { $0.id == tab.id }) { tabs[index].entry = detail }
      changed(detail)
    }
    models[tab.id] = model
    return model
  }

  /// Back to what was open before.
  func close(_ state: AppState) {
    isOpen = false
    guard let before else { return }
    self.before = nil
    guard state.selectionTag == nil, state.current?.draftProjectId == nil else { return }
    if let tag = before.tag {
      state.select(tag: tag)
    } else if let project = before.draft {
      (before.environment.flatMap(state.environment) ?? state.current)?.startDraft(projectId: project)
    }
  }

  /// A thread or draft was opened over the page.
  func dismissed() {
    isOpen = false
    before = nil
  }
}

extension Notification.Name {
  static let showIssues = Notification.Name("T3ShowIssues")
  static let showWorkflows = Notification.Name("T3ShowWorkflows")
  /// Opens the issues page with the new-issue dialog over it.
  static let newIssue = Notification.Name("T3NewIssue")
  /// A page in Settings opened a thread.
  static let closeSettings = Notification.Name("T3CloseSettings")
  /// Asks the open thread which issue to link.
  static let linkIssue = Notification.Name("T3LinkIssue")
}

extension AppModel {
  var servesIssues: Bool { config["environment"]?["capabilities"]?["issues"]?.bool == true }
}

/// `T3_OPEN_ISSUES=1` opens the issues page at launch and
/// `T3_OPEN_ISSUE=<projectId>|<tracker>|<host>|<scope>|<key>` one issue in it, for scripted checks.
/// `T3_OPEN_WORKFLOWS=1` opens Workflows, `=queue` what needs you.
struct IssuesEntry: ViewModifier {
  let state: AppState
  let model: AppModel
  @State private var scripted = false

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .showIssues)) { _ in IssuesPresenter.shared.open(state) }
      .onReceive(NotificationCenter.default.publisher(for: .showWorkflows)) { _ in IssuesPresenter.shared.open(state, workflows: true) }
      .onReceive(NotificationCenter.default.publisher(for: .newIssue)) { _ in
        IssuesPresenter.shared.creating = true
        NotificationCenter.default.post(name: .showIssues, object: nil)
      }
      .task(id: model.phase == .live) {
        guard !scripted, model.phase == .live else { return }
        scripted = true
        if let spec = Debug.environment["T3_OPEN_ISSUE"] {
          let parts = spec.split(separator: "|").map(String.init)
          guard parts.count == 5 else { return }
          let ref = IssueRef(projectId: parts[0], tracker: parts[1], host: parts[2], scope: parts[3], key: parts[4])
          IssuesPresenter.shared.open(state, target: (model.key, ref))
        } else if Debug.environment["T3_OPEN_WORKFLOWS"] != nil {
          IssuesPresenter.shared.open(state, workflows: true)
        } else if Debug.environment["T3_OPEN_ISSUES"] != nil {
          IssuesPresenter.shared.open(state)
        }
      }
  }
}

/// issuePresentation.tsx `issueStatePresentation`: work that stopped must not look finished.
struct IssueStateLook {
  let icon: Lucide
  let color: Color
  let name: String

  init(_ state: JSON?) {
    name = state?["name"]?.string ?? "Unknown state"
    if state?["category"]?.string == "open" {
      (icon, color) = (.circleDot, .tw("emerald-600", dark: "emerald-300/90"))
    } else if state?["closeReason"]?.string.map({ $0 != "completed" }) ?? false {
      (icon, color) = (.circleSlash, .tw("zinc-500", dark: "zinc-400/80"))
    } else {
      (icon, color) = (.circleCheck, .tw("violet-600", dark: "violet-300/90"))
    }
  }
}

struct IssueStateGlyph: View {
  let state: JSON
  var size: CGFloat = 16

  var body: some View {
    let look = IssueStateLook(state)
    Icon(look.icon, size: size).foregroundStyle(look.color).webTooltip(look.name).accessibilityLabel(look.name)
  }
}

/// `PullRequestLabelChip`.
struct IssueLabelChip: View {
  let label: JSON
  var size = WebBadge.Size.sm
  var maxWidth: CGFloat = 160
  /// "+2" for the labels left out after this one.
  var more = 0

  var body: some View {
    let name = label["name"]?.string ?? ""
    let chip = WebBadge(
      name, variant: Self.color(label["color"]?.string).map(WebBadge.Variant.label) ?? .secondary, size: size, maxWidth: maxWidth,
      trailing: more > 0 ? "+\(more)" : nil)
    if let about = label["description"]?.string, !about.isEmpty { chip.webTooltip(about) } else { chip }
  }

  static func color(_ hex: String?) -> Color? {
    hex.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.flatMap { $0.count == 6 ? UInt32($0, radix: 16) : nil }.map(Color.init(hex:))
  }
}

/// `issueTrackerPresentation`: a git host's own mark, a standalone tracker's, or a ticket.
struct IssueTrackerIcon: View {
  let kind: String
  var size: CGFloat = 16

  var body: some View {
    let brands: [String: Brand] = [
      "github": .hostGithub, "gitlab": .hostGitlab, "forgejo": .hostForgejo, "azure-devops": .hostAzureDevops,
      "bitbucket": .hostBitbucket, "linear": .linear, "jira": .jira,
    ]
    if let brand = brands[kind] { BrandIcon(brand, size: size) } else { Icon(.ticket, size: size) }
  }
}

enum IssueText {
  static func trackerName(_ kind: String) -> String {
    let names = [
      "github": "GitHub", "gitlab": "GitLab", "azure-devops": "Azure DevOps", "forgejo": "Forgejo", "gitea": "Gitea",
      "linear": "Linear", "jira": "Jira",
    ]
    return names[kind] ?? kind.split(separator: "-").map(\.capitalized).joined(separator: " ")
  }

  static func person(_ actor: JSON?) -> String { actor?["login"]?.string ?? "someone" }

  static func date(_ iso: String?) -> String {
    iso.flatMap(Sidebar.parse).map { ClientSettings.formatDateTime(Date(timeIntervalSince1970: $0 / 1000)) } ?? ""
  }

  /// "just now", or "3d ago".
  static func ago(_ iso: String?, now: Date = .now) -> String {
    let label = RowTime.label(iso.flatMap(Sidebar.parse), now: now)
    return label.isEmpty ? "" : label == "now" ? "just now" : "\(label) ago"
  }
}

/// `issues.candidates` for one or more scopes, merged by label name and login.
@MainActor @Observable
final class IssueCandidates {
  private(set) var labels: [JSON] = []
  private(set) var people: [JSON] = []
  private(set) var loading = false
  private(set) var error: String?
  /// More exist than the tracker listed.
  private(set) var truncated = false
  /// The tracker searches past the people it loaded.
  private(set) var searchesPeople = false
  @ObservationIgnored private var loaded: [(connection: RpcConnection, scope: IssueScope)] = []

  func load(_ scopes: [(connection: RpcConnection, scope: IssueScope)]) async {
    guard loaded.map(\.scope) != scopes.map(\.scope) || error != nil else { return }
    loaded = scopes
    (labels, people, error, searchesPeople, truncated, loading) = ([], [], nil, false, false, true)
    await read(query: nil)
    loading = false
  }

  func search(_ query: String) async {
    guard searchesPeople else { return }
    loading = true
    await read(query: query)
    loading = false
  }

  private func read(query: String?) async {
    let asked = loaded
    await withTaskGroup(of: Result<JSON, Error>.self) { group in
      for (connection, scope) in asked {
        group.addTask {
          do { return .success(try await connection.call("issues.candidates", payload: scope.candidates(query: query))) } catch {
            return .failure(error)
          }
        }
      }
      for await result in group {
        guard asked.map(\.scope) == loaded.map(\.scope) else { continue }
        switch result {
        case .success(let answer):
          searchesPeople = searchesPeople || answer["assigneeSearch"]?.bool == true
          if query == nil, answer["truncated"]?.bool == true { truncated = true }
          if query == nil { labels = Self.merged(labels, answer["labels"]?.array ?? [], by: "name") }
          people = Self.merged(people, answer["assignees"]?.array ?? [], by: "login")
        case .failure(let failure):
          if !(failure is CancellationError) { error = IssueFailure.describe(failure) }
        }
      }
    }
    if !labels.isEmpty || !people.isEmpty { error = nil }
  }

  private static func merged(_ held: [JSON], _ more: [JSON], by field: String) -> [JSON] {
    var seen = Set(held.compactMap { $0[field]?.string?.lowercased() })
    let added = more.filter { seen.insert($0[field]?.string?.lowercased() ?? "").inserted }
    return added.isEmpty ? held : (held + added).sorted {
      ($0[field]?.string ?? "").localizedStandardCompare($1[field]?.string ?? "") == .orderedAscending
    }
  }
}
