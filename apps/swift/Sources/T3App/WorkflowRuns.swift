import SwiftUI
import T3Core
import T3Net

/// The server's workflow runs and the questions they wait on (apps/web/src/components/workflows),
/// read-only but for answering. Shown while the server runs workflows.
struct WorkflowRunsSection: View {
  let model: AppModel
  @State private var state = Workflows()
  @State private var showsFinished = false
  @State private var error: String?

  private var active: [JSON] { state.runs.filter { $0["endedAt"]?.string == nil } }
  private var finished: [JSON] { state.runs.filter { $0["endedAt"]?.string != nil && $0["status"]?.string != "skipped" } }
  private var canAnswer: Bool { model.viewConnection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }

  var body: some View {
    if model.serverSettings["workflowsEnabled"]?.bool == true {
      if !state.questions.isEmpty {
        SettingsSection("Waiting for you") {
          ForEach(state.questions, id: \.questionKey) { question in
            WorkflowQuestionView(question: question, run: state.runs.first { $0["runId"] == question["runId"] }, enabled: canAnswer) { choice, reason in
              await answer(question, choice, reason)
            }
          }
        }
      }
      SettingsSection("Workflow runs") {
        if active.isEmpty { SettingsRow("Nothing is running", description: Self.known(state.workflows)) }
        ForEach(active, id: \.runKey) { row($0) }
        if !finished.isEmpty {
          SettingsRow("Finished", description: "\(finished.count) recent") {
            Button(showsFinished ? "Hide" : "Show") { showsFinished.toggle() }.controlSize(.small)
          }
          if showsFinished { ForEach(finished, id: \.runKey) { row($0) } }
        }
      }
      .task(id: model.viewConnection.map(ObjectIdentifier.init)) { await follow() }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled).padding(.horizontal, 16) }
    }
  }

  private static func known(_ workflows: [JSON]) -> String? {
    let names = workflows.compactMap { $0["name"]?.string }
    return names.isEmpty ? nil : "Workflows here: \(names.joined(separator: ", "))."
  }

  private func row(_ run: JSON) -> some View {
    let status = run["status"]?.string ?? ""
    let progress = run["progress"]
    let done = progress?["done"]?.int ?? 0
    let step = progress?["step"]?["name"]?.string
    let detail = [
      run["workflow"]?.string, progress == nil ? nil : "\(done) \(done == 1 ? "step" : "steps") done",
      run["endedAt"]?.string == nil ? step.map { "now on \($0)" } : nil, run["detail"]?.string,
      "started \(IssueText.ago(run["startedAt"]?.string))",
    ].compactMap { $0 }.joined(separator: " · ")
    return SettingsRow(run["title"]?.string ?? run["workflow"]?.string ?? "", description: detail) {
      if let url = run["subject"]?["url"]?.string.flatMap(URL.init(string:)), url.scheme == "https" {
        Link(run["subject"]?["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "Open", destination: url).font(Theme.Text.xs).lineLimit(1)
      }
      Text(status.capitalized).font(Theme.Text.xs).foregroundStyle(Self.color(status)).fixedSize()
    }
  }

  private static func color(_ status: String) -> Color {
    switch status {
    case "running": Theme.info
    case "waiting", "paused": Theme.warning
    case "completed": Theme.success
    default: Theme.mutedForeground
    }
  }

  private func follow() async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await updates in connection.stream("workflows.subscribe", payload: Workflows.subscribe) {
        var next = state
        for update in updates { next.apply(update) }
        state = next
        error = nil
      }
    } catch {
      if !Task.isCancelled { self.error = IssueFailure.describe(error) }
    }
  }

  private func answer(_ question: JSON, _ choice: String, _ reason: String?) async {
    guard let connection = model.viewConnection else { return }
    do {
      _ = try await connection.call(
        "workflows.answer",
        payload: Workflows.answer(
          runId: question["runId"]?.string ?? "", name: question["name"]?.string ?? "", choice: choice, reason: reason))
      error = nil
    } catch {
      self.error = IssueFailure.describe(error)
    }
  }
}

extension JSON {
  fileprivate var questionKey: String { Workflows.questionKey(self) }
  fileprivate var runKey: String { self["runId"]?.string ?? "" }
}

/// packages/client-runtime/src/workflows.ts `readWorkflowQuestion`: `request` is whatever the
/// workflow asked with, so a part of another shape is left out.
private struct WorkflowQuestionView: View {
  let question: JSON
  let run: JSON?
  let enabled: Bool
  let answer: (String, String?) async -> Void
  @State private var reason = ""
  @State private var sending = false

  var body: some View {
    let request = question["request"] ?? .null
    let choices = (request["choices"]?.array ?? []).compactMap(\.string)
    let details = request["choiceDetails"]?.array ?? []
    let given = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(request["title"]?.string ?? question["name"]?.string ?? "").font(Theme.Text.sm).fontWeight(.medium)
        Text([run?["title"]?.string, "asked \(IssueText.ago(question["askedAt"]?.string))"].compactMap { $0 }.joined(separator: " · "))
          .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
      if let text = request["data"]?["body"]?.string, !text.isEmpty { MarkdownView(text: text).textSelection(.enabled) }
      ForEach((request["links"]?.array ?? []).indices, id: \.self) { index in
        let link = request["links"]?.array?[index]
        if let url = link?["url"]?.string.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) {
          Link(link?["label"]?.string ?? url.absoluteString, destination: url).font(Theme.Text.xs)
        }
      }
      TextField("Reason", text: $reason, prompt: Text("Why (optional unless a choice asks for it)"), axis: .vertical)
        .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(1...4)
      ForEach(choices, id: \.self) { choice in
        let detail = details.first { $0["value"]?.string == choice }
        let needsReason = detail?["requireReason"]?.bool == true
        HStack(spacing: 10) {
          Button(choice) {
            sending = true
            Task {
              await answer(choice, given.isEmpty ? nil : given)
              sending = false
            }
          }
          .controlSize(.small).disabled(!enabled || sending || (needsReason && given.isEmpty))
          Text([detail?["description"]?.string, needsReason ? "Needs a reason." : nil].compactMap { $0 }.joined(separator: " "))
            .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
      if choices.isEmpty {
        Text("This question can only be answered in T3 Code on the web.").font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
