// Checks T3Core's issue list logic, write access, session scopes and workflow run updates
// against the TS originals.
import * as NodeAssert from "node:assert/strict";
import * as NodeFS from "node:fs";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { runParity } from "./parity.ts";

NodeModule.register(
  "data:text/javascript," +
    encodeURIComponent(`
      export async function resolve(specifier, context, next) {
        if (/^(\\.|file:)/.test(specifier) && !/\\.[cm]?[jt]s$/.test(specifier)) {
          try { return await next(specifier + ".ts", context); } catch {}
        }
        return next(specifier, context);
      }`),
);
const packages = new URL("../../../packages/", import.meta.url).href;
await import(`${packages}shared/src/testing/i18n.ts`);
const list = await import(`${packages}client-runtime/src/issueList.ts`);
const presentation = await import(`${packages}client-runtime/src/issuePresentation.ts`);
const { sessionGrantsScope } = await import(`${packages}contracts/src/auth.ts`);
const reading = await import(`${packages}client-runtime/src/workflows.ts`);
const { applyWorkflowRunsUpdate } = await import(`${packages}contracts/src/workflow.ts`);

let seed = 7;
const random = (below: number) => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return Math.floor((seed / 2147483648) * below);
};
const pick = <T>(values: ReadonlyArray<T>): T => values[random(values.length)]!;
const chance = () => random(2) === 0;

const trackers = [
  { tracker: "github", host: "github.com" },
  { tracker: "gitlab", host: "GitLab.example.com" },
  { tracker: "linear", host: "linear.app" },
];
const entry = () => {
  const { tracker, host } = pick(trackers);
  const [scope, key] = [pick(["acme/app", "Acme/App", "ENG"]), String(random(12))];
  const day = (value: number) => `2026-01-${String(1 + value).padStart(2, "0")}T00:00:00.000Z`;
  return {
    projectId: pick(["p1", "p2"]),
    tracker,
    host,
    scope,
    key,
    displayKey: `#${key}`,
    title: pick(["Crash on launch", "Slow list", "Typo"]),
    url: `https://${host}/${scope}/${key}`,
    createdAt: day(random(20)),
    updatedAt: day(random(20)),
  };
};
const answer = (errors: number) => ({
  viewers: {},
  trackers: trackers
    .filter(() => random(4) > 0)
    .map((tracker) => ({
      ...tracker,
      projectCount: 1,
      configured: chance(),
      capabilities: chance() ? { search: chance() } : null,
      detail: null,
    })),
  entries: Array.from({ length: random(12) }, entry),
  errors: Array.from({ length: errors }, () => ({
    projectId: "p1",
    projectTitle: pick(["App", "Site"]),
    message: pick(["Refused", "Timed out"]),
  })),
  nextCursors: Object.fromEntries(
    trackers.filter(chance).map(({ host }) => [`${host} acme/app`, String(random(9))]),
  ),
});
const groups = Array.from({ length: 300 }, () => ({
  query: pick(["", "crash", "#3"]),
  sort: pick(["updated", "created"]),
  pages: ["e1", "e2"].map((environment) => {
    const first = answer(random(3));
    return {
      environment,
      answer: first,
      ...(chance()
        ? { more: answer(random(2)), asked: Object.keys(first.nextCursors).filter(chance) }
        : {}),
    };
  }),
}));

