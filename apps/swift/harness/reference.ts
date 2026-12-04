// The TS side of the parity check: the real client reducers, folded the way
// packages/client-runtime/src/state/{shell,threads}.ts fold stream items.
import type {
  OrchestrationV2ShellSnapshot,
  OrchestrationV2ShellStreamItem,
  OrchestrationV2ThreadProjection,
  OrchestrationV2ThreadStreamItem,
} from "@t3tools/contracts";
import { applyOrchestrationV2ProjectionEvent } from "@t3tools/client-runtime/state/orchestration-v2-projection";
import { boundedSnapshotProjection } from "@t3tools/shared/orchestrationV2BoundedSnapshot";
import { mergeOlderHistoryIntoProjection } from "../../../packages/client-runtime/src/state/threadHistoryMerge.ts";
import { deriveThreadQueueWorkflowState } from "../../../packages/client-runtime/src/state/threadWorkflows.ts";
import { presentThreadShell } from "@t3tools/client-runtime/state/models";
import { effectiveSnoozed } from "@t3tools/client-runtime/state/thread-settled";
import {
  isThreadWorking,
  sortInboxThreadsByReturn,
  sortWorkingThreadsBySend,
} from "@t3tools/client-runtime/state/thread-inbox";
import {
  sortActiveThreadsByOrderKey,
  sortPinnedThreadsByOrderKey,
  sortSettledThreads,
} from "@t3tools/client-runtime/state/thread-sort";
import {
  applyShellStreamEvent,
  mergeShellSnapshotProjects,
} from "../../../packages/client-runtime/src/state/shellReducer.ts";

export function canonical(value: unknown): string {
  return JSON.stringify(value, (_key, child) =>
    child !== null && typeof child === "object" && !Array.isArray(child)
      ? Object.fromEntries(
          Object.keys(child)
            .sort()
            .map((key) => [key, child[key]]),
        )
      : child,
  );
}

export function foldShell(items: ReadonlyArray<OrchestrationV2ShellStreamItem>) {
  let snapshot: OrchestrationV2ShellSnapshot | null = null;
  let status = "empty";
  let waiting = false;
  for (const item of items) {
    if (item.kind === "synchronized") {
      waiting = false;
      if (snapshot !== null) status = "live";
      continue;
    }
    const next =
      item.kind === "snapshot"
        ? mergeShellSnapshotProjects(
            snapshot,
            item.snapshot,
            item.resolvedRepositoryIdentityRoots === undefined
              ? undefined
              : { resolvedRepositoryIdentityRoots: item.resolvedRepositoryIdentityRoots },
          )
        : snapshot === null
          ? null
          : item.sequence > snapshot.snapshotSequence
            ? applyShellStreamEvent(snapshot, item)
            : snapshot;
    if (next === null) continue;
    snapshot = next;
    status = waiting ? "synchronizing" : "live";
  }
  return { snapshot, status };
}

type Sequenced = Extract<OrchestrationV2ThreadStreamItem, { kind: "event" | "unknown-event" }>;

