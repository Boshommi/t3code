// Checks T3Core's pull request rules (PullRequestLogic, PullRequestQuery, ReviewDiff) against the
// TypeScript they port. Needs `swift build --product t3-parity`; no server or host is contacted.
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as DateTime from "effect/DateTime";
import { canPerformPullRequestAction } from "@t3tools/client-runtime/pull-request-actions";
import { parsePullRequestQuery } from "@t3tools/client-runtime/pull-request-query";
import { pullRequestReactionTooltip } from "@t3tools/client-runtime/pull-request-reactions";
import { pullRequestReviewerEntries } from "@t3tools/client-runtime/pull-request-reviewers";
import { pullRequestStackMergeScope } from "@t3tools/client-runtime/pull-request-stack";
import {
  detectPullRequestComposerTrigger,
  insertPullRequestCompletion,
} from "@t3tools/shared/pullRequestComposerTrigger";
import { runParity } from "./parity.ts";

// The Markdown parser is a WebAssembly package none of these rules call, so it is stubbed out.
const markdownStub = `data:text/javascript,${encodeURIComponent(
  [
    ...NodeFS.readFileSync(
      new URL("../../web/src/markdown/wordsHast.ts", import.meta.url),
      "utf8",
    ).matchAll(/^export function (\w+)/gm),
  ]
    .map((match) => `export const ${match[1]} = () => { throw new Error("stub"); };`)
    .join("\n"),
)}`;
const webSrc = new URL("../../web/src/", import.meta.url).href;
await import(new URL("../../../packages/shared/src/testing/i18n.ts", import.meta.url).href);
NodeModule.register(
  "data:text/javascript," +
    encodeURIComponent(`
      export async function resolve(specifier, context, next) {
        if (specifier.startsWith("~/")) specifier = ${JSON.stringify(webSrc)} + specifier.slice(2);
        if (specifier.endsWith("/wordsHast")) return { url: ${JSON.stringify(markdownStub)}, shortCircuit: true };
        if (/^(\\.|file:)/.test(specifier) && !/\\.[cm]?[jt]s$/.test(specifier)) {
          for (const end of [".ts", ".tsx"]) try { return await next(specifier + end, context); } catch {}
        }
        if (specifier.startsWith("@pierre/diffs")) context = { ...context, parentURL: ${JSON.stringify(webSrc)} + "main.tsx" };
        return next(specifier, context);
      }`),
);
const { parsePatchFiles } = await import("@pierre/diffs/utils/parsePatchFiles" as string);
const { resolveDiffReviewAnchor } = await import(`${webSrc}reviewCommentContext.ts`);
const {
  classifyPullRequestChecks,
  describePullRequestChecks,
  latestPullRequestReviewOutcomes,
  resolvePullRequestPrimaryControl,
  resolvePullRequestViewerReview,
} = await import(`${webSrc}components/pullRequest/pullRequestDetail.logic.ts`);
const { groupPullRequestsByInvolvement, sortPullRequestGroups } = await import(
  `${webSrc}components/pullRequest/pullRequestList.logic.ts`
);

const cases: Array<{ input: any; expected: unknown }> = [];
const add = (input: any, expected: unknown) => cases.push({ input, expected });
let seed = 7;
const random = () => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return seed / 2147483648;
};
const pick = <T>(values: ReadonlyArray<T>): T => values[Math.floor(random() * values.length)]!;
const some = <T>(values: ReadonlyArray<T>) => values.filter(() => random() < 0.6);

const words = [
  "fix",
  "label:bug",
  'label:"needs review",ui',
  "-label:wip",
  "Label:BUG",
  "label:",
  "author:octo",
  "author:@me",
  "author:me",
  "author:@Ana",
  "-author:bot",
  "draft:true",
  "-draft:true",
  "draft:maybe",
  "review:approved",
  "review:changes_requested",
  "-review:none",
  "review:odd",
  "status:pending",
  "status:success",
  "checks:failing",
  "is:draft",
  "is:open",
  "-is:draft",
  "assignee:ana",
  "type:pr",
  "type:bug",
  "area:web,docs",
  "area:,web",
  "http://x.dev/a",
  "C:\\dir",
  '"two words"',
  '"open',
  String.raw`label:"a\"b"`,
  "naïve",
  "日本語",
  "a:b:c",
  "🎉",
];
const addQuery = (raw: string) => {
  const { text, filters } = parsePullRequestQuery(raw);
  const { author, ...rest } = filters;
  add(
    { kind: "query", raw },
    {
      text,
      filters: author === undefined ? rest : { ...rest, author },
      conflict: "author" in filters && author === undefined,
    },
  );
};
words.forEach(addQuery);
addQuery("x".repeat(300));
for (let index = 0; index < 1500; index += 1)
  addQuery(
    Array.from({ length: 1 + Math.floor(random() * 6) }, () => pick(words)).join(pick([" ", "  "])),
  );

