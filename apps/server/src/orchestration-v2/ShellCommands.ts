/**
 * `!command`s from the composer: a run-less `command_execution` item the Orchestrator records
 * running and ShellCommandReactor runs. It never touches the thread's runs or reaches the agent.
 */
import { type CommandId, TurnItemId } from "@t3tools/contracts/baseSchemas";
import type {
  OrchestrationV2AppThread,
  OrchestrationV2TurnItem,
} from "@t3tools/contracts/orchestrationV2";
import type * as DateTime from "effect/DateTime";

export type ShellCommandTurnItem = Extract<
  OrchestrationV2TurnItem,
  { readonly type: "command_execution" }
>;

const ITEM_ID_PREFIX = "shell-command:";

export const shellCommandTurnItemId = (commandId: CommandId) =>
  TurnItemId.make(`${ITEM_ID_PREFIX}${commandId}`);

export const isShellCommandTurnItem = (
  item: OrchestrationV2TurnItem,
): item is ShellCommandTurnItem =>
  item.type === "command_execution" && item.runId === null && item.id.startsWith(ITEM_ID_PREFIX);

export function runningShellCommandTurnItem(input: {
  readonly thread: Pick<OrchestrationV2AppThread, "id">;
  readonly id: TurnItemId;
  readonly command: string;
  readonly now: DateTime.Utc;
}): ShellCommandTurnItem {
  return {
    id: input.id,
    threadId: input.thread.id,
    runId: null,
    nodeId: null,
    providerThreadId: null,
    providerTurnId: null,
    nativeItemRef: null,
    parentItemId: null,
    // EventSink places the row (see TurnItemPositionStore's `afterLatestRun`).
    ordinal: 0,
    status: "running",
    title: null,
    startedAt: input.now,
    completedAt: null,
    updatedAt: input.now,
    type: "command_execution",
    input: input.command,
  };
}
