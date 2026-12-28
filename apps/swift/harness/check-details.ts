// Compares the thread details port (T3Core SubagentOverview, PullRequestChains, ThreadDetailsState,
// HostPressure) with the web's own functions over small cases.
import "./gt.ts";
import { runParity } from "./parity.ts";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as DateTime from "effect/DateTime";
import { summarizeHostStorage } from "../../../packages/client-runtime/src/hostStorage.ts";
import {
  hideHostPressure,
  shownHostPressureKinds,
} from "../../../packages/client-runtime/src/hostPressureDismissals.ts";
import {
  deriveLatestContextWindowSnapshot,
  keptProviderTurns,
  latestProviderTurnTokenUsage,
} from "../../../packages/client-runtime/src/state/contextWindow.ts";
import { formatSubagentDisplayTitle } from "../../../packages/client-runtime/src/state/subagentDisplay.ts";
import {
  presentPendingBackgroundWork,
  presentRunStop,
} from "../../../packages/client-runtime/src/state/threadExecution.ts";
import { deriveThreadSubagentsOverview } from "../../../packages/client-runtime/src/state/threadSubagents.ts";
import { resolveLatestMergeBackRun } from "../../../packages/client-runtime/src/state/threadWorkflows.ts";
import {
  pullRequestListLines,
  resolveThreadCurrentPullRequestLink,
  resolveThreadPullRequestChains,
  threadPullRequestKeyOf,
} from "../../../packages/client-runtime/src/threadPullRequests.ts";

const at = (minute: number) => new Date(Date.UTC(2026, 10, 1, 12, minute)).toISOString();
const DATES = new Set(
  "startedAt completedAt updatedAt createdAt requestedAt unresponsiveAt activityRunStartedAt latestRunStartedAt latestRunRequestedAt latestRunCompletedAt".split(
    " ",
  ),
);
/** The reducers' decoded form: wire dates as DateTime, except inside token usage. */
const decoded = (value: any, key = ""): any =>
  Array.isArray(value)
    ? value.map((entry) => decoded(entry))
    : value !== null && typeof value === "object"
      ? key === "tokenUsage"
        ? value
        : Object.fromEntries(Object.entries(value).map(([k, v]) => [k, decoded(v, k)]))
      : typeof value === "string" && DATES.has(key)
        ? DateTime.makeUnsafe(value)
        : value;

const task = (kind: string, description?: string, fields: object = {}) => ({
  taskId: `${kind}-${description}`,
  kind,
  ...(description === undefined ? {} : { description }),
  ...fields,
});
const backgrounds = [
  [task("command", "vp run dev")],
  [task("command")],
  [task("monitor")],
  [task("subagent", "/root/review_api")],
  [task("subagent")],
  [task("background_task")],
  [task("command", "vp test", { awaited: true })],
  [task("monitor", "logs"), task("command", "a"), task("command", "b")],
  [task("command", "a"), task("subagent", "x"), task("monitor", "m")],
];

const agent = (id: string, fields: object = {}) => ({
  id,
  threadId: "main",
  runId: "run-1",
  parentNodeId: "root",
  origin: "app_owned",
  driver: "codex",
  childThreadId: `child-${id}`,
  nativeTaskRef: null,
  prompt: "Do it",
  title: id,
  model: null,
  status: "completed",
  result: null,
  startedAt: at(1),
  completedAt: at(2),
  updatedAt: at(2),
  ...fields,
});
const shell = (id: string, fields: object = {}, lineage: object = {}) => ({
  id,
  title: id,
  creationSource: "web",
  status: "completed",
  activityRunStatus: null,
  forkedFrom: null,
  createdAt: at(0),
  updatedAt: at(2),
  latestRunRequestedAt: at(1),
  latestRunStartedAt: at(1),
  latestRunCompletedAt: at(2),
  lineage: { parentThreadId: "main", relationshipToParent: "subagent", ...lineage },
  ...fields,
});
const native = (id: string, fields: object = {}) =>
  agent(id, { origin: "provider_native", driver: "claudeAgent", childThreadId: null, ...fields });
