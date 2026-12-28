import SwiftUI
import T3Core

/// The thread's timeline as the transcript's segments.
extension ThreadView {
  /// The window's entries, with opened folds and groups followed by what they hold.
  private var items: [TimelineItem] {
    model.timeline.suffix(window).flatMap { item -> [TimelineItem] in
      guard let fold = item.fold, expanded.contains(item.id) else { return [item] }
      return [item] + TimelineItem.grouping(fold.hidden.map { TimelineItem(id: $0.id, row: $0) })
    }
  }

  /// Each has a version, so the document re-renders only the ones that changed.
  var segments: [TranscriptDocument.Segment] {
    var segments: [TranscriptDocument.Segment] = []
    if model.timeline.count > window || model.hasMoreHistory {
      segments.append(.init(id: TranscriptDocument.loaderId, version: 0, body: .widget { AnyView(LoadEarlierRow()) }))
    }
    // MessagesTimeline's list header in a subagent's thread.
    if model.extras.isSubagent, let parent = model.parentThreadId {
      let title = context.threadTitle(parent) ?? "Parent thread"
      segments.append(.init(id: "subagent-of", version: Self.hash(title), body: .text { text in
        text.event(.init(icon: .bot, label: "Subagent of", detail: title) { openThread(parent) })
      }, spacing: 8))
    }
    let items = items
    let finals = finalReplies(items)
    let active = model.working ? items.lastIndex { $0.row.map(Self.startsRun) ?? false } : nil
    if model.working, active == nil { segments.append(workingHeader) }
    for (index, item) in items.enumerated() {
      let next = items.indices.contains(index + 1) ? items[index + 1] : nil
      let quiet = item.isWork && (next?.isWork == true || next?.row?.request?.isApproval == true) ? 0.0 : item.isWork ? 8 : 16
      if let fold = item.fold {
        let open = expanded.contains(item.id)
        segments.append(.init(id: item.id, version: Self.hash(fold.label, open), body: .text { text in
          text.fold(fold.label, time: fold.hidden.last?.time, expanded: open) { toggle(item.id) }
        }, spacing: 6))
      } else if !item.group.isEmpty {
        segments += group(item, live: index == items.count - 1, spacing: quiet)
      } else if let row = item.row {
        let previous = index > 0 ? items[index - 1].row : nil
        segments += self.segments(
          for: row, meta: finals.contains(row.id), live: index == items.count - 1, spacing: quiet,
          above: previous?.isOwnPrompt == true ? previous : nil, below: next?.row?.isOwnPrompt == true)
      }
      if index == active { segments.append(workingHeader) }
    }
    if let waiting = waitingLabel(items.last) {
      if let last = segments.indices.last, items.last?.isWork == true { segments[last].spacing = 0 }
      segments.append(.init(id: "thinking", version: Self.hash(waiting), body: .text { text in
        text.work(WorkRow(icon: .brain, label: waiting))
      }))
    }
    if let now = ThreadNow.state(model) {
      segments.append(.init(id: ThreadNow.id, version: now, body: .widget { AnyView(ThreadNow(thread: model, open: openThread)) }, spacing: 0))
    }
    if !model.queue.queued.isEmpty {
      segments.append(.init(id: QueueView.id, version: 0, body: .widget {
        AnyView(QueueView(thread: model, threadTitle: context.threadTitle))
      }))
    }
    return segments
  }

  private static func startsRun(_ row: TranscriptRow) -> Bool {
    row.kind == .user && row.inputIntent != "steer" && row.inputIntent != "promoted_queued_to_steer"
  }

  /// The reply that ends each finished run; its actions and time show under it.
  private func finalReplies(_ items: [TimelineItem]) -> Set<String> {
    var last: [String: String] = [:]
    var finals = Set<String>()
    for case let row? in items.map(\.row) where row.kind == .assistant && row.completed && !row.streaming {
      if let run = row.runId { last[run] = row.id } else { finals.insert(row.id) }
    }
    if model.working, let run = model.activeRunId { last[run] = nil }
    return finals.union(last.values)
  }

  /// WorkingTimelineRow, in the place the run's fold takes once it is done.
  private var workingHeader: TranscriptDocument.Segment {
    .init(id: WorkingRow.id, version: Self.hash(model.runStartedAt), body: .widget {
      AnyView(WorkingRow(startedAt: model.runStartedAt))
    }, spacing: 6)
  }

