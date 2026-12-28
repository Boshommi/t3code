import SwiftUI
import T3Core

/// threadRowPreviewThreads.ts: a sample thread for trying out a row layout.
private struct SampleThread {
  enum Status: CaseIterable { case working, waiting, input, approval, failed, done, woke, idle }

  let title: Int
  let status: Status
  let project: Int
  let branch: Int?
  let pull: (number: Int, state: String, draft: Bool)?
  let issues: Int
  let minutesAgo: Double
  let remote: Bool
  let subagents: Int
  var pinned = false

  static let titles = [
    "Add dynamic workflows to mobile", "Quick question about the sidebar", "Fix the flaky deploy check", "Rename the settings sections",
    "Speed up the build cache", "Review the onboarding copy", "Upgrade the editor to the new API",
    "Find out why the sidebar jumps when the window is resized in split view",
  ]
  private static let branches = [
    "t3/mobile-workflows", "fix/deploy-check", "feature/settings-rename", "perf/build-cache",
    "fix/sidebar-jumps-when-the-window-is-resized-in-split-view",
  ]

  /// Every status, so the first look shows each one.
  static let examples = [
    SampleThread(
      title: 0, status: .working, project: 0, branch: 0, pull: (18642, "open", false), issues: 2, minutesAgo: 4, remote: false,
      subagents: 0, pinned: true),
    SampleThread(title: 3, status: .input, project: 1, branch: 2, pull: nil, issues: 0, minutesAgo: 12, remote: true, subagents: 0),
    SampleThread(
      title: 2, status: .done, project: 0, branch: 1, pull: (18630, "merged", false), issues: 1, minutesAgo: 35, remote: false,
      subagents: 0),
    SampleThread(
      title: 6, status: .approval, project: 1, branch: 3, pull: (18660, "open", true), issues: 0, minutesAgo: 50, remote: true,
      subagents: 0),
    SampleThread(title: 5, status: .woke, project: 1, branch: nil, pull: nil, issues: 0, minutesAgo: 180, remote: false, subagents: 0),
    SampleThread(title: 4, status: .waiting, project: 0, branch: 3, pull: nil, issues: 3, minutesAgo: 9, remote: true, subagents: 2),
    SampleThread(
      title: 7, status: .failed, project: 0, branch: 4, pull: (18501, "closed", false), issues: 0, minutesAgo: 300, remote: false,
      subagents: 0),
    SampleThread(title: 1, status: .idle, project: 0, branch: nil, pull: nil, issues: 0, minutesAgo: 2880, remote: false, subagents: 0),
  ]

  static func random() -> [SampleThread] {
    titles.indices.shuffled().map { title in
      let status = (Status.allCases + [.idle]).randomElement()!
      let running = [.working, .waiting, .input, .approval].contains(status)
      let chance = { (share: Double) in Double.random(in: 0..<1) < share }
      return SampleThread(
        title: title, status: status, project: chance(0.6) ? 0 : 1, branch: chance(0.7) ? branches.indices.randomElement() : nil,
        pull: chance(0.5) ? (18000 + Int.random(in: 0..<900), ["open", "open", "merged", "closed"].randomElement()!, chance(0.2)) : nil,
        issues: chance(0.4) ? Int.random(in: 1...3) : 0,
        minutesAgo: Double(running ? Int.random(in: 1...45) : Int.random(in: 2..<4002)), remote: chance(0.4),
        subagents: status == .waiting ? Int.random(in: 1...3) : 0, pinned: chance(0.15))
    }
  }

  func shell(_ index: Int, instance: String, now: Date) -> JSON {
    let at = { (minutes: Double) in JSON.string(now.addingTimeInterval(-minutes * 60).ISO8601Format()) }
    let running = [.working, .waiting, .input, .approval].contains(status)
    let run = JSON.string("preview-run-\(index)")
    var shell: [String: JSON] = [
      "id": .string("preview-thread-\(index)"), "projectId": .string("preview-project-\(project)"), "title": .string(Self.titles[title]),
      "providerInstanceId": .string(instance), "modelSelection": ["instanceId": .string(instance), "model": "preview"],
      "branch": branch.map { .string(Self.branches[$0]) } ?? .null,
      "latestRunId": status != .idle || minutesAgo < 600 ? run : .null, "activeRunId": running ? run : .null,
      "status": running ? "running" : status == .failed ? "failed" : "completed", "latestRunStartedAt": at(minutesAgo),
      "latestRunCompletedAt": running && status != .waiting ? .null : at(minutesAgo),
      "pendingBackgroundTasks": .array((0..<subagents).map { ["taskId": .string("preview-task-\($0)"), "kind": "subagent"] }),
      "runningSubagentCount": .number(Double(subagents)), "latestUserMessageAt": at(minutesAgo), "createdAt": at(minutesAgo + 30),
      "updatedAt": at(minutesAgo),
      "lastVisitedAt": at([.done, .failed, .woke].contains(status) ? minutesAgo + 5 : max(0, minutesAgo - 1)),
      "issues": .array(
        (0..<issues).map { ["key": .string("\(41 + $0)"), "url": .string("https://github.com/pingdotgg/t3code/issues/\(41 + $0)")] }),
    ]
    if running { shell["activityRunStartedAt"] = at(minutesAgo) }
    if status == .woke { shell["snoozedUntil"] = at(2) }
    if status == .input || status == .approval {
      shell["pendingRuntimeRequest"] = [
        "id": "preview-request", "kind": status == .input ? "user_input" : "dynamic_tool_call", "createdAt": at(minutesAgo),
      ]
    }
    if let pull {
      shell["pullRequests"] = [
        [
          "host": "github.com", "repository": "pingdotgg/t3code", "number": .number(Double(pull.number)),
          "url": .string("https://github.com/pingdotgg/t3code/pull/\(pull.number)"), "source": "manual", "linkedAt": at(minutesAgo),
          "snapshot": [
            "state": .string(pull.state), "title": .string(Self.titles[title]), "headBranch": "main", "baseBranch": "main",
            "isDraft": .bool(pull.draft), "updatedAt": at(minutesAgo), "syncedAt": at(minutesAgo),
          ],
          "stack": .null,
        ]
      ]
    }
    return .object(shell)
  }
}

