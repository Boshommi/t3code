import Foundation
import T3Core
import T3Net

/// A named set of filters (issueSavedViews.ts), kept on this Mac.
struct IssueSavedView: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var filters: IssueListFilters
}

/// The issues page's list: every connected environment that serves issues, one page each,
/// grouped by tracker (apps/web/src/components/issue/IssuesPage.tsx).
@MainActor @Observable
final class IssuesModel {
  let state: AppState
  var filters: IssueListFilters {
    didSet { Self.store(filters, "issues.filters") }
  }
  private(set) var views: [IssueSavedView] {
    didSet { Self.store(views, "issues.savedViews") }
  }
  private(set) var groups: [IssueGroup] = []
  private(set) var loading = false
  private(set) var loaded = false
  /// Environments whose list could not be read.
  private(set) var failures: [(environment: String, message: String)] = []
  /// The search the rows shown answer.
  private(set) var answeredQuery = ""
  private(set) var loadingMore: Set<String> = []
  let candidates = IssueCandidates()
  @ObservationIgnored private var pages: [String: IssueListPage] = [:]
  /// Answers of an older listing are dropped.
  @ObservationIgnored private var generation = 0

  init(state: AppState) {
    self.state = state
    filters = Self.read("issues.filters") ?? IssueListFilters()
    views = Self.read("issues.savedViews") ?? []
  }

  private static func store(_ value: some Encodable, _ key: String) {
    if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
  }