  /// ThinkingTimelineRow: only while nothing else in view says what the agent does.
  private func waitingLabel(_ last: TimelineItem?) -> String? {
    guard model.working, model.pendingRequests.isEmpty else { return nil }
    if let startup = model.startup {
      return TimelineNotice.starting(provider: providers.first { $0.id == startup.instanceId }?.name, phase: startup.phase) + "…"
    }
    if let row = last?.rows.last, row.streaming || WorkEntry(row.item, cwd: nil).status == .running, row.kind != .user { return nil }
    let agents = model.subagents.count { TranscriptRow.Agent.live($0.status) }
    if agents > 0, last?.row?.kind == .subagent { return "Waiting on \(agents) subagent\(agents == 1 ? "" : "s")" }
    return "Thinking"
  }

  func toggle(_ id: String) {
    if expanded.remove(id) == nil { expanded.insert(id) }
  }

  /// Opens a step, and asks for what the server left out of it.
  private func toggle(step row: TranscriptRow) {
    toggle(row.id)
    guard expanded.contains(row.id), details[row.id] == nil, row.isCut else { return }
    Task {
      let payload: JSON = ["threadId": .string(row.sourceThreadId ?? model.threadId), "itemId": .string(row.id)]
      let result = try? await model.connection.call("orchestration.getTurnItem", payload: payload)
      if let item = result?["item"], !item.isNull { details[row.id] = item }
    }
  }

  /// Opens the fold and the group that hide a row, and pages it into the window.
  func unfold(_ id: String) -> Bool {
    guard let position = model.timeline.firstIndex(where: { $0.id == id || $0.rows.contains { $0.id == id } }) else { return false }
    let item = model.timeline[position]
    if item.id != id {
      expanded.insert(item.id)
      let inner = TimelineItem.grouping((item.fold?.hidden ?? []).map { TimelineItem(id: $0.id, row: $0) })
      if let group = inner.first(where: { $0.group.contains { $0.id == id } }) { expanded.insert(group.id) }
    }
    window = max(window, model.timeline.count - position)
    return true
  }

  // MARK: Work

  private func group(_ item: TimelineItem, live: Bool, spacing: CGFloat) -> [TranscriptDocument.Segment] {
    let open = expanded.contains(item.id)
    let live = live && model.working
    let header = TranscriptDocument.Segment(
      id: item.id, version: Self.hash(item.group.map(\.revision), open, live),
      body: .text { text in
        let entries = item.group.map { WorkEntry($0.item, cwd: context.cwd) }
        var row = WorkRow(icon: Lucide(named: WorkEntry.summaryIcon(entries)), label: WorkEntry.summary(entries))
        if live, !open {
          if let running = WorkEntry.latestRunning(entries) {
            (row.icon, row.label) = (Lucide(named: entries[running].icon), entries[running].liveLabel)
          } else if let thought = item.group.last, thought.streaming, thought.kind == .reasoning {
            (row.icon, row.label) = (.brain, Self.lastLine(thought.body))
          }
        }
        row.time = item.group.last?.time
        row.expanded = open
        row.short = open
        row.action = { toggle(item.id) }
        text.work(row)
      }, spacing: open ? 0 : spacing)
    guard open else { return [header] }
    return [header] + item.group.enumerated().map { index, row in
      step(row, nested: true, live: live && index == item.group.count - 1, spacing: index == item.group.count - 1 ? spacing : 0)
    }
  }

  private static func lastLine(_ thought: String) -> String {
    thought.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map {
      TranscriptRow.previewText(String($0))
    } ?? "Thinking"
  }