const strong = { nativeTaskRef: { strength: "strong", nativeId: "n1" } };
const live = { status: "running", completedAt: null };
const runs = [
  { id: "run-1", status: "completed", ordinal: 1, startedAt: at(0) },
  { id: "run-0", status: "rolled_back", ordinal: 0, startedAt: at(0) },
];
const overviews: Array<{ subagents: any[]; shells: any[]; complete?: boolean }> = [
  { subagents: [], shells: [] },
  { subagents: [agent("a"), agent("b", live)], shells: [shell("child-a"), shell("child-b")] },
  // The same child, sent work twice; a queued follow-up does not hide the running task.
  {
    subagents: [
      agent("a", { ...live, childThreadId: "c" }),
      agent("b", { status: "pending", childThreadId: "c", startedAt: at(9), completedAt: null }),
    ],
    shells: [shell("c", { activityRunStatus: "running" })],
  },
  // Rolled back, archived, and a child that ran again after its task ended.
  {
    subagents: [agent("a", { runId: "run-0" }), agent("b")],
    shells: [shell("child-a")],
    complete: true,
  },
  {
    subagents: [agent("a")],
    shells: [shell("child-a", { activityRunStatus: "running", activityRunStartedAt: at(7) })],
  },
  {
    subagents: [agent("a")],
    shells: [
      shell("child-a", {
        latestRunStartedAt: at(5),
        latestRunCompletedAt: at(6),
        status: "failed",
      }),
      shell("deep", { activityRunStatus: "running" }, { parentThreadId: "child-a" }),
      shell("side", {}, { sideChat: true }),
      shell("fork", {}, { relationshipToParent: "fork" }),
      shell("extra", { activityRunStatus: "waiting", updatedAt: at(8) }),
    ],
  },
  // Native agents nest under their launcher and stop only with a strong reference.
  {
    subagents: [
      native("n1", { ...live, ...strong }),
      native("n2", { ...live, parentNodeId: "n1" }),
      native("n3", { updatedAt: at(4), completedAt: at(4) }),
    ],
    shells: [],
  },
  {
    subagents: [
      agent("r1", {
        childThreadId: null,
        remoteChild: { environmentId: "env-2", threadId: "t", label: "Studio" },
        ...live,
      }),
      agent("r2", {
        childThreadId: null,
        remoteChild: { environmentId: "env-2", threadId: "t", label: "Studio" },
      }),
    ],
    shells: [],
  },
  {
    subagents: [
      native("w", {
        ...live,
        ...strong,
        workflow: {
          name: "Audit",
          phases: [],
          agents: [{ index: 0, label: "one", state: "running", childThreadId: "m1" }],
        },
      }),
    ],
    shells: [shell("m1", { activityRunStatus: "running" })],
  },
];

const link = (number: number, fields: any = {}) => ({
  host: "github.com",
  repository: "pingdotgg/t3code",
  number,
  url: `https://github.com/pingdotgg/t3code/pull/${number}`,
  source: "manual",
  linkedAt: at(number),
  stack: null,
  snapshot: {
    state: "open",
    title: `${number}`,
    headBranch: `b${number}`,
    baseBranch: "main",
    updatedAt: at(number),
    ...fields.snapshot,
  },
  ...Object.fromEntries(Object.entries(fields).filter(([key]) => key !== "snapshot")),
});
const merged = { state: "merged", mergedAt: at(1) };
const linkSets = [
  [],
  [link(1), link(2), link(3)],
  [
    link(3, { snapshot: { baseBranch: "b2" } }),
    link(2, { snapshot: { baseBranch: "b1" } }),
    link(1),
    link(9),
  ],
  [link(1, { snapshot: merged }), link(2, { snapshot: merged }), link(5)],
  [link(1, { snapshot: merged }), link(2, { snapshot: merged })],
  [
    link(4, { source: "stack-dismissed" }),
    link(6, { snapshot: { ...merged, baseBranch: "b7" } }),
    link(7),
  ],
  [8, 6, 7].map((number) =>
    link(number, { stack: { id: 1, layers: [{ number: 6 }, { number: 7 }, { number: 8 }] } }),
  ),
];

