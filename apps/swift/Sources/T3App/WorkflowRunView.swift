import SwiftUI
import T3Core
import T3Net

/// Which workflow a run is of, at a glance: the same letters and colour wherever it shows.
struct WorkflowChip: View {
  let name: String

  var body: some View {
    let chip = WorkflowSteps.chip(name)
    let hue = ["sky", "violet", "amber", "emerald", "rose"][chip.tone]
    Text(chip.letters).font(.scaled(8, weight: .bold)).foregroundStyle(Color.tw("\(hue)-700", dark: "\(hue)-300"))
      .frame(width: Zoom.px(16), height: Zoom.px(16))
      .background(Color.tw("\(hue)-500").opacity(0.15), in: rounded(4))
      .accessibilityHidden(true)
  }
}

struct WorkflowStateWord: View {
  let node: WorkflowNode

  var body: some View {
    let state = node.state
    HStack(spacing: Zoom.px(4)) {
      if state.tone == .working { Circle().fill(Theme.info).frame(width: Zoom.px(6), height: Zoom.px(6)) }
      if state.tone == .done { Icon(.check, size: 12) }
      Text(state.word).textStyle(.xs, .medium)
    }
    .foregroundStyle(state.tone.word).fixedSize()
  }
}

struct WorkflowReferenceChip: View {
  let reference: JSON
  /// On a step, where the label is enough.
  var small = false
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    let label = WorkflowReference.label(reference)
    let title = reference["title"]?.string ?? ""
    let icon: Lucide =
      switch WorkflowReference.item(reference) {
      case "pr": .gitPullRequestArrow
      case "issue": .circleDot
      default: reference["kind"]?.string == "thread" ? .messageSquare : .link2
      }
    let shape = Capsule(style: .circular)
    Button(action: open) {
      HStack(spacing: Zoom.px(6)) {
        Icon(icon, size: 12).foregroundStyle(Theme.mutedForeground)
        Text(label).foregroundStyle(Theme.mutedForeground).fixedSize()
        if !small, !title.isEmpty, title != label { Text(title).foregroundStyle(Theme.foreground).lineLimit(1) }
      }
      .textStyle(small ? .xs2 : .xs)
      .padding(.leading, Zoom.px(small ? 6 : 8)).padding(.trailing, Zoom.px(small ? 8 : 10)).padding(.vertical, Zoom.px(small ? 1 : 2))
      .background {
        shape.fill(hovering ? Theme.accent : Theme.card)
        shape.strokeBorder(Theme.border)
      }
      .contentShape(shape)
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }.modifier(WebMaxWidth(limit: 288))
  }
}

struct WorkflowExternalLink: View {
  let label: String
  let url: String
  @State private var hovering = false

  var body: some View {
    Button {
      if let url = URL(string: url), ["https", "http"].contains(url.scheme) { NSWorkspace.shared.open(url) }
    } label: {
      HStack(spacing: Zoom.px(4)) {
        Text(label).textStyle(.xs)
        Icon(.externalLink, size: 12)
      }
      .padding(.horizontal, Zoom.px(4)).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }.accessibilityAddTraits(.isLink)
  }
}

/// One run: its head, its steps on a rail, and what the picked step left behind (WorkflowRunFeed.tsx).
struct WorkflowRunView<Context: View>: View {
  let node: WorkflowNode
  let parent: JSON?
  let model: WorkflowsModel
  let state: AppState
  /// Its questions are decided there instead.
  let decide: (() -> Void)?
  let openRun: (String) -> Void
  let openReference: (JSON) -> Void
  let context: Context
  @State private var picked: String?
  @State private var showsAll = false
  @State private var cancelling = false
  @State private var width: CGFloat = 0

  private var run: JSON { node.run }
  private var detail: JSON? { model.details[node.id] }
  private var references: [JSON] { detail?["references"]?.array ?? [] }