export function foldThread(items: ReadonlyArray<OrchestrationV2ThreadStreamItem>) {
  let projection: OrchestrationV2ThreadProjection | null = null;
  let status = "empty";
  let lastSequence = 0;
  let waiting = false;
  let history = {
    historyCursor: null as string | null,
    hasMoreHistory: false,
    latestLocalTurnOrdinal: null as number | null,
  };

  const applyEvents = (batch: ReadonlyArray<Sequenced>) => {
    const applied = lastSequence;
    let sequence = applied;
    const fresh = [];
    for (const item of batch) {
      if (item.sequence <= sequence) continue;
      sequence = item.sequence;
      if (item.kind === "event") fresh.push(item);
    }
    if (sequence === applied) return;
    lastSequence = sequence;
    for (const { event } of fresh) {
      if (status === "deleted") return;
      if (event.type === "thread.deleted") {
        status = "deleted";
        projection = null;
        return;
      }
      if (projection === null) continue;
      const partial =
        history.hasMoreHistory || history.historyCursor !== null
          ? {
              partialTimeline: true as const,
              latestLocalTurnOrdinal: history.latestLocalTurnOrdinal,
            }
          : undefined;
      const next = applyOrchestrationV2ProjectionEvent(projection, event, partial);
      if (next === null || next === undefined || next === projection) continue;
      if (partial !== undefined && event.type === "turn-item.updated") {
        const ordinal = event.payload.ordinal;
        if (history.latestLocalTurnOrdinal === null || ordinal > history.latestLocalTurnOrdinal) {
          history = { ...history, latestLocalTurnOrdinal: ordinal };
        }
      }
      projection = next;
      status = waiting ? "synchronizing" : "live";
    }
  };

  const applyItem = (item: OrchestrationV2ThreadStreamItem) => {
    if (item.kind === "synchronized") {
      waiting = false;
      if (projection !== null && status !== "deleted") status = "live";
      return;
    }
    if (item.kind === "snapshot") {
      lastSequence = item.snapshotSequence;
      const progressive =
        item.historyCursor !== undefined ||
        item.hasMoreHistory !== undefined ||
        item.latestLocalTurnOrdinal !== undefined;
      history = progressive
        ? {
            historyCursor: item.historyCursor ?? null,
            hasMoreHistory: item.hasMoreHistory ?? false,
            latestLocalTurnOrdinal: item.latestLocalTurnOrdinal ?? null,
          }
        : { historyCursor: null, hasMoreHistory: false, latestLocalTurnOrdinal: null };
      projection = boundedSnapshotProjection(item);
      if (status !== "deleted") status = waiting ? "synchronizing" : "live";
      return;
    }
    applyEvents([item]);
  };

  let events: Sequenced[] = [];
  for (const item of items) {
    if (
      item.kind === "unknown-event" ||
      (item.kind === "event" && item.event.type !== "thread.deleted")
    ) {
      events.push(item);
      continue;
    }
    applyEvents(events);
    events = [];
    applyItem(item);
  }
  applyEvents(events);
  return { projection, status, lastSequence, history };
}

/** Fixed clock shared with the Swift side (t3-parity SIDEBAR_NOW). */
export const SIDEBAR_NOW = "2026-12-04T12:00:00.000Z";

/**
 * Sidebar shelves as apps/web/src/components/Sidebar.tsx builds them for one
 * environment: real presentThreadShell, effectiveSnoozed and sorts; the
 * project activity sort is mirrored from Sidebar.logic.ts.
 */
