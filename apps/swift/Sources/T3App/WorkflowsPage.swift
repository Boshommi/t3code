import SwiftUI
import T3Core
import T3Net

/// One server's runs and open questions, and what was read and written about them while the page is open.
@MainActor @Observable
final class WorkflowsModel {
  struct Answered {
    let row: WorkflowRow
    let choice: String
  }

  let environment: AppModel
  private(set) var list: Workflows?
  private(set) var error: String?
  private(set) var details: [String: JSON] = [:]
  private(set) var detailErrors: [String: String] = [:]
  private(set) var answered: [String: Answered] = [:]
  private(set) var pending: [String: String] = [:]
  private(set) var failures: [String: String] = [:]
  var reasons: [String: String] = [:]
  /// Goes up with each change, since steps do not move their run's `updatedAt`.
  private(set) var revision = 0
  private(set) var busy = false

  init(environment: AppModel) { self.environment = environment }

  var canOperate: Bool { environment.viewConnection.map { SessionScopes.shared.allows("orchestration:operate", on: $0) } ?? false }

  func follow() async {
    guard let connection = environment.viewConnection else { return }
    await SessionScopes.shared.load(connection)
    error = nil
    do {
      for try await updates in connection.stream("workflows.subscribe", payload: Workflows.subscribe) {
        var next = list ?? Workflows()
        for update in updates { next.apply(update) }
        list = next
        revision += 1
      }
    } catch {
      if !Task.isCancelled { self.error = IssueFailure.describe(error) }
    }
  }

  func read(_ runId: String) async {
    guard let connection = environment.viewConnection else { return }
    do {
      details[runId] = try await connection.call("workflows.get", payload: ["runId": .string(runId)])
      detailErrors[runId] = nil
    } catch {
      if !Task.isCancelled { detailErrors[runId] = IssueFailure.describe(error) }
    }
  }

  /// True once the answer is taken.
  func answer(_ row: WorkflowRow, _ ask: WorkflowAsk, _ choice: WorkflowQuestionText.Choice) async -> Bool {
    guard let connection = environment.viewConnection, canOperate, pending[ask.key] == nil, answered[ask.key] == nil else { return false }
    let reason = (reasons[ask.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    failures[ask.key] = nil
    pending[ask.key] = choice.value
    defer { pending[ask.key] = nil }
    do {
      _ = try await connection.call(
        "workflows.answer",
        payload: Workflows.answer(
          runId: ask.question["runId"]?.string ?? "", name: ask.question["name"]?.string ?? "", choice: choice.value,
          reason: reason.isEmpty ? nil : reason))
    } catch {
      failures[ask.key] = IssueFailure.describe(error)
      return false
    }
    answered[ask.key] = Answered(row: WorkflowRow(key: ask.key, node: row.node, runId: ask.question["runId"]?.string ?? row.runId, ask: ask), choice: choice.value)
    reasons[ask.key] = nil
    return true
  }

  func change(_ runId: String, _ method: String, failure: String) async {
    guard !busy, let connection = environment.viewConnection else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await connection.call(method, payload: ["runId": .string(runId)])
    } catch {
      WebToasts.show(.error, failure, description: IssueFailure.describe(error))
    }
  }
}

/// A question open on a run.
struct WorkflowAsk {
  let key: String
  let question: JSON
  let text: WorkflowQuestionText
  var kind: String { question["kind"]?.string ?? "" }

  init(_ question: JSON) {
    (key, self.question, text) = (Workflows.questionKey(question), question, WorkflowQuestionText(question))
  }
}

/// An open question with its run under Needs you, a whole run under All runs.
struct WorkflowRow: Identifiable {
  let key: String
  let node: WorkflowNode?
  let runId: String
  let ask: WorkflowAsk?
  var id: String { key }
  var title: String { node?.run["title"]?.string ?? ask?.text.title ?? runId }

  func matches(_ text: String) -> Bool {
    let words = text.lowercased().split(separator: " ")
    guard !words.isEmpty else { return true }
    let run = node?.run
    let parts = [ask?.text.title, run?["title"]?.string, run?["workflow"]?.string] + (run?["tags"]?.array ?? []).map(\.string)
    let haystack = parts.compactMap { $0 }.joined(separator: " ").lowercased()
    return words.allSatisfy { haystack.contains($0) }
  }
}

/// The window's content while Workflows is open (apps/web/src/components/workflows/WorkflowsPage.tsx).
struct WorkflowsPage: View {
  let state: AppState
  @State private var picked: String?
  @State private var queue = Debug.environment["T3_OPEN_WORKFLOWS"] == "queue"
  @State private var hidSidebar = false

  private var presenter: IssuesPresenter { .shared }