const access = Array.from({ length: 200 }, () => {
  const flags = (...names: string[]) => Object.fromEntries(names.map((name) => [name, chance()]));
  return {
    canWrite: random(5) > 0,
    detail: {
      writable: random(5) > 0,
      capabilities: flags("comment", "edit", "labels", "assignees", "reactions"),
      viewerPermissions: flags("setState", "comment", "edit", "labels", "assignees"),
      state: { name: "Open" },
      states: [{ name: "Open" }, { name: "Closed" }, { name: "Closed as not planned" }],
    },
  };
});
const events = [
  "closed",
  "reopened",
  "labeled",
  "unlabeled",
  "assigned",
  "unassigned",
  "renamed",
  "referenced",
  "state-changed",
].flatMap((kind) => [
  { kind, detail: null },
  { kind, detail: "NOT_planned" },
]);
const queries = ["  a ", "x".repeat(300), "x".repeat(199) + "😀tail", ""];
const scopes = ["source-control:write", "settings:write", "orchestration:operate", "access:write"];
const grants = [
  { authenticated: false, permissions: scopes },
  { authenticated: true, permissions: [] },
  { authenticated: true, permissions: ["settings:write"] },
  { authenticated: true, scopes: ["orchestration:operate"] },
  { authenticated: true, scopes: ["orchestration:operate"], auth: { serverUpdateScope: "x" } },
].flatMap((session) => scopes.map((scope) => ({ session, scope })));

const run = () => ({
  runId: `r${random(8)}`,
  startedAt: String(random(5)),
  title: String(random(99)),
});
const question = () => ({
  runId: `r${random(4)}`,
  name: pick(["a", "b"]),
  askedAt: String(random(3)),
});
const unique = <T>(values: T[], key: (value: T) => string) => [
  ...new Map(values.map((value) => [key(value), value])).values(),
];
const questionKey = (value: ReturnType<typeof question>) => `${value.runId} ${value.name}`;
const some = <T>(make: () => T, key: (value: T) => string) =>
  unique(Array.from({ length: random(5) }, make), key);
const workflows = Array.from({ length: 200 }, () => [
  {
    workflows: [],
    runs: some(run, (value) => value.runId),
    questions: some(question, questionKey),
  },
  ...Array.from({ length: 3 }, () => ({
    _tag: "changed",
    runs: some(run, (value) => value.runId),
    removed: chance() ? [`r${random(8)}`] : [],
    questions: some(question, questionKey),
    closed: chance() ? [question()] : [],
  })),
]);

const at = (seconds: number) => new Date(Date.UTC(2026, 0, 1) + seconds * 1000).toISOString();
const workflowReads = Array.from({ length: 300 }, () => {
  const runs = Array.from({ length: 1 + random(6) }, (_, index) => {
    const status = pick([
      "running",
      "waiting",
      "paused",
      "completed",
      "stopped",
      "skipped",
      "cancelled",
    ]);
    return {
      runId: `r${index}`,
      workflow: pick(["review", "nightly-build", "Ship it"]),
      title: `Run ${index}`,
      status,
      detail: pick([null, "agent fix", "sleep nap", "queue pool", "hook", "It broke\nbadly"]),
      result: pick([null, "All good", { found: 3 }]),
      parentRunId: index > 0 && chance() ? `r${random(index)}` : null,
      parentStep: pick(["s1", "s2"]),
      startedAt: at(index),
      updatedAt: at(10 + index),
      endedAt: ["running", "waiting", "paused"].includes(status) ? null : at(60),
    };
  });
  let clock = 0;
  const steps = Array.from({ length: random(9) }, (_, index) => {
    const status = pick(["running", "completed", "completed", "completed", "failed"]);
    clock += random(4) / 4;
    const kind = pick(["step", "step", "wait", "agent", "ask", "sleep", "queue"]);
    return {
      name: pick([`s${index}`, `s${index}/start`]),
      kind,
      status,
      attempts: 1 + random(2),
      detail: null,
      threadId: null,
      environmentId: null,
      said: pick([null, "Done."]),
      result: pick([
        null,
        "x",
        { summaryText: "ok", count: 2, tidy: true, long: "word ".repeat(30) },
      ]),
      startedAt: at(clock),
      endedAt: status === "running" ? null : at(clock + pick([0.2, 2, 5])),
    };
  });
  const questions = chance() ? [{ ...question(), request: { title: "Merge it?" } }] : [];
  return { runs, questions, steps: unique(steps, (step) => step.name), now: Date.parse(at(70)) };
});
const beatOf = (beat: any) => [beat.kind, beat.name, beat.startMs, beat.endMs];

