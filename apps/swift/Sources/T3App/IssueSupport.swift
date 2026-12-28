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

/// Whether the window shows the issues page, and which issue it opens on.
@MainActor @Observable
final class IssuesPresenter {
  static let shared = IssuesPresenter()
  private(set) var isOpen = false
  /// Taken by the page once it shows.
  var target: (environment: String, ref: IssueRef)?
  @ObservationIgnored private var before: (tag: String?, environment: String?, draft: String?)?

  func open(_ state: AppState, target: (environment: String, ref: IssueRef)? = nil) {
    if target != nil { self.target = target }
    guard !isOpen else { return }
    before = (state.selectionTag, state.selectedKey, state.current?.draftProjectId)
    // Nothing stays selected behind the page, so picking the same thread again leaves it.
    state.current?.open(threadId: nil)
    state.current?.draftProjectId = nil
    isOpen = true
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
  /// A page in Settings opened a thread.
  static let closeSettings = Notification.Name("T3CloseSettings")
  /// Asks the open thread which issue to link.
  static let linkIssue = Notification.Name("T3LinkIssue")
}

extension AppModel {
  var servesIssues: Bool { capabilities["issues"]?.bool == true }
}

/// `T3_OPEN_ISSUES=1` opens the issues page at launch and
/// `T3_OPEN_ISSUE=<projectId>|<tracker>|<host>|<scope>|<key>` one issue in it, for scripted checks.
struct IssuesEntry: ViewModifier {
  let state: AppState
  let model: AppModel
  @State private var scripted = false

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .showIssues)) { _ in IssuesPresenter.shared.open(state) }
      .task(id: model.phase == .live) {
        guard !scripted, model.phase == .live else { return }
        scripted = true
        if let spec = Debug.environment["T3_OPEN_ISSUE"] {
          let parts = spec.split(separator: "|").map(String.init)
          guard parts.count == 5 else { return }
          let ref = IssueRef(projectId: parts[0], tracker: parts[1], host: parts[2], scope: parts[3], key: parts[4])
          IssuesPresenter.shared.open(state, target: (model.key, ref))
        } else if Debug.environment["T3_OPEN_ISSUES"] != nil {
          IssuesPresenter.shared.open(state)
        }
      }
  }
}

/// issuePresentation.tsx `issueStatePresentation`: work that stopped must not look finished.
struct IssueStateGlyph: View {
  let state: JSON

  var body: some View {
    Image(systemName: icon).font(.scaled(13)).foregroundStyle(color)
      .help(name).accessibilityLabel(name)
  }

  private var name: String { state["name"]?.string ?? "Unknown state" }
  private var icon: String {
    if state["category"]?.string == "open" { return "smallcircle.filled.circle" }
    return stopped ? "circle.slash" : "checkmark.circle"
  }
  private var color: Color {
    if state["category"]?.string == "open" { return Theme.success }
    return stopped ? Theme.mutedForeground : .purple
  }
  private var stopped: Bool { state["closeReason"]?.string.map { $0 != "completed" } ?? false }
}

struct IssueLabelChip: View {
  let label: JSON

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Circle().fill(Self.color(label["color"]?.string) ?? Theme.mutedForeground).frame(width: Zoom.px(7), height: Zoom.px(7))
      Text(label["name"]?.string ?? "").lineLimit(1)
    }
    .font(Theme.Text.xxs)
    .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(2))
    .overlay { Capsule().strokeBorder(Theme.border) }
  }

  static func color(_ hex: String?) -> Color? {
    hex.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.flatMap { $0.count == 6 ? UInt32($0, radix: 16) : nil }.map(Color.init(hex:))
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

  /// "now", or "3d ago".
  static func ago(_ iso: String?, now: Date = .now) -> String {
    let label = RowTime.label(iso.flatMap(Sidebar.parse), now: now)
    return label.isEmpty || label == "now" ? label : "\(label) ago"
  }
}

/// A searchable checklist in a popover, for labels, people, projects and threads.
struct IssueChecklist: View {
  struct Option: Identifiable {
    let id: String
    let title: String
    var detail: String?
    var color: Color?
  }

  let placeholder: String
  let options: [Option]
  var loading = false
  var error: String?
  var empty = "Nothing to pick."
  let isPicked: (String) -> Bool
  let toggle: (String) -> Void
  /// Trackers that load only some people search the rest themselves.
  var search: ((String) async -> Void)?
  @State private var query = ""
  @FocusState private var focused: Bool

  private var shown: [Option] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return options }
    return options.filter { "\($0.title) \($0.detail ?? "")".localizedStandardContains(needle) }
  }

  var body: some View {
    let shown = shown
    VStack(spacing: Zoom.px(8)) {
      TextField(placeholder, text: $query).textFieldStyle(.roundedBorder).focused($focused)
        .onSubmit { if let first = shown.first { toggle(first.id) } }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).frame(maxWidth: .infinity, alignment: .leading) }
      if shown.isEmpty {
        Group {
          if loading { ProgressView().controlSize(.small) } else if error == nil { Text(options.isEmpty ? empty : "Nothing matches that.") }
        }
        .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, minHeight: Zoom.px(60))
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { option in
              Button { toggle(option.id) } label: {
                HStack(spacing: Zoom.px(8)) {
                  Image(systemName: "checkmark").font(.scaled(11, weight: .semibold)).opacity(isPicked(option.id) ? 1 : 0)
                  if let color = option.color { Circle().fill(color).frame(width: Zoom.px(8), height: Zoom.px(8)) }
                  VStack(alignment: .leading, spacing: 0) {
                    Text(option.title).lineLimit(1)
                    if let detail = option.detail, !detail.isEmpty {
                      Text(detail).font(Theme.Text.xxs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                    }
                  }
                  Spacer(minLength: 0)
                }
                .padding(.vertical, Zoom.px(4))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityAddTraits(isPicked(option.id) ? .isSelected : [])
            }
          }
        }
        .frame(maxHeight: Zoom.px(280))
      }
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(12))
    .frame(width: Zoom.px(280))
    .onAppear { focused = true }
    .task(id: query) {
      guard let search, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
      try? await Task.sleep(for: .milliseconds(300))
      if !Task.isCancelled { await search(query.trimmingCharacters(in: .whitespaces)) }
    }
  }
}

/// `issues.candidates` for one or more scopes, merged by label name and login.
@MainActor @Observable
final class IssueCandidates {
  private(set) var labels: [JSON] = []
  private(set) var people: [JSON] = []
  private(set) var loading = false
  private(set) var error: String?
  /// The tracker searches past the people it loaded.
  private(set) var searchesPeople = false
  @ObservationIgnored private var loaded: [(connection: RpcConnection, scope: IssueScope)] = []

  func load(_ scopes: [(connection: RpcConnection, scope: IssueScope)]) async {
    guard loaded.map(\.scope) != scopes.map(\.scope) || error != nil else { return }
    loaded = scopes
    (labels, people, error, searchesPeople, loading) = ([], [], nil, false, true)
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

  static func labelOption(_ label: JSON) -> IssueChecklist.Option {
    .init(
      id: label["name"]?.string ?? "", title: label["name"]?.string ?? "", detail: label["description"]?.string,
      color: IssueLabelChip.color(label["color"]?.string) ?? Theme.mutedForeground)
  }

  static func personOption(_ person: JSON) -> IssueChecklist.Option {
    let login = person["login"]?.string ?? ""
    return .init(id: login.lowercased(), title: login, detail: person["name"]?.string)
  }
}
