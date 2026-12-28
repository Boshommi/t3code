// Checks the sidebar's thread organisation (groups, snooze, tags, row layout, recent threads)
// against the TypeScript it was ported from, and decodes its RPC inputs.
//
//   node harness/check-organise.ts
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as Schema from "effect/Schema";
import { WsRpcGroup } from "@t3tools/contracts/rpc";
import { OrchestrationV2ThreadShell } from "@t3tools/contracts/orchestrationV2";
import { runParity } from "./parity.ts";
import { presentThreadShell } from "@t3tools/client-runtime/state/models";

const source = (path: string): Promise<any> =>
  import(new URL(`../../../${path}`, import.meta.url).href);
// Labels go through gt-i18n, which throws until it is initialized.
await source("packages/shared/src/testing/i18n.ts");
const { hiddenThreadKeys } = await source("packages/client-runtime/src/state/threadTagFilter.ts");
const groups = await source("packages/client-runtime/src/state/threadGroups.ts");
const settled = await source("packages/client-runtime/src/state/threadSettled.ts");
const statuses = await source("packages/client-runtime/src/state/threadStatus.ts");
const list = await source("packages/client-runtime/src/state/threadList.ts");
const layouts = await source("packages/client-runtime/src/threadRowLayout.ts");
const links = await source("packages/shared/src/threadLinks.ts");
const recents = await source("apps/web/src/components/recentThreads/recentThreadVisits.logic.ts");
const switcher = await source(
  "apps/web/src/components/recentThreads/recentThreadSwitcher.logic.ts",
);

const swift = runParity;

let failures = 0;
const check = (name: string, actual: unknown, expected: unknown) => {
  const [a, b] = [actual, expected].map((value) => JSON.stringify(sorted(value)));
  if (a === b) return;
  failures += 1;
  console.log(`FAIL ${name}\n  swift ${a}\n  ts    ${b}`);
};
const sorted = (value: unknown): unknown =>
  Array.isArray(value)
    ? value.map(sorted)
    : value !== null && typeof value === "object"
      ? Object.fromEntries(
          Object.entries(value)
            .sort(([a], [b]) => (a < b ? -1 : 1))
            .map(([key, item]) => [key, sorted(item)]),
        )
      : value;

const payloads = swift("organise-payloads");
for (const { method, payload } of payloads) {
  try {
    const rpc = WsRpcGroup.requests.get(method);
    if (rpc === undefined) throw new Error("unknown RPC method");
    Schema.decodeUnknownSync(Schema.toCodecJson(rpc.payloadSchema as never), {
      onExcessProperty: "error",
    })(payload);
  } catch (error: any) {
    failures += 1;
    console.log(`FAIL ${method}: ${String(error.message).split("\n").slice(0, 3).join(" ")}`);
  }
}