  /// One step of the agent's work, opening to what it did.
  private func step(_ row: TranscriptRow, nested: Bool = false, live: Bool = false, spacing: CGFloat) -> TranscriptDocument.Segment {
    let open = expanded.contains(row.id)
    let type = row.item["type"]?.string
    let full = details[row.id]
    let running = model.working && WorkEntry(row.item, cwd: nil).status == .running
    return .init(id: row.id, version: Self.hash(row.revision, open, nested, live, running, full != nil), body: .text { text in
      let entry = WorkEntry(row.item, cwd: context.cwd)
      let opens =
        switch type {
        case "reasoning": !row.body.isEmpty
        case "command_execution", "file_change": true
        case "todo_list", "approval_request", "user_input_request": !row.body.isEmpty
        default: row.isCut || !FileReadPanel.output(row.item).isEmpty || !FileReadPanel.arguments(row.item).isEmpty
        }
      var label = live || running ? entry.liveLabel : entry.label
      if type == "reasoning" { label = open ? "Thought" : row.streaming ? Self.lastLine(row.body) : label }
      text.work(
        WorkRow(
          icon: Lucide(named: entry.icon), label: label, tone: type == "todo_list" ? .info : .quiet, failed: entry.failed,
          time: row.time, expanded: opens ? open : nil, nested: nested, action: opens ? { toggle(step: row) } : nil))
      guard open else { return }
      switch type {
      case "reasoning": text.thought(full?["text"]?.string ?? row.body, nested: nested)
      case "todo_list", "approval_request": text.lines(row.body, nested: nested)
      case "command_execution": text.panel("output", nested: nested, top: 4) { CommandPanel(row: row, thread: model) }
      case "file_change":
        text.panel("diff", nested: nested, bottom: 0) { FileChangePanel(item: row.item) { openDiff(row) } }
      default:
        text.panel("result", nested: nested) {
          FileReadPanel(
            path: entry.files.first.map { WorkEntry.relative($0, cwd: context.cwd) }, arguments: FileReadPanel.arguments(full ?? row.item),
            text: row.isCut && full == nil ? nil : FileReadPanel.output(full ?? row.item))
        }
      }
    }, spacing: spacing, menu: row.stepMenu)
  }

  /// The diff of the turn that made an edit.
  private func openDiff(_ row: TranscriptRow) {
    let path = row.item["changes"]?.array?.first?["path"]?.string ?? row.item["fileName"]?.string
    guard let checkpoint = model.checkpoints.first(where: { $0.value.runId == row.runId })?.key ?? path.flatMap({ model.latestTurn(changing: $0)?.checkpointId })
    else { return showDiff(DiffTarget()) }
    showDiff(DiffTarget(scope: .turn(checkpointId: checkpoint), path: path.flatMap { model.latestTurn(changing: $0)?.path }))
  }

  // MARK: Rows

  private func findMark(_ id: String) -> FindMark? {
    guard finding, found.rows.contains(id) else { return nil }
    return FindMark(query: findQuery.trimmingCharacters(in: .whitespacesAndNewlines), active: found.entryId == id)
  }

  /// A row as text where it is text, else as a SwiftUI widget.
  private func segments(for row: TranscriptRow, meta: Bool, live: Bool, spacing: CGFloat, above: TranscriptRow?, below: Bool) -> [TranscriptDocument.Segment] {
    let settings = context.config["settings"]
    let mark = findMark(row.id)
    func widget(_ version: Int, spacing: CGFloat = 16, _ view: @escaping () -> some View) -> TranscriptDocument.Segment {
      .init(id: row.id, version: Self.hash(row.revision, version, mark), body: .widget {
        AnyView(view().findTint(mark).environment(\.findMark, mark))
      }, spacing: spacing)
    }
    if let request = row.request {
      // Questions are asked over the composer.
      guard request.isApproval else { return [step(row, spacing: spacing)] }
      return [widget(Self.hash(request.gone)) { RequestCard(request: request, thread: model) }]
    }
    if row.kind == .card || row.line != nil {
      let state = Self.hash(
        settings?["dismissedMcpSignIns"], settings?["disabledAgentMcpServers"], settings?["secretProviders"], signedIn)
      if row.kind == .card { return [widget(state) { requestCard(row) }] }
      if let line = row.line, let target = McpSignInTarget(row.item, threadId: model.threadId) {
        return [widget(state) { mcpRow(line, target) }]
      }
    }
    if row.steps || row.kind == .todo { return [step(row, live: live && model.working, spacing: spacing)] }
    if let line = row.line { return [self.line(line, row: row, spacing: spacing)] }
    switch row.kind {
    case .divider: return [divider(row)]
    case .user: return prompt(row, above: row.isOwnPrompt ? above : nil, below: row.isOwnPrompt && below)
    case .subagent: return [widget(0, spacing: spacing) { SubagentRowView(row: row, open: openThread) }]
    case .page:
      guard let page = row.page else { return [] }
      return [widget(0, spacing: 8) { HtmlPageView(page: page) }]
    case .plan: return [widget(model.running ? 1 : 0) { PlanCard(row: row, thread: model, cwd: context.cwd) }]
    case .assistant: return [reply(row, meta: meta)]
    default: return [step(row, spacing: spacing)]
    }
  }

