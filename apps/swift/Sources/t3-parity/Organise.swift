import Foundation
import T3Core

/// Inputs and results for harness/check-organise.ts.
enum Organise {
  static let payloads: JSON = [
    [
      "method": "threads.moveWorkspace",
      "payload": ThreadOrganise.moveWorkspace(threadId: "thread-1", to: .project("project-2")),
    ],
    ["method": "threads.moveWorkspace", "payload": ThreadOrganise.moveWorkspace(threadId: "thread-1", to: .scratch)],
    ["method": "projects.createFromThread", "payload": ThreadOrganise.createProject(fromThread: "thread-1")],
    ["method": "projects.mutate", "payload": mutation(ThreadOrganise.setProject("project-1", pinned: true))],
    ["method": "projects.mutate", "payload": mutation(ThreadOrganise.setProject("project-1", archived: false))],
    ["method": "projects.ensureScratch", "payload": [:]],
    ["method": "server.updateSettings", "payload": SettingsPatch.set("hideTaggedThreads", true)],
    ["method": "orchestration.searchThreads", "payload": ["query": "\"fix the sidebar\" crash", "limit": 30]],
  ]

  private static func mutation(_ fields: [String: JSON]) -> JSON {
    .object(fields.merging(["commandId": "command-1"]) { first, _ in first })
  }

  private static func presets(_ settings: JSON, now: Date, calendar: Calendar) -> JSON {
    .array(SnoozePreset.all(settings, now: now, calendar: calendar, time: { _ in "" }).map { preset -> JSON in
      [
        "id": .string(preset.id), "label": .string(preset.label),
        "until": .number((preset.until.timeIntervalSince1970 * 1000).rounded(.down)),
      ]
    })
  }

  private static func layout(_ stored: JSON) -> JSON {
    guard let layout = SidebarRowLayout(stored: stored) else { return .null }
    let line = { (tokens: [SidebarRowLayout.Token]) -> JSON in
      .array(tokens.map { token in .string(token.item.rawValue + (token.form.map { ":" + $0 } ?? "")) })
    }
    return [
      "top": line(layout.top), "middle": line(layout.middle), "bottom": line(layout.bottom), "hidden": line(layout.hidden),
      "keep": .bool(layout.keepsLines),
    ]
  }

  private static func status(_ thread: JSON, now: Date) -> JSON {
    [
      "status": .string(Sidebar.status(thread)), "unread": .bool(Sidebar.isUnread(thread)),
      "woke": .bool(Sidebar.woke(thread, now: now)), "canSnooze": .bool(Sidebar.canSnooze(thread, now: now)),
    ]
  }

  static func results(_ input: JSON) -> JSON {
    let now = Date(timeIntervalSince1970: (input["now"]?.number ?? 0) / 1000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let threads = input["threads"]?.array ?? []
    let snapshot: JSON = ["projects": input["projects"] ?? [], "threads": .array(threads)]
    var options = SidebarOptions()
    options.groupedEnvironments = ["env"]
    options.environmentIds = ["env": "env"]
    let shelves = Sidebar.shelves(
      environments: [("env", snapshot)], groupingMode: "separate", preferredEnvironment: nil, now: now, workingShelf: false,
      options: options)
    let ids = { (list: [SidebarThread]) in JSON.array(list.map { .string($0.id ?? "") }) }
    options.hiddenTags = ["env": ["private"]]
    return [
      "snooze": .array((input["snoozeSettings"]?.array ?? []).map { presets($0, now: now, calendar: calendar) }),
      "wakeLabels": .array((input["wakes"]?.array ?? []).map { .string(SnoozePreset.wakeLabel($0.number, now: now)) }),
      "layouts": .array((input["layouts"]?.array ?? []).map(layout)),
      "statuses": .object(Dictionary(uniqueKeysWithValues: threads.map { ($0.id ?? "", status($0, now: now)) })),
      "pinned": .array(shelves.flatMap(\.pinned).map { .string($0.id ?? "") }),
      "active": ids(shelves.flatMap(\.active)), "snoozed": ids(shelves.flatMap(\.snoozed)),
      "settled": ids(shelves.flatMap(\.settled)),
      "joinable": .array(ThreadGroups.joinable(threads).map(\.json)),
      "hidden": .array(ThreadVisibility.hidden([("env", snapshot)], options: options).sorted().map(JSON.string)),
      "groupNames": .array((input["groupNames"]?.array ?? []).map { ThreadGroups.name($0.string ?? "").map(JSON.string) ?? .null }),
      "links": .array((input["links"]?.array ?? []).map {
        .string(ThreadOrganise.link(environmentId: $0["environmentId"]?.string ?? "", threadId: $0["threadId"]?.string ?? ""))
      }),
      "recent": .array((input["recent"]?.array ?? []).map { test in
        let list = RecentThreads.list(
          visits: test["visits"]?.array?.compactMap(\.string) ?? [],
          fill: test["fill"]?.array?.map { ($0["key"]?.string ?? "", $0["recentUse"]?.number ?? 0) } ?? [])
        let backwards = test["backwards"]?.bool == true
        var open = RecentThreads(
          order: list.order, ownCount: list.ownCount, covered: test["covered"]?.bool == true, backwards: backwards)
        let tap = open?.choice()
        for _ in 0..<(test["tabs"]?.int ?? 0) { open?.tab(backwards: backwards) }
        return [
          "order": .array(list.order.map(JSON.string)), "tap": tap.map(JSON.string) ?? .null,
          "tabbed": open?.choice().map(JSON.string) ?? .null,
        ]
      }),
    ]
  }
}
