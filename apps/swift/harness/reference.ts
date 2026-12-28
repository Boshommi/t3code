// The TS side of the parity check: the real client reducers, folded the way
// packages/client-runtime/src/state/{shell,threads}.ts fold stream items.
import "./gt.ts";
import type {
  OrchestrationV2ShellSnapshot,
  OrchestrationV2ShellStreamItem,
  OrchestrationV2ThreadProjection,
  OrchestrationV2ThreadStreamItem,
} from "@t3tools/contracts/orchestrationV2";
import {
  applyOrchestrationV2ProjectionEvent,
  applyOrchestrationV2ThreadTextDelta,
} from "@t3tools/client-runtime/state/orchestration-v2-projection";
import { boundedSnapshotProjection } from "@t3tools/shared/orchestrationV2BoundedSnapshot";
import { deriveThreadQueueWorkflowState } from "../../../packages/client-runtime/src/state/threadWorkflows.ts";
import { presentThreadShell } from "@t3tools/client-runtime/state/models";
import {
  hasUnseenCompletion,
  resolveThreadListRowStatus,
} from "../../../packages/client-runtime/src/state/threadStatus.ts";
import { partitionThreadList } from "../../../packages/client-runtime/src/state/threadList.ts";
import { adjacentGroupMembers } from "../../../packages/client-runtime/src/state/threadGroups.ts";
import { getThreadSortTimestamp } from "@t3tools/client-runtime/state/thread-sort";
import {
  applyShellStreamEventsWithStatus,
  mergeShellSnapshotProjects,
  type ShellStreamEvent,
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

/** environmentShells.ts `applyLocked`; a second subscription resumes at `resumeAt`. */
export function foldShell(items: ReadonlyArray<OrchestrationV2ShellStreamItem>, resumeAt?: number) {
  let snapshot: OrchestrationV2ShellSnapshot | null = null;
  let status = "empty";
  let needsSnapshot = false;
  let resuming = false;
  let deltas: ShellStreamEvent[] = [];
  const flush = () => {
    if (deltas.length > 0 && snapshot !== null) {
      const applied = applyShellStreamEventsWithStatus(snapshot, deltas);
      snapshot = applied.snapshot;
      needsSnapshot = applied.missingPatchTarget;
      status = "live";
    }
    deltas = [];
  };
  const apply = (item: OrchestrationV2ShellStreamItem) => {
    if (
      item.kind !== "snapshot" &&
      item.kind !== "synchronized" &&
      item.kind !== "snapshot-required"
    ) {
      deltas.push(item);
      return;
    }
    flush();
    if (needsSnapshot) return;
    if (item.kind === "snapshot-required") {
      needsSnapshot = true;
    } else if (item.kind === "synchronized") {
      if (snapshot === null) {
        needsSnapshot = true;
        return;
      }
      if (resuming && (item.throughSequence ?? 0) > snapshot.snapshotSequence) {
        snapshot = { ...snapshot, snapshotSequence: item.throughSequence! };
      }
      if (item.eventLogId !== undefined) snapshot = { ...snapshot, eventLogId: item.eventLogId };
      resuming = false;
      status = "live";
    } else {
      const roots = item.resolvedRepositoryIdentityRoots;
      if (roots === undefined) resuming = false;
      snapshot = mergeShellSnapshotProjects(
        snapshot,
        item.snapshot,
        roots === undefined ? undefined : { resolvedRepositoryIdentityRoots: roots },
      );
      status = "live";
    }
  };
  items.forEach((item, index) => {
    if (index === resumeAt) {
      flush();
      // The held rows still show while a full snapshot is asked for.
      resuming = snapshot !== null && !needsSnapshot;
      needsSnapshot = false;
    }
    if (!needsSnapshot) apply(item);
  });
  if (!needsSnapshot) flush();
  return { snapshot, status, needsSnapshot };
}

type Sequenced = Extract<
  OrchestrationV2ThreadStreamItem,
  { kind: "event" | "unknown-event" | "text-delta" }
>;

/** environmentThreads.ts `receiveItems` / `applyEventsLocked` / `applyItemLocked`. */
export function foldThread(items: ReadonlyArray<OrchestrationV2ThreadStreamItem>) {
  let projection: OrchestrationV2ThreadProjection | null = null;
  let status = "empty";
  let lastSequence = 0;
  let eventLogId: string | null = null;
  let needsSnapshot = false;
  let history = {
    historyCursor: null as string | null,
    hasMoreHistory: false,
    latestLocalTurnOrdinal: null as number | null,
  };

  const applySequenced = (item: Sequenced) => {
    if (needsSnapshot || item.sequence <= lastSequence) return;
    const partial =
      history.hasMoreHistory || history.historyCursor !== null
        ? { partialTimeline: true as const, latestLocalTurnOrdinal: history.latestLocalTurnOrdinal }
        : undefined;
    if (item.kind === "text-delta") {
      if (projection !== null && status !== "deleted") {
        const next = applyOrchestrationV2ThreadTextDelta(projection, item, partial);
        if (next === null) {
          needsSnapshot = true;
          return;
        }
        projection = next;
        status = "live";
      }
      lastSequence = item.sequence;
      return;
    }
    lastSequence = item.sequence;
    if (item.kind === "unknown-event" || status === "deleted") return;
    const { event } = item;
    if (event.type === "thread.deleted") {
      status = "deleted";
      projection = null;
      return;
    }
    if (projection === null) return;
    const next = applyOrchestrationV2ProjectionEvent(projection, event, partial);
    if (next === null || next === undefined || next === projection) return;
    if (partial !== undefined && event.type === "turn-item.updated") {
      const ordinal = event.payload.ordinal;
      if (history.latestLocalTurnOrdinal === null || ordinal > history.latestLocalTurnOrdinal) {
        history = { ...history, latestLocalTurnOrdinal: ordinal };
      }
    }
    projection = next;
    status = "live";
  };

  for (const item of items) {
    if (item.kind === "synchronized") {
      if (needsSnapshot) continue;
      eventLogId = item.eventLogId ?? eventLogId;
      if (projection !== null && status !== "deleted") status = "live";
    } else if (item.kind === "snapshot") {
      needsSnapshot = false;
      lastSequence = item.snapshotSequence;
      history = {
        historyCursor: item.historyCursor ?? null,
        hasMoreHistory: item.hasMoreHistory ?? false,
        latestLocalTurnOrdinal: item.latestLocalTurnOrdinal ?? null,
      };
      projection = boundedSnapshotProjection(item);
      if (status !== "deleted") status = "live";
    } else {
      applySequenced(item);
    }
  }
  return { projection, status, lastSequence, eventLogId, needsSnapshot, history };
}

/** Fixed clock shared with the Swift side (t3-parity SIDEBAR_NOW). */
export const SIDEBAR_NOW = "2026-12-04T12:00:00.000Z";

/**
 * Sidebar shelves, one `partitionThreadList` per project; the project activity
 * sort is mirrored from Sidebar.logic.ts `sortProjectsByActivity`.
 */
export function sidebarShelves(snapshot: OrchestrationV2ShellSnapshot, workingShelf = false) {
  const threads = snapshot.threads.map((raw) => presentThreadShell("env" as never, raw));
  const visible = partitionThreadList({ threads, now: SIDEBAR_NOW }).visibleThreads;
  const toMs = (value: unknown) => {
    const parsed = value == null ? NaN : Date.parse(String(value));
    return Number.isFinite(parsed) ? parsed : null;
  };
  return snapshot.projects
    .map((project) => {
      const own = visible.filter((thread) => thread.projectId === project.id);
      const timestamp =
        own.length > 0
          ? Math.max(...own.map((thread) => getThreadSortTimestamp(thread, "updated_at")))
          : (toMs(project.updatedAt ?? project.createdAt) ?? Number.NEGATIVE_INFINITY);
      return { project, own, timestamp };
    })
    .sort(
      (left, right) =>
        (right.timestamp === left.timestamp ? 0 : right.timestamp > left.timestamp ? 1 : -1) ||
        left.project.title.localeCompare(right.project.title) ||
        left.project.id.localeCompare(right.project.id),
    )
    .map(({ project, own }) => {
      const shelves = partitionThreadList({
        threads: own,
        now: SIDEBAR_NOW,
        workingShelfEnabled: workingShelf,
      });
      const ids = (list: ReadonlyArray<{ id: string }>) => list.map((thread) => thread.id);
      return {
        projectId: project.id,
        pinned: ids(shelves.pinnedThreads),
        active: ids(shelves.activeThreads),
        working: ids(shelves.workingThreads),
        snoozed: ids(shelves.snoozedThreads),
        settled: ids(adjacentGroupMembers(shelves.settledThreads)),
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
      stopBlocksPromotion: entry.stopBlocksPromotion,
      startsOwnTurn: entry.startsOwnTurn,
    })),
    isHeld: state.isHeld,
    canSendNow: state.canSendNow,
    promoteSkipsCompaction: state.promoteSkipsCompaction,
    canPromoteToSteer: state.canPromoteToSteer,
  };
}

/** Per-thread sidebar status and unread flag, by thread id. */
export function threadStatuses(snapshot: OrchestrationV2ShellSnapshot) {
  return Object.fromEntries(
    snapshot.threads.map((raw) => {
      const thread = presentThreadShell("env" as never, raw);
      return [
        raw.id,
        { status: resolveThreadListRowStatus(thread), unread: hasUnseenCompletion(thread) },
      ];
    }),
  );
}
