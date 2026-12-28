// Fuzz cases for ProjectGrouping.swift vs projectGrouping.ts `buildProjectGroups`.
import "./gt.ts";
import * as NodeFS from "node:fs";
import {
  buildProjectGroups,
  derivePhysicalProjectKey,
} from "@t3tools/client-runtime/state/project-grouping";

let seed = Number(process.argv[3] ?? 1);
const random = () => ((seed = (seed * 1103515245 + 12345) % 2147483648), seed / 2147483648);
const int = (n: number) => Math.floor(random() * n);
const pick = <T>(items: readonly T[]): T => items[int(items.length)]!;
const out = new URL("../fixtures/grouping/", import.meta.url);
NodeFS.rmSync(out, { recursive: true, force: true });
NodeFS.mkdirSync(out, { recursive: true });

const environments = ["env-a", "env-b", "env-c"];
const repos = ["github.com/acme/app", "github.com/acme/lib", "gitlab.com/x/y"];
const roots = [
  "/w/app",
  "/w/app/",
  "/w/app/packages/core",
  "/w/lib",
  "/other/app",
  "C:\\Work\\App\\",
  "/w/app//",
  "/",
  "\\\\host\\share\\app",
  "//host/share",
  "d:\\",
  "D:\\code",
  "C:",
];
const titles = ["No project", "app", "App", "core", "lib", "acme/app", "app ", ""];
const stamps = [
  "2026-01-01T00:00:00.000Z",
  "2026-02-01T00:00:00.000Z",
  "not a date",
  "2026-02-01T00:00:00Z",
];

function identity(root: string) {
  const r = random();
  if (r < 0.25) return null;
  const canonicalKey = pick(repos);
  const base: Record<string, unknown> = {
    canonicalKey,
    locator: { source: "git-remote", remoteName: "origin", remoteUrl: `git@${canonicalKey}.git` },
  };
  if (random() < 0.7)
    base.rootPath = random() < 0.6 ? root.replace(/\/packages\/core$/, "") : pick(roots);
  if (random() < 0.6) base.displayName = canonicalKey.split("/").slice(1).join("/");
  if (random() < 0.6) base.name = canonicalKey.split("/").at(-1);
  if (random() < 0.2)
    base.origin =
      random() < 0.5
        ? { canonicalKey: pick(repos) }
        : { canonicalKey: pick(repos), displayName: "Origin" };
  return base;
}

const count = Number(process.argv[2] ?? 400);
for (let index = 0; index < count; index += 1) {
  const projects = Array.from({ length: 1 + int(7) }, (_, i) => {
    const root = pick(roots);
    return {
      environmentId: pick(environments),
      id: `p${int(5)}-${i % 3}`,
      title: pick(titles),
      workspaceRoot: root,
      repositoryIdentity: identity(root),
      createdAt: pick(stamps),
      updatedAt: pick(stamps),
      isScratch: random() < 0.08,
      ...(random() < 0.25 ? { hasCustomTitle: random() < 0.8 } : {}),
      ...(random() < 0.2 ? { pinnedAt: stamps[0] } : {}),
      ...(random() < 0.2 ? { archivedAt: random() < 0.8 ? stamps[0] : null } : {}),
    };
  });
  const modes = ["repository", "repository_path", "separate"] as const;
  const mode = pick(modes);
  const overrides = Object.fromEntries(
    projects
      .filter(() => random() < 0.2)
      .map((project) => [derivePhysicalProjectKey(project as never), pick(modes)]),
  );
  const preferredEnvironmentId = random() < 0.5 ? pick(environments) : null;
  const groups = buildProjectGroups({
    projects: projects as never,
    settings: { sidebarProjectGroupingMode: mode, sidebarProjectGroupingOverrides: overrides },
    preferredEnvironmentId: preferredEnvironmentId as never,
  });
  const expected = groups.map((group) => ({
    key: group.key,
    label: group.label,
    pinned: group.pinned,
    archived: group.archived,
    representative: `${group.representative.environmentId}/${group.representative.id}`,
    members: group.memberProjectRefs.map((ref) => `${ref.environmentId}/${ref.projectId}`),
  }));
  NodeFS.writeFileSync(
    new URL(`${String(index).padStart(5, "0")}.json`, out),
    JSON.stringify({ projects, mode, overrides, preferredEnvironmentId, expected }),
  );
}
console.log(`wrote ${count} grouping cases`);
