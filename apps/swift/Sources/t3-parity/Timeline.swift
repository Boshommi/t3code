import Foundation
import T3Core

/// One `harness/check-timeline.ts` case: `kind` names the function, `input` holds its arguments.
func timelineAnswer(_ test: JSON) -> JSON {
  let input = test["input"] ?? .null
  switch test["kind"]?.string {
  case "answers":
    let questions = (input["questions"]?.array ?? []).compactMap(UserInputQuestion.init)
    var drafts: [String: UserInputQuestion.Draft] = [:]
    for (id, draft) in input["drafts"]?.object ?? [:] {
      drafts[id] = UserInputQuestion.Draft(
        selected: draft["selectedOptionValues"]?.array?.compactMap(\.string) ?? [], custom: draft["customAnswer"]?.string)
    }
    return UserInputQuestion.answers(questions, drafts).map(JSON.object) ?? .null
  case "approval":
    let parts = ApprovalText.parts(input["text"]?.string ?? "")
    let json = { (parts: [ApprovalText.Part]) in
      JSON.array(parts.map { ["text": .string($0.text), "named": .bool($0.named)] })
    }
    return ["head": json(parts.head), "hidden": .number(Double(parts.hidden)), "tail": json(parts.tail)]
  case "failure":
    let failure = TimelineNotice.failure(input) { _ in nil }
    return ["title": .string(failure.title), "message": .string(failure.message)]
  case "work":
    let entries = (input["items"]?.array ?? []).map { WorkEntry($0, cwd: nil) }
    return [
      "icons": .array(entries.map { .string($0.icon) }), "summary": .string(WorkEntry.summary(entries)),
      "summaryIcon": .string(WorkEntry.summaryIcon(entries)),
    ]
  case "secret":
    return .bool(AnswerSecretSource.isReference(input["text"]?.string ?? ""))
  case "threadLink":
    return .string(ThreadLink.url(environmentId: input["environmentId"]?.string ?? "", threadId: input["threadId"]?.string ?? ""))
  case "tokens":
    return .string(TimelineNotice.tokens(input["value"]?.number ?? 0))
  case "references":
    return .array(
      ContextReference.parts(of: input["text"]?.string ?? "").compactMap { part in
        switch part {
        case .text: nil
        case .reference(let reference): ["kind": .string(reference.kind), "id": .string(reference.id), "label": .string(reference.label)]
        }
      })
  default: return .null
  }
}
