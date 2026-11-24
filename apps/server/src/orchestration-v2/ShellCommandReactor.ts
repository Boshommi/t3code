/**
 * Runs each new `!command` row in its own fiber, not the effect outbox, which serializes a
 * thread's effects: a two-minute command must not hold up the thread's turn or Stop. Results go
 * back as `thread.shell-command.complete`; startup recovery cancels rows a server stop cut off.
 */
import { CommandId } from "@t3tools/contracts/baseSchemas";
import * as HostProcess from "@t3tools/shared/HostProcess";
import * as Cause from "effect/Cause";
import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as FiberSet from "effect/FiberSet";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import type * as Scope from "effect/Scope";
import * as Stream from "effect/Stream";

import { ProcessRunner, type ProcessRunOutput } from "../processRunner.ts";
import { forkParked } from "../serverActivation.ts";
import * as EventSink from "./EventSink.ts";
import * as Orchestrator from "./Orchestrator.ts";
import * as ProjectionStore from "./ProjectionStore.ts";
import * as ProjectStore from "./ProjectStore.ts";
import { isShellCommandTurnItem, type ShellCommandTurnItem } from "./ShellCommands.ts";

const COMMAND_TIMEOUT_SECONDS = 120;
const OUTPUT_MAX_BYTES = 64 * 1024;
const TRUNCATED_MARKER = "\n[output truncated]";

interface CommandResult {
  readonly status: "completed" | "failed";
  readonly output: string;
  readonly exitCode?: number;
  readonly outputIndicatesFailure?: boolean;
}

export class ShellCommandReactor extends Context.Service<
  ShellCommandReactor,
  {
    /** Runs every shell command recorded from now on. */
    readonly start: () => Effect.Effect<void, never, Scope.Scope>;
    /** Resolves once no command is running. For tests. */
    readonly drain: Effect.Effect<void>;
  }
>()("t3/orchestration-v2/ShellCommandReactor") {}

/** The user's shell as a login shell, so `PATH` matches what their terminal sees. */
const shellInvocation = Effect.gen(function* () {
  const platform = yield* HostProcess.Platform;
  const env = yield* HostProcess.Environment;
  return platform === "win32"
    ? { command: env.ComSpec ?? "cmd.exe", args: ["/d", "/s", "/c"] }
    : { command: env.SHELL || "/bin/sh", args: ["-lc"] };
});

function settle(output: ProcessRunOutput): CommandResult {
  const text = [output.stdout, output.stderr]
    .map((part) => part.trimEnd())
    .filter((part) => part.length > 0)
    .join("\n");
  if (output.timedOut) {
    return {
      status: "failed",
      output: `${text}\n[timed out after ${COMMAND_TIMEOUT_SECONDS}s]`.trim(),
      outputIndicatesFailure: true,
    };
  }
  if (output.code === null) {
    return { status: "failed", output: text, outputIndicatesFailure: true };
  }
  const exitCode = Number(output.code);
  return { status: exitCode === 0 ? "completed" : "failed", output: text, exitCode };
}

const RUN_FAILED: CommandResult = {
  status: "failed",
  output: "Couldn't run the command in this thread's directory.",
  outputIndicatesFailure: true,
};

const make = Effect.gen(function* () {
  const engine = yield* Orchestrator.OrchestratorV2;
  const eventSink = yield* EventSink.EventSinkV2;
  const projections = yield* ProjectionStore.ProjectionStoreV2;
  const projects = yield* ProjectStore.ProjectStoreV2;
  const runner = yield* ProcessRunner;
  const running = yield* FiberSet.make<void>();
  // A command runs once even if its running item is delivered twice.
  const claimed = new Set<ShellCommandTurnItem["id"]>();

  /** The thread's worktree, else its project root. Null when the thread is gone. */
  const workingDirectory = Effect.fn("ShellCommandReactor.workingDirectory")(function* (
    item: ShellCommandTurnItem,
  ) {
    const thread = yield* projections.findThread(item.threadId);
    if (thread === null || thread.deletedAt !== null) return null;
    if (thread.worktreePath !== null) return thread.worktreePath;
    const project = yield* projects.get(thread.projectId);
    return Option.isSome(project) ? project.value.workspaceRoot : null;
  });

  const execute = Effect.fn("ShellCommandReactor.execute")(
    function* (item: ShellCommandTurnItem) {
      const cwd = yield* workingDirectory(item);
      const shell = yield* shellInvocation;
      const result =
        cwd === null
          ? RUN_FAILED
          : yield* runner
              .run({
                command: shell.command,
                args: [...shell.args, item.input],
                cwd,
                timeout: `${COMMAND_TIMEOUT_SECONDS} seconds`,
                timeoutBehavior: "timedOutResult",
                maxOutputBytes: OUTPUT_MAX_BYTES,
                outputMode: "truncate",
                truncatedMarker: TRUNCATED_MARKER,
              })
              .pipe(
                Effect.map(settle),
                Effect.catchCauseIf(
                  (cause) => !Cause.hasInterruptsOnly(cause),
                  (cause) =>
                    Effect.logWarning("shell command failed to run", {
                      threadId: item.threadId,
                      cause: Cause.pretty(cause),
                    }).pipe(Effect.as(RUN_FAILED)),
                ),
              );
      yield* engine.dispatch({
        type: "thread.shell-command.complete",
        commandId: CommandId.make(`server:shell-command-complete:${item.id}`),
        threadId: item.threadId,
        turnItemId: item.id,
        ...result,
      });
    },
    (effect, item) =>
      effect.pipe(
        Effect.catchCauseIf(
          (cause) => !Cause.hasInterruptsOnly(cause),
          (cause) =>
            Effect.logWarning("shell command result could not be recorded", {
              threadId: item.threadId,
              cause: Cause.pretty(cause),
            }),
        ),
        Effect.ensuring(Effect.sync(() => claimed.delete(item.id))),
      ),
  );

  const start: ShellCommandReactor["Service"]["start"] = Effect.fn("ShellCommandReactor.start")(
    function* () {
      // Items an earlier process left running are runtime recovery's to cancel,
      // so only commands recorded after this cursor run. Taken before forking so
      // a command dispatched right after start is not missed.
      const cursor = yield* eventSink.latestSequence();
      const items = eventSink.stream({ afterSequence: cursor, eventType: "turn-item.updated" });
      yield* forkParked(
        Stream.runForEach(items, ({ event }) => {
          if (
            event.type !== "turn-item.updated" ||
            !isShellCommandTurnItem(event.payload) ||
            event.payload.status !== "running" ||
            claimed.has(event.payload.id)
          ) {
            return Effect.void;
          }
          claimed.add(event.payload.id);
          return FiberSet.run(running, execute(event.payload)).pipe(Effect.asVoid);
        }).pipe(
          Effect.catchCauseIf(
            (cause) => !Cause.hasInterruptsOnly(cause),
            (cause) =>
              Effect.logWarning("shell command event stream failed", {
                cause: Cause.pretty(cause),
              }),
          ),
        ),
      );
    },
    Effect.catch((cause) => Effect.logWarning("shell command reactor could not start", { cause })),
  );

  return ShellCommandReactor.of({ start, drain: FiberSet.awaitEmpty(running) });
});

export const layer = Layer.effect(ShellCommandReactor, make);