const usage = (minute: number, usedTokens: number) => ({
  usedTokens,
  maxTokens: 200_000,
  updatedAt: at(minute),
});
const turn = (minute: number, used: number, providerThreadId = "p1", runAttemptId = "a1") => ({
  providerThreadId,
  runAttemptId,
  tokenUsage: usage(minute, used),
});
const projection = (fields: object) => ({
  thread: { id: "main", activeProviderThreadId: "p1", lineage: { relationshipToParent: "fork" } },
  runs,
  attempts: [
    { id: "a1", runId: "run-1" },
    { id: "a0", runId: "run-0" },
  ],
  providerThreads: [{ id: "p1", contextUsage: null, updatedAt: at(1) }],
  providerTurns: [],
  turnItems: [],
  plans: [],
  contextTransfers: [],
  ...fields,
});
const plan = (runId: string, fields: object = {}) => ({
  id: `plan-${runId}`,
  kind: "todo_list",
  runId,
  status: "active",
  steps: [
    { id: "s1", text: "one", status: "completed" },
    { id: "s2", text: "two", status: "running" },
  ],
  ...fields,
});
const interrupt = (type: string, fields: object = {}) => ({
  id: type,
  type,
  runId: "run-2",
  status: "completed",
  startedAt: at(3),
  updatedAt: at(3),
  ...fields,
});
const running = [...runs, { id: "run-2", status: "running", ordinal: 2, startedAt: at(3) }];
const compaction = (minute: number) => ({
  id: "c",
  type: "compaction",
  status: "completed",
  runId: "run-1",
  providerThreadId: "p1",
  afterTokenCount: 9_000,
  completedAt: at(minute),
  updatedAt: at(minute),
});
// session-logic.ts `findLatestTaskList` loads the whole web app, so these answers are by hand.
const steps: Record<number, string[]> = {
  1: ["s1:completed", "s2:pending"],
  2: ["s1:completed", "s2:running"],
  3: ["s1:completed", "s2:running"],
};
const projections = [
  projection({}),
  projection({
    plans: [plan("run-1")],
    providerTurns: [turn(1, 10), turn(2, 50_000), turn(3, 1, "old")],
  }),
  projection({
    runs: running,
    plans: [plan("run-1"), plan("run-2")],
    providerTurns: [turn(4, 7, "p1", "a0")],
  }),
  projection({ runs: running, plans: [plan("run-1", { reportedByRunId: "run-2" })] }),
  projection({
    plans: [plan("run-1", { status: "superseded" })],
    turnItems: [compaction(5)],
    providerTurns: [turn(2, 5)],
  }),
  projection({ turnItems: [compaction(1)], providerTurns: [turn(2, 5)] }),
  projection({
    providerThreads: [
      { id: "p1", updatedAt: at(1), contextUsage: { usedTokens: 12, maxTokens: 100 } },
    ],
  }),
  projection({ runs: running, turnItems: [interrupt("run_interrupt_request")] }),
  projection({
    runs: running,
    turnItems: [interrupt("run_interrupt_request", { unresponsiveAt: at(4) })],
  }),
  projection({
    runs: running,
    turnItems: [interrupt("run_interrupt_request"), interrupt("run_interrupt_result")],
  }),
  projection({
    turnItems: [interrupt("run_interrupt_request", { runId: "run-1", unresponsiveAt: at(4) })],
  }),
];

const now = Date.parse(at(30));
const calm = {
  memory: "none",
  cpu: "none",
  io: "none",
  disk: "none",
  diskFreeBytes: null,
  heaviestAgents: [],
};
const pressures = [
  calm,
  { ...calm, disk: "severe", cpu: "severe", severeSince: { disk: 5, cpu: 6 } },
  { ...calm, memory: "severe" },
  { ...calm, memory: "elevated", macOSMemory: { since: 9, agentBytes: 1 }, severeSince: {} },
  { ...calm, memory: "severe", io: "severe", macOSMemory: null, severeSince: { io: 3, memory: 4 } },
];
const disk = (mount: string, freeBytes: number, fields: object = {}) => ({
  mount,
  freeBytes,
  totalBytes: 1000,
  ...fields,
});
const snapshots = [
  {},
  { diskFreeBytes: 100, diskTotalBytes: 400 },
  { disks: [disk("/", 250, { isT3Storage: true }), disk("/Volumes/x", 900, { label: "X" })] },
  { disks: [disk("C:\\", 250, { label: "Win", isWslDrive: true }), disk("/", 100)] },
];
const titles = ["Subagent: Fix it", "/root/audit/fix_the_bug", "/root/a b/", "Plain"];
// apps/web formatBytes.ts needs the web's i18n runtime; these answers are by hand.
const sizes: Array<[number, string]> = [
  [0, "0 B"],
  [1023, "1023 B"],
  [1024, "1.00 KB"],
  [1536, "1.50 KB"],
  [10_240, "10.0 KB"],
  [1_048_166, "1.00 MB"],
  [5e9, "4.66 GB"],
  [123_456_789_012, "115 GB"],
];

