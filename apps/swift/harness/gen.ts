// Differential fuzz cases for the Swift reducers.
//
// Each case is a raw stream (exactly what the Swift client receives) built
// from recorded real snapshots: a thread is rebuilt from an empty projection
// through entity events, mixed with mutations that hit every reducer branch.
// The expected result comes from the real TS reducers on schema-decoded input,
// re-encoded through the contract schemas.
//
//   node harness/gen.ts [cases-per-thread=4] [seed=1]
import * as NodeFS from "node:fs";
import { OrchestrationV2ThreadHistoryPage, isKnownOrchestrationV2EventType, OrchestrationV2ShellStreamItem, OrchestrationV2ThreadStreamItem } from "@t3tools/contracts/orchestrationV2";
import * as Schema from "effect/Schema";
import {
  canonical,
  foldShell,
  foldThread,
  queueSummary,
  sidebarShelves,
  threadStatuses,
} from "./reference.ts";
import {
  mergeOlderHistoryIntoProjection,
  mergeOlderSubagentsIntoProjection,
} from "../../../packages/client-runtime/src/state/threadHistoryMerge.ts";

const casesPerThread = Number(process.argv[2] ?? 4);
let seed = Number(process.argv[3] ?? 1);
const random = () => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return seed / 2147483648;
};
const chance = (p: number) => random() < p;
const pick = <T>(items: ReadonlyArray<T>): T => items[Math.floor(random() * items.length)]!;
const shuffleNear = <T>(items: T[]): T[] => {
  // Mostly ordered, like a real stream, with occasional local swaps.
  for (let index = 1; index < items.length; index += 1) {
    if (chance(0.08)) [items[index - 1], items[index]] = [items[index]!, items[index - 1]!];
  }
  return items;
};

const fixtures = new URL("../fixtures/", import.meta.url);
const casesDir = new URL("cases/", fixtures);
NodeFS.rmSync(casesDir, { recursive: true, force: true });
NodeFS.mkdirSync(casesDir, { recursive: true });

// Effect RPC's JSON serialization decodes through `Schema.toCodecJson`.
const ThreadItemJson = Schema.toCodecJson(OrchestrationV2ThreadStreamItem);
const ShellItemJson = Schema.toCodecJson(OrchestrationV2ShellStreamItem);
const decodeThreadItem = Schema.decodeUnknownSync(ThreadItemJson);
const decodeShellItem = Schema.decodeUnknownSync(ShellItemJson);
const decodes = (decode: (item: unknown) => unknown) => (item: unknown) => {
  try {
    decode(item);
    return true;
  } catch {
    return false;
  }
};
const isThreadItem = decodes(decodeThreadItem);
// Unknown events decode to a placeholder that cannot be encoded; keep them raw.
const isKnownEvent = (event: any) =>
  isKnownOrchestrationV2EventType(event.type) &&
  !(
    event.type === "turn-item.updated" &&
    !decodes(decodeThreadItem)({ kind: "event", sequence: 1, event })
  );
const isShellItem = decodes(decodeShellItem);
// Encode through the stream-item schemas: their projection is the wire variant.
const encodeThreadItem = Schema.encodeSync(ThreadItemJson);
const encodeShellItem = Schema.encodeSync(ShellItemJson);
const encodeProjection = (projection: any) =>
  (encodeThreadItem({ kind: "snapshot", snapshotSequence: 0, projection }) as any).projection;
const encodeShell = (snapshot: any) =>
  (encodeShellItem({ kind: "snapshot", snapshot }) as any).snapshot;

const ENTITY_EVENTS: ReadonlyArray<readonly [string, string]> = [
  ["runs", "run.updated"],
  ["attempts", "run-attempt.updated"],
  ["nodes", "node.updated"],
  ["subagents", "subagent.updated"],
  ["providerSessions", "provider-session.updated"],
  ["providerThreads", "provider-thread.updated"],
  ["providerTurns", "provider-turn.updated"],
  ["runtimeRequests", "runtime-request.updated"],
  ["messages", "message.updated"],
  ["plans", "plan.updated"],
  ["checkpointScopes", "checkpoint-scope.created"],
  ["checkpoints", "checkpoint.captured"],
  ["contextHandoffs", "context-handoff.updated"],
  ["contextTransfers", "context-transfer.updated"],
];
const THREAD_EVENTS = [
  "thread.metadata-updated",
  "thread.pinned",
  "thread.settled",
  "thread.visited",
  "thread.marked-unread",
  "thread.active-reordered",
  "thread.pull-request-synced",
  "thread.issue-synced",
  "thread.tags-updated",
  "thread.tool-overrides-updated",
  "thread.guest-share-updated",
  "thread.runtime-mode-updated",
];
const RUN_STATUSES = ["running", "completed", "cancelled", "rolled_back", "interrupted", "queued"];