const pieces = [
  "@",
  "#",
  "!",
  "oc",
  "12",
  " ",
  "(",
  ")",
  "、",
  "é",
  "-",
  ".",
  "a@b",
  "\n",
  "，",
  "🎉",
];
for (let index = 0; index < 3000; index += 1) {
  const text = Array.from({ length: 1 + Math.floor(random() * 6) }, () => pick(pieces)).join("");
  const cursor = Math.floor(random() * (text.length + 1));
  const sigils = some(["@", "#", "!"]);
  const trigger = detectPullRequestComposerTrigger(text, cursor, {
    mentions: sigils.includes("@"),
    referenceSigils: sigils.filter((sigil) => sigil !== "@") as Array<"#" | "!">,
  });
  if (trigger === null) add({ kind: "trigger", text, cursor, sigils }, null);
  else {
    const inserted = insertPullRequestCompletion(text, trigger, "@octo");
    add(
      { kind: "trigger", text, cursor, sigils },
      {
        sigil: trigger.sigil,
        query: trigger.query,
        start: trigger.rangeStart,
        end: trigger.rangeEnd,
        text: inserted.text,
        cursor: inserted.cursor,
      },
    );
  }
}

const actions = [
  "merge",
  "ready",
  "draft",
  "close",
  "reopen",
  "delete-branch",
  "update-branch",
  "enable-auto-merge",
  "disable-auto-merge",
  "revert",
  "approve-workflows",
] as const;
const statuses = [
  "success",
  "failure",
  "pending",
  "cancelled",
  "skipped",
  "neutral",
  "action-required",
];
for (let index = 0; index < 3000; index += 1) {
  const checks = Array.from({ length: Math.floor(random() * 4) }, () => ({
    name: "check",
    status: pick(statuses),
  }));
  const detail: any = {
    state: pick(["open", "open", "open", "closed", "merged"]),
    isDraft: random() < 0.2,
    mergeability: pick(["mergeable", "mergeable", "conflicting", "unknown"]),
    autoMergeEnabled: pick([undefined, false, false, true]),
    workflowApprovalsRequired: pick([undefined, 0, 2]),
    baseComparison: pick([undefined, "behind", "current"]),
    checks,
    capabilities: {
      actions: random() < 0.7 ? actions : some(actions),
      mergeMethods: some(["merge", "squash", "rebase", "fast-forward"]),
      updateMethods: pick([undefined, ["merge", "rebase"]]),
      deleteBranch: random() < 0.7,
    },
    viewerPermissions: {
      actions: random() < 0.7 ? actions : some(actions),
      updateMethods: pick([undefined, ["rebase"], []]),
    },
    mergeCapabilities: {
      merge: true,
      squash: random() < 0.7,
      rebase: false,
      "fast-forward": false,
    },
  };
  const stackOwnsMerge = random() < 0.2;
  const can = (action: (typeof actions)[number]) => canPerformPullRequestAction(detail, action);
  const state = classifyPullRequestChecks(checks as never);
  const checksState = state === "none" ? null : state;
  add(
    { kind: "detail", detail, stackOwnsMerge },
    {
      can: actions.filter(can).toSorted(),
      primary: resolvePullRequestPrimaryControl({
        ...detail,
        checksState,
        hasMergeMethod: detail.capabilities.mergeMethods.some(
          (method: string) => detail.mergeCapabilities[method],
        ),
        canMerge: !stackOwnsMerge && can("merge"),
        canMarkReady: can("ready"),
        canEnableAutoMerge: !stackOwnsMerge && can("enable-auto-merge"),
      }),
      checks: describePullRequestChecks(checks as never),
      checksState,
    },
  );
}