const expected = {
  workflowReads: workflowReads.map(({ runs, questions, steps, now }) => {
    const nodes = reading.workflowRunLists(reading.groupWorkflowRuns([], runs, questions)).all;
    const read = (node: any): any => ({
      id: node.run.runId,
      ...reading.workflowRunState(node),
      now: reading.workflowRunNow(node),
      children: node.children.map(read),
    });
    const [run] = runs;
    const feed = reading.buildWorkflowFeed(
      reading.buildWorkflowTimeline({ run, steps, children: runs.slice(1), nowMs: now }),
    );
    return {
      nodes: nodes.map(read),
      chips: runs.map((each) => Object.values(reading.workflowChip(each.workflow))),
      feed: feed.map((row: any) =>
        row.kind === "quick"
          ? row.steps.map((step: any) => step.name)
          : row.kind === "together"
            ? row.beats.map(beatOf)
            : [beatOf(row)],
      ),
      paused: reading.workflowPausedBeat(feed, run!.status)?.name ?? null,
      said: steps.map((step) => reading.workflowAgentSummary(step).said),
      facts: steps.map((step) =>
        reading
          .workflowAgentSummary(step)
          .facts.map((fact: any) => `${fact.label}: ${fact.value}`)
          .toSorted(),
      ),
    };
  }),
  groups: groups.map(({ pages, query, sort }) => {
    const answers = pages.map((page) => [page.environment, page.answer]);
    let held = list.holdIssuePages(answers, new Map());
    for (const page of pages) {
      if (page.more === undefined) continue;
      const current = held.get(page.environment);
      const asked = Object.fromEntries(page.asked!.map((key) => [key, current.nextCursors[key]]));
      held = new Map(held).set(page.environment, list.continueIssuePage(current, page.more, asked));
    }
    return list.groupIssues(held, query, [], sort).map((group: any) => ({
      tracker: group.tracker,
      more: group.more,
      rows: group.rows.map(({ environmentId, ...rest }: any) => ({
        environment: environmentId,
        entry: rest,
      })),
      errors: group.errors.map((error: any) => `${error.projectTitle}: ${error.message}`),
    }));
  }),
  access: access.map(({ detail, canWrite }) => {
    const result = presentation.issueWriteAccess(detail, canWrite);
    return { ...result, states: result.states.map((state: any) => state.name) };
  }),
  events: events.map((event) => presentation.issueEventSentence(event)),
  queries: queries.map((query) => list.issueSearchQuery(query)),
  grants: grants.map(({ session, scope }) => sessionGrantsScope(session as never, scope as never)),
  workflows: workflows.map((updates) => {
    let state: any;
    for (const update of updates) state = applyWorkflowRunsUpdate(state, update as never);
    return { runs: state.runs, questions: state.questions };
  }),
};

const directory = NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-issues-"));
const file = NodePath.join(directory, "cases.json");
NodeFS.writeFileSync(
  file,
  JSON.stringify({ groups, access, events, queries, grants, workflows, workflowReads }),
);
const actual = runParity("issues", file);
NodeFS.rmSync(directory, { recursive: true });

let failed = 0;
for (const [name, cases] of Object.entries(expected)) {
  let same = 0;
  for (const [index, value] of cases.entries()) {
    try {
      NodeAssert.deepEqual(actual[name][index], JSON.parse(JSON.stringify(value)));
      same += 1;
    } catch (error: any) {
      failed += 1;
      if (cases.length - same < 3 || failed < 3)
        console.log(`FAIL ${name}[${index}]: ${String(error.message).slice(0, 600)}`);
    }
  }
  console.log(`${same}/${cases.length} ${name} match`);
}
process.exit(failed === 0 ? 0 : 1);
