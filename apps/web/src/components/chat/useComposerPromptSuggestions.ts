import type { EnvironmentId, ProjectId } from "@t3tools/contracts";
import { useGT } from "gt-react";
import { useState } from "react";

import { useMediaQuery } from "../../hooks/useMediaQuery";
import type { TimelineEntry } from "../../session-logic";
import { orchestrationEnvironment } from "../../state/orchestration";
import { useEnvironmentQuery } from "../../state/query";
import type { ComposerCommandItem } from "./ComposerCommandMenu";
import {
  buildComposerPromptHistoryEntries,
  recallableComposerPrompt,
} from "./composerPromptHistory";
import {
  buildPromptSuggestionCorpus,
  findPromptCompletion,
  searchPromptSuggestions,
} from "./composerPromptSuggestions";

const PROMPT_SEARCH_RESULT_LIMIT = 30;
// Older prompts of the open thread are already in the project list, so the
// thread only adds what was sent since that list was fetched.
const THREAD_MESSAGES_SCANNED = 40;

/**
 * Past prompts of the project: the rest of the newest one that starts with the
 * draft, shown after the caret, and the fuzzy search the keybinding opens in
 * the composer menu. The project's list is fetched once and matched locally,
 * so typing never waits on the network.
 */
export function useComposerPromptSuggestions(input: {
  readonly environmentId: EnvironmentId;
  readonly projectId: ProjectId | null;
  /** False while the composer answers a question or approval instead of holding a prompt. */
  readonly available: boolean;
  readonly focused: boolean;
  readonly prompt: string;
  /** An open `@`, `/`, `$` or `#` menu owns the keyboard, so no completion shows. */
  readonly triggerActive: boolean;
  readonly draftTargetKey: string;
  readonly threadEntries: ReadonlyArray<TimelineEntry>;
}) {
  const gt = useGT();
  // Keyed by draft target so a search left open does not follow a thread switch.
  const [searchTargetKey, setSearchTargetKey] = useState<string | null>(null);
  const searchOpen = input.available && searchTargetKey === input.draftTargetKey;
  // Tab accepts the completion, so it is offered only where a keyboard is likely.
  const hasFinePointer = useMediaQuery("(any-pointer: fine)");
  const wantsCompletion =
    input.available &&
    hasFinePointer &&
    input.focused &&
    !searchOpen &&
    !input.triggerActive &&
    input.prompt.trim().length > 0;

  // Fetched only once the composer is in use, so browsing projects over a
  // relay does not download every project's prompt list.
  const recentPrompts = useEnvironmentQuery(
    input.projectId === null || !(input.focused || searchOpen)
      ? null
      : orchestrationEnvironment.recentPrompts({
          environmentId: input.environmentId,
          input: { projectId: input.projectId },
        }),
  );
  // Depends only on the fetched list, so the compiler caches it across the
  // per-delta renders of a streaming turn.
  const projectPrompts = (recentPrompts.data?.prompts ?? []).map((text) =>
    recallableComposerPrompt(text),
  );
  // Built only while a suggestion can show: the thread's entries change on
  // every streamed delta.
  const corpus =
    searchOpen || wantsCompletion
      ? buildPromptSuggestionCorpus(
          buildComposerPromptHistoryEntries(
            input.threadEntries
              .flatMap((entry) => (entry.kind === "message" ? [entry.message] : []))
              .slice(-THREAD_MESSAGES_SCANNED)
              // Only the text is inserted, so mention chips without their records are dropped.
              .map((message) => ({ ...message, context: undefined })),
          ),
          projectPrompts,
        )
      : [];

  const items: ComposerCommandItem[] = searchOpen
    ? searchPromptSuggestions(corpus, input.prompt, PROMPT_SEARCH_RESULT_LIMIT).map((prompt) => ({
        id: `prompt:${prompt}`,
        type: "prompt",
        prompt,
        label: prompt.replace(/\s+/g, " "),
        description: "",
      }))
    : [];

  return {
    inlineCompletion: wantsCompletion ? findPromptCompletion(corpus, input.prompt) : null,
    search: {
      open: searchOpen,
      items,
      emptyState: recentPrompts.isPending
        ? gt("Loading past prompts...")
        : gt("No matching prompts."),
      listLabel: gt("Past prompts"),
      toggle: () => {
        if (!input.available) return;
        setSearchTargetKey(searchOpen ? null : input.draftTargetKey);
      },
      close: () => setSearchTargetKey(null),
    },
  };
}