let caseCount = 0;
let rejected = 0;
const rejectedKinds = new Map<string, number>();
const reject = (item: any) => {
  rejected += 1;
  const kind = String(item.event?.type ?? item.kind);
  rejectedKinds.set(kind, (rejectedKinds.get(kind) ?? 0) + 1);
};
const clone = <T>(value: T): T => structuredClone(value);

function writeCase(
  kind: "thread" | "shell" | "history",
  items: unknown[],
  expected: string,
  extra: Record<string, unknown> = {},
) {
  const name = String(caseCount++).padStart(5, "0");
  NodeFS.writeFileSync(new URL(`${name}.json`, casesDir), JSON.stringify({ kind, items, ...extra }));
  NodeFS.writeFileSync(new URL(`${name}.expected`, casesDir), expected);
}

function threadCase(snapshot: any) {
  const real = snapshot.projection;
  const threadId = real.thread.id;
  const base: any = { ...clone(real), visibleTurnItems: [] };
  for (const key of [...ENTITY_EVENTS.map(([key]) => key), "turnItems"]) {
    if (Array.isArray(base[key])) base[key] = [];
  }
  const partial = chance(0.3);
  const snapshotItem: any = { kind: "snapshot", snapshotSequence: 0, projection: base };
  if (partial) {
    snapshotItem.hasMoreHistory = true;
    snapshotItem.historyCursor = "cursor";
    snapshotItem.latestLocalTurnOrdinal = chance(0.5) ? null : 0;
  }

  let sequence = 0;
  let clock = Date.parse(real.updatedAt) - 1_000_000;
  const event = (type: string, payload: unknown, extra: Record<string, unknown> = {}) => ({
    kind: "event",
    sequence: ++sequence,
    event: {
      id: `evt-${sequence}`,
      threadId,
      occurredAt: new Date((clock += 1000)).toISOString(),
      type,
      payload,
      ...extra,
    },
  });

  const body: any[] = [];
  for (const [key, type] of ENTITY_EVENTS) {
    for (const entity of real[key] ?? []) {
      body.push(event(type, entity));
      if (key === "providerTurns" && chance(0.5)) {
        // A later update without usage must keep the usage already known.
        const { tokenUsage: _dropped, ...rest } = entity;
        body.push(event(type, { ...rest, status: "completed" }));
      }
    }
  }
  const items: any[] = real.turnItems ?? [];
  for (const item of items) {
    if (item.type === "assistant_message" && item.text.length > 8 && chance(0.4)) {
      // Streaming with `acceptTextDeltas`: a running message and item grow by chunks.
      const live = { ...item, text: "", status: "running", streaming: true, completedAt: null };
      const message = real.messages.find((entry: any) => entry.id === item.messageId);
      if (message) body.push(event("message.updated", { ...message, text: "", streaming: true }));
      body.push(event("turn-item.updated", live));
      let offset = 0;
      while (offset < item.text.length) {
        const chunk = item.text.slice(offset, offset + 1 + Math.floor(random() * 80));
        const done = offset + chunk.length === item.text.length;
        const target =
          message && chance(0.8)
            ? { target: "message", id: message.id, mirrorItemId: item.id }
            : { target: "turn-item", id: item.id };
        body.push({
          kind: "text-delta",
          sequence: ++sequence,
          ...target,
          offset: chance(0.01) ? offset + 1 : offset,
          chunk,
          occurredAt: new Date((clock += 1000)).toISOString(),
          ...(chance(0.3) ? { updatedAt: item.updatedAt } : {}),
          ...(done && chance(0.5) ? { done: true } : {}),
        });
        offset += chunk.length;
        if (message && target.target === "turn-item") break;
      }
    } else if (typeof item.text === "string" && item.text.length > 8 && chance(0.5)) {
      // Streaming: the same item grows chunk by chunk.
      const steps = 1 + Math.floor(random() * 4);
      for (let step = 1; step <= steps; step += 1) {
        body.push(
          event("turn-item.updated", {
            ...item,
            text: item.text.slice(0, Math.ceil((item.text.length * step) / (steps + 1))),
          }),
        );
      }
    }
    body.push(event("turn-item.updated", item));
  }
  if (chance(0.6)) shuffleNear(body);

  const mutations: any[] = [];
  const runs = real.runs ?? [];
  const attempts = real.attempts ?? [];
  for (let count = 0; count < 6 + Math.floor(random() * 10); count += 1) {
    const roll = random();
    if (roll < 0.12 && runs.length > 0) {
      mutations.push(event("run.updated", { ...pick(runs), status: pick(RUN_STATUSES) }));
    } else if (roll < 0.2 && runs.length > 0) {
      // Queued runs: positions, held queues, and runs sharing one position.
      const source = pick(runs);
      mutations.push(
        event("run.updated", {
          ...source,
          id: chance(0.5) ? source.id : `${source.id}-q${count}`,
          ordinal: source.ordinal + count,
          status: "queued",
          queuePosition: chance(0.3) ? null : 1 + Math.floor(random() * 4),
          queueHeld: chance(0.3),
        }),
      );
    } else if (roll < 0.3 && attempts.length > 0) {
      mutations.push(event("run-attempt.updated", { ...pick(attempts), status: "superseded" }));
    } else if (roll < 0.42 && items.length > 0) {
      const source = pick(items);
      const type = chance(0.5) ? "run_interrupt_request" : "run_interrupt_result";
      const { text: _text, ...rest } = source;
      mutations.push(
        event("turn-item.updated", {
          ...rest,
          id: `${source.id}-${type}-${count}`,
          type,
          message: "stop",
          ...(chance(0.2) ? { status: "cancelled" } : {}),
          ordinal: source.ordinal + (chance(0.5) ? 0 : 1),
        }),
      );
    } else if (roll < 0.5 && items.length > 0) {
      const source = items.find((item: any) => item.type === "user_message") ?? pick(items);
      mutations.push(event("turn-item.updated", { ...source, inputIntent: "queued_turn" }));
    } else if (roll < 0.62) {
      mutations.push(event(pick(THREAD_EVENTS), { ...real.thread, title: `t${count}` }));
    } else if (roll < 0.68 && (real.providerSessions ?? []).length > 0) {
      mutations.push(
        event("provider-session.detached", {
          providerSessionId: pick(real.providerSessions as any[]).id,
          detachedAt: real.updatedAt,
          reason: "fuzz",
        }),
      );
    } else if (roll < 0.74 && runs.length > 0) {
      mutations.push(
        event("run.background-work-cancelled", {
          runId: pick(runs).id,
          restartCancelledBackgroundWork: chance(0.5)
            ? []
            : [{ kind: "shell", label: "server" }],
        }),
      );
    } else if (roll < 0.8) {
      mutations.push(event("totally.unknown-event", { anything: count }));
    } else if (roll < 0.86) {
      mutations.push({ ...event("thread.visited", real.thread) });
      mutations.at(-1).event.threadId = "other-thread";
    } else if (roll < 0.92 && body.length > 0) {
      // Duplicate (already-applied) sequence: must be ignored.
      mutations.push({ ...pick(body), sequence: Math.max(1, sequence - 3) });
    } else if (roll < 0.95 && runs.length > 0) {
      mutations.push(
        event("run.output-submitted", { runId: pick(runs).id, output: { value: count, submittedAt: real.updatedAt } }),
      );
    } else if (roll < 0.97) {
      mutations.push(event("thread.visit-recorded", { lastVisitedAt: real.updatedAt, opens: [] }));
    } else if (roll < 0.98) {
      mutations.push(event("thread.metadata-updated", real.thread, { cleanup: true }));
    } else {
      mutations.push({ kind: "synchronized", ...(chance(0.7) ? { eventLogId: "log-1" } : {}) });
    }
  }

  // A steer returned to the queue, then delivered: its message leaves and rejoins the timeline.
  if (chance(0.3) && runs.length > 0) {
    const run = pick(runs as any[]);
    const input = items.find((item) => item.type === "user_message" && item.runId === run.id);
    if (input) {
      body.push(event("run.updated", { ...run, status: "queued", startedAt: null }));
      body.push(event("turn-item.updated", { ...input, inputIntent: "queued_turn" }));
      body.push(event("run.updated", { ...run, status: chance(0.8) ? "running" : "cancelled" }));
    }
  }

  // Queue scenario: several queued runs sharing positions (ties), sometimes
  // behind a steerable running turn.
  if (chance(0.5) && runs.length > 0) {
    const source = runs[runs.length - 1];
    const top = Math.max(...runs.map((run: any) => run.ordinal));
    for (let q = 0; q < 3 + Math.floor(random() * 3); q += 1) {
      mutations.push(
        event("run.updated", {
          ...source,
          id: `${source.id}-queue-${q}`,
          ordinal: top + 1 + Math.floor(random() * 3),
          status: "queued",
          ...pick([{ queuePosition: null }, { queuePosition: 1 }, { queuePosition: 2 }, {}]),
          queueHeld: chance(0.2),
          ...(chance(0.2) ? { freshContext: true } : {}),
        }),
      );
    }
    if (chance(0.3)) {
      const message = pick(real.messages as any[]);
      const text = pick(["/compact", "/context all", "/src/a.ts", " /COMPACT "]);
      if (message) {
        mutations.push(event("message.updated", { ...message, text, attachments: [] }));
        mutations.push(event("run.updated", { ...source, status: pick(["starting", "running"]) }));
      }
    }
    const attempt = (real.attempts ?? []).find((candidate: any) => candidate.runId === source.id);
    const turn = (real.providerTurns ?? [])[0];
    if (attempt && turn && chance(0.6)) {
      mutations.push(
        event("run.updated", { ...source, status: "running", activeAttemptId: attempt.id }),
      );
      mutations.push(
        event("provider-turn.updated", { ...turn, runAttemptId: attempt.id, status: "running" }),
      );
    }
  }
  const stream: any[] = [snapshotItem, ...body];
  for (const mutation of mutations) {
    stream.splice(1 + Math.floor(random() * stream.length), 0, mutation);
  }
  if (chance(0.05))
    stream.push(event("thread.deleted", { ...real.thread, deletedAt: real.updatedAt }));

  // Re-encode through the schema: a real server never sends excess properties.
  const valid = stream
    .filter((item) => {
      if (isThreadItem(item)) return true;
      reject(item);
      return false;
    })
    .map((item) =>
      item.kind === "event" && !isKnownEvent(item.event)
        ? item
        : encodeThreadItem(decodeThreadItem(item)),
    );
  const decoded = valid.map((item) => decodeThreadItem(item));
  const result = foldThread(decoded);
  const expected = canonical({
    ...result,
    projection: result.projection === null ? null : encodeProjection(result.projection),
    queue: queueSummary(result.projection),
  });
  writeCase("thread", valid, expected);
}

