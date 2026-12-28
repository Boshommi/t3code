import SwiftUI
import T3Core

/// Checks that need attention first, then running ones, then the rest folded (PullRequestChecksPopover.tsx).
struct PullRequestChecksTab: View {
  let model: PullRequestModel
  @State private var showsCompleted = false

  var body: some View {
    let checks = model.detail?["checks"]?.array ?? []
    let (attention, running, completed) = PullRequestRules.groupedChecks(checks)
    let folds = !(attention.isEmpty && running.isEmpty) && !completed.isEmpty
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(PullRequestRules.describe(checks)).font(.ui(.headline))
        Spacer()
        if model.can("approve-workflows") {
          let count = model.detail?["workflowApprovalsRequired"]?.int ?? 0
          Button("Approve \(count) workflow\(count == 1 ? "" : "s") to run") { Task { await model.run("approve-workflows") } }
            .disabled(model.busy)
        }
      }
      .padding(Zoom.px(12))
      if checks.isEmpty {
        ContentUnavailableView("No checks", systemImage: "checkmark.seal", description: Text("The host reports none for the latest commit."))
      } else {
        List {
          rows("Needs attention", attention)
          rows("Running", running)
          if folds, !showsCompleted {
            Button("Show \(completed.count) completed") { showsCompleted = true }.buttonStyle(.link)
          } else {
            rows("Completed", completed)
          }
        }
      }
    }
  }

  @ViewBuilder private func rows(_ title: String, _ checks: [JSON]) -> some View {
    if !checks.isEmpty {
      Section(title) {
        ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
          let status = check["status"]?.string
          HStack {
            Image(systemName: PullRequestDetailView.checkIcon(status)).foregroundStyle(PullRequestDetailView.checkColor(status))
              .accessibilityLabel(status ?? "unknown")
            Text(check["name"]?.string ?? "check")
            if check["required"]?.bool == true { Text("Required").font(.ui(.caption)).foregroundStyle(.secondary) }
            Spacer()
            if let description = check["description"]?.string { Text(description).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1) }
            if let url = check["url"]?.string.flatMap(URL.init(string:)) { Link(status == "failure" ? "View log" : "Details", destination: url) }
          }
        }
      }
    }
  }
}

/// Files the host's workflows attached to the head commit (PullRequestArtifactsTab.tsx).
struct PullRequestArtifactsTab: View {
  let model: PullRequestModel
  @State private var items: [JSON]?
  @State private var page = 1
  @State private var hasMore = false
  @State private var error: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if let error { Text(error).foregroundStyle(Theme.error).textSelection(.enabled) }
        if let items {
          if items.isEmpty { ContentUnavailableView("No artifacts", systemImage: "shippingbox") }
          ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            GroupBox {
              VStack(alignment: .leading, spacing: Zoom.px(6)) {
                HStack {
                  Text(item["name"]?.string ?? "").font(.ui(.headline))
                  Spacer()
                  if let author = item["author"]?.string { Text(author) }
                  if let sha = item["commitSha"]?.string { Text(sha.prefix(7)).font(Theme.Text.mono) }
                }
                .foregroundStyle(.secondary)
                if let markdown = item["markdown"]?.string {
                  MarkdownView(text: markdown).textSelection(.enabled)
                } else {
                  Text("This artifact is a web page.").foregroundStyle(.secondary)
                  if let url = model.detail?["url"]?.string.flatMap({ URL(string: $0 + "/artifacts") }) { Link("Open on host", destination: url) }
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          if hasMore { Button("Load more") { page += 1 } }
        } else if error == nil {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding()
    }
    .task(id: page) {
      do {
        let result = try await model.connection.call(
          "pullRequests.artifacts", payload: model.ref.artifacts(page: page, head: model.detail?["headSha"]?.string))
        items = (page == 1 ? [] : items ?? []) + (result["items"]?.array ?? [])
        hasMore = result["hasNextPage"]?.bool == true
        error = nil
      } catch {
        if !Task.isCancelled { self.error = PullRequestModel.message(error) }
      }
    }
  }
}

/// The change in a sensible reading order, one stop at a time.
struct PullRequestGuideTab: View {
  let model: PullRequestModel
  let openFile: (String) -> Void

  var body: some View {
    let guide = model.guide?["guide"] ?? .null
    let run = model.guide?["run"] ?? .null
    ScrollView {
      VStack(alignment: .leading, spacing: Zoom.px(14)) {
        if run["_tag"]?.string == "Running" || model.pending == "guide" {
          Label("Writing the review guide…", systemImage: "hourglass")
        } else if run["_tag"]?.string == "Failed" {
          Text(run["detail"]?.string ?? "The review guide failed.").foregroundStyle(Theme.error)
        }
        if guide.isNull {
          ContentUnavailableView {
            Label("No review guide yet", systemImage: "map")
          } description: {
            Text("A guide walks through the change in a sensible reading order. Writing one runs a model turn.")
          } actions: {
            Button("Write a guide") { Task { await model.generateGuide() } }.disabled(model.busy || !model.canOperate)
          }
        } else {
          if guide["headSha"]?.string != model.guide?["currentHeadSha"]?.string {
            Text("Written for an older commit.").font(.ui(.caption)).foregroundStyle(Theme.warning)
          }
          ForEach(Array((guide["stops"]?.array ?? []).enumerated()), id: \.offset) { index, stop in self.stop(index, stop) }
          Button("Rewrite the guide") { Task { await model.generateGuide() } }.disabled(model.busy || !model.canOperate)
        }
      }
      .padding()
    }
  }

  private func stop(_ index: Int, _ stop: JSON) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      Text("\(index + 1). \(stop["title"]?.string ?? "")").font(.ui(.headline))
      if let attention = stop["attention"], !attention.isNull {
        Label(attention["note"]?.string ?? "", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
      }
      MarkdownView(text: stop["summary"]?.string ?? "")
      ForEach(Array((stop["files"]?.array ?? []).enumerated()), id: \.offset) { _, file in
        HStack(alignment: .firstTextBaseline) {
          Button(file["path"]?.string ?? "") { openFile(file["path"]?.string ?? "") }.buttonStyle(.link).font(Theme.Text.mono)
          if let note = file["note"]?.string { Text(note).foregroundStyle(.secondary) }
        }
        .font(.ui(.callout))
      }
      ForEach(Array((stop["notes"]?.array ?? []).enumerated()), id: \.offset) { _, note in
        VStack(alignment: .leading, spacing: 2) {
          Text("\(note["path"]?.string ?? ""):\(note["line"]?.int ?? 0), \(note["title"]?.string ?? "")").font(.ui(.callout).bold())
          MarkdownView(text: note["body"]?.string ?? "")
        }
      }
      ForEach(Array((stop["questions"]?.array ?? []).enumerated()), id: \.offset) { _, question in
        Label(question.string ?? "", systemImage: "questionmark.circle")
      }
    }
    .padding(Zoom.px(10))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Zoom.px(8)))
  }
}
