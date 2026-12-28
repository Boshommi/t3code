import Foundation
import T3Core

/// One harness/check-thread-actions.ts case.
func threadActionCase(_ input: JSON) -> JSON {
  let text = { (key: String) in input[key]?.string ?? "" }
  let optional = { (value: String?) in value.map(JSON.string) ?? .null }
  let scripts = { (key: String) in (input[key]?.array ?? []).compactMap(ProjectScript.init) }
  let status = input["status"].flatMap { $0.isNull ? nil : GitStatus($0) }
  switch text("kind") {
  case "git":
    let busy = input["busy"]?.bool == true
    let quick = GitActionLogic.quick(status, busy: busy)
    let changes = status?.changes
    return [
      "quick": .array([.string(quick.label), .string(quick.kind.rawValue), optional(quick.action), optional(quick.hint)]),
      "menu": .array(GitActionLogic.menu(status, busy: busy).map { .array([.string($0.label), optional($0.reason)]) }),
      "changes": changes.map { .array([.number(Double($0.insertions)), .number(Double($0.deletions)), optional($0.baseRef)]) } ?? .null,
    ]
  case "copy":
    let commits = input["commits"]?.bool == true
    let copy = GitActionLogic.defaultBranchCopy(text("action"), branch: text("branch"), commits: commits, provider: input["provider"]?.string)
    return [
      "copy": .array([.string(copy.title), .string(copy.description), .string(copy.proceed)]),
      "blocked": optional(GitActionLogic.featureBranchBlocked(text("action"), branch: text("branch"), dirty: input["dirty"]?.bool == true)),
    ]
  case "target":
    let target = BranchTarget(
      root: text("root"), worktree: input["worktree"]?.string, isDefault: input["isDefault"]?.bool == true,
      refWorktree: input["refWorktree"]?.string)
    return .array([.string(target.cwd), optional(target.worktree), .bool(target.reuses)])
  case "scripts":
    let list = ProjectScripts.resolve(settings: input["settings"] ?? .null, projectId: "p", project: ["scripts": input["own"] ?? .null])
    return [
      "ids": .array(list.map { .string($0.id) }), "primary": optional(ProjectScripts.primary(list)?.id),
      "labels": .array(list.map { .string($0.menuLabel) }), "input": .array(list.map { .string($0.terminalInput) }),
      "json": .array(list.map(\.json)),
    ]
  case "scriptId":
    return .string(ProjectScripts.nextId(text("name"), taken: Set((input["taken"]?.array ?? []).compactMap(\.string))))
  case "prompts":
    let detail = input["detail"] ?? .null
    let here = input["here"]?.bool == true
    return .array([
      .string(PullRequestRules.resolveConflictsPrompt(detail, inThisThread: here)),
      .string(PullRequestRules.fixChecksPrompt(detail, inThisThread: here)),
    ])
  default: return .null
  }
}