const isoNear = (hours: number) =>
  new Date(Date.parse("2026-12-04T12:00:00.000Z") + hours * 3_600_000).toISOString();
// Moves a thread between sidebar shelves and reorders it.
function sidebarMutation(): Record<string, unknown> {
  if (chance(0.15)) return { group: chance(0.3) ? null : { id: pick(["g1", "g2"]), name: "G" } };
  if (chance(0.1))
    return {
      latestRunPermissionDenied: chance(0.7),
      pendingGuestMessageCount: chance(0.7) ? 0 : 2,
      latestRunQuiet: chance(0.3),
      lastResultAt: isoNear(-random() * 10),
    };
  if (chance(0.1))
    return {
      pendingBackgroundTasks: [
        {
          taskId: "task",
          kind: pick(["command", "monitor", "subagent", "background_task"]),
          label: "work",
          description: "work",
          startedAt: isoNear(-2),
          ...(chance(0.3) ? { awaited: true } : {}),
          ...(chance(0.4)
            ? { needsUserAction: true, needsUserActionAt: isoNear(-random() * 60) }
            : {}),
        },
      ],
    };
  const roll = random();
  if (roll < 0.2)
    return {
      settledOverride: null,
      settledAt: null,
      pinnedAt: isoNear(-random() * 50),
      pinOrderKey: chance(0.6) ? `a${Math.floor(random() * 30)}` : null,
    };
  if (roll < 0.4)
    return {
      settledOverride: null,
      settledAt: null,
      pinnedAt: null,
      activeOrderKey: chance(0.5) ? `k${Math.floor(random() * 30)}` : null,
      ...(chance(0.6) ? { activeOrderAt: isoNear(-random() * 90) } : {}),
      unsettledAt: isoNear(-random() * 90),
    };
  if (roll < 0.55) return { snoozedUntil: isoNear(random() * 40 - 20), snoozedAt: isoNear(-30) };
  if (roll < 0.7)
    return { settledOverride: "settled", settledAt: chance(0.5) ? isoNear(-random() * 200) : null };
  if (roll < 0.8)
    return {
      latestUserMessageAt: isoNear(-random() * 300),
      ...(chance(0.5) ? { latestUserAuthoredMessageAt: isoNear(-random() * 300) } : {}),
    };
  if (roll < 0.9) {
    const status = pick(["running", "completed", "failed", "idle", "starting", "waiting"]);
    return {
      status,
      ...pick([
        {},
        ...[null, "running", "waiting", "starting"].map((activityRunStatus) => ({
          activityRunStatus,
        })),
      ]),
      pendingRuntimeRequest: chance(0.6)
        ? null
        : {
            id: `request-${Math.floor(random() * 1000)}`,
            kind: pick(["command", "user_input", "auth_refresh", "permission"]),
            createdAt: isoNear(-1),
            ...(chance(0.5) ? { blocking: chance(0.5) } : {}),
          },
      lastErrorClass: pick([null, "usage_limit", "provider_error"]),
      blockedOnThreadWait: chance(0.3),
      latestRunCompletedAt: chance(0.6) ? isoNear(-random() * 10) : null,
      lastVisitedAt: pick([null, isoNear(-5), isoNear(-20)]),
    };
  }
  return {};
}