// A Wednesday noon, local time, so day-based presets are checked in this machine's zone.
const now = new Date(2026, 11, 23, 12, 0, 20).getTime();
const at = (minutes: number) => new Date(now + minutes * 60_000).toISOString();
const base = {
  createdBy: "user",
  creationSource: "web",
  projectId: "p1",
  title: "Thread",
  providerInstanceId: "codex",
  modelSelection: { instanceId: "codex", model: "gpt" },
  runtimeMode: "full-access",
  interactionMode: "default",
  branch: null,
  worktreePath: null,
  lineage: { parentThreadId: null, relationshipToParent: null, rootThreadId: "t" },
  forkedFrom: null,
  activeProviderThreadId: null,
  latestRunId: null,
  activeRunId: null,
  status: "idle",
  latestVisibleMessage: null,
  latestUserMessageAt: null,
  hasActionableProposedPlan: false,
  pendingRuntimeRequest: null,
  itemCount: 0,
  visibleItemCount: 0,
  createdAt: at(-5000),
  updatedAt: at(-4000),
  archivedAt: null,
  deletedAt: null,
  settledOverride: null,
  settledAt: null,
  snoozedUntil: null,
  snoozedAt: null,
  lastVisitedAt: at(-100),
};
const group = (id: string, icon?: unknown) => ({
  id,
  name: `Group ${id}`,
  ...(icon ? { icon } : {}),
});
const icon = { kind: "lucide", name: "rocket", color: "blue" };
const done = (minutes: number) => ({ latestRunId: "r", latestRunCompletedAt: at(minutes) });
const question = (minutes: number) => ({
  pendingRuntimeRequest: { id: "q", kind: "user_input", createdAt: at(minutes) },
});
const lineage = (parentThreadId: string, extra: object) => ({
  lineage: { ...base.lineage, parentThreadId, ...extra },
});
const raw: Array<Record<string, unknown>> = [
  { id: "plain" },
  { id: "g1-a", group: group("g1"), createdAt: at(-4900) },
  { id: "g1-b", group: group("g1", icon), createdAt: at(-900) },
  { id: "g2-pinned", group: group("g2"), pinnedAt: at(-50) },
  { id: "g2-active", group: group("g2"), createdAt: at(-800) },
  { id: "g2-settled", group: group("g2"), settledOverride: "settled", settledAt: at(-30) },
  { id: "g3-settled", group: group("g3"), settledOverride: "settled", settledAt: at(-10) },
  { id: "pinned", pinnedAt: at(-60) },
  { id: "snoozed", snoozedUntil: at(90), snoozedAt: at(-10) },
  { id: "snoozed-group", snoozedUntil: at(600), snoozedAt: at(-10), group: group("g1") },
  { id: "forever", snoozedUntil: "9999-12-31T23:59:59.000Z", snoozedAt: at(-10) },
  { id: "woke", snoozedUntil: at(-20), snoozedAt: at(-200) },
  { id: "woke-seen", snoozedUntil: at(-200), snoozedAt: at(-300) },
  { id: "old-question", snoozedUntil: at(90), snoozedAt: at(-10), ...question(-30) },
  { id: "new-question", snoozedUntil: at(90), snoozedAt: at(-10), ...question(-5) },
  { id: "unread", ...done(-20) },
  { id: "read", ...done(-200) },
  { id: "interrupted", ...done(-20), status: "interrupted" },
  { id: "failed-unseen", ...done(-20), status: "failed" },
  { id: "failed-seen", ...done(-200), status: "failed" },
  { id: "denied", ...done(-20), latestRunPermissionDenied: true },
  { id: "guest", pendingGuestMessageCount: 2 },
  { id: "just-sent", latestUserMessageAt: at(-1) },
  { id: "running", latestRunId: "r", activeRunId: "r", status: "running" },
  { id: "tagged", tags: ["private"] },
  { id: "tagged-child", ...lineage("tagged", { relationshipToParent: "subagent" }) },
  { id: "side", ...lineage("plain", { relationshipToParent: "fork", sideChat: true }) },
];
const threads = raw.map((thread) => ({ ...base, ...thread }));
const decode = Schema.decodeUnknownSync(Schema.toCodecJson(OrchestrationV2ThreadShell as never));
const shells: any[] = threads.map((thread) => {
  try {
    return decode(thread);
  } catch (error: any) {
    throw new Error(`fixture ${(thread as any).id}: ${error.message}`, { cause: error });
  }
});

const snoozeSettings = [
  [
    { kind: "after", minutes: 60 },
    { kind: "after", minutes: 180 },
    { kind: "at", day: "today", time: "18:00" },
    { kind: "at", day: "tomorrow", time: "09:00" },
    { kind: "at", day: "monday", time: "09:00" },
  ],
  [
    { kind: "at", day: "wednesday", time: "08:15" },
    { kind: "at", day: "today", time: "09:00" },
    { kind: "at", day: "friday", time: "13:00" },
    { kind: "after", minutes: 90 },
    { kind: "after", minutes: 2880 },
    { kind: "at", day: "today", time: "13:30" },
  ],
  [],
];
const wakes = [30, 61, 1500, -5].map((minutes) => now + minutes * 60_000).concat(253402300799000);
const rowLayouts = [
  {},
  { top: ["title:wrap", "time"], hidden: ["title", "issues"], keep: ["middle"] },
  {
    top: ["spacer", "projectIcon", "spacer", "nope"],
    bottom: ["branch:compact", "environment:odd", "title"],
  },
];
const recent = [
  {
    visits: ["a", "gone", "b"],
    fill: [
      ["c", 5],
      ["b", 1],
      ["d", 9],
      ["a", 2],
    ],
    covered: false,
    tabs: 1,
  },
  {
    visits: ["a", "b", "c"],
    fill: [
      ["a", 1],
      ["b", 2],
      ["c", 3],
    ],
    backwards: true,
    covered: false,
    tabs: 2,
  },
  {
    visits: [],
    fill: [
      ["a", 1],
      ["b", 2],
    ],
    covered: true,
    tabs: 0,
  },
  { visits: ["a"], fill: [["a", 1]], covered: false, tabs: 0 },
].map((test) => ({ ...test, fill: test.fill.map(([key, recentUse]) => ({ key, recentUse })) }));
const groupNames = ["  Release\n 1 ", "", "x".repeat(90), "\t"];
const threadLinks = [
  { environmentId: "env_1", threadId: "a-b.c" },
  { environmentId: "env 1", threadId: "th/é" },
];