  var body: some View {
    // A second hand only while it runs.
    TimelineView(.periodic(from: .now, by: node.ended ? 86_400 : 1)) { timeline in
      let now = node.ended ? run["endedAt"]?.string.flatMap(Sidebar.parse) ?? 0 : timeline.date.timeIntervalSince1970 * 1000
      WebScrollArea {
        VStack(alignment: .leading, spacing: 0) {
          context
          head(now)
          if let steps = detail?["steps"]?.array {
            flow(WorkflowSteps.feed(run: run, steps: steps, children: children, now: now), now)
          } else {
            Text(model.detailErrors[node.id] ?? "Loading steps…").textStyle(.xs)
              .foregroundStyle(model.detailErrors[node.id] == nil ? Theme.mutedForeground : Theme.destructive).padding(.top, Zoom.px(16))
          }
        }
        .padding(.horizontal, Zoom.px(20)).padding(.top, Zoom.px(20)).padding(.bottom, Zoom.px(40))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .webAlert(
      "Cancel \(run["title"]?.string ?? "")? Its agents stop and the run cannot be resumed.", isPresented: $cancelling
    ) {
      WebButton("Confirm", variant: .destructive) {
        cancelling = false
        Task { await model.change(node.id, "workflows.cancel", failure: "Could not cancel the run") }
      }
    }
  }

  /// The detail reaches past the list's window, and the list's copies are live.
  private var children: [JSON] {
    let live = node.children.map(\.run)
    return (detail?["children"]?.array ?? []).filter { child in !live.contains { $0["runId"] == child["runId"] } } + live
  }

  private func head(_ now: Double) -> some View {
    let started = run["startedAt"]?.string
    let ran = WorkflowDuration.text(now - (started.flatMap(Sidebar.parse) ?? now), whole: !node.ended)
    let workflow = run["workflow"]?.string ?? ""
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      if let parent, let id = parent["runId"]?.string {
        WorkflowTextLink("Part of \(parent["title"]?.string ?? "")") { openRun(id) }.textStyle(.xs)
      }
      HStack(spacing: Zoom.px(8)) {
        Text(run["title"]?.string ?? "").textStyle(.base, .semibold).foregroundStyle(Theme.foreground)
          .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
        WorkflowStateWord(node: node)
        if !node.ended {
          Button { cancelling = true } label: {
            HStack(spacing: Zoom.px(4)) {
              rounded(1).fill(.foreground).frame(width: Zoom.px(8), height: Zoom.px(8))
              Text("Stop")
            }
          }
          .buttonStyle(.web(.ghostDestructive, size: .xs)).disabled(model.busy || !model.canOperate).help("Cancel run")
        }
      }
      HStack(spacing: Zoom.px(6)) {
        WorkflowChip(name: workflow)
        Text(workflow)
        Text("·")
        Text("started \(IssueText.ago(started))")
        if node.status != "paused" { Text("·"); Text(node.ended ? "took \(ran)" : "\(ran) so far").monospacedDigit() }
        if run["retired"]?.bool == true { Text("·"); Text("its version is no longer registered") }
      }
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
      if !references.isEmpty {
        IssueFlow(spacing: Zoom.px(6)) {
          ForEach(references, id: \.workflowReferenceKey) { reference in
            let title = reference["title"]?.string ?? ""
            WorkflowReferenceChip(reference: reference, small: !title.isEmpty && run["title"]?.string?.contains(title) == true) { openReference(reference) }
          }
        }
        .padding(.top, Zoom.px(6))
      }
    }
  }

  // MARK: Steps

  @ViewBuilder private func flow(_ rows: [WorkflowSteps.Row], _ now: Double) -> some View {
    let beats = rows.flatMap(\.beats)
    let stopped = WorkflowSteps.paused(rows, status: node.status)
    let shown = shownKey(rows, beats, stopped)
    let wide = width >= Zoom.px(672)
    let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Zoom.px(16))) : AnyLayout(VStackLayout(alignment: .leading, spacing: Zoom.px(16)))
    if rows.isEmpty, node.status == "paused" {
      pause(nil).padding(.top, Zoom.px(16)).divider(.top).padding(.top, Zoom.px(16))
    } else {
      layout {
        timeline(rows, stopped: stopped, shown: shown, now: now).frame(width: wide ? max(Zoom.px(384), (width - Zoom.px(40)) * 0.4) : nil)
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          if let beat = beats.first(where: { $0.id == shown }) {
            if beat.id == stopped?.id { pause(beat) }
            card(beat, now)
            let touched = references.count > 1 ? references.filter { $0["steps"]?.array?.contains(.string(beat.name)) == true } : []
            if !touched.isEmpty {
              IssueFlow(spacing: Zoom.px(6)) {
                ForEach(touched, id: \.workflowReferenceKey) { reference in
                  WorkflowReferenceChip(reference: reference, small: true) { openReference(reference) }
                }
              }
            }
          } else if case .quick(let steps, _)? = rows.first(where: { $0.id == shown }) {
            ForEach(steps, id: \.workflowName) { step in
              VStack(alignment: .leading, spacing: 0) {
                Text(step.workflowName).textStyle(.sm, .semibold).foregroundStyle(Theme.foreground)
                results(WorkflowSteps.lines(step["result"]))
              }
            }
          } else if shown == "pause" {
            pause(nil)
          } else if shown == "end" {
            ending
          } else {
            Text("Nothing yet.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, wide ? Zoom.px(24) : 0).padding(.top, wide ? Zoom.px(4) : Zoom.px(16))
        .divider(wide ? .leading : .top)
      }
      .padding(.top, Zoom.px(16))
    }
  }

  /// `workflowFlowFocus`: where it failed, how it ended, else what is under way; what led up to a question that waits.
  private func shownKey(_ rows: [WorkflowSteps.Row], _ beats: [WorkflowBeat], _ stopped: WorkflowBeat?) -> String? {
    if let picked, picked == "end" || picked == "pause" || rows.contains(where: { $0.id == picked }) || beats.contains(where: { $0.id == picked }) { return picked }
    let agents = beats.filter { $0.kind == "agent" && !$0.running }
    if node.status == "paused" { return stopped?.id ?? "pause" }
    if node.ended {
      guard node.status == "completed", WorkflowSteps.lines(detail?["run"]?["result"] ?? run["result"]).isEmpty else { return "end" }
      return agents.last { !$0.failed }?.id ?? "end"
    }
    if !node.questions.isEmpty {
      return (agents.max { $0.end < $1.end } ?? beats.last { !$0.running && $0.kind != "ask" && !$0.idles })?.id
        ?? rows.last { if case .quick = $0 { true } else { false } }?.id
    }
    return (beats.last(where: \.running) ?? beats.last)?.id
  }

  private func timeline(_ rows: [WorkflowSteps.Row], stopped: WorkflowBeat?, shown: String?, now: Double) -> some View {
    let ending = node.ended && node.status != "completed"
    let paused = node.status == "paused" && stopped == nil
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        let last = index == rows.count - 1 && !ending && !paused && node.ended
        switch row {
        case .beat(let beat): beatRow(beat, shown: shown, now: now, first: index == 0, last: last)
        case .quick(let steps, let elapsed):
          let names = steps.map(\.workflowName)
          WorkflowTimelineRow(
            mark: .done, name: names.count <= 2 ? names.joined(separator: " · ") : "\(names.prefix(2).joined(separator: " · ")) and \(names.count - 2) more",
            duration: time(elapsed), selected: picked == row.id, current: shown == row.id, first: index == 0, last: last
          ) { picked = row.id }
        case .together(let beats):
          let running = beats.filter(\.running)
          let working = running.contains { !$0.idles }
          let elapsed = (beats.map(\.end).max() ?? 0) - (beats.map(\.start).min() ?? 0)
          WorkflowTimelineRow(
            mark: running.contains(where: asks) ? .input : working ? .working : !running.isEmpty ? .quiet : beats.contains(where: \.failed) ? .failed : .done,
            name: "\(beats.count) in parallel", verb: working ? "\(running.count) running" : nil, verbTone: Theme.infoForeground, duration: time(elapsed),
            selected: false, current: false, first: index == 0, last: false, pick: nil)
          ForEach(Array(beats.enumerated()), id: \.element.id) { place, beat in
            beatRow(beat, shown: shown, now: now, first: false, last: last && place == beats.count - 1, sub: true)
          }
        }
      }
      if paused {
        WorkflowTimelineRow(mark: .failed, name: "Paused", selected: picked == "pause", current: shown == "pause", first: rows.isEmpty, last: true) {
          picked = "pause"
        }
      }
      if ending {
        WorkflowTimelineRow(
          mark: .ended, name: node.state.word, note: run["detail"]?.string, selected: picked == "end", current: shown == "end", first: rows.isEmpty, last: true
        ) { picked = "end" }
      } else if !node.ended, !paused {
        Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 0, y: Zoom.px(20))) }
          .stroke(Theme.border, style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
          .frame(width: 2, height: Zoom.px(20)).padding(.leading, Zoom.px(10)).accessibilityHidden(true)
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Steps so far")
  }

  private func time(_ ms: Double) -> String { WorkflowSteps.time(ms) ?? WorkflowDuration.text(ms, whole: false) }
  private func asks(_ beat: WorkflowBeat) -> Bool { node.questions.contains { $0["name"]?.string == beat.name } }
  private func child(_ beat: WorkflowBeat) -> WorkflowNode? { node.children.first { $0.run["runId"] == beat.child?["runId"] } }

  private func beatRow(_ beat: WorkflowBeat, shown: String?, now: Double, first: Bool, last: Bool, sub: Bool = false) -> some View {
    let needsYou = beat.running && beat.kind == "ask"
    return WorkflowTimelineRow(
      mark: beat.failed ? .failed : needsYou ? .input : beat.running ? (beat.idles ? .quiet : .working) : .done,
      chip: beat.kind == "run" ? beat.child?["workflow"]?.string : nil, name: beat.child?["title"]?.string ?? beat.name,
      note: aside(beat), noteFailed: beat.failed, verb: verb(beat, now),
      verbTone: needsYou ? Theme.warningForeground : beat.idles ? Theme.mutedForeground : Theme.infoForeground,
      duration: time(beat.elapsed), selected: picked == beat.id, current: shown == beat.id, first: first, last: last, sub: sub
    ) { (picked, showsAll) = (beat.id, false) }
  }

  private func wakes(_ beat: WorkflowBeat, _ now: Double) -> String {
    guard let at = beat.step["detail"]?.string.flatMap(Sidebar.parse), at > now else { return "about to wake" }
    return "wakes in \(WorkflowDuration.text(at - now, whole: true))"
  }

  private func queued(_ beat: WorkflowBeat) -> String {
    let ahead = beat.step["ahead"]?.int ?? 0
    return ahead == 0 ? "queued, next in line" : "queued, \(ahead) ahead"
  }

  private func verb(_ beat: WorkflowBeat, _ now: Double) -> String? {
    guard beat.running else { return nil }
    return switch beat.kind {
    case "agent": "working"
    case "ask": asks(beat) ? "Asks you" : nil
    case "sleep": wakes(beat, now)
    case "wait": "waiting"
    case "queue": queued(beat)
    case "run": child(beat)?.now ?? "running"
    default: "running"
    }
  }

  private func aside(_ beat: WorkflowBeat) -> String? {
    let result = beat.step["result"]
    if beat.failed { return oneLine(beat.step["detail"]?.string ?? "failed") }
    guard !beat.running else { return nil }
    switch beat.kind {
    case "agent": return WorkflowSteps.summary(beat.step).said.map(oneLine)
    case "ask":
      if let choice = result?["choice"]?.string { return "\(answeredBy(result)) said \(choice)" }
      return result?["withdrawn"]?["by"]?.string.map { "withdrawn by \($0)" } ?? "nobody answered"
    case "sleep", "wait", "queue": return nil
    case "run": return child(beat)?.now
    default: return WorkflowSteps.lines(result).first?.text
    }
  }

  /// This client's own answer reads "You"; anyone else's its name.
  private func answeredBy(_ result: JSON?) -> String {
    let own = result?["answeredBySession"]?.string.map { $0 == model.environment.viewConnection.flatMap(SessionScopes.shared.sessionId) } ?? false
    return own ? "You" : result?["answeredBy"]?.string ?? "You"
  }

  private func oneLine(_ text: String) -> String {
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    let line = lines.first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("|") && !$0.hasPrefix("```") } ?? lines.first ?? ""
    return line.replacing(/\[([^\]]*)\]\([^)]*\)/) { "\($0.1)" }.replacing(/^[-*+>]\s+/, with: "").replacing(/\*\*|`/, with: "")
  }

  // MARK: What happened

  private func cardHead<Action: View>(
    _ name: String, _ sub: String, icon: Lucide? = nil, tint: Color = Theme.mutedForeground, chip: String? = nil, @ViewBuilder action: () -> Action
  ) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      HStack(spacing: Zoom.px(8)) {
        if let icon { Icon(icon, size: 14).foregroundStyle(tint) }
        if let chip { WorkflowChip(name: chip) }
        Text(name).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        action()
      }
      if !sub.isEmpty { Text(sub).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground) }
    }
  }

  private func cardHead(_ name: String, _ sub: String, icon: Lucide? = nil, tint: Color = Theme.mutedForeground) -> some View {
    cardHead(name, sub, icon: icon, tint: tint) { EmptyView() }
  }

  @ViewBuilder private func card(_ beat: WorkflowBeat, _ now: Double) -> some View {
    let length = WorkflowDuration.text(beat.elapsed, whole: false)
    let attempts = beat.step["attempts"]?.int ?? 1
    let tries = attempts > 1 ? " · \(WorkflowSteps.nthTry(attempts))" : ""
    switch beat.kind {
    case "agent": agent(beat, length, tries)
    case "ask": answer(beat, length)
    case "sleep": beat.running ? cardHead(beat.name, wakes(beat, now), icon: .moon) : cardHead(beat.name, "slept · \(length)")
    case "wait": beat.running ? cardHead(beat.name, "\(length) so far", icon: .hourglass) : cardHead(beat.name, "waited · \(length)")
    case "queue": beat.running ? cardHead(beat.name, "\(queued(beat)) · \(length)", icon: .hourglass) : cardHead(beat.name, "queued · \(length)")
    case "run":
      let node = child(beat)
      let workflow = beat.child?["workflow"]?.string ?? beat.name
      cardHead(beat.child?["title"]?.string ?? beat.name, "\(workflow) · \(node?.now ?? length)", chip: workflow) {
        if let node { WorkflowStateWord(node: node) }
        WebButton("Open run", variant: .outline, size: .compact) { beat.child?["runId"]?.string.map(openRun) }
      }
    default:
      VStack(alignment: .leading, spacing: 0) {
        cardHead(beat.name, beat.running ? "running for \(length)\(tries)" : beat.failed ? "failed · \(length)\(tries)" : "\(length)\(tries)")
        results(WorkflowSteps.lines(beat.step["result"]))
      }
    }
  }

  private func agent(_ beat: WorkflowBeat, _ length: String, _ tries: String) -> some View {
    let summary = WorkflowSteps.summary(beat.step)
    let thread = beat.step["threadId"]?.string
    let elsewhere = beat.step["environmentId"]?.string
    let host = elsewhere == nil ? model.environment : state.environments.first { $0.config["environment"]?["environmentId"]?.string == elsewhere }
    let selection = host?.snapshot?["threads"]?.array?.first { $0.id == thread }?["modelSelection"]
    let name = host?.modelName(selection?["model"]?.string, instanceId: selection?["instanceId"]?.string)
    let sub = [name, beat.running ? "working" : nil, length + tries, elsewhere.map { "on \(host?.label ?? $0)" }].compactMap { $0 }.joined(separator: " · ")
    let start = summary.said.flatMap { WorkflowSteps.start($0) }
    return VStack(alignment: .leading, spacing: 0) {
      cardHead(beat.name, sub, icon: .bot, tint: beat.running ? Theme.infoForeground : Theme.mutedForeground) {
        if let thread, let host {
          WebButton(beat.running ? "Watch live" : "Transcript", trailingIcon: .arrowUpRight, variant: .ghostMuted, size: .compact) {
            if state.current !== host { state.selectedKey = host.key }
            host.open(threadId: thread)
          }
        }
      }
      if beat.failed, let detail = beat.step["detail"]?.string {
        HStack(alignment: .top, spacing: Zoom.px(6)) {
          Icon(.circleAlert, size: 14).padding(.top, Zoom.px(2))
          Text(detail).textStyle(.sm).textSelection(.enabled)
        }
        .foregroundStyle(Theme.destructive).padding(.top, Zoom.px(12))
      }
      if let said = summary.said {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          MarkdownView(text: showsAll ? said : start ?? said).textSelection(.enabled)
          if start != nil { WorkflowTextLink(showsAll ? "Show less" : "Show more") { showsAll.toggle() }.textStyle(.xs) }
        }
        .padding(.top, Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading).divider(.top, Theme.border.opacity(0.6)).padding(.top, Zoom.px(12))
      }
      results(summary.facts)
    }
  }

  @ViewBuilder private func answer(_ beat: WorkflowBeat, _ length: String) -> some View {
    let result = beat.step["result"]
    if let choice = result?["choice"]?.string {
      let reason = result?["reason"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        cardHead(beat.name, length).padding(.bottom, Zoom.px(8))
        (Text("\(answeredBy(result)) said ") + Text(choice).fontWeight(.semibold) + Text(reason.map { ": \($0)" } ?? ".")).textStyle(.sm)
          .foregroundStyle(Theme.foreground)
        if let at = result?["answeredAt"]?.string { Text("answered \(IssueText.ago(at))").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      }
    } else if let by = result?["withdrawn"]?["by"]?.string {
      let reason = result?["withdrawn"]?["reason"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        cardHead(beat.name, "withdrawn · \(length)")
        Text(reason.map { "Withdrawn by \(by): \($0)" } ?? "Withdrawn by \(by).").textStyle(.sm).foregroundStyle(Theme.foreground)
      }
    } else if beat.running, let decide {
      cardHead(beat.name, "Asks you · \(length)", icon: .messageCircleQuestion, tint: Theme.warningForeground) {
        WebButton("Decide", variant: .outline, size: .compact, action: decide)
      }
    } else {
      cardHead(beat.name, "\(beat.running ? "Asks you" : "nobody answered") · \(length)")
    }
  }

  private func pause(_ beat: WorkflowBeat?) -> some View {
    let attempts = beat?.step["attempts"]?.int ?? run["pauses"]?.int ?? 0
    let reason = beat?.step["detail"]?.string ?? run["detail"]?.string
    let resumes = run["resumesAt"]?.string.flatMap(Sidebar.parse).map { $0 - Date.now.timeIntervalSince1970 * 1000 }
    let retired = run["retired"]?.bool == true
    let next = retired
      ? "cannot go on until its workflow version is registered again"
      : resumes.map { $0 > 0 ? "tries again by itself in \(WorkflowDuration.text($0, whole: true))" : "about to try again by itself" }
        ?? "waits for you to resume it"
    let sub = [attempts > 0 ? WorkflowSteps.nthTry(attempts) : nil, IssueText.ago(run["updatedAt"]?.string), next].compactMap { $0 }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 0) {
      cardHead(beat.map { "Paused at \($0.name)" } ?? "Paused", sub, icon: .circleAlert, tint: Theme.destructive) {
        WebButton("Resume", size: .compact) { Task { await model.change(node.id, "workflows.resume", failure: "Could not resume the run") } }
          .disabled(model.busy || !model.canOperate || retired)
      }
      if let reason { Text(reason).textStyle(.sm).foregroundStyle(Theme.foreground).textSelection(.enabled).padding(.top, Zoom.px(12)) }
      if detail?["steps"]?.array?.contains(where: { $0["status"]?.string == "completed" }) == true {
        Text("Only the failed step runs again; what finished before it is kept.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .padding(.top, Zoom.px(8))
      }
    }
  }

  private var ending: some View {
    let done = node.status == "completed"
    return VStack(alignment: .leading, spacing: 0) {
      cardHead(
        done ? "Finished" : node.state.word, IssueText.ago(run["endedAt"]?.string ?? run["updatedAt"]?.string), icon: done ? .check : nil,
        tint: Theme.successForeground)
      if !done, let detail = run["detail"]?.string { Text(detail).textStyle(.sm).foregroundStyle(Theme.foreground).padding(.top, Zoom.px(12)) }
      results(WorkflowSteps.lines(detail?["run"]?["result"] ?? run["result"]))
    }
  }

  @ViewBuilder private func results(_ lines: [WorkflowSteps.Line]) -> some View {
    if !lines.isEmpty {
      Grid(alignment: .topLeading, horizontalSpacing: Zoom.px(16), verticalSpacing: Zoom.px(6)) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          GridRow {
            if let label = line.label { Text(label).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
            Text(line.value).foregroundStyle(Theme.foreground).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      .textStyle(.sm).padding(.top, Zoom.px(12))
    }
  }
}

extension JSON { fileprivate var workflowReferenceKey: String { WorkflowReference.key(self) } }

@MainActor private enum WorkflowDuration {
  /// `whole` steps through seconds, for a time that is still growing.
  static func text(_ ms: Double, whole: Bool) -> String { TimelineItem.duration(max(0, whole ? (ms / 1000).rounded(.down) * 1000 : ms)) }
}

/// One line of the run: its mark on the rail, name, a word on how it went, what it is doing, its time.
private struct WorkflowTimelineRow: View {
  enum Mark { case working, input, quiet, done, failed, ended }

  let mark: Mark
  var chip: String?
  let name: String
  var note: String?
  var noteFailed = false
  var verb: String?
  var verbTone = Theme.infoForeground
  var duration: String?
  let selected: Bool
  let current: Bool
  let first: Bool
  let last: Bool
  var sub = false
  let pick: (() -> Void)?
  @State private var hovering = false

  var body: some View {
    let live = mark == .working || mark == .input
    Button { pick?() } label: {
      HStack(spacing: Zoom.px(10)) {
        symbol.frame(width: Zoom.px(20), height: Zoom.px(20)).padding(.leading, sub ? Zoom.px(29) : 0)
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
          if let chip { WorkflowChip(name: chip) }
          Text(name).textStyle(.sm, live || selected || current ? .medium : .regular)
            .foregroundStyle(live || selected || current ? Theme.foreground : Theme.foreground.opacity(0.75)).layoutPriority(1)
          if let note { Text(note).textStyle(.xs).foregroundStyle(noteFailed ? Theme.destructive : Theme.mutedForeground) }
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if let verb { Text(verb).textStyle(.xs).monospacedDigit().foregroundStyle(verbTone).lineLimit(1) }
        Text(duration ?? "").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).lineLimit(1)
          .frame(minWidth: Zoom.px(48), alignment: .trailing)
        Icon(.chevronRight, size: 12).foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground)
          .opacity(selected || current ? 1 : 0)
      }
      .padding(.vertical, Zoom.px(sub ? 4 : 6)).padding(.trailing, Zoom.px(8))
      .background {
        rounded(Theme.Radius.lg).fill(selected ? Theme.accent : hovering && pick != nil ? Theme.accent.opacity(0.6) : .clear)
          .padding(.leading, Zoom.px(sub ? 53 : 24))
      }
      .background(alignment: .topLeading) { rail }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  /// From the row above to this mark, and on to the next unless it is last.
  private var rail: some View {
    VStack(spacing: 0) {
      Rectangle().fill(first ? .clear : Theme.border).frame(width: 2, height: Zoom.px(16))
      Rectangle().fill(last ? .clear : Theme.border).frame(width: 2).frame(maxHeight: .infinity)
    }
    .padding(.leading, Zoom.px(9))
  }

  @ViewBuilder private var symbol: some View {
    if sub {
      Circle().fill(color).frame(width: Zoom.px(10), height: Zoom.px(10))
    } else {
      ZStack {
        Circle().fill(Theme.background)
        Circle().strokeBorder(color, style: StrokeStyle(lineWidth: Zoom.px(1.6), dash: mark == .input ? [Zoom.px(2.6), Zoom.px(2.2)] : []))
          .padding(Zoom.px(1))
        switch mark {
        case .working, .input, .quiet: Circle().fill(color).frame(width: Zoom.px(6.8), height: Zoom.px(6.8))
        case .done: Icon(.check, size: 10).foregroundStyle(Theme.mutedForeground)
        case .failed: Text("!").font(.scaled(11, weight: .bold)).foregroundStyle(Theme.destructive)
        case .ended: Icon(.minus, size: 10).foregroundStyle(Theme.mutedForeground)
        }
      }
    }
  }

  private var color: Color {
    switch mark {
    case .working: Theme.info
    case .input: Theme.warning
    case .quiet, .ended: Theme.mutedForeground.opacity(0.6)
    case .done: Theme.mutedForeground.opacity(0.45)
    case .failed: Theme.destructive
    }
  }
}