function shellCase(shell: any) {
  const snapshot = shell.snapshot;
  let sequence = snapshot.snapshotSequence;
  const stream: any[] = [clone(shell)];
  const threads: any[] = snapshot.threads;
  const projects: any[] = snapshot.projects;
  for (let count = 0; count < 20 + Math.floor(random() * 40); count += 1) {
    const roll = random();
    const next = chance(0.1) ? sequence - 1 : ++sequence;
    if (roll < 0.55 && threads.length > 0) {
      const thread = pick(threads);
      stream.push({
        kind: "thread.updated",
        sequence: next,
        location: chance(0.8) ? "active" : "archive",
        thread: chance(0.15)
          ? thread
          : { ...thread, title: `title-${count}`, ...sidebarMutation() },
      });
    } else if (roll < 0.6 && threads.length > 0) {
      stream.push({
        kind: "thread.removed",
        sequence: next,
        location: "active",
        threadId: pick(threads).id,
      });
    } else if (roll < 0.7 && projects.length > 0) {
      const project = pick(projects);
      stream.push({
        kind: "project.updated",
        sequence: next,
        project: chance(0.5)
          ? { ...project, repositoryIdentity: null }
          : { ...project, title: `p${count}` },
      });
    } else if (roll < 0.73 && projects.length > 0) {
      stream.push({ kind: "project.removed", sequence: next, projectId: pick(projects).id });
    } else if (roll < 0.8 && projects.length > 0) {
      const project = pick(projects);
      stream.push({
        kind: "snapshot",
        snapshot: {
          ...snapshot,
          threads: [],
          archivedThreads: [],
          projects: projects.map((candidate) =>
            candidate.id === project.id ? { ...candidate, repositoryIdentity: null } : candidate,
          ),
        },
        resolvedRepositoryIdentityRoots: chance(0.5) ? [project.workspaceRoot] : [],
      });
    } else if (roll < 0.82) {
      stream.push({
        kind: "snapshot",
        snapshot: { ...clone(snapshot), snapshotSequence: sequence },
      });
    } else if (roll < 0.9 && threads.length > 0) {
      stream.push({
        kind: "thread.patched",
        sequence: next,
        location: chance(0.9) ? "active" : "archive",
        threadId: chance(0.98) ? pick(threads).id : "thread-not-held",
        patch: chance(0.1) ? {} : { title: `patched-${count}`, ...sidebarMutation() },
      });
    } else if (roll < 0.93) {
      stream.push({ kind: "cursor", sequence: next });
    } else if (roll < 0.935) {
      stream.push({ kind: "snapshot-required" });
    } else {
      stream.push({
        kind: "synchronized",
        ...(chance(0.5) ? { throughSequence: sequence + Math.floor(random() * 3) } : {}),
        ...(chance(0.5) ? { eventLogId: "log-1" } : {}),
      });
    }
  }
  // Status sweep: every request kind × blocking × runtime combination lands
  // on some thread, so each branch of the status rules is compared.
  const kinds = [null, "user_input", "command", "auth_refresh"];
  const blockings = [true, false, undefined];
  const runtimes: Array<[string, string | null]> = [
    ["running", "running"],
    ["running", null],
    ["idle", null],
    ["failed", null],
    ["completed", null],
    ["waiting", "waiting"],
  ];
  let sweep = 0;
  for (const kind of kinds)
    for (const blocking of blockings)
      for (const [status, activity] of runtimes) {
        if (threads.length === 0 || !chance(0.5)) continue;
        const thread = threads[sweep++ % threads.length];
        stream.push({
          kind: "thread.updated",
          sequence: ++sequence,
          location: "active",
          thread: {
            ...thread,
            status,
            activityRunStatus: activity,
            latestRunId: thread.latestRunId ?? "run-sweep",
            lastErrorClass: chance(0.5) ? "usage_limit" : null,
            blockedOnThreadWait: chance(0.3),
            pendingRuntimeRequest:
              kind === null
                ? null
                : {
                    id: `request-${sweep}`,
                    kind,
                    createdAt: isoNear(-1),
                    ...(blocking === undefined ? {} : { blocking }),
                  },
          },
        });
      }
  const valid = stream
    .filter((item) => {
      if (isShellItem(item)) return true;
      reject(item);
      return false;
    })
    .map((item) => encodeShellItem(decodeShellItem(item)));
  const resumeAt = Math.floor(random() * valid.length * 2);
  const result = foldShell(
    valid.map((item) => decodeShellItem(item)),
    resumeAt,
  );
  writeCase(
    "shell",
    valid,
    canonical({
      ...result,
      snapshot: result.snapshot === null ? null : encodeShell(result.snapshot),
      shelves: result.snapshot === null ? [] : sidebarShelves(result.snapshot),
      workingShelves: result.snapshot === null ? [] : sidebarShelves(result.snapshot, true),
      statuses: result.snapshot === null ? {} : threadStatuses(result.snapshot),
    }),
    { resumeAt },
  );
}

