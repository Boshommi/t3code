import SwiftUI
import T3Core
import T3Net

/// The workflow runs about an issue or that touched it on any connected server, on its own view (WorkflowRunsAbout.tsx).
struct WorkflowRunsAbout: View {
  let subject: String
  let ref: IssueRef
  let environments: [AppModel]
  let state: AppState?
  @State private var found: [Found] = []

  private struct Found: Identifiable {
    let environment: AppModel
    let node: WorkflowNode
    var id: String { "\(node.run["runId"]?.string ?? "")" }
  }

  var body: some View {
    let servers = environments.filter(\.runsWorkflows)
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if !found.isEmpty {
        Text("Workflow runs").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).accessibilityAddTraits(.isHeader)
        VStack(spacing: Zoom.px(2)) {
          ForEach(found) { row in
            WorkflowAboutRow(node: row.node) {
              guard let state else { return }
              IssuesPresenter.shared.open(state, run: (row.environment.key, row.node.id))
            }
          }
        }
      }
    }
    .padding(.top, found.isEmpty ? 0 : Zoom.px(12))
    .task(id: servers.map(\.key).joined(separator: "\n") + subject) {
      var next: [Found] = []
      for server in servers {
        let answer = try? await server.viewConnection?.call(
          "workflows.about", payload: ["subject": .string(subject), "issue": .object(ref.payload)])
        guard let answer else { continue }
        var list = Workflows()
        list.apply(answer)
        next += list.nodes.map { Found(environment: server, node: $0) }
      }
      if !Task.isCancelled { found = next }
    }
  }
}

private struct WorkflowAboutRow: View {
  let node: WorkflowNode
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: Zoom.px(6)) {
        WorkflowChip(name: node.run["workflow"]?.string ?? "")
        Text(node.run["title"]?.string ?? "").foregroundStyle(Theme.foreground).frame(maxWidth: .infinity, alignment: .leading)
        if let question = node.questions.first { Text(WorkflowQuestionText(question).title).foregroundStyle(Theme.mutedForeground) }
        WorkflowStateWord(node: node)
      }
      .lineLimit(1).textStyle(.xs)
      .padding(.horizontal, Zoom.px(6)).padding(.vertical, Zoom.px(4))
      .background(hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.md))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
  }
}
