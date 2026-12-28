import SwiftUI
import T3Core
import T3Net

/// Files an issue in one of the scopes the projects read (`issues.create`). The web leaves this to
/// agents; the templates, labels and people come from the same RPCs they use.
struct NewIssueView: View {
  let model: IssuesModel
  let filed: (_ environment: String, _ ref: IssueRef) -> Void
  @State private var project = ""
  @State private var scopes: [(scope: IssueScope, capabilities: JSON)] = []
  @State private var scope: IssueScope?
  @State private var templates: JSON = .null
  @State private var title = ""
  @State private var text = ""
  @State private var labels: Set<String> = []
  /// Lowercased logins.
  @State private var assignees: Set<String> = []
  @State private var candidates = IssueCandidates()
  @State private var query = ""
  @Environment(\.webDismiss) private var dismiss
  @State private var loading = false
  @State private var saving = false
  @State private var error: String?

  private var chosen: (environment: AppModel, id: String, title: String)? {
    model.projects.first { "\($0.environment.key)|\($0.id)" == project }
  }
  private var capabilities: JSON { scopes.first { $0.scope == scope }?.capabilities ?? .null }
  /// The scope's config forbids an issue filed from nothing, and this app cannot fill in its forms.
  private var needsTemplate: Bool {
    templates["blankIssuesEnabled"]?.bool == false && (templates["templates"]?.array ?? []).isEmpty
  }
  private var canWrite: Bool {
    chosen?.environment.viewConnection.map { SessionScopes.shared.allows("source-control:write", on: $0) } ?? false
  }

  var body: some View {
    WebDialog("New issue") {
      field("Project") {
        WebSelect(
          "Project", selection: $project, options: model.projects.map { .init("\($0.environment.key)|\($0.id)", $0.title) }, fill: true)
      }
      if scopes.count > 1 {
        field("Where") {
          WebSelect(
            "Where", selection: $scope,
            options: scopes.map { .init(Optional($0.scope), "\(IssueText.trackerName($0.scope.tracker)) · \($0.scope.scope)") }, fill: true)
        }
      }
      templateRow
      field("Title") { WebInput("Title", text: $title).accessibilityLabel("Title") }
      field("Description") { WebTextArea("", text: $text, rows: 8).accessibilityLabel("Description") }
      HStack(spacing: Zoom.px(8)) {
        if capabilities["labels"]?.bool == true { picker(.labels) }
        if capabilities["assignees"]?.bool == true { picker(.assignees) }
      }
      if let problem = error ?? (canWrite ? nil : "Writing to this tracker needs the source-control write scope.") {
        Text(problem).textStyle(.sm).foregroundStyle(Theme.destructiveForeground).textSelection(.enabled)
      }
    } footer: {
      WebDialogClose()
      WebButton("Create issue", loading: loading || saving) { Task { await create() } }
        .disabled(saving || !canWrite || scope == nil || needsTemplate || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onAppear {
      if project.isEmpty, let first = model.projects.first(where: { !model.isHidden($0.id, in: $0.environment) }) ?? model.projects.first {
        project = "\(first.environment.key)|\(first.id)"
      }
    }
    .task(id: project) { await loadScopes() }
    .task(id: scope) { await loadTemplates() }
  }

  private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      WebLabel(title)
      content()
    }
  }