const PageJson = Schema.toCodecJson(OrchestrationV2ThreadHistoryPage);
const decodePage = Schema.decodeUnknownSync(PageJson);

// A bounded snapshot (the tail of a real thread) merged with an older page
// built from its head: duplicates, overlap with the tail, and unknown rows.
function historyCase(snapshot: any) {
  const rows: any[] = snapshot.projection.visibleTurnItems;
  if (rows.length < 6) return;
  const split = 1 + Math.floor(random() * (rows.length - 2));
  const tail = rows.slice(split).map((row: any, position: number) => ({ ...row, position }));
  const bounded = {
    ...snapshot,
    projection: { ...snapshot.projection, visibleTurnItems: tail },
    historyCursor: "cursor-1",
    hasMoreHistory: true,
    latestLocalTurnOrdinal: null,
  };
  let older = rows.slice(Math.max(0, split - 1 - Math.floor(random() * 40)), split);
  // Overlap with the window, also deeper in it, as a page beside a stale cursor does.
  if (chance(0.3) && tail.length > 0) older = [...older, ...tail.slice(0, 1 + Math.floor(random() * 4))];
  if (chance(0.15)) older = older.filter(() => chance(0.7));
  if (chance(0.2)) {
    const run = pick(snapshot.projection.runs as any[]);
    const runs = snapshot.projection.runs.map((entry: any) =>
      entry.id === run?.id ? { ...entry, status: "rolled_back" } : entry,
    );
    bounded.projection = { ...bounded.projection, runs };
  }
  if (chance(0.3) && older.length > 0) older = [...older, older[0]]; // duplicate row
  // A real bounded snapshot only carries the window's items; keep a few head
  // items anyway so the "already known" branch runs too.
  const headIds = new Set(rows.slice(0, split).map((row: any) => row.sourceItemId));
  const keep = new Set([...headIds].filter(() => chance(0.15)));
  let turnItems = bounded.projection.turnItems.filter(
    (item: any) => !headIds.has(item.id) || keep.has(item.id),
  );
  if (chance(0.5) && older.length > 0) {
    // An interrupt request the window knows, paged in with a stale copy: the
    // merge must take the window's item.
    const base = older[0].item;
    const id = `${base.id}-interrupt`;
    const current = { ...base, id, type: "run_interrupt_request", message: "current" };
    delete current.text;
    turnItems = [...turnItems, current];
    older = [
      {
        ...older[0],
        sourceItemId: id,
        visibility: "local",
        item: { ...current, message: "stale" },
      },
      ...older,
    ];
  }
  bounded.projection = { ...bounded.projection, turnItems };
  const page = {
    snapshotSequence: snapshot.snapshotSequence,
    items: older,
    nextCursor: chance(0.5) ? "cursor-2" : null,
    hasMoreHistory: chance(0.5),
    ...(chance(0.5) ? { subagents: snapshot.projection.subagents } : {}),
  };
  if (chance(0.5)) bounded.projection = { ...bounded.projection, subagents: [] };
  let decodedPage;
  try {
    decodedPage = decodePage(page);
  } catch {
    reject({ kind: "history-page" });
    return;
  }
  const encodedPage = Schema.encodeSync(PageJson)(decodedPage);
  const decodedSnapshot = decodeThreadItem(bounded) as any;
  const folded = foldThread([decodedSnapshot]);
  const merged = mergeOlderSubagentsIntoProjection(
    mergeOlderHistoryIntoProjection(folded.projection!, decodedPage.items),
    decodedPage.subagents,
  );
  writeCase(
    "history",
    [encodeThreadItem(decodedSnapshot), { kind: "history-page", page: encodedPage }],
    canonical({
      ...folded,
      projection: encodeProjection(merged),
      history: {
        historyCursor: decodedPage.nextCursor,
        hasMoreHistory: decodedPage.hasMoreHistory,
        latestLocalTurnOrdinal: folded.history.latestLocalTurnOrdinal,
      },
    }),
  );
}

