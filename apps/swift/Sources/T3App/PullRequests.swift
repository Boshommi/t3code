import SwiftUI
import T3Core
import T3Net

/// One pull request: review and merge controls over its conversation, checks,
/// files, review guide and artifacts (PullRequestDetailPanel.tsx).
struct PullRequestDetailView: View {
  @State private var model: PullRequestModel
  @State private var files = PullRequestFilesState()
  @State private var tab: Tab
  private let close: () -> Void

  init(ref: PullRequestRef, connection: RpcConnection, environment: JSON, initialTab: Tab = .conversation, close: @escaping () -> Void) {
    _model = State(initialValue: PullRequestModel(ref: ref, connection: connection, environment: environment))
    _tab = State(initialValue: initialTab)
    self.close = close
  }

  enum Tab: String, CaseIterable {
    case conversation = "Conversation", checks = "Checks", files = "Files", guide = "Guide", artifacts = "Artifacts"
  }

  private var tabs: [Tab] {
    let capabilities = model.detail?["capabilities"]
    return Tab.allCases.filter { tab in
      switch tab {
      case .files: capabilities == nil || capabilities?["diff"]?.bool == true
      case .artifacts: capabilities?["artifacts"]?.bool == true
      default: true
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      notices
      if model.detail == nil {
        if model.error == nil {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ContentUnavailableView {
            Label("Could not load this pull request", systemImage: "arrow.triangle.pull")
          } description: {
            Text(model.error ?? "").textSelection(.enabled)
          } actions: {
            Button("Try again") { Task { await model.load() } }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        content
      }
    }
    .frame(minWidth: Zoom.px(980), idealWidth: Zoom.px(1120), minHeight: Zoom.px(620), idealHeight: Zoom.px(760))
    .id(model.ref)
    .task(id: model.ref) { await model.load() }
    .task(id: model.ref) { await model.follow() }
    .shortcutHandlers([
      "pullRequest.copyNumber": {
        copyToPasteboard("#\(model.ref.number)")
        return true
      },
      "thread.copyReference": {
        guard let url = model.detail?["url"]?.string else { return false }
        copyToPasteboard(url)
        return true
      },
    ])
  }

  @ViewBuilder private var content: some View {
    let openFile = { (path: String) in
      if model.commit != nil { model.show(commit: nil) }
      files.show(path)
      tab = .files
    }
    switch tabs.contains(tab) ? tab : .conversation {
    case .conversation:
      PullRequestConversation(model: model, openFile: openFile) { commit in
        model.show(commit: commit)
        tab = .files
      }
    case .checks: PullRequestChecksTab(model: model)
    case .files: PullRequestFilesTab(model: model, state: files)
    case .guide: PullRequestGuideTab(model: model, openFile: openFile)
    case .artifacts: PullRequestArtifactsTab(model: model)
    }
  }

  @ViewBuilder private var notices: some View {
    if let error = model.error, model.detail != nil {
      HStack {
        Text(error).foregroundStyle(Theme.error).textSelection(.enabled)
        Spacer()
        Button("Dismiss") { model.dismissError() }.buttonStyle(.borderless)
      }
      .font(.ui(.callout)).padding(.horizontal).padding(.vertical, Zoom.px(6))
    }
    if model.hasNewerCommits {
      HStack {
        Text("New commits were pushed since you opened this.")
        Button("Show them") { model.showNewerCommits() }
        Spacer()
      }
      .font(.ui(.callout)).padding(.horizontal).padding(.vertical, Zoom.px(6))
      .background(Theme.info.opacity(0.1))
    }
  }

  private var header: some View {
    let detail = model.detail
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(alignment: .firstTextBaseline) {
        Text(detail?["title"]?.string ?? model.ref.repository).font(.ui(.title3).bold()).lineLimit(2).textSelection(.enabled)
        Text(verbatim: "#\(model.ref.number)").foregroundStyle(.secondary)
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        if let url = detail?["url"]?.string.flatMap(URL.init(string:)) { Link("Open on host", destination: url) }
        Button("Done", action: close).keyboardShortcut(.cancelAction)
      }
      HStack(spacing: Zoom.px(8)) {
        if let detail {
          PullRequestStateBadge(state: detail["state"]?.string, draft: detail["isDraft"]?.bool == true)
          Text(
            "\(detail["author"]?["login"]?.string ?? "ghost") \(Self.verb(detail["state"]?.string)) \(detail["headBranch"]?.string ?? "") into \(detail["baseBranch"]?.string ?? "")"
          )
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          DiffCounts(additions: detail["additions"]?.int ?? 0, deletions: detail["deletions"]?.int ?? 0)
        }
        PullRequestStackStrip(model: model, open: openLayer)
        Spacer()
      }
      .font(.ui(.callout))
      HStack {
        Picker("", selection: $tab) {
          ForEach(tabs, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Spacer()
        PullRequestActionBar(model: model)
      }
    }
    .padding()
  }

  private func openLayer(_ number: Int) {
    guard number != model.ref.number else { return }
    model = PullRequestModel(ref: model.ref.layer(number), connection: model.connection, environment: model.environment)
    files = PullRequestFilesState()
  }

  static func verb(_ state: String?) -> String {
    state == "merged" ? "merged" : state == "closed" ? "wanted to merge" : "wants to merge"
  }

  static func checkIcon(_ status: String?) -> String {
    switch status {
    case "success", "passing": "checkmark.circle.fill"
    case "failure", "failing": "xmark.circle.fill"
    case "skipped", "neutral", "cancelled": "minus.circle"
    case "action-required": "exclamationmark.circle.fill"
    default: "clock"
    }
  }

  static func checkColor(_ status: String?) -> Color {
    switch checkIcon(status) {
    case "checkmark.circle.fill": Theme.success
    case "xmark.circle.fill": Theme.error
    case "exclamationmark.circle.fill": Theme.warning
    default: .secondary
    }
  }

  static func date(_ iso: String) -> String {
    guard let ms = Sidebar.parse(iso) else { return iso }
    return ClientSettings.formatDateTime(Date(timeIntervalSince1970: ms / 1000))
  }
}

struct PullRequestStateBadge: View {
  let state: String?
  let draft: Bool

  var body: some View {
    let (label, color): (String, Color) =
      draft && state == "open" ? ("Draft", .secondary)
      : state == "open" ? ("Open", .green) : state == "merged" ? ("Merged", .purple) : ("Closed", .red)
    Text(label).font(.ui(.caption).bold()).padding(.horizontal, Zoom.px(6)).padding(.vertical, 2)
      .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
  }
}

/// `T3_OPEN_PR=<projectId>|<host>|<repository>|<number>` (+ `T3_PR_TAB`)
/// opens one pull request's detail at launch, for scripted checks.
struct ScriptedPullRequest: ViewModifier {
  let model: AppModel?
  @State private var ref: PullRequestRef?

  func body(content: Content) -> some View {
    content
      .task(id: model?.phase == .live) {
        guard ref == nil, model?.phase == .live, let spec = Debug.environment["T3_OPEN_PR"] else { return }
        let parts = spec.split(separator: "|").map(String.init)
        guard parts.count == 4, let number = Int(parts[3]) else { return }
        ref = PullRequestRef(projectId: parts[0], host: parts[1], repository: parts[2], number: number)
      }
      .sheet(item: $ref) { ref in
        if let connection = model?.viewConnection {
          PullRequestDetailView(
            ref: ref, connection: connection, environment: model?.capabilities ?? .null,
            initialTab: PullRequestDetailView.Tab(rawValue: Debug.environment["T3_PR_TAB"] ?? "") ?? .conversation
          ) { self.ref = nil }
        }
      }
  }
}
