import Foundation
import T3Core

/// `T3_TIMELINE_SAMPLES=1` ends every open thread with one of each row a server can send but
/// that is hard to provoke, for screenshots. `T3_TIMELINE_SAMPLES=secret_request,error` picks
/// types. They exist only on screen: answering one reaches the server, which refuses it.
enum TimelineSamples {
  static func add(to projection: inout JSON) {
    guard let wanted = Debug.environment["T3_TIMELINE_SAMPLES"], !wanted.isEmpty else { return }
    let types = Set(wanted.split(separator: ",").map(String.init))
    let thread = projection["thread"]?.id ?? ""
    let samples = items.filter { types.contains("1") || types.contains($0["type"]?.string ?? "") }.enumerated().map { index, item in
      item.setting("id", .string("sample-\(index)")).setting("threadId", .string(thread))
        .setting("updatedAt", "2026-01-01T00:00:00.000Z")
    }
    func append(_ key: String, _ values: [JSON]) {
      projection = projection.setting(key, .array((projection[key]?.array ?? []) + values))
    }
    append("visibleTurnItems", samples.map { ["visibility": "local", "item": $0] })
    append("turnItems", samples)
    append(
      "runtimeRequests",
      samples.compactMap { item in
        item["requestId"].map { ["id": $0, "status": "pending", "responseCapability": ["type": item["sampleResponse"] ?? "live"]] }
      })
  }

  private static let items: [JSON] = [
    [
      "type": "user_message", "status": "completed", "text": "Look at this [app.ts](t3-context://v1/review-comment/c1) and `src`.",
      "messageId": "sample-user", "inputIntent": "turn_start", "createdBy": "user", "freshContext": true,
      "context": [
        "records": [
          [
            "contextId": "c1", "kind": "review-comment", "label": "app.ts", "sectionId": "file:src/app.ts", "text": "",
            "filePath": "src/app.ts", "rangeLabel": "L12 to L14", "diff": "const port = 3000;\nserver.listen(port);\nlog(port);",
          ]
        ]
      ],
      "modelSwitch": [
        "from": ["instanceId": "codex", "model": "gpt-5.5", "options": [["id": "reasoningEffort", "value": "medium"]]],
        "to": ["instanceId": "codex", "model": "gpt-5.5", "options": [["id": "reasoningEffort", "value": "high"]]],
      ],
    ],
    [
      "type": "user_message", "status": "completed", "text": "", "messageId": "sample-files", "createdBy": "user",
      "attachments": [
        ["id": "a", "type": "file", "name": "notes.pdf", "mimeType": "application/pdf", "sizeBytes": 48213],
        [
          "id": "b", "type": "file", "name": "paste.txt", "mimeType": "text/plain", "sizeBytes": 5120,
          "source": ["_tag": "pasted-text"],
        ],
      ],
    ],
    [
      "type": "user_message", "status": "completed", "text": "Check the nightly build.\n\nReport anything red.",
      "messageId": "sample-automation", "createdBy": "user", "scheduledTaskId": "task",
    ],
    [
      "type": "user_message", "status": "pending", "text": "The migration is done.", "messageId": "sample-agent",
      "createdBy": "agent", "senderThreadId": "other", "inputIntent": "steer",
    ],
    [
      "type": "notification", "status": "completed", "outcome": "completed", "summary": "Command finished: vp run build",
      "detail": "Built in 41s.", "source": ["kind": "command"],
    ],
    ["type": "thread_created", "status": "completed", "title": "Fix the flaky login test", "targetThreadId": "other"],
    ["type": "system_notice", "status": "completed", "level": "info", "message": "The session continues with a new provider process."],
    ["type": "system_notice", "status": "completed", "message": "The agent's rules file is too long, so its end was left out."],
    [
      "type": "system_notice", "status": "completed", "message": "linear needs a sign-in.", "providerThreadId": "sample",
      "mcpSignIn": ["server": "linear"],
    ],
    [
      "type": "system_notice", "status": "completed", "message": "Sign in to sentry.", "providerThreadId": "sample",
      "mcpSignIn": ["server": "sentry", "requested": true],
    ],
    ["type": "error", "status": "failed", "failure": ["class": "usage_limit", "message": "", "resetAt": "2030-01-01T09:00:00.000Z"]],
    [
      "type": "error", "status": "running", "failure": ["class": "transport", "message": "Connection reset."],
      "retry": ["attempt": 2, "maxAttempts": 5, "retryDelayMs": 4000],
    ],
    ["type": "compaction", "status": "completed", "beforeTokenCount": 182_000, "afterTokenCount": 21_400],
    ["type": "file_search", "status": "completed", "pattern": "**/*.swift"],
    ["type": "newer_than_this_app", "status": "completed", "message": "Something this version does not know."],
    [
      "type": "approval_request", "status": "waiting", "requestId": "sample-approval", "requestKind": "command",
      "prompt": "rm -rf \"$BUILD\u{200B}DIR\"", "reason": "The path comes from a variable.", "fullAccessOverride": "provider_check",
    ],
    [
      "type": "user_input_request", "status": "waiting", "requestId": "sample-question", "sampleResponse": "message",
      "questions": [
        [
          "id": "q1", "header": "Storage", "question": "Where should the cache live?",
          "options": [["label": "On disk", "description": "Survives a restart"], ["label": "In memory", "description": "Faster"]],
        ],
        [
          "id": "q2", "header": "Checks", "question": "Which checks should run?", "multiSelect": true,
          "options": [["label": "Types"], ["label": "Tests"], ["label": "Lint"]],
        ],
      ],
    ],
    [
      "type": "secret_request", "status": "waiting", "secretStatus": "pending", "label": "Stripe test key",
      "reason": "Needed to run the checkout tests. Create one at https://dashboard.stripe.com/test/apikeys.",
    ],
    [
      "type": "secret_request", "status": "waiting", "secretStatus": "pending", "label": "Staging account", "delivery": "file",
      "reason": "The end-to-end tests sign in with it.",
      "fields": [
        ["name": "email", "label": "Email", "secret": false, "placeholder": "you@example.com"], ["name": "password", "label": "Password"],
        ["name": "otp", "label": "One-time code", "optional": true],
      ],
    ],
    ["type": "secret_request", "status": "completed", "secretStatus": "saved", "label": "Deploy token", "reason": ""],
    ["type": "link_request", "status": "waiting", "linkStatus": "pending", "label": "build-box", "reason": "The GPU tests only run there."],
    ["type": "handoff_request", "status": "completed", "handoffStatus": "accepted", "acceptedLabel": "studio"],
    [
      "type": "feedback_request", "status": "waiting", "feedbackStatus": "pending",
      "preview": [
        "kind": "wrong_docs", "subject": "schedule_task", "expected": "A cron field", "actual": "Only intervals",
        "workaround": "Used an interval", "trace": ["turns": 1, "entries": [["turn": 1, "type": "tool", "tool": "Bash", "outcome": "ok", "durationMs": 1800]]],
      ],
      "conversationTrace": ["turns": 1, "entries": [["turn": 1, "type": "user", "length": 12, "text": "Run nightly."]]],
    ],
  ]
}
