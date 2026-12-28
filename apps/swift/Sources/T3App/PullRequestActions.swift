import SwiftUI
import T3Core

enum PullRequestLabels {
  static func merge(_ method: String) -> String {
    ["merge": "Merge", "squash": "Squash and merge", "rebase": "Rebase and merge", "fast-forward": "Fast-forward merge"][method] ?? method.capitalized
  }

  static func autoMerge(_ method: String?) -> String {
    method.map { "Auto-merge (\(merge($0).lowercased()))" } ?? "Auto-merge"
  }

  static func queue(_ entry: JSON) -> String {
    let state = ["queued": "waiting", "mergeable": "ready to merge", "unmergeable": "cannot merge", "locked": "locked"][entry["state"]?.string ?? ""]
    return "Queued (#\(entry["position"]?.int ?? 0), \(state ?? "awaiting checks"))"
  }

  static func blocker(_ reason: String?) -> String? {
    switch reason {
    case nil: nil
    case "draft-layers": "A layer below is still a draft"
    case "closed-layers": "A layer below is closed"
    case "missing-revisions": "The host did not report every layer's commit"
    default: "Nothing to merge here"
    }
  }
}

/// The header's review, merge and more-actions controls (PullRequestDetailPanel.tsx).
struct PullRequestActionBar: View {
  let model: PullRequestModel
  @State private var reviewing = false
  @State private var confirming: Confirmation?

  /// What a dialog asks before it runs.
  enum Confirmation: String, Identifiable {
    case deleteBranch, mergeStack, autoMergeStack, rebaseStack
    var id: String { rawValue }
  }