  private func reply(_ row: TranscriptRow, meta: Bool) -> TranscriptDocument.Segment {
    let actions = meta ? replyActions(row) : []
    let pinned = model.isPinned(row, environmentId: context.environmentId)
    return .init(
      id: row.id, version: Self.hash(row.revision, row.streaming, meta, pinned, actions.count),
      body: .text { text in
        text.space(text.style.px(2))
        text.markdown(row.body)
        text.dropMargin()
        text.space(text.style.px(2))
        guard meta else { return }
        text.space(text.style.px(6))
        text.messageMeta(actions, time: row.endTime, trailing: false)
      }, spacing: meta ? 16 : 8, menu: actions.map(\.menuItem), citeMessageId: row.streaming ? nil : row.messageId)
  }

  private func prompt(_ row: TranscriptRow, above: TranscriptRow?, below: Bool) -> [TranscriptDocument.Segment] {
    guard let user = row.user else { return [] }
    var segments: [TranscriptDocument.Segment] = []
    if user.freshContext {
      segments.append(.init(id: row.id + "#session", version: 0, body: .text { $0.event(.init(icon: .eraser, label: "New session")) }, spacing: 8))
    }
    let foreign = row.foreignSender(threadTitle: context.threadTitle)
    let delivery = row.delivery(continuesSteer: row.isSteer && above?.isSteer == true)
    let media = !row.attachments.isEmpty
    let worded = foreign != nil || !user.text.isEmpty || !user.quotes.isEmpty
    if let delivery, media { segments.append(.init(id: row.id + "#delivery", version: Self.hash(row.revision), body: .text { $0.delivery(delivery) }, spacing: 0)) }
    if media {
      let joins = (above: above != nil, below: worded || below)
      segments.append(.init(id: row.id + "#attachments", version: Self.hash(row.attachments.map(\.id), joins.above, joins.below), body: .widget {
        AnyView(SentAttachments(attachments: row.attachments, joins: joins))
      }, spacing: worded ? 4 : 0))
    }
    let open = expanded.contains(row.id)
    let actions = promptActions(row)
    segments.append(.init(
      id: row.id,
      version: Self.hash(row.revision, open, actions.count, foreign?.label, delivery?.steer, above != nil, below, user.modelSwitch == nil ? 0 : providers.count),
      body: .text { text in
        if let delivery, !media { text.delivery(delivery) }
        if let foreign {
          let summary = user.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
          text.foldedBubble(
            icon: foreign.icon, label: foreign.label, summary: summary, body: user.text, expanded: open,
            openSender: foreign.threadId.map { thread in { openThread(thread) } }
          ) { toggle(row.id) }
        } else {
          if let sender = user.author.label(threadTitle: context.threadTitle) {
            text.caption(sender, small: true)
            text.space(text.style.px(4))
          }
          if worded { text.userBubble(user, joins: (media || above != nil, below)) { jump(toMessage: $0.messageId) } }
        }
        if let change = user.modelSwitch.map({ ModelSwitchNote.text($0, providers: providers) }), !change.isEmpty { text.note(change) }
        // The web floats a joined prompt's actions beside its bubble; here they stay in its menu.
        guard foreign == nil || open, !below else { return }
        text.space(text.style.px(4))
        text.messageMeta(actions, time: row.time, trailing: true)
      }, spacing: below ? 4 : 16, menu: actions.map(\.menuItem)))
    return segments
  }

  /// A line of status; one with more to say opens on click.
  private func line(_ line: TranscriptLine, row: TranscriptRow, spacing: CGFloat) -> TranscriptDocument.Segment {
    let open = expanded.contains(row.id)
    return .init(id: row.id, version: Self.hash(row.revision, open), body: .text { text in
      var event = WorkRow(icon: line.icon, label: line.text, detail: line.detail, tone: line.tone == .error ? .danger : .quiet)
      if line.tone == .warning { event.iconColor = line.color }
      if let thread = line.threadId { event.links = [(line.linkLabel, { openThread(thread) })] }
      if !line.more.isEmpty { event.action = { toggle(row.id) } }
      text.event(event)
      if open { text.thought(line.more, nested: false) }
    }, spacing: 8)
  }

