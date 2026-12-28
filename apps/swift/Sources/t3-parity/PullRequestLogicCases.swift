import Foundation
import T3Core

private func optional(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
private func strings(_ values: [String]) -> JSON { .array(values.map(JSON.string)) }

/// One `harness/check-pull-request-logic.ts` case, answered in the shape the TypeScript side builds.
func pullRequestLogicCase(_ input: JSON) -> JSON {
  switch input["kind"]?.string {
  case "query":
    let (text, filters) = PullRequestQuery.parse(input["raw"]?.string ?? "")
    return ["text": .string(text), "filters": filters.payload ?? [:], "conflict": .bool(filters.authorConflict)]
  case "trigger":
    let text = input["text"]?.string ?? ""
    guard
      let trigger = PullRequestTrigger.detect(
        text, cursor: input["cursor"]?.int ?? 0, sigils: Set((input["sigils"]?.array ?? []).compactMap(\.string)))
    else { return .null }
    let inserted = trigger.inserting("@octo", into: text)
    return [
      "sigil": .string(trigger.sigil), "query": .string(trigger.query), "start": .number(Double(trigger.range.location)),
      "end": .number(Double(NSMaxRange(trigger.range))), "text": .string(inserted.text), "cursor": .number(Double(inserted.cursor)),
    ]
  case "detail":
    let detail = input["detail"] ?? .null
    let checks = detail["checks"]?.array ?? []
    return [
      "can": strings(PullRequestRules.actions.filter { PullRequestRules.can($0, detail) }.sorted()),
      "primary": optional(PullRequestRules.primaryControl(detail, stackOwnsMerge: input["stackOwnsMerge"]?.bool == true)),
      "checks": .string(PullRequestRules.describe(checks)), "checksState": optional(PullRequestRules.checksState(checks)),
    ]
  case "reviewers":
    let activity = input["activity"] ?? .null
    return [
      "entries": .array(PullRequestRules.reviewers(activity).map {
        ["login": optional($0.login), "state": .string($0.state), "outdated": .bool($0.outdated)]
      }),
      "viewer": optional(PullRequestRules.viewerReview(input["detail"] ?? .null, activity)),
    ]
  case "stack":
    guard let stack = PullRequestStack(input["stack"] ?? .null) else { return .null }
    let scope = stack.mergeScope(input["number"]?.int ?? 0)
    return [
      "layers": .array(scope.layers.map { .number(Double($0.number)) }),
      "heads": .array(scope.heads.map { ["number": .number(Double($0.number)), "headSha": .string($0.sha)] }),
      "blocker": optional(scope.blocker),
    ]
  case "reaction": return .string(PullRequestRules.reactionTooltip(input["reaction"] ?? .null))
  case "sort":
    let groups = PullRequestRows.groups(input["entries"]?.array ?? [], viewers: input["viewers"], involvement: "all")
    return .array(
      PullRequestRows.sorted(groups, by: input["sort"]?.string ?? "", searching: false).map { group in
        ["key": .string(group.id), "numbers": .array(group.entries.map { $0["number"] ?? .null })]
      })
  case "link-turn":
    guard let turn = DiffLink.latestTurn(changing: input["path"]?.string ?? "", in: input["checkpoints"]?.array ?? []) else { return .null }
    return ["id": .string(turn.checkpointId), "path": .string(turn.path)]
  case "link-path": return optional(DiffLink.path(input["href"]?.string ?? "", cwd: "/repo"))
  case "anchor":
    let file = ReviewDiffFile.parse(input["patch"]?.string ?? "").first
    return .array(
      (input["pairs"]?.array ?? []).map { pair in
        let ends = (pair.array ?? []).compactMap(\.int)
        guard let anchor = file?.anchor(from: ends[0], to: ends[1], ranged: input["ranged"]?.bool == true) else { return .null }
        var result: [String: JSON] = ["position": anchor.position.payload]
        if let start = anchor.start { result["startPosition"] = start.payload }
        return .object(result)
      })
  case "patch":
    return .array(
      ReviewDiffFile.parse(input["patch"]?.string ?? "").map { file in
        [
          "path": .string(file.path), "oldPath": optional(file.oldPath), "additions": .number(Double(file.additions)),
          "deletions": .number(Double(file.deletions)), "id": optional(file.newObjectId),
          "rows": .array(
            file.rows.filter { $0.kind == .added || $0.kind == .removed || $0.kind == .context }.map {
              [
                "old": $0.old.map { .number(Double($0)) } ?? .null, "new": $0.new.map { .number(Double($0)) } ?? .null,
                "text": .string($0.text),
              ]
            }),
        ]
      })
  default: return .null
  }
}