  private static func read<Value: Decodable>(_ key: String) -> Value? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
  }

  var environments: [AppModel] { state.environments.filter { $0.servesIssues && $0.phase == .live && $0.viewConnection != nil } }

  /// Every project an issue list can read, with its server when there are several.
  var projects: [(environment: AppModel, id: String, title: String)] {
    let several = environments.count > 1
    return environments.flatMap { environment in
      (environment.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil }.compactMap { project in
        project.id.map { id in
          let title = project["title"]?.string ?? "Untitled"
          return (environment, id, several ? "\(title) · \(state.label(environment))" : title)
        }
      }
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  func isHidden(_ id: String, in environment: AppModel) -> Bool { filters.hiddenProjects[environment.key]?.contains(id) == true }

  func setHidden(_ hidden: Bool, _ id: String, in environment: AppModel) {
    var ids = filters.hiddenProjects[environment.key] ?? []
    ids.removeAll { $0 == id }
    if hidden { ids.append(id) }
    filters.hiddenProjects[environment.key] = ids.isEmpty ? nil : ids
  }

  var everyProjectHidden: Bool {
    let projects = projects
    return !projects.isEmpty && projects.allSatisfy { isHidden($0.id, in: $0.environment) }
  }

  var shownGroups: [IssueGroup] { filters.host.map { host in groups.filter { $0.host == host } } ?? groups }

  // MARK: Reading

  func reload(refresh: Bool = false) async {
    generation += 1
    let (asked, filters) = (generation, filters)
    let targets = environments.filter { environment in
      let hidden = Set(filters.hiddenProjects[environment.key] ?? [])
      return hidden.isEmpty || (environment.snapshot?["projects"]?.array ?? []).contains { !hidden.contains($0.id ?? "") }
    }.compactMap { environment in environment.viewConnection.map { (key: environment.key, connection: $0) } }
    loading = true
    defer { if asked == generation { loading = false } }
    let keys = Set(targets.map(\.key))
    pages = pages.filter { keys.contains($0.key) }
    var failed: [(environment: String, message: String)] = []
    await withTaskGroup(of: (String, Result<JSON, Error>).self) { group in
      for (key, connection) in targets {
        let payload = filters.list(environment: key, refresh: refresh)
        group.addTask {
          do { return (key, .success(try await connection.call("issues.list", payload: payload))) } catch { return (key, .failure(error)) }
        }
      }
      for await (key, result) in group {
        guard asked == generation else { continue }
        switch result {
        case .success(let answer): pages[key] = IssueListPage(answer)
        case .failure(let error):
          guard !(error is CancellationError) else { continue }
          pages[key] = nil
          failed.append((state.environment(key).map(state.label) ?? key, IssueFailure.describe(error)))
        }
        regroup()
      }
    }
    guard asked == generation, !Task.isCancelled else { return }
    failures = failed
    loaded = true
    answeredQuery = IssueListFilters.searchText(filters.query)
    regroup()
  }

  /// One tracker's next page from every environment that has more of it.
  func loadMore(_ group: IssueGroup) async {
    guard loadingMore.insert(group.id).inserted else { return }
    defer { loadingMore.remove(group.id) }
    let asked = generation
    for key in group.more {
      guard let cursors = pages[key]?.cursors(host: group.host), !cursors.isEmpty,
        let connection = state.environment(key)?.viewConnection
      else { continue }
      let keys = Array(cursors.keys)
      do {
        let answer = try await connection.call("issues.list", payload: filters.list(environment: key, cursors: cursors))
        guard asked == generation else { return }
        pages[key]?.carryOn(answer, asked: keys)
      } catch {
        guard asked == generation else { return }
        pages[key]?.failMore(IssueFailure.describe(error), asked: keys)
      }
    }
    regroup()
  }

  func moreFailure(_ group: IssueGroup) -> String? {
    group.more.lazy.compactMap { self.pages[$0]?.moreFailure(host: group.host) }.first
  }

  /// After a write, the list shows what the issue became without asking every tracker again.
  func update(_ detail: JSON, ref: IssueRef, in environment: String) {
    let category = detail["state"]?["category"]?.string
    let leaves = filters.state != "all" && category != filters.state
    let kept = [
      "tracker", "host", "scope", "key", "displayKey", "title", "url", "author", "state", "createdAt", "updatedAt", "closedAt",
      "assignees", "labels", "commentCount", "projectId", "projectTitle",
    ]
    let summary = JSON.object((detail.object ?? [:]).filter { kept.contains($0.key) })
    pages[environment]?.replace(ref, with: leaves ? nil : summary)
    regroup()
  }

  private func regroup() {
    let held = state.environments.compactMap { model in pages[model.key].map { (environment: model.key, page: $0) } }
    groups = IssueGroup.groups(held, query: IssueListFilters.searchText(filters.query), sort: filters.sort) { [state] environment, id in
      let identity = state.environment(environment)?.project(id)?["repositoryIdentity"]
      return identity?["canonicalKey"]?.string?.split(separator: "/").first.map(String.init)
    }
  }

  // MARK: Filters

  /// The scopes whose labels and people the filters offer.
  func loadCandidates() async {
    var seen = Set<[String]>()
    var scopes: [(connection: RpcConnection, scope: IssueScope)] = []
    for environment in environments {
      guard let page = pages[environment.key], let connection = environment.viewConnection else { continue }
      for scope in page.scopes {
        let tracker = page.trackers.first {
          $0["tracker"]?.string == scope.tracker && $0["host"]?.string?.lowercased() == scope.host?.lowercased()
        }
        guard tracker?["configured"]?.bool == true,
          tracker?["capabilities"]?["labels"]?.bool == true || tracker?["capabilities"]?["assignees"]?.bool == true,
          seen.insert([environment.key, scope.host ?? "", scope.scope.lowercased()]).inserted
        else { continue }
        scopes.append((connection, scope))
      }
    }
    await candidates.load(scopes)
  }

  func toggleLabel(_ name: String) {
    if let index = filters.labels.firstIndex(of: name) {
      filters.labels.remove(at: index)
    } else if filters.labels.count < 20 {
      filters.labels.append(name)
    }
  }

  func toggleAssignee(_ login: String) {
    let person = candidates.people.first { $0["login"]?.string?.lowercased() == login }?["login"]?.string
    filters.assignee = filters.assignee?.lowercased() == login ? nil : person
  }

  // MARK: Saved views

  /// The view picked last; the first that matches stands in for it.
  private var pickedView: UUID?

  /// savedViews.ts `savedViewSelection`.
  var currentView: (view: IssueSavedView, modified: Bool)? {
    if let view = views.first(where: { $0.id == pickedView }) { return (view, !view.filters.isSame(as: filters)) }
    return views.first { $0.filters.isSame(as: filters) }.map { ($0, false) }
  }

  func apply(_ view: IssueSavedView) {
    pickedView = view.id
    filters = view.filters
  }

  /// savedViews.ts `savedViewNameError`.
  func nameProblem(_ name: String, editing: UUID? = nil) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "Enter a name for this view." }
    if trimmed.count > 80 { return "Use 80 characters or fewer." }
    return views.contains { $0.id != editing && $0.name.lowercased() == trimmed.lowercased() }
      ? "A view with this name already exists." : nil
  }

  /// Renames the view, or saves the filters as a new one.
  func saveView(_ name: String, editing: UUID? = nil) {
    guard nameProblem(name, editing: editing) == nil else { return }
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let index = views.firstIndex(where: { $0.id == editing }) {
      views[index].name = name
      pickedView = editing
    } else {
      let view = IssueSavedView(name: name, filters: filters)
      views.append(view)
      pickedView = view.id
    }
  }

  func overwrite(_ view: IssueSavedView) {
    guard let index = views.firstIndex(where: { $0.id == view.id }) else { return }
    views[index].filters = filters
    pickedView = view.id
  }

  func delete(_ view: IssueSavedView) {
    views.removeAll { $0.id == view.id }
    pickedView = nil
  }
}