/// `PreviewSidebar`: sample threads drawn by the sidebar's own row, so the preview cannot drift from it.
struct SidebarRowPreview: View {
  let state: AppState
  let layout: SidebarRowLayout
  @State private var samples = SampleThread.examples
  @State private var several: Bool?
  @State private var selected: Int?
  @State private var width = SidebarModel.shared.width
  @State private var room = Double.infinity
  @State private var dragged: Double?
  @State private var now = Date()

  var body: some View {
    let several = several ?? (state.environments.count > 1)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(4)) {
        Text("Preview").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        Spacer(minLength: 0)
        ForEach([false, true], id: \.self) { value in
          WebButton(value ? "Multiple environments" : "One environment", variant: several == value ? .secondary : .ghostMuted, size: .xs) {
            self.several = value
          }
          .accessibilityAddTraits(several == value ? .isSelected : [])
        }
        WebButton("Randomize", icon: .shuffle, variant: .ghostMuted, size: .xs) { samples = SampleThread.random() }
      }
      WebHugHeight(limit: Zoom.px(384)) {
        ScrollView {
          rows(several)
            .overlay(alignment: .trailing) { handle }
            .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
      }
      .background(Theme.muted.opacity(0.6), in: rounded(Theme.Radius.lg))
      .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 / Zoom.shared.factor - 32 }
    }
  }

  private func rows(_ several: Bool) -> some View {
    let model = state.current ?? state.environments.first
    let provider = model?.providers.first
    return VStack(spacing: 0) {
      ForEach(samples.indices, id: \.self) { index in
        let sample = samples[index]
        let thread = ThreadRow(sample.shell(index, instance: provider?.id ?? "codex", now: now), environment: "preview")
        let section = sample.pinned ? ThreadListSection.pinned : .working
        SidebarThreadRow(
          thread: thread, section: section, style: .card, context: context(sample, model, provider?.driver ?? "codex", several),
          layout: layout, time: RowTime.text(thread, section, now: now), active: selected == index, picked: false, focused: false,
          renaming: false, jump: nil, state: state
        )
        // A click only selects a sample; its Settle and Snooze must not act.
        .overlay { Color.clear.contentShape(Rectangle()).onTapGesture { selected = selected == index ? nil : index } }
      }
    }
    .padding(Zoom.px(4)).frame(width: Zoom.px(min(width, room)))
    .background(Theme.InSidebar.sidebar, in: rounded(Theme.Radius.md))
  }

  private func context(_ sample: SampleThread, _ model: AppModel?, _ driver: String, _ several: Bool) -> RowContext {
    var project = ProjectIconInfo(title: ["t3code", "website"][sample.project])
    project.icon = ["kind": "monogram", "text": sample.project == 0 ? "T3" : "WS", "color": sample.project == 0 ? "blue" : "emerald"]
    let remote = several && sample.remote
    return RowContext(
      project: project, environment: remote ? "Studio Mac" : model.map(state.label) ?? "",
      machine: remote ? "laptop" : model?.machineKind ?? "server", drivers: [driver])
  }

  /// The column is centered, so it grows by twice the pointer's travel.
  private var handle: some View {
    Capsule().fill(dragged == nil ? Theme.border : Theme.primary.opacity(0.6)).frame(width: Zoom.px(2)).padding(.vertical, Zoom.px(8))
      .frame(width: Zoom.px(12)).contentShape(Rectangle()).offset(x: Zoom.px(8))
      .pointerStyle(.columnResize)
      .onTapGesture(count: 2) { width = SidebarModel.shared.width }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { change in
            let start = dragged ?? min(width, room)
            dragged = start
            resize(start + change.translation.width * 2 / Zoom.shared.factor)
          }
          .onEnded { _ in dragged = nil }
      )
      .focusable()
      .onKeyPress(keys: [.leftArrow, .rightArrow]) {
        resize(min(width, room) + ($0.key == .rightArrow ? 16 : -16))
        return .handled
      }
      .accessibilityElement().accessibilityLabel("Preview width").accessibilityValue("\(Int(width))")
  }

  private func resize(_ next: Double) { width = max(SidebarModel.minWidth, min(next, room).rounded()) }
}
