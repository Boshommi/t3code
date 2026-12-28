// Compares the details card's git actions, branch targets, project scripts and pull request
// prompts (T3Core GitActions, ProjectScripts, PullRequestPrompts) with the web's own functions.
import { runParity } from "./parity.ts";
import { webSrc } from "./webSource.ts";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as NodeUtil from "node:util";
import { changeRequestTerminologyFor } from "../../../packages/client-runtime/src/state/vcs.ts";
import {
  projectScriptTerminalInput,
  resolveProjectScripts,
} from "../../../packages/shared/src/projectScripts.ts";
import { projectScriptMenuLabel } from "../../../packages/shared/src/projectScriptsCopy.ts";

const {
  buildMenuItems,
  getMenuActionDisabledReason,
  resolveChangesTotals,
  resolveDefaultBranchActionDialogCopy,
  resolveFeatureBranchUnavailableReason,
  resolveQuickAction,
} = await import(`${webSrc}components/GitActionsControl.logic.ts`);
const { resolveBranchSelectionTarget } = await import(`${webSrc}components/BranchToolbar.logic.ts`);
const { buildFixFindingsHandoff, buildResolveConflictsPrompt } = await import(
  `${webSrc}components/pullRequest/pullRequestDetail.logic.ts`
);
const { nextProjectScriptId, primaryProjectScript } = await import(`${webSrc}projectScripts.ts`);

const product = (axes: Record<string, ReadonlyArray<unknown>>): any[] =>
  Object.entries(axes).reduce<any[]>(
    (rows, [key, values]) =>
      rows.flatMap((row) => values.map((value) => ({ ...row, [key]: value }))),
    [{}],
  );
const provider = (kind: string | null) =>
  kind === null ? {} : { sourceControlProvider: { kind, name: kind, baseUrl: "https://x.test" } };

const statuses = product({
  kind: [null, "github", "gitlab", "unknown"],
  hasPrimaryRemote: [true, false],
  isDefaultRef: [true, false],
  refName: ["main", null],
  dirty: [true, false],
  hasUpstream: [true, false],
  aheadCount: [0, 2],
  behindCount: [0, 1],
  aheadOfDefaultCount: [undefined, 0, 3],
  pr: [null, "open", "merged"],
}).map(({ kind, dirty, pr, ...rest }) => ({
  isRepo: true,
  ...rest,
  ...provider(kind),
  hasWorkingTreeChanges: dirty,
  workingTree: {
    files: dirty ? [{ path: "a.ts", insertions: 3, deletions: 1 }] : [],
    insertions: dirty ? 3 : 0,
    deletions: dirty ? 1 : 0,
  },
  ...(rest.aheadCount > 0
    ? { branchChanges: { insertions: dirty ? 0 : 7, deletions: 0, baseRef: "origin/main" } }
    : {}),
  pr: pr && { number: 1, title: "t", url: "https://x.test/1", state: pr },
}));

const script = (id: string, fields: object = {}) => ({
  id,
  name: id.toUpperCase(),
  command: `run ${id}\nnext\r\nlast`,
  icon: "play",
  runOnWorktreeCreate: false,
  ...fields,
});
const lists = [
  [],
  [script("a"), script("b", { runOnSettle: true })],
  [script("setup", { runOnWorktreeCreate: true, async: false }), script("dev")],
  [script("both", { runOnWorktreeCreate: true, runOnSettle: true, stopOnSettle: true })],
  [script("web", { previewUrl: "http://localhost:1", autoOpenPreview: true })],
];

const long = "x".repeat(1200);
const check = (name: string, status: string, description: string | null = null) => ({
  name,
  status,
  description,
  url: null,
});
const details = product({
  url: ["https://github.com/a/b/pull/7", "https://gitlab.com/a/b/-/merge_requests/7"],
  title: ["Fix\n  the header", long],
  checks: [
    [],
    [check("lint", "failure", "2 errors"), check("ok", "success"), check("e2e", "cancelled")],
    Array.from({ length: 23 }, (_, index) => check(`job ${index}`, "failure")),
  ],
}).map((fields) => ({
  number: 7,
  headBranch: "feature/x",
  baseBranch: "main",
  state: "open",
  isDraft: false,
  provider: fields.url.includes("gitlab") ? "gitlab" : "github",
  reviewThreads: [],
  comments: [],
  commentsTruncated: false,
  ...fields,
}));