  /// V2LifecycleRow.tsx: what happened to the thread itself.
  private func divider(_ row: TranscriptRow) -> TranscriptDocument.Segment {
    if let handoff = row.handoff {
      return .init(id: row.id, version: Self.hash(row.revision, providers.count), body: .widget {
        AnyView(HandoffRow(label: row.title, danger: row.danger, from: handoff.from, to: handoff.to, providers: providers))
      }, spacing: 8)
    }
    let resumes = row.isInterruption && row.runId != nil && row.runId == model.extras.resumableRunId && !model.running
    return .init(id: row.id, version: Self.hash(row.revision, resumes), body: .text { text in
      var event = WorkRow(icon: .minimize2, label: row.title, detail: row.body)
      if row.isInterruption { (event.icon, event.wraps) = (.circleStop, true) }
      if resumes { event.links = [("Resume", { Task { await model.resume() } })] }
      if let linked = row.linkedThreadId { (event.icon, event.action) = (.gitFork, { openThread(linked) }) }
      if row.isInterruption { text.work(event) } else { text.event(event) }
    }, spacing: row.isInterruption ? 0 : 8)
  }

  private func mcpRow(_ line: TranscriptLine, _ target: McpSignInTarget) -> some View {
    McpSignInRow(
      line: line, target: target, settings: context.config["settings"] ?? .null, signedIn: signedIn.contains(target.server)
    ) {
      guard let provider = target.providerThreadId else { return }
      signingIn = .thread(model.connection, threadId: target.threadId, providerThreadId: provider, server: target.server) {
        signedIn.insert(target.server)
      }
    }
  }

  @ViewBuilder private func requestCard(_ row: TranscriptRow) -> some View {
    let thread = row.sourceThreadId ?? model.threadId
    switch row.item["type"]?.string {
    case "secret_request":
      SecretRequestCard(
        threadId: thread, itemId: row.id, request: SecretRequest(row.item), sources: AnswerSecretSource.configured(context.config))
    case "feedback_request":
      FeedbackRequestCard(threadId: thread, itemId: row.id, item: row.item)
    case "link_request", "handoff_request":
      MachineRequestCard(threadId: thread, itemId: row.id, item: row.item)
    default:
      if let line = row.line, let target = McpSignInTarget(row.item, threadId: model.threadId) { mcpRow(line, target) }
    }
  }

  // MARK: Message actions

  private func promptActions(_ row: TranscriptRow) -> [TranscriptAction] {
    var actions: [TranscriptAction] = []
    if model.extras.revertTargets[row.id] != nil, !model.running {
      actions.append(.init(label: "Edit from here", icon: .pencil) { rewinding = row })
    }
    guard !row.body.isEmpty else { return actions }
    actions.append(.init(label: "Copy message", icon: .copy) { Pasteboard.copy(row.body) })
    if let link = Self.promptLink(row.body) {
      actions.append(.init(label: "Copy prompt link", icon: .link) { Pasteboard.copy(link) })
    }
    return actions
  }

