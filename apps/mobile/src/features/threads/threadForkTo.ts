import { scopeThreadRef } from "@t3tools/client-runtime/environment";
import { errorDisplayMessage } from "@t3tools/client-runtime/errors";
import {
  isAtomCommandInterrupted,
  runAtomCommand,
  squashAtomCommandFailure,
} from "@t3tools/client-runtime/state/runtime";
import type { EnvironmentThreadShell } from "@t3tools/client-runtime/state/shell";
import {
  resolveThreadForkTargets,
  type ThreadForkTarget,
} from "@t3tools/client-runtime/state/thread-fork-targets";
import { AuthOrchestrationOperateScope } from "@t3tools/contracts/auth";
import { ThreadId } from "@t3tools/contracts/baseSchemas";
import type { ModelSelection } from "@t3tools/contracts/modelSelection";
import * as Haptics from "expo-haptics";
import { mSource, msg } from "gt-react-native";

import * as Dialog from "../../components/ui/Dialog";
import type { MessageResolver } from "../../i18n/messages";
import { uuidv4 } from "../../lib/uuid";
import { appAtomRegistry } from "../../state/atom-registry";
import { environmentServerConfigsAtom } from "../../state/server";
import { readEnvironmentScope } from "../../state/session";
import { environmentThreadShells, threadEnvironment } from "../../state/threads";
import { stickyComposerModelSelectionAtom } from "../../state/use-composer-drafts";
import { waitForThreadShell } from "./threadForkNavigation";

/**
 * "Fork to" targets for a thread row's menu. Read rather than subscribed so
 * rows don't re-render on provider status pushes; empty hides the item.
 */
export function readThreadForkTargets(
  thread: EnvironmentThreadShell,
): ReadonlyArray<ThreadForkTarget> {
  const config = appAtomRegistry.get(environmentServerConfigsAtom).get(thread.environmentId);
  // A thread without a run has nothing to carry over; starting a new thread is the same.
  if (config?.environment.capabilities.threadForkToProvider !== true || !thread.latestRun) {
    return [];
  }
  const sticky = appAtomRegistry.get(stickyComposerModelSelectionAtom);
  return resolveThreadForkTargets({
    thread,
    providers: config.providers,
    settings: config.settings,
    recentModelSelections: sticky ? [sticky] : [],
  });
}

/** Forks the conversation onto `modelSelection`; resolves with the fork once it reaches this device. */
export async function forkThreadTo(
  thread: EnvironmentThreadShell,
  modelSelection: ModelSelection,
  m: MessageResolver = mSource,
): Promise<EnvironmentThreadShell | null> {
  const title = m(msg("Could not fork thread"));
  if (!readEnvironmentScope(thread.environmentId, AuthOrchestrationOperateScope)) {
    Dialog.alert(title, m(msg("This connection cannot change threads.")));
    return null;
  }
  void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
  const forkRef = scopeThreadRef(thread.environmentId, ThreadId.make(uuidv4()));
  const result = await runAtomCommand(
    appAtomRegistry,
    threadEnvironment.forkTo,
    {
      environmentId: thread.environmentId,
      input: {
        sourceThreadId: thread.id,
        targetThreadId: forkRef.threadId,
        modelSelection,
        creationSource: "mobile",
      },
    },
    { reportFailure: false },
  );
  if (result._tag === "Failure") {
    if (!isAtomCommandInterrupted(result)) {
      const error = squashAtomCommandFailure(result);
      Dialog.alert(title, errorDisplayMessage(error, m) ?? m(msg("Try again.")));
    }
    return null;
  }
  if (!(await waitForThreadShell(forkRef))) {
    Dialog.alert(
      m(msg("Fork created")),
      m(msg("It did not reach this device. Reconnect and open it from the thread list.")),
    );
    return null;
  }
  return appAtomRegistry.get(environmentThreadShells.threadShellAtom(forkRef));
}