const logins = ["ana", "Ana", "octo", null];
const at = (minute: number) => new Date(Date.UTC(2026, 0, 1, 0, minute)).toISOString();
for (let index = 0; index < 2000; index += 1) {
  const activity: any = {
    comments: Array.from({ length: Math.floor(random() * 6) }, (_, id) => {
      const login = pick(logins);
      return {
        id: `r${id}`,
        kind: pick(["review", "review", "issue-comment"]),
        author: login === null ? null : { login, name: null, avatarUrl: null },
        reviewState: pick([
          "APPROVED",
          "changes-requested",
          "DISMISSED",
          "COMMENTED",
          "PENDING",
          null,
        ]),
        createdAt: at(Math.floor(random() * 20)),
        ...(random() < 0.2 ? { approvalConfirmed: random() < 0.5 } : {}),
      };
    }),
    commits: some([{ oid: "c", committedDate: at(Math.floor(random() * 20)) }]),
    ...(random() < 0.2
      ? { currentApprovers: [{ login: "Octo", name: null, avatarUrl: null }] }
      : {}),
  };
  const detail = {
    state: pick(["open", "open", "closed"]),
    isDraft: random() < 0.1,
    viewer: pick(["ana", "octo", "zoe"]),
    author: { login: pick(["Ana", "sam"]) },
    capabilities: { review: { verdicts: ["comment", "approve"] } },
    viewerPermissions: { verdicts: pick([["approve"], ["comment"]]) },
  };
  add(
    { kind: "reviewers", activity, detail },
    {
      entries: pullRequestReviewerEntries(activity).map((entry) => ({
        login: entry.author?.login ?? null,
        state: entry.reviewState,
        outdated: entry.outdated,
      })),
      viewer: resolvePullRequestViewerReview({
        ...detail,
        author: detail.author as never,
        canApprove: detail.viewerPermissions.verdicts.includes("approve"),
        outcomes: latestPullRequestReviewOutcomes(activity),
      } as never),
    },
  );
}

for (let index = 0; index < 1000; index += 1) {
  const layers = Array.from({ length: 1 + Math.floor(random() * 4) }, (_, layer) => ({
    number: layer + 1,
    headBranch: `b${layer}`,
    state: pick(["open", "open", "merged", "closed"]),
    ...(random() < 0.85 ? { headSha: `sha${layer}` } : {}),
    ...(random() < 0.2 ? { isDraft: true } : {}),
  }));
  const stack: any = { id: "s", number: 9, url: null, base: "main", layers };
  const number = 1 + Math.floor(random() * 5);
  const scope = pullRequestStackMergeScope(stack, number);
  add(
    { kind: "stack", stack, number },
    {
      layers: scope.layers.map((layer) => layer.number),
      heads: scope.heads,
      blocker: scope.blocker,
    },
  );
}

for (const count of [1, 2, 3, 5])
  for (const actors of [[], ["ana"], ["ana", "bo"], ["ana", "bo", "cy", "di"]])
    for (const viewerHasReacted of [true, false]) {
      const reaction = {
        content: "rocket" as const,
        count,
        actors: actors.slice(0, count),
        viewerHasReacted,
      };
      add({ kind: "reaction", reaction }, pullRequestReactionTooltip(reaction));
    }

for (const sort of ["ready", "blocked", "updated", "newest", "oldest", "largest", "smallest"])
  for (let index = 0; index < 100; index += 1) {
    const entries = Array.from({ length: 8 }, (_, number) => ({
      number: number + 1,
      host: "github.com",
      repository: "acme/app",
      url: `u${number}`,
      state: pick(["open", "open", "merged"]),
      isDraft: random() < 0.2,
      mergeability: pick(["mergeable", "conflicting", "unknown"]),
      reviewDecision: pick([undefined, "approved", "changes-requested"]),
      checksState: pick([undefined, "passing", "failing", "pending"]),
      author: { login: pick(["me", "ana"]) },
      viewerReviewRequested: random() < 0.4,
      additions: Math.floor(random() * 3),
      deletions: 0,
      createdAt: at(Math.floor(random() * 50)),
      updatedAt: at(50 + Math.floor(random() * 50)),
    }));
    const viewers = { "github.com": "me" };
    const groups = groupPullRequestsByInvolvement(entries as never, viewers as never);
    add(
      { kind: "sort", sort, entries, viewers },
      sortPullRequestGroups(groups, sort as never, "").map((group: any) => ({
        key: group.key,
        numbers: group.entries.map((entry: any) => entry.number),
      })),
    );
  }