  @ViewBuilder private var templateRow: some View {
    let own = templates["templates"]?.array ?? []
    let external = templates["externalTemplates"]?.array ?? []
    if !own.isEmpty || !external.isEmpty {
      WebMenu(align: .start) {
        for template in own {
          WebMenuItem(template["name"]?.string ?? "", description: template["about"]?.string) { apply(template) }
        }
        // Forms only the tracker's own site can render.
        for template in external {
          if let url = IssueDetailView.url(template) {
            WebMenuItem(template["name"]?.string ?? "", icon: .externalLink) { NSWorkspace.shared.open(url) }
          }
        }
      } label: {
        WebButtonLabel(title: "Use a template", trailingIcon: .chevronDown, size: .sm)
      }
      .buttonStyle(.web(.outline, size: .sm))
    }
    if needsTemplate {
      Text("This tracker only takes issues filed from its own forms.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    }
  }

  private func apply(_ template: JSON) {
    if let text = template["title"]?.string, !text.isEmpty { title = text }
    text = template["body"]?.string ?? text
    labels = Set((template["labels"]?.array ?? []).compactMap(\.string))
    assignees = Set((template["assignees"]?.array ?? []).compactMap { $0.string?.lowercased() })
  }

  private func picker(_ kind: IssuePicker.Kind) -> some View {
    let picked = kind == .labels ? labels : assignees
    let name = kind == .labels ? "Labels" : "Assignees"
    return WebCombobox(
      search: kind == .labels ? "Search labels" : "Search people", query: $query, busy: candidates.loading, width: 288
    ) {
      let held = picked.map { [kind == .labels ? "name" : "login": .string($0)] as JSON }
      for option in IssuePickerOption.shown(
        kind == .labels ? candidates.labels : candidates.people, held: held, query: query, kind: kind)
      {
        option.entry(picked: picked.contains(option.id)) {
          if kind == .labels { labels.formSymmetricDifference([option.id]) } else { assignees.formSymmetricDifference([option.id]) }
        }
      }
    } label: {
      WebButtonLabel(
        title: picked.isEmpty ? name : picked.sorted().joined(separator: ", "), icon: kind == .labels ? .tag : .userPlus, size: .sm)
        .lineLimit(1)
        .task(id: scope) { await loadCandidates() }
    }
    .buttonStyle(.web(.outline, size: .sm))
    .accessibilityLabel(name)
    .task(id: query) {
      let needle = query.trimmingCharacters(in: .whitespaces)
      guard kind == .assignees, !needle.isEmpty else { return }
      try? await Task.sleep(for: .milliseconds(250))
      if !Task.isCancelled { await candidates.search(needle) }
    }
  }

  private func loadCandidates() async {
    if let connection = chosen?.environment.viewConnection, let scope { await candidates.load([(connection, scope)]) }
  }

  /// A listing names the scopes a project's issues live in and what each tracker can do.
  private func loadScopes() async {
    guard let chosen, let connection = chosen.environment.viewConnection else { return }
    (scopes, scope, templates, error, loading) = ([], nil, .null, nil, true)
    defer { loading = false }
    await SessionScopes.shared.load(connection)
    do {
      let payload = IssueListFilters().list(environment: "").setting("projectId", .string(chosen.id))
      let page = IssueListPage(try await connection.call("issues.list", payload: payload))
      guard !Task.isCancelled else { return }
      scopes = page.scopes.compactMap { scope in
        let tracker = page.trackers.first {
          $0["tracker"]?.string == scope.tracker && $0["host"]?.string?.lowercased() == scope.host?.lowercased()
        }
        guard tracker?["configured"]?.bool == true, let capabilities = tracker?["capabilities"], capabilities["create"]?.bool == true
        else { return nil }
        return (scope, capabilities)
      }
      scope = scopes.first?.scope
      if scopes.isEmpty {
        error =
          page.trackers.first { $0["configured"]?.bool != true }?["detail"]?.string ?? page.errors.first?["message"]?.string
          ?? "No tracker that takes new issues is connected for this project."
      }
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
  }

  private func loadTemplates() async {
    templates = .null
    (labels, assignees) = ([], [])
    guard let connection = chosen?.environment.viewConnection, let scope, capabilities["templates"]?.bool == true else { return }
    let answer = try? await connection.call("issues.templates", payload: .object(scope.payload))
    if !Task.isCancelled, let answer { templates = answer }
  }

  private func create() async {
    guard let chosen, let connection = chosen.environment.viewConnection, let scope else { return }
    saving = true
    defer { saving = false }
    // The write takes the tracker's ids, which only its candidates carry.
    if !assignees.isEmpty { await loadCandidates() }
    let ids = candidates.people.filter { assignees.contains($0["login"]?.string?.lowercased() ?? "") }.compactMap { $0["id"]?.string }
    guard ids.count == assignees.count else {
      error = "Some assignees are not available here. Pick them again."
      return
    }
    do {
      let answer = try await connection.call(
        "issues.create",
        payload: scope.create(
          title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: text, labels: labels.sorted(), assignees: ids))
      dismiss()
      if let key = answer["key"]?.string {
        filed(
          chosen.environment.key,
          IssueRef(projectId: scope.projectId, tracker: scope.tracker, host: scope.host, scope: scope.scope, key: key))
      }
    } catch {
      self.error = IssueFailure.describe(error)
    }
  }
}