  var body: some View {
    let connected = state.environments.filter(\.runsWorkflows)
    let asked = picked.flatMap(state.environment)
    let environment = asked.map { asked in connected.first { $0 === asked } } ?? connected.first { $0 === state.current } ?? connected.first
    VStack(spacing: 0) {
      if let environment {
        WorkflowInbox(model: WorkflowsModels.model(environment), state: state, queue: queue).id(environment.key)
      } else if let asked, asked.phase != .live {
        WebEmpty(
          "\(state.label(asked)) is not connected", icon: .workflow,
          description: "Its workflows show again when it reconnects. Pick another environment to see its runs.")
          .frame(maxHeight: .infinity)
      } else if state.environments.contains(where: { $0.phase == .connecting || ($0.phase == .live && $0.serverSettings.isNull) }) {
        Text("Loading workflow runs…").textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(24))
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else if state.environments.contains(where: { $0.phase == .live }) {
        off
      } else {
        WebEmpty("No environment connected", icon: .workflow, description: "Connect an environment to see its workflow runs.")
          .frame(maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .workspaceHeader {
      Text("Workflows").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1).accessibilityAddTraits(.isHeader)
    } trailing: {
      if connected.count > 1 || (environment == nil && !connected.isEmpty) {
        WebSelect(
          "Environment", selection: Binding { environment?.key ?? picked ?? "" } set: { picked = $0 },
          options: connected.map { WebOption($0.key, state.label($0)) }, placeholder: asked.map(state.label) ?? "", size: .sm)
      }
      if environment != nil {
        WebToggleGroup(selection: $queue, options: [WebOption(true, "Needs you"), WebOption(false, "All runs")], size: .sm)
          .accessibilityElement(children: .contain).accessibilityLabel("How to show workflows")
      }
    }
    .overlay(alignment: .top) { Theme.border.frame(height: Theme.borderWidth).padding(.top, TitleBar.height - Theme.borderWidth) }
    .navigationTitle("Workflows")
    // Workflows wants the width the threads sidebar takes; leaving gives it back.
    .onAppear {
      if let run = presenter.workflowRun { (picked, queue) = (run.environment, false) }
      guard SidebarModel.shared.open else { return }
      (hidSidebar, SidebarModel.shared.open) = (true, false)
    }
    .onDisappear { if hidSidebar { SidebarModel.shared.open = true } }
    .onChange(of: state.selectionTag) { _, tag in if tag != nil { presenter.dismissed() } }
    .onChange(of: state.current?.draftProjectId) { _, draft in if draft != nil { presenter.dismissed() } }
    .shortcutHandlers([
      "navigation.back": {
        presenter.close(state)
        return true
      }
    ])
  }

  private var off: some View {
    VStack(spacing: 0) {
      WebEmptyMedia(.workflow).padding(.bottom, Zoom.px(24))
      Text("Workflows are off").textStyle(.xl, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
      HStack(spacing: 0) {
        Text("Turn them on for this server in ")
        WorkflowTextLink("Settings → Labs") { SettingsModel.shared.open(.labs) }
        Text(".")
      }
      .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(4))
    }
    .padding(Zoom.px(24)).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Unsent reasons and this session's answers outlive the page.
@MainActor enum WorkflowsModels {
  private static var held: [String: WorkflowsModel] = [:]

  static func model(_ environment: AppModel) -> WorkflowsModel {
    if let model = held[environment.key], model.environment === environment { return model }
    let model = WorkflowsModel(environment: environment)
    held[environment.key] = model
    return model
  }
}

extension AppModel {
  var runsWorkflows: Bool { phase == .live && serverSettings["workflowsEnabled"]?.bool == true }
}

struct WorkflowTextLink: View {
  let title: String
  let action: () -> Void
  @State private var hovering = false

  init(_ title: String, action: @escaping () -> Void) { (self.title, self.action) = (title, action) }

  var body: some View {
    Button(action: action) { Text(title).underline().foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground) }
      .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
  }
}

// MARK: - The list and what is picked in it (WorkflowInbox.tsx)

private struct WorkflowInbox: View {
  @Bindable var model: WorkflowsModel
  let state: AppState
  let queue: Bool
  @State private var search = ""
  @State private var kind = "*"
  @State private var newest = false
  @State private var workflow = ""
  @State private var showsSkipped = false
  @State private var picked: WorkflowRow?
  /// On a narrow page the list and the detail take turns.
  @State private var reading = false
  @State private var runOpen = false
  @State private var armed: (key: String, choice: String)?
  /// Another run shown in place of the picked row's, such as one it invoked.
  @State private var named: String?
  @State private var width: CGFloat = 0
  @FocusState private var focus: Area?

  private enum Area { case list, filter, reason }

  private struct Lists {
    var nodes: [WorkflowNode] = []
    var byId: [String: WorkflowNode] = [:]
    var open: [WorkflowRow] = []
    var openKeys: Set<String> = []
    var skipped = 0
    var workflows: [String] = []
    var kinds: [(kind: String, label: String, count: Int)] = []
    var labels: [String: String] = [:]
    var rows: [WorkflowRow] = []
  }

  private func lists(_ list: Workflows) -> Lists {
    var all = Lists()
    let list = list.including(named.flatMap { model.details[$0] })
    all.nodes = list.nodes
    for node in all.nodes.flatMap(\.flattened) { all.byId[node.id] = node }
    all.open = list.questions.map { question in
      let (ask, runId) = (WorkflowAsk(question), question["runId"]?.string ?? "")
      return WorkflowRow(key: ask.key, node: all.byId[runId], runId: runId, ask: ask)
    }
    all.openKeys = Set(all.open.map(\.key))
    all.skipped = all.nodes.filter { $0.status == "skipped" }.count
    all.workflows = Set(list.runs.compactMap { $0["workflow"]?.string }).sorted()
    for asks in list.workflows.compactMap({ $0["asks"]?.array }) {
      for ask in asks { all.labels[ask["kind"]?.string ?? ""] = ask["label"]?.string }
    }
    for row in all.open where model.answered[row.key] == nil {
      let kind = row.ask?.kind ?? ""
      if let index = all.kinds.firstIndex(where: { $0.kind == kind }) { all.kinds[index].count += 1 } else {
        all.kinds.append((kind: kind, label: all.labels[kind] ?? "Other", count: 1))
      }
    }
    if queue {
      var rows = all.open + model.answered.values.map(\.row).filter { !all.openKeys.contains($0.key) }
      // One closed elsewhere stays where it was while it is picked.
      if let picked, picked.key == picked.ask?.key, !rows.contains(where: { $0.key == picked.key }) { rows.append(picked) }
      all.rows = rows.filter { (kind == "*" || $0.ask?.kind == kind) && $0.matches(search) }.sorted { left, right in
        let (a, b) = (left.ask?.question["askedAt"]?.string ?? "", right.ask?.question["askedAt"]?.string ?? "")
        return a == b ? left.key < right.key : newest ? a > b : a < b
      }
    } else {
      all.rows = all.nodes
        .filter { ($0.status != "skipped" || showsSkipped || $0.id == picked?.runId) && (workflow.isEmpty || $0.involves(workflow)) }
        .map { WorkflowRow(key: "run:\($0.id)", node: $0, runId: $0.id, ask: $0.firstQuestion.map(WorkflowAsk.init)) }
        .filter { $0.matches(search) }
    }
    return all
  }

  private func isOpen(_ ask: WorkflowAsk?, _ all: Lists) -> Bool {
    ask.map { all.openKeys.contains($0.key) && model.answered[$0.key] == nil } ?? false
  }

  /// The pick follows across scopes: the same row, else the same question, else the same run, else the first to decide.
  private func current(_ all: Lists) -> WorkflowRow? {
    if let picked {
      if let row = all.rows.first(where: { $0.key == picked.key })
        ?? all.rows.first(where: { $0.ask != nil && $0.ask?.key == picked.ask?.key })
        ?? all.rows.first(where: { row in row.runId == picked.runId || row.node?.flattened.contains { $0.id == picked.runId } == true })
      { return row }
    }
    return all.rows.first { !queue || isOpen($0.ask, all) }
  }

  var body: some View {
    let all = model.list.map(lists)
    let selected = all.flatMap(current)
    let wide = width >= Zoom.px(768)
    VStack(spacing: 0) {
      if let error = model.error {
        WebEmpty("Could not load workflow runs", icon: .workflow, description: error).frame(maxHeight: .infinity)
      } else {
        if model.list?.hasProblem == true { problem }
        if let list = model.list, list.runs.isEmpty, list.workflows.isEmpty {
          WebEmpty(
            "No workflow runs yet", icon: .workflow,
            description: "A workflow ties agents, code, schedules and questions to you into one run that survives restarts. Ask an agent to write one."
          ) {
            WebButton("Read the guide", variant: .link) {
              URL(string: "https://github.com/pingdotgg/t3code/blob/main/docs/user/workflows.md").map { _ = NSWorkspace.shared.open($0) }
            }
          }
          .frame(maxHeight: .infinity)
        } else {
          HStack(spacing: 0) {
            if wide || !reading {
              listPane(all, selected)
                .frame(width: wide ? min(max(width * 0.42, Zoom.px(340)), Zoom.px(620)) : nil)
                .divider(.trailing)
            }
            if wide || reading {
              detail(all, selected, wide: wide).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
          if wide { legend(deciding: isOpen(selected?.ask, all ?? Lists())) }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .task(id: model.environment.viewConnection.map(ObjectIdentifier.init)) { await model.follow() }
    .onChange(of: selected?.key, initial: true) {
      if let selected, picked?.key != selected.key { picked = selected }
    }
    .onChange(of: queue) { (runOpen, named, armed) = (false, nil, nil) }
    .onAppear {
      focus = .list
      guard let run = IssuesPresenter.shared.workflowRun, run.environment == model.environment.key else { return }
      IssuesPresenter.shared.workflowRun = nil
      picked = WorkflowRow(key: "run:\(run.id)", node: nil, runId: run.id, ask: nil)
      (named, reading) = (run.id, true)
    }
  }

  private var problem: some View {
    HStack(spacing: Zoom.px(12)) {
      (Text("A workflow file has a problem.").fontWeight(.medium).foregroundStyle(Theme.destructiveForeground)
        + Text(" The last version that did keeps running.").foregroundStyle(Theme.mutedForeground))
        .textStyle(.xs).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(8))
    .background(Theme.destructive.opacity(0.04)).divider(.bottom)
  }

  // MARK: List

  private func listPane(_ all: Lists?, _ selected: WorkflowRow?) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(6)) {
        WebInput("Filter", text: $search, size: .sm) {
          if search.isEmpty { WebKbd("/") }
        }
        .focused($focus, equals: .filter).onSubmit { focus = .list }.onExitCommand { focus = .list }
        .accessibilityLabel(queue ? "Filter questions" : "Filter runs")
        if queue {
          WebSelect(
            "Kind of question", selection: $kind,
            options: [WebOption("*", "All kinds")] + (all?.kinds ?? []).map { WebOption($0.kind, $0.label, detail: String($0.count)) }, size: .sm)
          WebSelect("Order", selection: $newest, options: [WebOption(false, "Oldest first"), WebOption(true, "Newest first")], size: .sm)
        } else if let names = all?.workflows, names.count > 1 {
          WebSelect("Workflow", selection: $workflow, options: [WebOption("", "All workflows")] + names.map { WebOption($0, $0) }, size: .sm)
        }
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6)).divider(.bottom)
      if let all {
        if all.rows.isEmpty {
          Text(
            queue
              ? (all.open.isEmpty ? "Nothing waits on you." : "No question matches the filter.")
              : "No run matches the filter."
          )
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(32))
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
          rows(all, selected)
        }
        footer(all)
      } else {
        VStack(spacing: 0) {
          ForEach(0..<14, id: \.self) { index in
            HStack(spacing: Zoom.px(8)) {
              Circle().fill(Theme.muted).frame(width: Zoom.px(14), height: Zoom.px(14))
              GeometryReader { space in
                rounded(4).fill(Theme.muted).frame(width: space.size.width * CGFloat(40 + (index * 17) % 45) / 100)
              }
              .frame(height: Zoom.px(10))
            }
            .padding(.horizontal, Zoom.px(12)).frame(height: Zoom.px(32))
          }
        }
        .padding(.vertical, Zoom.px(4)).frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading workflow runs")
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func rows(_ all: Lists, _ selected: WorkflowRow?) -> some View {
    ScrollViewReader { scroller in
      ScrollView {
        TimelineView(.everyMinute) { timeline in
          LazyVStack(spacing: 0) {
            ForEach(all.rows) { row in
              WorkflowInboxRow(
                row: row, now: timeline.date, wide: width >= Zoom.px(640), kindLabel: all.labels[row.ask?.kind ?? ""] ?? "Other",
                asks: isOpen(row.ask, all), current: row.key == selected?.key,
                answered: row.ask.flatMap { ask in
                  model.answered[ask.key]?.choice ?? (queue && !all.openKeys.contains(ask.key) ? "Closed elsewhere" : nil)
                },
                pending: row.ask.flatMap { model.pending[$0.key] }, failed: row.ask.map { model.failures[$0.key] != nil } ?? false
              ) { pick(row) }
            }
          }
          .padding(.vertical, Zoom.px(4))
        }
      }
      .focusable().focusEffectDisabled().focused($focus, equals: .list)
      .onKeyPress { key(($0.key, $0.characters, $0.modifiers), all, selected) }
      .onChange(of: selected?.key) { _, key in key.map { scroller.scrollTo($0) } }
      .accessibilityElement(children: .contain).accessibilityLabel(queue ? "Questions" : "Runs")
    }
  }

  private func footer(_ all: Lists) -> some View {
    let waiting = all.open.filter { model.answered[$0.key] == nil }.count
    let shown = all.rows.filter { isOpen($0.ask, all) }.count
    let count = all.rows.count
    let answered = model.answered.isEmpty ? "" : " · \(model.answered.count) answered"
    return HStack(spacing: Zoom.px(12)) {
      Text((queue ? "\(shown) waiting" : "\(count) \(count == 1 ? "run" : "runs") · \(waiting) waiting on you") + answered)
        .monospacedDigit().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      if !queue, all.skipped > 0 {
        WebButton(showsSkipped ? "Hide skipped" : "Show \(all.skipped) skipped", variant: .ghost, size: .xs) { showsSkipped.toggle() }
      }
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6)).divider(.top)
  }

  private func pick(_ row: WorkflowRow?) {
    (picked, named, armed, runOpen) = (row, nil, nil, false)
    if row != nil { reading = true }
    focus = .list
  }

  /// Under Needs you the list moves over answered rows; under All runs every run is a stop.
  private func move(_ step: Int, _ all: Lists, _ selected: WorkflowRow?) {
    let stops = all.rows.filter { !queue || isOpen($0.ask, all) || $0.key == selected?.key }
    guard !stops.isEmpty else { return }
    let at = stops.firstIndex { $0.key == selected?.key } ?? -step
    pick(stops[min(max(at + step, 0), stops.count - 1)])
  }

  private func key(_ press: (key: KeyEquivalent, characters: String, modifiers: EventModifiers), _ all: Lists, _ selected: WorkflowRow?) -> KeyPress.Result {
    guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    let deciding = isOpen(selected?.ask, all)
    switch press.key {
    case .downArrow: move(1, all, selected)
    case .upArrow: move(-1, all, selected)
    case .escape:
      if armed != nil { armed = nil } else if named != nil { named = nil } else if runOpen { runOpen = false } else if reading, width < Zoom.px(768) {
        reading = false
      } else { return .ignored }
    case .return:
      guard let selected, confirm(selected, all) else { return .ignored }
    default:
      switch press.characters.lowercased() {
      case "j": move(1, all, selected)
      case "k": move(-1, all, selected)
      case "/": focus = .filter
      case "r" where deciding: focus = .reason
      case "o" where selected != nil:
        reading = true
        if selected?.ask != nil { runOpen.toggle() }
      case "l":
        guard let link = selected.flatMap({ links($0).inApp.first }) else { return .ignored }
        open(link)
      case let digit:
        guard deciding, let ask = selected?.ask, let index = Int(digit), let choice = ask.text.choices[safe: index - 1], model.pending[ask.key] == nil
        else { return .ignored }
        armed = (ask.key, choice.value)
        if needsReason(ask, choice) { focus = .reason }
      }
    }
    return .handled
  }

  private func legend(deciding: Bool) -> some View {
    HStack(spacing: Zoom.px(16)) {
      if focus == .filter || focus == .reason {
        hint(["Esc"], "back to the list")
      } else {
        hint(["J", "K"], "move")
        if deciding {
          hint(["1–9"], "pick a choice")
          hint(["Enter"], "confirm")
          hint(["Esc"], "cancel")
          hint(["R"], "reason")
        }
        hint(["O"], deciding ? "open run" : "read the run")
        hint(["/"], "filter")
      }
      Spacer(minLength: 0)
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6)).divider(.top)
    .accessibilityElement(children: .combine).accessibilityLabel("Keyboard shortcuts")
  }

  private func hint(_ keys: [String], _ text: String) -> some View {
    HStack(spacing: Zoom.px(4)) {
      ForEach(keys, id: \.self) { WebKbd($0) }
      Text(text)
    }
  }

  // MARK: Answering

  private func needsReason(_ ask: WorkflowAsk, _ choice: WorkflowQuestionText.Choice) -> Bool {
    choice.requireReason && (model.reasons[ask.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func confirm(_ row: WorkflowRow, _ all: Lists) -> Bool {
    guard let ask = row.ask, armed?.key == ask.key, let choice = ask.text.choices.first(where: { $0.value == armed?.choice }) else { return false }
    submit(row, ask, choice, all)
    return true
  }

  private func submit(_ row: WorkflowRow, _ ask: WorkflowAsk, _ choice: WorkflowQuestionText.Choice, _ all: Lists) {
    guard isOpen(ask, all) else { return }
    if needsReason(ask, choice) {
      armed = (ask.key, choice.value)
      focus = .reason
      return
    }
    armed = nil
    let rows = all.rows
    let at = rows.firstIndex { $0.key == row.key } ?? 0
    let next = rows[(at + 1)...].first { isOpen($0.ask, all) } ?? rows[..<at].last { isOpen($0.ask, all) }
    Task {
      let done = await model.answer(row, ask, choice)
      // Needs you is worked through, so it moves on, unless another was picked meanwhile.
      if done, queue, picked?.key == row.key, let next { pick(next) }
    }
  }

  // MARK: Detail

  @ViewBuilder private func detail(_ all: Lists?, _ selected: WorkflowRow?, wide: Bool) -> some View {
    if let all, let selected {
      let shown = named ?? selected.runId
      Group {
        if let ask = selected.ask {
          question(selected, ask, all, wide: wide)
        } else {
          run(shown, all) {
            if named != nil || !wide {
              WebButton(named == nil ? "Back to the list" : "Back to run", icon: .arrowLeft, variant: .ghost, size: .compact) {
                if named == nil { reading = false } else { named = nil }
              }
              .padding(.leading, -Zoom.px(10)).padding(.bottom, Zoom.px(8))
            }
          }
        }
      }
      .task(id: ReadKey(runId: shown, revision: all.byId[shown]?.ended == true ? 0 : model.revision, updated: all.byId[shown]?.run["updatedAt"]?.string)) {
        await model.read(shown)
      }
      .task(id: ReadKey(runId: selected.ask?.question["runId"]?.string ?? shown, revision: 0, updated: nil)) {
        if let asker = selected.ask?.question["runId"]?.string, asker != shown { await model.read(asker) }
      }
    } else if all != nil, queue {
      cleared(all ?? Lists())
    } else {
      Color.clear
    }
  }

  private struct ReadKey: Equatable {
    let runId: String
    let revision: Int
    let updated: String?
  }

  private func cleared(_ all: Lists) -> some View {
    let answered = model.answered.count
    let hidden = all.open.filter { model.answered[$0.key] == nil }.count - all.rows.filter { isOpen($0.ask, all) }.count
    let note = (answered == 0 ? "" : "\(answered) answered in this session. ")
      + (hidden == 0 ? "" : "\(hidden) more \(hidden == 1 ? "waits" : "wait") outside this filter.")
    return VStack(spacing: Zoom.px(8)) {
      Icon(.check, size: 24).foregroundStyle(Theme.success)
      Text(answered == 0 ? "Nothing here waits on you." : "Queue clear.").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      if !note.isEmpty { Text(note).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      if hidden > 0 { WebButton("Show all", variant: .outline, size: .sm) { (search, kind) = ("", "*") } }
    }
    .padding(Zoom.px(24)).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private func run<Context: View>(
    _ runId: String, _ all: Lists, decide: (() -> Void)? = nil, @ViewBuilder context: () -> Context
  ) -> some View {
    if let node = all.byId[runId] {
      WorkflowRunView(
        node: node, parent: node.run["parentRunId"]?.string.flatMap { all.byId[$0]?.run }, model: model, state: state, decide: decide,
        openRun: { named = $0 }, openReference: open, context: context()
      )
      .id(runId)
    } else {
      Text(model.detailErrors[runId] ?? "Loading the run…").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  @ViewBuilder private func question(_ row: WorkflowRow, _ ask: WorkflowAsk, _ all: Lists, wide: Bool) -> some View {
    let label = all.labels[ask.kind] ?? "Other"
    let asked = "asked \(IssueText.ago(ask.question["askedAt"]?.string))"
    VStack(spacing: 0) {
      if runOpen || named != nil {
        run(named ?? row.runId, all, decide: { (runOpen, named) = (false, nil) }) {
          VStack(alignment: .leading, spacing: Zoom.px(2)) {
            WebButton("Back to decision", icon: .arrowLeft, variant: .ghost, size: .compact) { (runOpen, named) = (false, nil) }
              .padding(.leading, -Zoom.px(10))
            HStack(spacing: Zoom.px(6)) {
              Text(label).fontWeight(.medium).foregroundStyle(Theme.warningForeground)
              if ask.text.title != row.node?.run["title"]?.string { Text(ask.text.title).foregroundStyle(Theme.foreground.opacity(0.8)) }
              Text("· \(asked)")
            }
            .lineLimit(1).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          .padding(.bottom, Zoom.px(12))
        }
      } else {
        questionHeader(row, ask, label: label, asked: asked, wide: wide)
        WebScrollArea {
          VStack(alignment: .leading, spacing: 0) {
            Text(ask.text.title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
            if let body = ask.text.body { MarkdownView(text: body).textSelection(.enabled).padding(.top, Zoom.px(6)) }
            evidence(ask)
          }
          .frame(maxWidth: Zoom.px(576), alignment: .leading)
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      decision(row, ask, all)
    }
  }

  private func questionHeader(_ row: WorkflowRow, _ ask: WorkflowAsk, label: String, asked: String, wide: Bool) -> some View {
    let links = links(row)
    return HStack(alignment: .top, spacing: Zoom.px(8)) {
      if !wide { WebButton(icon: .arrowLeft, label: "Back to the list", variant: .ghost, size: .iconSm) { reading = false } }
      VStack(alignment: .leading, spacing: 0) {
        Text(row.title).textStyle(.sm, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
        HStack(spacing: Zoom.px(8)) {
          Text(label).fontWeight(.medium).foregroundStyle(Theme.foreground.opacity(0.8))
          if let workflow = row.node?.run["workflow"]?.string { Text(workflow) }
          Text(asked)
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(2))
        if !links.inApp.isEmpty || !links.external.isEmpty {
          IssueFlow(spacing: Zoom.px(6)) {
            ForEach(Array(links.inApp.enumerated()), id: \.offset) { index, reference in
              HStack(spacing: Zoom.px(4)) {
                WorkflowReferenceChip(reference: reference) { open(reference) }
                if index == 0 { WebKbd("L") }
              }
            }
            ForEach(links.external, id: \.url) { WorkflowExternalLink(label: $0.label, url: $0.url) }
          }
          .padding(.top, Zoom.px(6))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button { runOpen = true } label: {
        HStack(spacing: Zoom.px(6)) {
          Icon(.panelsTopLeft, size: 14)
          Text("Open run")
          WebKbd("O")
        }
      }
      .buttonStyle(.web(.ghost, size: .compact))
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(10)).divider(.bottom)
  }

  /// What the run did before it asked, one line per step.
  @ViewBuilder private func evidence(_ ask: WorkflowAsk) -> some View {
    let steps = (model.details[ask.question["runId"]?.string ?? ""]?["steps"]?.array ?? []).filter { $0["kind"]?.string != "ask" }
    if !steps.isEmpty {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("What the run did").textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.bottom, Zoom.px(2))
        ForEach(steps, id: \.workflowName) { step in
          let lines = WorkflowSteps.lines(step["result"]).map(\.text).joined(separator: ", ")
          let said = step["said"]?.string ?? lines
          HStack(spacing: Zoom.px(8)) {
            Text(step.workflowName).fontWeight(.medium)
              .foregroundStyle(step["status"]?.string == "failed" ? Theme.destructiveForeground : Theme.foreground)
              .frame(width: Zoom.px(96), alignment: .leading)
            Text(said.isEmpty ? step["status"]?.string ?? "" : said).foregroundStyle(Theme.mutedForeground)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .lineLimit(1).textStyle(.xs)
        }
      }
      .padding(.top, Zoom.px(12)).divider(.top).padding(.top, Zoom.px(16))
    }
  }

  private func decision(_ row: WorkflowRow, _ ask: WorkflowAsk, _ all: Lists) -> some View {
    let (answered, pending) = (model.answered[ask.key]?.choice, model.pending[ask.key])
    let locked = answered != nil || pending != nil || !model.canOperate
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if let answered {
        HStack(spacing: Zoom.px(8)) {
          Icon(.check, size: 16).foregroundStyle(Theme.success)
          Text("Answered \(answered). The run goes on without you.").textStyle(.sm).foregroundStyle(Theme.foreground)
        }
      } else if !all.openKeys.contains(ask.key) {
        Text("This question was closed somewhere else, so nothing here can answer it. Press J for the next one.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Zoom.px(176)), spacing: Zoom.px(8), alignment: .top)], spacing: Zoom.px(8)) {
          ForEach(Array(ask.text.choices.enumerated()), id: \.element.id) { index, choice in
            WorkflowChoiceButton(
              choice: choice, number: index + 1, armed: armed?.key == ask.key && armed?.choice == choice.value, pending: pending == choice.value
            ) { submit(row, ask, choice, all) }
          }
        }
        .disabled(locked)
        WebTextArea(
          "Reason (r). Goes with whichever answer you pick.",
          text: Binding { model.reasons[ask.key] ?? "" } set: { model.reasons[ask.key] = $0.isEmpty ? nil : $0 }, size: .sm, rows: 2,
          onSubmit: { _ = confirm(row, all) }
        )
        .focused($focus, equals: .reason).onExitCommand { focus = .list }.disabled(locked)
        .accessibilityLabel("Reason for \(ask.text.title)")
        hintLine(ask, pending: pending).textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(minHeight: Zoom.px(20))
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.card).divider(.top)
  }

  @ViewBuilder private func hintLine(_ ask: WorkflowAsk, pending: String?) -> some View {
    if let pending {
      Text("Sending \(pending)…")
    } else if let error = model.failures[ask.key] {
      Text("Not answered: \(error). Nothing changed; try again.").foregroundStyle(Theme.destructiveForeground)
    } else if armed?.key == ask.key, let choice = ask.text.choices.first(where: { $0.value == armed?.choice }) {
      let missing = needsReason(ask, choice)
      HStack(spacing: Zoom.px(8)) {
        Text(missing ? "\(choice.value) needs a reason. Write it, then press" : "Answer \(choice.value)? Press").foregroundStyle(Theme.foreground)
        WebKbd(missing || focus == .reason ? "⌘ Enter" : "Enter")
        Button { armed = nil } label: {
          HStack(spacing: Zoom.px(4)) {
            Text("Cancel")
            WebKbd("Esc")
          }
        }
        .buttonStyle(.web(.ghost, size: .xs))
      }
    } else if !model.canOperate {
      Text("You can read this question but not answer it here.")
    } else {
      Text(
        focus == .filter || focus == .reason
          ? "Click a choice, or press Esc and pick with a number." : "Pick with a number, then confirm with Enter, or click a choice.")
    }
  }

  // MARK: Linked items

  /// `workflowInboxLinks`: what the app has a view for, the run's subject first, and what only opens on the web.
  private func links(_ row: WorkflowRow) -> (inApp: [JSON], external: [(label: String, url: String)]) {
    let ids = Set([row.runId, row.ask?.question["runId"]?.string].compactMap { $0 })
    var seen = Set<String>()
    let references = ([row.node?.run["subject"]].compactMap { $0 } + ids.sorted().flatMap { model.details[$0]?["references"]?.array ?? [] })
      .filter { !$0.isNull && seen.insert(WorkflowReference.key($0)).inserted }
    func opens(_ reference: JSON) -> Bool {
      WorkflowReference.issue(reference) != nil || WorkflowReference.thread(reference) != nil || reference["kind"]?.string == "pullRequest"
    }
    var covered = Set(references.filter(opens).compactMap { $0["url"]?.string })
    let external = references.filter { !opens($0) }.compactMap { reference in
      reference["url"]?.string.map { (label: WorkflowReference.label(reference), url: $0) }
    } + (row.ask?.text.links ?? []).map { (label: $0.label, url: $0.url) }
    return (references.filter(opens), external.filter { covered.insert($0.url).inserted })
  }

  private func open(_ reference: JSON) {
    if let issue = WorkflowReference.issue(reference) {
      IssuesPresenter.shared.open(state, target: (model.environment.key, issue))
    } else if let thread = WorkflowReference.thread(reference) {
      model.environment.open(threadId: thread)
    } else if let url = reference["url"]?.string.flatMap(URL.init(string:)), ["https", "http"].contains(url.scheme) {
      NSWorkspace.shared.open(url)
    }
  }
}

extension JSON { var workflowName: String { self["name"]?.string ?? "" } }

private struct WorkflowChoiceButton: View {
  let choice: WorkflowQuestionText.Choice
  let number: Int
  let armed: Bool
  let pending: Bool
  let pick: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    let shape = WebShape(radius: Zoom.px(8))
    Button(action: pick) {
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        HStack(spacing: Zoom.px(8)) {
          WebKbd("\(number)", variant: .outline)
          Text(choice.value).textStyle(.sm, .medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          if pending { WebSpinner(size: 14) }
        }
        if let description = choice.description {
          Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(2).multilineTextAlignment(.leading)
        }
      }
      .foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
      .background {
        shape.fill(armed ? Theme.primary.opacity(0.08) : hovering && enabled ? Theme.accent.opacity(0.5) : .clear)
        shape.strokeBorder(armed ? Theme.primary : hovering && enabled ? Theme.foreground.opacity(0.25) : Theme.border, lineWidth: armed ? 2 : 1)
      }
      .contentShape(shape)
    }
    .buttonStyle(.webBare).webPointer().webDisabled(!enabled).onHover { hovering = $0 }
    .accessibilityAddTraits(armed ? .isSelected : [])
  }
}

private struct WorkflowInboxRow: View {
  let row: WorkflowRow
  let now: Date
  let wide: Bool
  let kindLabel: String
  let asks: Bool
  let current: Bool
  let answered: String?
  let pending: String?
  let failed: Bool
  let pick: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      if answered != nil {
        Icon(.check, size: 14).foregroundStyle(Theme.success)
      } else if pending != nil {
        WebSpinner(size: 14)
      } else {
        let item = WorkflowReference.item(row.node?.run["subject"])
        Icon(item == "pr" ? .gitPullRequestArrow : item == "issue" ? .circleDot : .workflow, size: 14).foregroundStyle(Theme.mutedForeground)
      }
      Text(row.title).textStyle(.sm).strikethrough(answered != nil)
        .foregroundStyle(answered == nil ? Theme.foreground : Theme.mutedForeground).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if wide, let node = row.node { WorkflowTrack(node: node) }
      if answered == nil, pending == nil, !asks, let node = row.node {
        let phase = node.phase(now: now)
        trail(phase.text, phase.tone.text, phase.since)
      } else {
        trail(
          answered ?? pending ?? kindLabel,
          failed ? Theme.destructiveForeground : asks && pending == nil ? Theme.warningForeground : Theme.mutedForeground,
          row.ask?.question["askedAt"]?.string ?? row.node?.run["updatedAt"]?.string)
      }
    }
    .padding(.leading, Zoom.px(12)).padding(.trailing, Zoom.px(12)).frame(height: Zoom.px(32))
    .background(current ? Theme.accent : hovering ? Theme.accent.opacity(0.5) : .clear)
    .overlay(alignment: .leading) { if current { Theme.primary.frame(width: 2) } }
    .contentShape(Rectangle()).onTapGesture(perform: pick).webPointer().onHover { hovering = $0 }
    .accessibilityElement(children: .combine).accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
  }

  @ViewBuilder private func trail(_ text: String, _ color: Color, _ since: String?) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(color).lineLimit(1).frame(width: Zoom.px(112), alignment: .leading)
    Text(IssueText.ago(since, now: now)).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).lineLimit(1)
      .frame(width: Zoom.px(64), alignment: .trailing)
  }
}

extension WorkflowTone {
  var text: Color {
    switch self {
    case .input: Theme.warningForeground
    case .failed: Theme.destructiveForeground
    case .working: Theme.foreground
    case .quiet, .done: Theme.mutedForeground
    }
  }

  fileprivate var dot: Color {
    switch self {
    case .input: Theme.warning
    case .failed: Theme.destructive
    case .working: Theme.info
    case .quiet: Theme.mutedForeground
    case .done: Theme.success
    }
  }

  /// `WORKFLOW_TONE_CLASS`.
  var word: Color {
    switch self {
    case .input: Theme.warningForeground
    case .failed: Theme.destructive
    case .working: Theme.infoForeground
    case .quiet: Theme.mutedForeground
    case .done: Theme.successForeground
    }
  }
}

/// A run's steps as a fixed-width track: done ones filled, the one it is on ringed.
private struct WorkflowTrack: View {
  let node: WorkflowNode

  var body: some View {
    let (tone, ended) = (node.state.tone.dot, node.ended)
    let filled = min(node.run["progress"]?["done"]?.int ?? 0, ended ? 8 : 7)
    HStack(spacing: 0) {
      ForEach(0..<8, id: \.self) { index in
        if index > 0 { Spacer(minLength: 0) }
        if !ended, index == filled {
          Circle().fill(tone).padding(Zoom.px(2)).background(Theme.background, in: Circle())
            .overlay { Circle().strokeBorder(tone, lineWidth: 1) }
            .frame(width: Zoom.px(8), height: Zoom.px(8))
        } else {
          Circle().fill(index < filled ? (ended ? tone : Theme.foreground.opacity(0.7)) : Theme.background)
            .overlay { if index >= filled { Circle().strokeBorder(Theme.border, lineWidth: 1) } }
            .frame(width: Zoom.px(6), height: Zoom.px(6))
        }
      }
    }
    .background { Theme.border.frame(height: 1).padding(.horizontal, Zoom.px(2)) }
    .frame(width: Zoom.px(56)).accessibilityHidden(true)
  }
}