export function sidebarShelves(snapshot: OrchestrationV2ShellSnapshot, workingShelf = false) {
  // filterSidebarV2VisibleThreads: no archived or subagent rows.
  const threads = snapshot.threads
    .filter((raw) => raw.archivedAt === null && raw.lineage.relationshipToParent !== "subagent")
    .map((raw) => presentThreadShell("env" as never, raw));
  const byProject = new Map<string, typeof threads>();
  for (const thread of threads) {
    byProject.set(thread.projectId, [...(byProject.get(thread.projectId) ?? []), thread]);
  }
  const toMs = (value: string | null | undefined) => {
    if (!value) return null;
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? parsed : null;
  };
  const latestUserMessage = (thread: (typeof threads)[number]) =>
    toMs(thread.latestUserMessageAt) ??
    toMs(thread.updatedAt) ??
    toMs(thread.createdAt) ??
    Number.NEGATIVE_INFINITY;
  const projects = snapshot.projects
    .map((project) => {
      const own = byProject.get(project.id) ?? [];
      const timestamp =
        own.length > 0
          ? own.reduce(
              (latest, thread) => Math.max(latest, latestUserMessage(thread)),
              Number.NEGATIVE_INFINITY,
            )
          : (toMs(String(project.updatedAt ?? project.createdAt)) ?? Number.NEGATIVE_INFINITY);
      return { project, timestamp };
    })
    .sort(
      (left, right) =>
        (right.timestamp === left.timestamp ? 0 : right.timestamp > left.timestamp ? 1 : -1) ||
        left.project.title.localeCompare(right.project.title) ||
        left.project.id.localeCompare(right.project.id),
    );
  return projects.map(({ project }) => {
    const pinned = [],
      active = [],
      working = [],
      snoozed = [],
      settled = [];
    for (const thread of byProject.get(project.id) ?? []) {
      if (effectiveSnoozed(thread, { now: SIDEBAR_NOW })) snoozed.push(thread);
      else if (thread.settledOverride === "settled") settled.push(thread);
      else if (thread.pinnedAt != null) pinned.push(thread);
      else if (workingShelf && isThreadWorking(thread)) working.push(thread);
      else active.push(thread);
    }
    const ids = (list: ReadonlyArray<{ id: string }>) => list.map((thread) => thread.id);
    return {
      projectId: project.id,
      pinned: ids(sortPinnedThreadsByOrderKey(pinned)),
      active: ids(
        workingShelf ? sortInboxThreadsByReturn(active) : sortActiveThreadsByOrderKey(active),
      ),
      working: ids(sortWorkingThreadsBySend(working)),
      snoozed: ids(
        snoozed.toSorted(
          (left, right) => (toMs(left.snoozedUntil) ?? NaN) - (toMs(right.snoozedUntil) ?? NaN),
        ),
      ),
      settled: ids(sortSettledThreads(settled)),
    };
  });
}

/** The queue panel's inputs (threadWorkflows.ts), by id and text. */
export function queueSummary(projection: OrchestrationV2ThreadProjection | null) {
  if (projection === null) return null;
  const state = deriveThreadQueueWorkflowState(projection);
  return {
    activeRunId: state.activeRun?.id ?? null,
    queued: state.queuedRuns.map((entry) => ({
      runId: entry.run.id,
      messageId: entry.messageId,
      text: entry.text,
    })),
    isHeld: state.isHeld,
    canReorder: state.canReorder,
    canPromoteToSteer: state.canPromoteToSteer,
  };
}

// Verbatim from apps/web/src/components/Sidebar.logic.ts (that module needs the
// web app's environment to load); inputs come from the real presentThreadShell.
function resolveSidebarThreadStatus(thread: any): string {
  if (thread.hasPendingApprovals || thread.pendingSubagentRequest === "approval") return "approval";
  if (thread.hasPendingUserInput || thread.pendingSubagentRequest === "user_input") return "input";
  if (thread.runtime?.status === "running" && thread.blockedOnThreadWait === true) return "waiting";
  if (
    thread.runtime !== null &&
    ["preparing", "queued", "starting", "running", "waiting"].includes(thread.runtime.status)
  )
    return "working";
  if (thread.runtime?.status === "idle") return "waiting";
  if (thread.runtime?.status === "failed")
    return thread.runtime.lastErrorClass === "usage_limit" ? "limited" : "failed";
  return "ready";
}
function hasUnseenCompletion(thread: any): boolean {
  if (!thread.latestRun?.completedAt) return false;
  const completedAt = Date.parse(thread.latestRun.completedAt);
  if (Number.isNaN(completedAt)) return false;
  if (!thread.lastVisitedAt) return false;
  const lastVisitedAt = Date.parse(thread.lastVisitedAt);
  if (Number.isNaN(lastVisitedAt)) return true;
  return completedAt > lastVisitedAt;
}

/** Per-thread sidebar status and unread flag, by thread id. */
export function threadStatuses(snapshot: OrchestrationV2ShellSnapshot) {
  return Object.fromEntries(
    snapshot.threads.map((raw) => {
      const thread = presentThreadShell("env" as never, raw);
      return [
        raw.id,
        { status: resolveSidebarThreadStatus(thread), unread: hasUnseenCompletion(thread) },
      ];
    }),
  );
}
