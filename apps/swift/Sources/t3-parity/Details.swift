import Foundation
import T3Core

/// One harness/check-details.ts case, in the shape its TS reference returns.
func detailsCase(_ input: JSON) -> JSON {
  let time = { (value: Double?) in value.map(JSON.number) ?? .null }
  switch input["kind"]?.string {
  case "subagents":
    let overview = SubagentOverview.derive(
      threadId: input["threadId"]?.string ?? "", projection: input["projection"] ?? .null,
      shells: input["shells"]?.array ?? [], shellsComplete: input["complete"]?.bool == true)
    return .array(overview.rows.map { row in
      let stop: JSON =
        switch row.stop {
        case .workflow(let thread, let agent): .string("workflow:\(thread):\(agent)")
        case .subagent(let thread, _, let agent, _): .string("subagent:\(thread):\(agent)")
        case .thread(let thread): .string("thread:\(thread)")
        case nil: .null
        }
      return [
        "key": .string(row.remote == nil ? row.key : "remote"), "depth": .number(Double(row.depth)),
        "status": .string(row.status), "startedAt": time(row.startedAt), "completedAt": time(row.completedAt),
        "stop": stop, "updatedAt": time(row.updatedAt), "childCount": .number(Double(row.childCount)),
      ]
    })
  case "background":
    let tasks = BackgroundWork.tasks(["pendingBackgroundTasks": input["tasks"] ?? .null])
    return ["title": .string(BackgroundWork.title(tasks)), "labels": .array(tasks.map { .string($0.label) })]
  case "title": return .string(SubagentOverview.displayTitle(input["title"]?.string) ?? "")
  case "pullRequests": return .array(PullRequestChains.ordered(input["links"]?.array ?? []).map { $0["number"] ?? .null })
  case "bytes": return .string(Bytes.format(input["bytes"]?.number ?? 0))
  case "details":
    let state = ThreadDetailsState(input["projection"] ?? .null)
    return [
      "steps": .array(state.steps.map { .string("\($0.id):\($0.status)") }),
      "context": state.context.map { ["used": .number($0.used), "max": time($0.max), "percent": time($0.percent)] } ?? .null,
      "stop": state.stop.map {
        ["runId": .string($0.runId), "unresponsive": .bool($0.unresponsive), "background": .bool($0.background)]
      } ?? .null,
      "mergeRunId": state.mergeRunId.map(JSON.string) ?? .null,
    ]
  case "pressure":
    guard let pressure = HostPressure(input["pressure"]) else { return .null }
    let now = Date(timeIntervalSince1970: (input["now"]?.number ?? 0) / 1000)
    let shown = pressure.shown(environmentId: "env", dismissals: [], now: now)
    return .array([HostPressure.Hide.untilClear, .hour, .tomorrow].map { hide in
      let hidden = pressure.hiding(shown, environmentId: "env", hide, dismissals: [], now: now)
      return [
        "until": .array(hidden.map { time($0.until) }), "since": .array(hidden.map { time($0.since) }),
        "kinds": .array(shown.map { .string($0.rawValue) }),
        "after": .array(pressure.shown(environmentId: "env", dismissals: hidden, now: now).map { .string($0.rawValue) }),
        "later": .array(
          pressure.shown(environmentId: "env", dismissals: hidden, now: now.addingTimeInterval(7200)).map {
            .string($0.rawValue)
          }),
      ]
    })
  case "storage":
    let resources = HostResources(input["snapshot"] ?? .null)
    return [
      "primary": resources.storage.map { .number(Double($0.percent)) } ?? .null,
      "combined": resources.combined.map { .number(Double($0.percent)) } ?? .null,
      "disks": .array(resources.disks.map { .string("\($0.name):\($0.usage.percent)") }),
    ]
  default: return .null
  }
}
