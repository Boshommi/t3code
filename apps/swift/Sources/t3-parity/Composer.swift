import Foundation
import T3Core

/// `t3-parity composer cases.json`: the composer ports' answers for the
/// harness's inputs, which harness/check-composer.ts compares with the TS ones.
func composerResults(_ input: JSON) -> JSON {
  func text(_ key: String) -> [String] { (input[key]?.array ?? []).compactMap(\.string) }
  func optional(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
  func command(_ text: String) -> JSON {
    switch ComposerCommand.parse(text) {
    case .clear: ["type": "clear"]
    case .fork: ["type": "fork"]
    case .side(let prompt): ["type": "side", "prompt": .string(prompt)]
    case .shell(let command): ["type": "shell", "command": .string(command)]
    case nil: .null
    }
  }
  func alert(_ item: JSON) -> JSON {
    let now = Date(timeIntervalSince1970: (item["now"]?.number ?? 0) / 1000)
    switch QuotaAlert(item["limits"], now: now) {
    case .low(let remaining): return ["level": "low", "remaining": .number(Double(remaining))]
    case .empty(let backAt): return ["level": "empty", "backAt": backAt.map { .number($0.timeIntervalSince1970 * 1000) } ?? .null]
    case nil: return .null
    }
  }
  return [
    "commands": .array(text("commands").map(command)),
    "paths": .array(text("paths").map { .string(ComposerReferences.fileLink($0)) }),
    "threads": .array((input["threads"]?.array ?? []).map { item in
      let made = ComposerReferences.thread(
        environmentId: "env", threadId: item["id"]?.string ?? "", title: item["title"]?.string ?? "")
      return ["link": .string(made.link), "record": made.record]
    }),
    "secrets": .array(text("secrets").map { paste in
      guard let found = PastedSecret.detectAll(paste) else { return .null }
      return [
        "secrets": .array(found.secrets.map { ["value": .string($0.value), "name": .string($0.name), "text": .string($0.text)] }),
        "text": .string(found.rest),
      ]
    }),
    "names": .array((input["names"]?.array ?? []).map { item in
      .string(ModelNames.short(item["name"]?.string ?? "", driver: item["driver"]?.string ?? ""))
    }),
    "quotas": .array((input["quotas"]?.array ?? []).map(alert)),
  ]
}