  /// `promptLinkFor`: opens a new thread with this prompt on the hosted app.
  static func promptLink(_ prompt: String) -> String? {
    let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty, prompt.utf16.count <= 8_000 else { return nil }
    var form = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7F}"))
    form.insert(charactersIn: "*-._ ")
    return prompt.addingPercentEncoding(withAllowedCharacters: form).map {
      "https://app.t3.codes/new?prompt=" + $0.replacingOccurrences(of: " ", with: "+")
    }
  }

  private func replyActions(_ row: TranscriptRow) -> [TranscriptAction] {
    var actions = [TranscriptAction(label: "Copy message", icon: .copy) { Pasteboard.copy(row.body) }]
    if !model.running, !model.extras.isProviderSubagent {
      actions.append(.init(label: "Fork from this response", icon: .gitFork) {
        Task { if let id = await model.fork(runId: row.runId, sourceThreadId: row.sourceThreadId) { model.app?.open(threadId: id) } }
      })
    }
    guard let message = row.messageId else { return actions }
    let opening = row.body.split(whereSeparator: \.isNewline).lazy.map { TranscriptRow.previewText(String($0)) }.first { !$0.isEmpty }
    if let opening, !context.environmentId.isEmpty, !model.extras.isProviderSubagent {
      actions.append(.init(label: "Reply to this response", icon: .reply) {
        let text = String(opening.prefix(280))
        cite(
          AssistantCitation(
            environmentId: context.environmentId, threadId: model.threadId, messageId: message, text: text, start: 0,
            end: text.utf16.count, prefix: "", suffix: ""))
      })
    }
    let pinned = model.isPinned(row, environmentId: context.environmentId)
    actions.append(.init(label: pinned ? "Unpin response" : "Pin response", icon: .pin, on: pinned) {
      model.togglePin(row, environmentId: context.environmentId)
    })
    return actions
  }

  /// `onAskInSideChat`: the selection waits as a draft in a new side chat.
  var askInSideChat: ((AssistantCitation) -> Void)? {
    guard model.canSideChat else { return nil }
    return { citation in Task { await model.openSideChat(citing: citation) } }
  }

  func cite(_ citation: AssistantCitation) {
    NotificationCenter.default.post(name: .composerCite, object: nil, userInfo: ["citation": citation, "threadId": model.threadId])
  }
}

extension TimelineItem {
  /// A line of the work log, which sits against the ones around it.
  fileprivate var isWork: Bool {
    if !group.isEmpty { return true }
    guard let row, row.request == nil else { return false }
    return row.steps || row.kind == .todo || row.kind == .subagent
  }
}

extension TranscriptRow {
  fileprivate var endTime: String? {
    endedAt.flatMap(Sidebar.parse).map { ClientSettings.formatTime(Date(timeIntervalSince1970: $0 / 1000)) }
  }

  /// The server sent only the start of its text, or none of its output.
  fileprivate var isCut: Bool { ["textOmitted", "outputOmitted"].contains { item[$0]?.bool == true } }

  fileprivate var stepMenu: [TranscriptMenuItem] {
    guard let command = item["input"]?.string, item["type"]?.string == "command_execution" else { return [] }
    return [TranscriptMenuItem(title: "Copy Command") { Pasteboard.copy(command) }]
  }
}

extension TranscriptTextBuilder {
  /// TimelineSystemDivider.tsx: a work row that wraps, with a little room around it.
  mutating func event(_ row: WorkRow) {
    var row = row
    row.wraps = true
    space(style.px(4))
    work(row)
    space(style.px(4))
  }
}

/// The list's top while older history loads.
private struct LoadEarlierRow: View {
  var body: some View {
    HStack(spacing: Zoom.px(12)) {
      line
      Text("Loading earlier turns…").textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize()
      line
    }
    .padding(.vertical, Zoom.px(6))
  }

  private var line: some View { Rectangle().fill(Theme.border.opacity(0.7)).frame(height: 1) }
}

/// V2LifecycleRow.tsx `HandoffRow`: the models the thread moved between.
private struct HandoffRow: View {
  let label: String
  let danger: Bool
  let from: [JSON]
  let to: JSON
  let providers: [ProviderOption]

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Icon(.arrowRightLeft, size: 16, strokeWidth: 2).foregroundStyle(danger ? Theme.destructive : Theme.iconMuted)
        .opacity(danger ? 1 : 0.7).frame(width: Zoom.px(24), height: Zoom.px(24)).accessibilityHidden(true)
      Text(label).foregroundStyle(danger ? Theme.destructive : Theme.secondaryLabel).fixedSize()
      HStack(spacing: Zoom.px(6)) {
        ForEach(Array(from.enumerated()), id: \.offset) { index, selection in
          HStack(spacing: Zoom.px(2)) {
            HandoffEndpoint(selection: selection, providers: providers)
            if index < from.count - 1 { Text(",") }
          }
        }
        if !from.isEmpty { Icon(.arrowRight, size: 12).accessibilityHidden(true) }
        HandoffEndpoint(selection: to, providers: providers)
      }
      .opacity(0.7)
    }
    .textStyle(.sm)
    .padding(.leading, Zoom.px(2)).padding(.vertical, Zoom.px(6))
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}
