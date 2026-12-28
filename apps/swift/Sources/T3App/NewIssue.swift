import SwiftUI
import T3Core
import T3Net

/// Files an issue in one of the scopes the projects read (`issues.create`). The web leaves this to
/// agents; the templates, labels and people come from the same RPCs they use.
struct NewIssueView: View {
  let model: IssuesModel
  /// The issue filed, or nil when cancelled.
  let done: (_ environment: String, _ ref: IssueRef?) -> Void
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
  @State private var picking: Pick?
  @State private var loading = false
  @State private var saving = false
  @State private var error: String?

  private enum Pick: Identifiable {
    case labels, assignees
    var id: Self { self }
  }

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
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("New issue").font(.ui(.title3).bold())
      Form {
        Picker("Project", selection: $project) {
          ForEach(model.projects, id: \.id) { Text($0.title).tag("\($0.environment.key)|\($0.id)") }
        }
        if scopes.count > 1 {
          Picker("Where", selection: $scope) {
            ForEach(scopes, id: \.scope) { Text("\(IssueText.trackerName($0.scope.tracker)) · \($0.scope.scope)").tag(Optional($0.scope)) }
          }
        } else if let scope {
          LabeledContent("Where", value: "\(IssueText.trackerName(scope.tracker)) · \(scope.scope)")
        }
      }
      if loading { ProgressView().controlSize(.small) }
      templateRow
      TextField("Title", text: $title).textFieldStyle(.roundedBorder)
      TextEditor(text: $text).font(Theme.Text.sm).frame(minHeight: Zoom.px(180)).issueFieldStyle().accessibilityLabel("Description")
      HStack(spacing: Zoom.px(8)) {
        if capabilities["labels"]?.bool == true {
          Button(labels.isEmpty ? "Labels…" : "Labels: \(labels.sorted().joined(separator: ", "))") { picking = .labels }
        }
        if capabilities["assignees"]?.bool == true {
          Button(assignees.isEmpty ? "Assignees…" : "Assignees: \(assignees.sorted().joined(separator: ", "))") { picking = .assignees }
        }
      }
      .lineLimit(1)
      .popover(item: $picking, arrowEdge: .bottom) { checklist($0) }
      if let problem = error ?? (canWrite ? nil : "Writing to this tracker needs the source-control write scope.") {
        Text(problem).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled)
      }
      HStack {
        Spacer()
        Button("Cancel") { done("", nil) }.keyboardShortcut(.cancelAction)
        Button("Create Issue") { Task { await create() } }
          .keyboardShortcut(.defaultAction)
          .disabled(
            saving || !canWrite || scope == nil || needsTemplate || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(560))
    .onAppear {
      if project.isEmpty, let first = model.projects.first(where: { !model.isHidden($0.id, in: $0.environment) }) ?? model.projects.first {
        project = "\(first.environment.key)|\(first.id)"
      }
    }
    .task(id: project) { await loadScopes() }
    .task(id: scope) { await loadTemplates() }
  }

  @ViewBuilder private var templateRow: some View {
    let own = templates["templates"]?.array ?? []
    let external = templates["externalTemplates"]?.array ?? []
    if !own.isEmpty || !external.isEmpty {
      Menu("Use a Template") {
        ForEach(own.indices, id: \.self) { index in
          Button(own[index]["name"]?.string ?? "") { apply(own[index]) }.help(own[index]["about"]?.string ?? "")
        }
        // Forms only the tracker's own site can render.
        ForEach(external.indices, id: \.self) { index in
          if let url = external[index]["url"]?.string.flatMap(URL.init(string:)), url.scheme == "https" {
            Link("\(external[index]["name"]?.string ?? "") (in the browser)", destination: url)
          }
        }
      }
      .fixedSize()
    }
    if needsTemplate {
      Text("This tracker only takes issues filed from its own forms.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
    }
  }

  private func apply(_ template: JSON) {
    if let text = template["title"]?.string, !text.isEmpty { title = text }
    text = template["body"]?.string ?? text
    labels = Set((template["labels"]?.array ?? []).compactMap(\.string))
    assignees = Set((template["assignees"]?.array ?? []).compactMap { $0.string?.lowercased() })
  }

  private func checklist(_ pick: Pick) -> some View {
    IssueChecklist(
      placeholder: pick == .labels ? "Filter labels" : "Filter people",
      options: pick == .labels ? candidates.labels.map(IssueCandidates.labelOption) : candidates.people.map(IssueCandidates.personOption),
      loading: candidates.loading, error: candidates.error,
      isPicked: { pick == .labels ? labels.contains($0) : assignees.contains($0) },
      toggle: { id in
        if pick == .labels { labels.formSymmetricDifference([id]) } else { assignees.formSymmetricDifference([id]) }
      },
      search: { if pick == .assignees { await candidates.search($0) } }
    )
    .task { await loadCandidates() }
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
      let key = answer["key"]?.string
      done(
        chosen.environment.key,
        key.map { IssueRef(projectId: scope.projectId, tracker: scope.tracker, host: scope.host, scope: scope.scope, key: $0) })
    } catch {
      self.error = IssueFailure.describe(error)
    }
  }
}