  var body: some View {
    if let detail = model.detail {
      HStack(spacing: Zoom.px(8)) {
        review(detail)
        primary(detail)
        more(detail)
      }
      .disabled(model.busy)
      .fixedSize()
      .confirmationDialog(title(confirming, detail), isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { choice in
        Button(verb(choice), role: choice == .deleteBranch ? .destructive : nil) { perform(choice) }
      } message: { choice in
        Text(message(choice, detail))
      }
    }
  }

  // MARK: Review

  @ViewBuilder private func review(_ detail: JSON) -> some View {
    let own = model.canWrite ? PullRequestRules.viewerReview(detail, model.activity) : nil
    if model.canReview {
      if !model.drafts.isEmpty {
        Button("Finish review (\(model.drafts.count))") { reviewing = true }.buttonStyle(.borderedProminent)
      } else {
        if own == "approve" {
          ConfirmButton("Approve", confirm: "Confirm approve?") { Task { await model.review(verdict: "approve", body: "") } }
        } else if own == "approved" {
          Label("You approved", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success).font(.ui(.callout))
        }
        Button("Review…") { reviewing = true }
      }
    }
    // Anchored apart from the button, which changes while the form is open.
    Color.clear.frame(width: 0, height: 0)
      .popover(isPresented: $reviewing, arrowEdge: .bottom) { PullRequestReviewForm(model: model) { reviewing = false } }
  }

  // MARK: Merge

  @ViewBuilder private func primary(_ detail: JSON) -> some View {
    switch PullRequestRules.primaryControl(detail, stackOwnsMerge: model.mergesStack) {
    case "resolve":
      Label("Conflicts", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning).font(.ui(.callout))
        .help("This branch conflicts with \(detail["baseBranch"]?.string ?? "its base")")
    case "ready" where model.can("ready"):
      Button("Ready for review") { run("ready") }
    case "auto-merge-armed":
      let queue = detail["mergeQueue"] ?? .null
      Label(queue.isNull ? PullRequestLabels.autoMerge(detail["autoMergeMethod"]?.string) : PullRequestLabels.queue(queue), systemImage: "clock.arrow.circlepath")
        .foregroundStyle(.secondary).font(.ui(.callout))
    case "enable-auto-merge" where model.can("enable-auto-merge"):
      mergeButton(PullRequestLabels.autoMerge(model.mergeMethod), confirm: "Confirm auto-merge?", action: "enable-auto-merge")
    case "merge" where model.can("merge"):
      mergeButton(PullRequestLabels.merge(model.mergeMethod), confirm: "Confirm merge?", action: "merge")
    default: EmptyView()
    }
    if model.mergesStack, let stack = model.stack { stackControls(stack, detail) }
  }

  @ViewBuilder private func mergeButton(_ title: String, confirm: String, action: String) -> some View {
    HStack(spacing: Zoom.px(2)) {
      ConfirmButton(title, confirm: confirm, prominent: true) { run(action) }
        .disabled(!model.mergesAlone || (action == "merge" && model.blockedByThreads))
        .help(blockedReason(action) ?? title)
      if model.mergeMethods.count > 1 { methodMenu }
    }
  }

  private func blockedReason(_ action: String) -> String? {
    if !model.mergesAlone { return model.stackError == nil ? "Checking stack membership…" : "Couldn’t check stack membership" }
    return action == "merge" && model.blockedByThreads ? "Resolve every conversation first" : nil
  }

  private var methodMenu: some View {
    Menu {
      Picker("Merge method", selection: Binding(get: { model.mergeMethod }, set: { model.mergeMethodChoice = $0 })) {
        ForEach(model.mergeMethods, id: \.self) { Text(PullRequestLabels.merge($0)).tag($0) }
      }
      .pickerStyle(.inline)
    } label: {
      Image(systemName: "chevron.down")
    }
    .menuIndicator(.hidden).fixedSize()
    .help("Merge method").accessibilityLabel("Merge method")
  }

  @ViewBuilder private func stackControls(_ stack: PullRequestStack, _ detail: JSON) -> some View {
    let scope = stack.mergeScope(model.ref.number)
    if detail["state"]?.string == "open", detail["autoMergeEnabled"]?.bool != true, model.can("merge") {
      Button(scope.layers.count > 1 ? "Merge \(scope.layers.count) layers…" : "Merge layer…") { confirming = .mergeStack }
        .buttonStyle(.borderedProminent)
        .disabled(scope.blocker != nil || model.blockedByThreads || model.stackPending)
        .help(PullRequestLabels.blocker(scope.blocker) ?? "Merge this layer and the open ones below it")
      if model.mergeMethods.count > 1 { methodMenu }
    }
  }

  // MARK: More

  private func more(_ detail: JSON) -> some View {
    Menu {
      if detail["isDraft"]?.bool != true, model.can("draft") { Button("Convert to draft") { run("draft") } }
      if model.mergesAlone {
        let leading = PullRequestRules.primaryControl(detail, stackOwnsMerge: false)
        if leading != "merge", detail["mergeQueue"] == nil, !model.blockedByThreads, model.can("merge") {
          Button("\(PullRequestLabels.merge(model.mergeMethod)) now") { run("merge") }
        }
        if leading != "enable-auto-merge", model.can("enable-auto-merge") {
          Button("Merge when checks pass") { run("enable-auto-merge") }
        }
        if model.can("disable-auto-merge") { Button("Cancel auto-merge") { run("disable-auto-merge") } }
      } else if model.mergesStack, let stack = model.stack {
        let blocked = stack.mergeScope(model.ref.number).blocker != nil
        if detail["capabilities"]?["stackAutoMerge"]?.bool == true {
          if model.can("disable-auto-merge") {
            Button("Cancel stack auto-merge") { run("disable-auto-merge", stack: true) }
          } else if model.can("enable-auto-merge") {
            Button("Merge stack when checks pass…") { confirming = .autoMergeStack }.disabled(blocked)
          }
        }
        if model.canWrite, detail["viewerPermissions"]?["stackRebase"]?.bool == true {
          Button("Rebase stack…") { confirming = .rebaseStack }.disabled(stack.rebase == nil)
        }
      }
      if model.can("update-branch") {
        Menu("Update branch") {
          ForEach(PullRequestRules.updateMethods(detail), id: \.self) { method in
            Button(method == "rebase" ? "Rebase onto \(detail["baseBranch"]?.string ?? "base")" : "Merge \(detail["baseBranch"]?.string ?? "base") in") {
              Task { await model.run("update-branch", updateMethod: method) }
            }
          }
        }
      }
      if model.can("approve-workflows") { Button("Approve workflows to run") { run("approve-workflows") } }
      if model.can("reopen") { Button("Reopen") { run("reopen") } }
      if model.can("revert") { Menu("Revert") { Button("Open a revert pull request") { run("revert") } } }
      if model.can("delete-branch") { Button("Delete branch…") { confirming = .deleteBranch } }
      if model.can("close") { Menu("Close") { Button("Close without merging") { run("close") } } }
      Divider()
      Button("Copy link") { if let url = detail["url"]?.string { copyToPasteboard(url) } }
      Button("Copy number") { copyToPasteboard("#\(model.ref.number)") }
      Button("Copy branch name") { if let branch = detail["headBranch"]?.string { copyToPasteboard(branch) } }
      Button("Refresh") { Task { await model.refresh() } }
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuIndicator(.hidden).fixedSize()
    .help("More actions").accessibilityLabel("More actions")
  }

  private func run(_ action: String, stack: Bool = false) { Task { await model.run(action, stack: stack) } }

  // MARK: Dialogs

  private func perform(_ choice: Confirmation) {
    switch choice {
    case .deleteBranch: run("delete-branch")
    case .mergeStack: run("merge", stack: true)
    case .autoMergeStack: run("enable-auto-merge", stack: true)
    case .rebaseStack: Task { await model.rebaseStack() }
    }
  }

  private func verb(_ choice: Confirmation) -> String {
    switch choice {
    case .deleteBranch: "Delete branch"
    case .mergeStack: PullRequestLabels.merge(model.mergeMethod)
    case .autoMergeStack: "Merge when checks pass"
    case .rebaseStack: "Rebase stack"
    }
  }

  private func title(_ choice: Confirmation?, _ detail: JSON) -> String {
    switch choice {
    case .deleteBranch: "Delete branch \(detail["headBranch"]?.string ?? "")?"
    case .mergeStack: "Merge the stack through #\(model.ref.number)?"
    case .autoMergeStack: "Merge the stack through #\(model.ref.number) when checks pass?"
    case .rebaseStack: "Rebase the whole stack?"
    case nil: ""
    }
  }

  private func message(_ choice: Confirmation, _ detail: JSON) -> String {
    let layers = model.stack?.mergeScope(model.ref.number).layers.map { "#\($0.number)" }.joined(separator: ", ") ?? ""
    return switch choice {
    case .deleteBranch:
      "This deletes it from \(detail["headRepositoryNameWithOwner"]?.string ?? model.ref.repository). Local branches and worktrees are not changed."
    case .mergeStack, .autoMergeStack: "Lands \(layers) into \(model.stack?.base ?? "the base branch")."
    case .rebaseStack: "Every unmerged layer is rebased onto the one below it and its branch is rewritten on the host."
    }
  }
}

/// The verdict and summary sent with every held line comment (PullRequestReviewForm.tsx).
private struct PullRequestReviewForm: View {
  let model: PullRequestModel
  let close: () -> Void
  @State private var summary: String
  @State private var verdict = "comment"

  init(model: PullRequestModel, close: @escaping () -> Void) {
    self.model = model
    self.close = close
    _summary = State(initialValue: PullRequestDrafts.read(model.ref).summary)
  }

  /// Authors may comment on their own change, not judge it.
  private var verdicts: [String] { model.verdicts }

  private var ready: Bool {
    PullRequestRules.canSubmit(
      verdict: verdict, summary: summary, comments: model.drafts.count, provider: model.detail?["provider"]?.string)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      Text("Finish your review").font(.ui(.headline))
      Picker("Verdict", selection: $verdict) {
        ForEach(verdicts, id: \.self) { verdict in
          Text(verdict == "approve" ? "Approve" : verdict == "comment" ? "Comment" : "Request changes").tag(verdict)
        }
      }
      .pickerStyle(.radioGroup).labelsHidden()
      PullRequestTextBox(model: model, placeholder: "Summarize your review", text: $summary, focusOnAppear: true, submit: submit)
      if !model.drafts.isEmpty {
        Text("\(model.drafts.count) line comment\(model.drafts.count == 1 ? "" : "s") will be sent with it.").foregroundStyle(.secondary)
      }
      if let error = model.error { Text(error).foregroundStyle(Theme.error).textSelection(.enabled) }
      HStack {
        Spacer()
        Button("Cancel", action: close)
        Button(model.busy ? "Submitting…" : "Submit review", action: submit).buttonStyle(.borderedProminent)
          .disabled(!ready || model.busy || !verdicts.contains(verdict))
      }
    }
    .font(.ui(.callout))
    .padding(Zoom.px(14))
    .frame(width: Zoom.px(400))
    .onAppear { if !verdicts.contains(verdict), let first = verdicts.first { verdict = first } }
    .onChange(of: summary) { PullRequestDrafts.update(model.ref) { $0.summary = summary } }
  }

  private func submit() {
    guard ready, !model.busy, verdicts.contains(verdict) else { return }
    let body = summary
    Task {
      guard await model.review(verdict: verdict, body: body) else { return }
      if summary == body {
        summary = ""
        PullRequestDrafts.update(model.ref) { $0.summary = "" }
      }
      close()
    }
  }
}

/// Where this pull request sits in its stack, with every layer one click away
/// (PullRequestStackHeader.tsx).
struct PullRequestStackStrip: View {
  let model: PullRequestModel
  let open: (Int) -> Void

  var body: some View {
    if let stack = model.stack {
      let position = (stack.layers.firstIndex { $0.number == model.ref.number } ?? 0) + 1
      Menu {
        // Top layer first, as it reads on the host.
        ForEach(stack.layers.reversed()) { layer in
          Button { open(layer.number) } label: {
            Label(
              String("#\(layer.number)  \(layer.title ?? layer.headBranch)\(layer.isDraft ? " (draft)" : layer.state == "open" ? "" : " (\(layer.state))")"),
              systemImage: layer.number == model.ref.number ? "checkmark" : "")
          }
        }
        Divider()
        Text("Based on \(stack.base)")
      } label: {
        Label("Stack, layer \(position) of \(stack.layers.count)", systemImage: "square.stack.3d.up")
      }
      .menuStyle(.borderlessButton).fixedSize()
      .help("Layers of this stack")
    }
  }
}