// Real `git diff` output, for paths and counts Git itself wrote.
const repo = NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-pr-logic-"));
const git = (...args: string[]) =>
  NodeChildProcess.execFileSync("git", ["-C", repo, ...args], { encoding: "utf8" });
const write = (name: string, text: string) => NodeFS.writeFileSync(NodePath.join(repo, name), text);
const lines = (count: number, edit: (line: number) => string | null = (line) => `line ${line}`) =>
  Array.from({ length: count }, (_, index) => edit(index + 1))
    .filter((line) => line !== null)
    .join("\n") + "\n";
git("init", "-q");
write("plain.txt", lines(60));
write("with space.txt", lines(5));
write("café.txt", lines(5));
write("moved.txt", lines(30));
write("gone.txt", "a\nb\n");
write("dashes.sql", "-- one\n++ two\nthree\n");
write("crlf.txt", "a\r\nb\r\nc\r\n");
git("add", "-A");
git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "base");
write(
  "plain.txt",
  lines(60, (line) =>
    line === 5 ? "changed" : line === 6 ? null : line === 40 ? "x\ny\nz" : `line ${line}`,
  ),
);
write("with space.txt", lines(6));
write(
  "café.txt",
  lines(5, (line) => (line === 2 ? "\u0301combining" : `line ${line}`)),
);
NodeFS.renameSync(NodePath.join(repo, "moved.txt"), NodePath.join(repo, "new name.txt"));
write(
  "new name.txt",
  lines(30, (line) => (line === 10 ? "edited" : `line ${line}`)),
);
NodeFS.rmSync(NodePath.join(repo, "gone.txt"));
write("dashes.sql", "three\n-- four");
write("crlf.txt", "a\r\nB\r\nc\r\n");
write("added.txt", "one\n\ntwo\n");
git("add", "-A");
const patch = git("diff", "--cached", "-M");
NodeFS.rmSync(repo, { recursive: true });
const parsed = parsePatchFiles(patch).flatMap((entry: any) => entry.files);
const rowsOf = (file: any) => {
  const rows: Array<{ old: number | null; new: number | null; text: string }> = [];
  const text = (line: string | undefined) => (line ?? "").replace(/\r?\n$/, "");
  for (const hunk of file.hunks) {
    let [old, next] = [hunk.deletionStart, hunk.additionStart];
    let [oldIndex, newIndex] = [hunk.deletionLineIndex, hunk.additionLineIndex];
    for (const part of hunk.hunkContent) {
      if (part.type === "context")
        for (let line = 0; line < part.lines; line += 1, newIndex += 1, oldIndex += 1)
          rows.push({ old: old++, new: next++, text: text(file.additionLines[newIndex]) });
      else {
        for (let line = 0; line < part.deletions; line += 1)
          rows.push({ old: old++, new: null, text: text(file.deletionLines[oldIndex++]) });
        for (let line = 0; line < part.additions; line += 1)
          rows.push({ old: null, new: next++, text: text(file.additionLines[newIndex++]) });
      }
    }
  }
  return rows;
};
add(
  { kind: "patch", patch },
  parsed.map((file: any) => {
    const rows = rowsOf(file);
    return {
      path: file.name,
      oldPath: file.prevName && file.prevName !== file.name ? file.prevName : null,
      additions: rows.filter((row) => row.old === null).length,
      deletions: rows.filter((row) => row.new === null).length,
      id: file.newObjectId ?? null,
      rows,
    };
  }),
);

// Every pair of lines in the two-hunk file. Swift indexes rows with each hunk's header counted.
const plainPatch = patch.slice(patch.indexOf("diff --git a/plain.txt"));
const plain = parsed.find((file: any) => file.name === "plain.txt");
const onlyPlain = plainPatch.slice(0, plainPatch.indexOf("\ndiff --git", 1) + 1 || undefined);
const rows: Array<{ index: number; line: number; side: string }> = [];
{
  let index = 0;
  for (const line of onlyPlain
    .split("\n")
    .slice(onlyPlain.split("\n").findIndex((row) => row.startsWith("@@")))) {
    const match = /^@@ -(\d+)\S* \+(\d+)/.exec(line);
    if (match) rows.push({ index, line: -1, side: `${match[1]},${match[2]}` });
    else if (/^[ +-]/.test(line)) rows.push({ index, line: 0, side: line[0]! });
    index += 1;
  }
  let [old, next] = [0, 0];
  for (const row of rows) {
    if (row.line === -1) [old, next] = row.side.split(",").map(Number) as [number, number];
    else if (row.side === "-") [row.line, row.side] = [old++, "deletions"];
    else {
      if (row.side === " ") old += 1;
      [row.line, row.side] = [next++, "additions"];
    }
  }
}
const selectable = rows.filter((row) => row.line > 0);
for (const ranged of [true, false]) {
  const pairs = selectable.flatMap((from) => selectable.map((to) => [from, to] as const));
  add(
    {
      kind: "anchor",
      patch: onlyPlain,
      ranged,
      pairs: pairs.map(([from, to]) => [from.index, to.index]),
    },
    pairs.map(([from, to]) =>
      resolveDiffReviewAnchor(
        plain,
        { start: from.line, side: from.side, end: to.line, endSide: to.side },
        ranged,
      ),
    ),
  );
}