const cases: Array<[any, unknown]> = [
  ...product({ status: [null, ...statuses], busy: [false, true] }).map(
    ({ status, busy }): [any, unknown] => {
      const remote = status?.hasPrimaryRemote ?? true;
      const quick = resolveQuickAction(status, busy, status?.isDefaultRef ?? false, remote);
      const totals = resolveChangesTotals(status);
      return [
        { kind: "git", status, busy },
        {
          quick: [quick.label, quick.kind, quick.action ?? null, quick.hint ?? null],
          menu: buildMenuItems(status, busy, remote).map((item: any) => [
            item.label,
            getMenuActionDisabledReason({
              item,
              gitStatus: status,
              isBusy: busy,
              hasPrimaryRemote: remote,
            }),
          ]),
          changes: totals && [totals.insertions, totals.deletions, totals.baseRef],
        },
      ];
    },
  ),
  ...product({
    action: ["push", "commit_push", "create_pr", "commit_push_pr"],
    commits: [true, false],
    dirty: [true, false],
    provider: [null, "github", "gitlab", "unknown"],
  }).map((input): [any, unknown] => {
    const copy = resolveDefaultBranchActionDialogCopy({
      action: input.action,
      branchName: "main",
      includesCommit: input.commits,
      terminology: changeRequestTerminologyFor(provider(input.provider) as never),
    });
    return [
      { kind: "copy", branch: "main", ...input },
      {
        copy: [copy.title, copy.description, copy.continueLabel],
        blocked: resolveFeatureBranchUnavailableReason({
          action: input.action,
          branchName: "main",
          hasWorkingTreeChanges: input.dirty,
        }),
      },
    ];
  }),
  ...product({
    root: ["/r", "/r/app"],
    worktree: [null, "/w/one"],
    isDefault: [true, false],
    refWorktree: [null, "/r", "/w/one", "/w/two", "/r/ap"],
  }).map((input): [any, unknown] => {
    const target = resolveBranchSelectionTarget({
      activeProjectCwd: input.root,
      activeWorktreePath: input.worktree,
      refName: { isDefault: input.isDefault, worktreePath: input.refWorktree },
    });
    return [
      { kind: "target", ...input },
      [target.checkoutCwd, target.nextWorktreePath, target.reuseExistingWorktree],
    ];
  }),
  ...product({
    shared: lists.slice(0, 2),
    own: lists,
    override: [undefined, ...lists.slice(0, 2)],
    legacy: [undefined, null, lists[2]],
    folded: [true, false],
  }).map(({ shared, own, override, legacy, folded }): [any, unknown] => {
    const settings: any = {
      defaultProjectScripts: shared,
      projectSettingsFolded: folded,
      projectSettingsOverrides: override ? { p: { defaultProjectScripts: override } } : {},
      projectScriptOverrides: legacy === undefined ? {} : { p: legacy },
    };
    const list = resolveProjectScripts(settings, { id: "p", scripts: own } as never);
    return [
      { kind: "scripts", settings, own },
      {
        ids: list.map((entry) => entry.id),
        primary: primaryProjectScript(list)?.id ?? null,
        labels: list.map((entry) => projectScriptMenuLabel(entry)),
        input: list.map((entry) => projectScriptTerminalInput(entry.command)),
        json: list,
      },
    ];
  }),
  ...product({
    name: [
      "Dev server",
      "  ",
      "--A--",
      "Ünï code",
      "a very long script name that is cut",
      "x".repeat(24),
    ],
    taken: [
      [],
      ["dev-server", "script", "a", "n-code"],
      ["a-very-long-script-name", "x".repeat(24)],
    ],
  }).map((input): [any, unknown] => [
    { kind: "scriptId", ...input },
    nextProjectScriptId(input.name, input.taken),
  ]),
  ...product({ detail: details, here: [true, false] }).map(({ detail, here }): [any, unknown] => [
    { kind: "prompts", detail, here },
    [
      buildResolveConflictsPrompt({ ...detail, inThisThread: here }),
      buildFixFindingsHandoff({ ...detail, inThisThread: here }).prompt,
    ],
  ]),
];

const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-thread-actions-")),
  "cases.json",
);
NodeFS.writeFileSync(file, JSON.stringify(cases.map(([input]) => input)));
const answers = runParity("thread-actions", file);
let failed = 0;
cases.forEach(([input, expected], index) => {
  const want = JSON.parse(JSON.stringify(expected));
  if (NodeUtil.isDeepStrictEqual(want, answers[index])) return;
  if (++failed > 12) return;
  console.log(
    `FAIL ${JSON.stringify(input).slice(0, 400)}\n  web   ${JSON.stringify(want).slice(0, 900)}\n  swift ${JSON.stringify(answers[index]).slice(0, 900)}`,
  );
});
console.log(`${cases.length - failed}/${cases.length} thread action cases match the web`);
process.exitCode = failed === 0 ? 0 : 1;