const shell = JSON.parse(NodeFS.readFileSync(new URL("shell.json", fixtures), "utf8"));
// A small recording still has to exercise ordering: list copies of its threads.
const recorded: any[] = shell.snapshot.threads;
for (let index = 0; recorded.length > 0 && shell.snapshot.threads.length < 12; index += 1) {
  const source = recorded[index % recorded.length];
  shell.snapshot.threads = [
    ...shell.snapshot.threads,
    {
      ...source,
      id: `copy-${index % 3 === 0 ? "B" : "a"}${index}`,
      createdAt: isoNear(-random() * 200),
      lineage:
        index === 5 ? { ...source.lineage, sideChat: true } : source.lineage,
    },
  ];
}
for (let index = 0; index < 150; index += 1) shellCase(shell);
const threadFiles = NodeFS.readdirSync(new URL("threads/", fixtures));
for (const file of threadFiles) {
  const snapshot = JSON.parse(NodeFS.readFileSync(`${fixtures.pathname}threads/${file}`, "utf8"));
  // The real snapshot itself must round-trip unchanged.
  const decoded = foldThread([decodeThreadItem(snapshot)]);
  writeCase(
    "thread",
    [snapshot],
    canonical({
      ...decoded,
      projection: encodeProjection(decoded.projection!),
      queue: queueSummary(decoded.projection),
    }),
  );
  for (let index = 0; index < casesPerThread; index += 1) threadCase(snapshot);
  for (let index = 0; index < casesPerThread; index += 1) historyCase(snapshot);
}
console.log(`${caseCount} cases written, ${rejected} generated items rejected by the schema`, rejectedKinds);