const { deriveThreadCheckpointSummaries, findLatestTurnChangingFile } = await import(
  "@t3tools/client-runtime/state/thread-checkpoints" as string
);
const linkPaths = ["a.ts", "src/a.ts", "lib/a.ts", "src/b.ts", "b.ts"];
for (let index = 0; index < 1000; index += 1) {
  const checkpoints = Array.from({ length: Math.floor(random() * 4) }, (_, turn) => ({
    id: `checkpoint-${turn}`,
    scopeId: "scope",
    runId: random() < 0.1 ? null : `run-${turn}`,
    appRunOrdinal: random() < 0.1 ? null : turn + 1,
    status: pick(["ready", "ready", "ready", "stale"]),
    files: linkPaths.filter(() => random() < 0.3).map((path) => ({ path, kind: "modified" })),
    ...(random() < 0.15 ? { filesTotal: { count: 900, additions: 1, deletions: 1 } } : {}),
    capturedAt: DateTime.makeUnsafe(0),
  }));
  const path = pick([...linkPaths, "./a.ts", "././src/a.ts", "gone.ts", ".."]);
  const turn = findLatestTurnChangingFile(
    deriveThreadCheckpointSummaries({ checkpoints, messages: [] }),
    path,
  );
  add(
    { kind: "link-turn", path, checkpoints: checkpoints.map(({ capturedAt: _, ...rest }) => rest) },
    turn && { id: turn.summary.checkpointId, path: turn.path },
  );
}
for (const [href, path] of [
  ["src/a.ts:12", "src/a.ts"],
  ["a.ts:12:4", "a.ts"],
  ["./src/a.ts#L3-L9", "./src/a.ts"],
  ["/repo/src/my%20file.ts:3", "src/my file.ts"],
  ["file:///repo/src/a.ts", "src/a.ts"],
  ["/elsewhere/a.ts", null],
  ["/repository/a.ts", null],
  ["https://example.com/a.ts", null],
  ["mailto:a@example.com", null],
  ["#section", null],
])
  add({ kind: "link-path", href }, path);

const directory = NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-pr-logic-"));
const file = NodePath.join(directory, "cases.json");
NodeFS.writeFileSync(file, JSON.stringify(cases.map((entry) => entry.input)));
const actual = runParity("pr-logic", file);
NodeFS.rmSync(directory, { recursive: true });
const canonical = (value: any): any =>
  Array.isArray(value)
    ? value.map(canonical)
    : value !== null && typeof value === "object"
      ? Object.fromEntries(
          Object.keys(value)
            .toSorted()
            .filter((key) => value[key] !== undefined)
            .map((key) => [key, canonical(value[key])]),
        )
      : value;
const totals = new Map<string, { passed: number; all: number }>();
cases.forEach((entry, index) => {
  const total = totals.get(entry.input.kind) ?? { passed: 0, all: 0 };
  totals.set(entry.input.kind, total);
  total.all += 1;
  const [want, got] = [
    JSON.stringify(canonical(entry.expected)),
    JSON.stringify(canonical(actual[index])),
  ];
  if (want === got) total.passed += 1;
  else if (total.all - total.passed <= 4)
    console.log(
      `FAIL ${JSON.stringify(entry.input).slice(0, 400)}\n  want ${want.slice(0, 600)}\n  got  ${got.slice(0, 600)}`,
    );
});
let failed = 0;
for (const [kind, { passed, all }] of totals) {
  failed += all - passed;
  console.log(`${passed}/${all} ${kind} cases match the TypeScript`);
}
process.exit(failed === 0 ? 0 : 1);