const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-organise-")),
  "in.json",
);
NodeFS.writeFileSync(
  file,
  JSON.stringify({
    now,
    threads,
    projects: [
      { id: "p1", title: "P", workspaceRoot: "/p", createdAt: at(-9000), updatedAt: at(-9000) },
    ],
    snoozeSettings,
    wakes,
    layouts: rowLayouts,
    recent,
    groupNames,
    links: threadLinks,
  }),
);
const actual = swift("organise", file);
NodeFS.rmSync(NodePath.dirname(file), { recursive: true });

const nowDate = new Date(now);
const nowIso = nowDate.toISOString();
check(
  "snooze presets",
  actual.snooze,
  snoozeSettings.map((presets) =>
    settled.resolveSnoozePresets(nowDate, { presets, formatTime: () => "" }).map((preset: any) => ({
      id: preset.id,
      label: preset.label,
      until: Date.parse(preset.snoozedUntil),
    })),
  ),
);
check(
  "wake labels",
  actual.wakeLabels,
  wakes.map((wake) => settled.snoozeWakeLabel(new Date(wake).toISOString(), { now: nowIso })),
);
check(
  "row layouts",
  actual.layouts,
  rowLayouts.map((stored) => {
    if (Object.keys(stored).length === 0) return null;
    const layout = layouts.resolveSidebarRowLayout(stored);
    const line = (tokens: any[]) => tokens.map((t) => (t.form ? `${t.id}:${t.form}` : t.id));
    return {
      top: line(layout.top),
      middle: line(layout.middle),
      bottom: line(layout.bottom),
      hidden: line(layout.hidden),
      keep: layout.keepLines.length > 0,
    };
  }),
);
const presented = shells.map((shell) => {
  const thread: any = presentThreadShell("env" as never, shell);
  return thread;
});
check(
  "statuses",
  actual.statuses,
  Object.fromEntries(
    presented.map((thread) => [
      thread.id,
      {
        status: statuses.resolveThreadListRowStatus(thread),
        unread: statuses.hasUnseenCompletion(thread),
        woke: list.resolveThreadListWokeAt(thread, { now: nowIso }) !== null,
        canSnooze: settled.canSnooze(thread, { now: nowIso }),
      },
    ]),
  ),
);
const partition = list.partitionThreadList({ threads: presented, now: nowIso });
const ids = (rows: any[]) => rows.map((thread) => thread.id);
check("pinned", actual.pinned, ids(partition.pinnedThreads));
check("active", actual.active, ids(partition.activeThreads));
check("snoozed", actual.snoozed, ids(partition.snoozedThreads));
check("settled", actual.settled, ids(groups.adjacentGroupMembers(partition.settledThreads)));
check("joinable groups", actual.joinable, groups.createListedThreadGroupsCache()(presented));
check(
  "hidden threads",
  actual.hidden,
  [...hiddenThreadKeys([{ environmentId: "env", threads: shells, hiddenTags: ["private"] }])]
    .map((key: any) => `env|${key.slice(4)}`)
    .sort(),
);
check("group names", actual.groupNames, groupNames.map(groups.threadGroupName));
check(
  "links",
  actual.links,
  threadLinks.map((link) => links.hostedThreadLink(link)),
);
check(
  "recent threads",
  actual.recent,
  recent.map(({ visits, fill, covered, backwards = false, tabs }: any) => {
    const { keys, ownCount } = recents.recentThreadList(
      visits,
      new Set(fill.map((item: any) => item.key)),
      fill,
    );
    const options = { backwards, covered, ownCount };
    let { state } = switcher.openSwitcher(keys, options);
    for (let i = 0; i < tabs && state; i += 1)
      state = switcher.updateSwitcher(state, { type: "tab", backwards }).state;
    return {
      order: keys,
      tap: switcher.tapTarget(keys, options),
      tabbed: state ? switcher.updateSwitcher(state, { type: "commit" }).switchTo : null,
    };
  }),
);
console.log(failures === 0 ? "organise: all checks pass" : `organise: ${failures} failures`);
process.exitCode = failures === 0 ? 0 : 1;