const ms = (value: any) => (value == null ? null : DateTime.toEpochMillis(value));
const cases: Array<[any, unknown]> = [
  ...overviews.map(({ subagents, shells, complete = false }): [any, unknown] => {
    const source = { runs, subagents };
    const overview = deriveThreadSubagentsOverview({
      currentThreadId: "main" as never,
      projection: decoded(source),
      shells: decoded(shells),
      childShellsComplete: complete,
    });
    return [
      { kind: "subagents", threadId: "main", projection: source, shells, complete },
      overview.rows.map((row) => ({
        key: row.key.startsWith("remote:") ? "remote" : row.key,
        depth: row.depth,
        status: row.status,
        startedAt: ms(row.startedAt),
        completedAt: ms(row.completedAt),
        updatedAt: ms(row.updatedAt),
        childCount: row.childCount,
        stop:
          row.stopTarget === null
            ? null
            : row.stopTarget.kind === "thread"
              ? `thread:${row.stopTarget.input.threadId}`
              : `${row.stopTarget.kind}:${row.stopTarget.input.threadId}:${row.stopTarget.input.subagentId}`,
      })),
    ];
  }),
  ...linkSets.map((links): [any, unknown] => {
    const current = resolveThreadCurrentPullRequestLink(links as never);
    const rest = pullRequestListLines(resolveThreadPullRequestChains(links as never))
      .map((line) => line.link)
      .filter(
        (entry) => current && threadPullRequestKeyOf(entry) !== threadPullRequestKeyOf(current),
      );
    return [
      { kind: "pullRequests", links },
      (current ? [current, ...rest] : []).map((entry) => entry.number),
    ];
  }),
  ...projections.map((source, index): [any, unknown] => {
    const value = decoded(source);
    const providerThread = value.providerThreads[0];
    const context = deriveLatestContextWindowSnapshot(
      value.turnItems.map((item: any) => ({ item })),
      latestProviderTurnTokenUsage(keptProviderTurns(value), value, providerThread),
      providerThread,
    );
    const stop = presentRunStop(value);
    return [
      { kind: "details", projection: source },
      {
        steps: steps[index] ?? [],
        context:
          context === null
            ? null
            : { used: context.usedTokens, max: context.maxTokens, percent: context.usedPercentage },
        stop:
          stop === null
            ? null
            : {
                runId: stop.runId,
                unresponsive: stop.state === "unresponsive",
                background: stop.background,
              },
        mergeRunId: resolveLatestMergeBackRun(value)?.id ?? null,
      },
    ];
  }),
  ...pressures.map((pressure): [any, unknown] => {
    const target = { environmentId: "env", pressure } as never;
    const kinds = shownHostPressureKinds([], target, now);
    return [
      { kind: "pressure", pressure, now },
      (["untilClear", "hour", "tomorrow"] as const).map((hide) => {
        const hidden = hideHostPressure([], [{ ...(target as any), kinds }], hide, now);
        return {
          until: hidden.map((entry) => entry.until),
          since: hidden.map((entry) => entry.since),
          kinds,
          after: shownHostPressureKinds(hidden, target, now),
          later: shownHostPressureKinds(hidden, target, now + 7_200_000),
        };
      }),
    ];
  }),
  ...snapshots.map((snapshot): [any, unknown] => {
    const storage = summarizeHostStorage(snapshot as never);
    return [
      { kind: "storage", snapshot },
      {
        primary: storage?.primary.usedPercent ?? null,
        combined: storage?.disks.length ? (storage.combined?.usedPercent ?? null) : null,
        disks: (storage?.disks ?? []).map((entry) => `${entry.displayName}:${entry.usedPercent}`),
      },
    ];
  }),
  ...backgrounds.map((tasks): [any, unknown] => {
    const work = presentPendingBackgroundWork(tasks as never);
    return [
      { kind: "background", tasks },
      { title: work?.title, labels: work?.items.map((item) => item.label) },
    ];
  }),
  ...titles.map((title): [any, unknown] => [
    { kind: "title", title },
    formatSubagentDisplayTitle(title),
  ]),
  ...sizes.map(([bytes, text]): [any, unknown] => [{ kind: "bytes", bytes }, text]),
];

const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-details-")),
  "cases.json",
);
NodeFS.writeFileSync(file, JSON.stringify(cases.map(([input]) => input)));
const answers = runParity("details", file);
const canonical = (value: any): any =>
  Array.isArray(value)
    ? value.map(canonical)
    : value !== null && typeof value === "object"
      ? Object.fromEntries(
          Object.keys(value)
            .sort()
            .map((key) => [key, canonical(value[key])]),
        )
      : value;
let failed = 0;
cases.forEach(([input, expected], index) => {
  const [want, got] = [expected, answers[index]].map((value) => JSON.stringify(canonical(value)));
  if (want === got) return;
  failed += 1;
  console.log(`FAIL #${index} ${input.kind}\n  web   ${want}\n  swift ${got}`);
});
console.log(`${cases.length - failed}/${cases.length} thread details cases match the web`);
process.exitCode = failed === 0 ? 0 : 1;
