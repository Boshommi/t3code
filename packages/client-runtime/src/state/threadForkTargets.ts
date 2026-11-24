import type { ProjectId } from "@t3tools/contracts/baseSchemas";
import type { ModelSelection } from "@t3tools/contracts/modelSelection";
import type { ServerProvider } from "@t3tools/contracts/server";
import {
  resolveProjectProviderInstanceEnabled,
  type ServerSettings,
} from "@t3tools/contracts/settings";

import { resolveProviderInstanceDisplayName } from "./providerInstanceDisplay.ts";

export interface ThreadForkTarget {
  readonly label: string;
  readonly modelSelection: ModelSelection;
}

/** Menu action id for a target; one target per instance, so the instance id is enough. */
export function threadForkTargetMenuId(target: ThreadForkTarget): `fork:${string}` {
  return `fork:${target.modelSelection.instanceId}`;
}

/**
 * Every instance the model picker could start a thread on: a fork has no provider
 * session for the switch policy to restrict. Each starts on the thread's model on
 * its own instance, else the user's last model there, else the instance default.
 */
export function resolveThreadForkTargets(input: {
  readonly thread: { readonly projectId: ProjectId; readonly modelSelection: ModelSelection };
  readonly providers: ReadonlyArray<ServerProvider>;
  /** Folds in project enablement overrides, as the picker does; null uses the snapshot. */
  readonly settings: Pick<ServerSettings, "providerInstances" | "projectSettingsOverrides"> | null;
  readonly recentModelSelections: ReadonlyArray<ModelSelection>;
}): ReadonlyArray<ThreadForkTarget> {
  return input.providers.flatMap((provider) => {
    const enabled = input.settings
      ? resolveProjectProviderInstanceEnabled(
          input.settings,
          input.thread.projectId,
          provider.instanceId,
        )
      : provider.enabled;
    if (!enabled || provider.availability === "unavailable" || provider.status !== "ready") {
      return [];
    }
    const hasModel = (model: string) => provider.models.some((entry) => entry.slug === model);
    const preferred = [input.thread.modelSelection, ...input.recentModelSelections].find(
      (selection) => selection.instanceId === provider.instanceId && hasModel(selection.model),
    );
    const model =
      preferred?.model ??
      provider.models.find((entry) => entry.isDefault && !entry.isCustom)?.slug ??
      provider.models.find((entry) => !entry.isCustom)?.slug ??
      provider.models[0]?.slug;
    if (model === undefined) return [];
    return [
      {
        label: resolveProviderInstanceDisplayName(provider),
        // Keep the thread's or user's options (effort, etc.) only with the model they were set for.
        modelSelection: preferred ?? { instanceId: provider.instanceId, model },
      },
    ];
  });
}
