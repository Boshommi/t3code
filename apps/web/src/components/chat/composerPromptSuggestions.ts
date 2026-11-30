import {
  insertRankedSearchResult,
  normalizeSearchQuery,
  scoreQueryMatch,
  type RankedSearchResult,
} from "@t3tools/shared/searchRanking";

import type { ComposerPromptHistoryEntry } from "./composerPromptHistory";

const MIN_COMPLETION_PREFIX_LENGTH = 3;

/**
 * Past prompts, newest first, each once. The open thread's entries come first
 * because the project list is cached and can miss what was just sent.
 * `projectPrompts` must already be cleaned with `recallableComposerPrompt`.
 */
export function buildPromptSuggestionCorpus(
  threadEntries: ReadonlyArray<ComposerPromptHistoryEntry>,
  projectPrompts: ReadonlyArray<string>,
): string[] {
  const seen = new Set<string>();
  const corpus: string[] = [];
  const add = (prompt: string) => {
    if (prompt.length === 0 || seen.has(prompt)) return;
    seen.add(prompt);
    corpus.push(prompt);
  };
  for (const entry of threadEntries.toReversed()) add(entry.prompt);
  for (const prompt of projectPrompts) add(prompt);
  return corpus;
}

/** The rest of the newest prompt that starts with `typed`, ignoring case. */
export function findPromptCompletion(corpus: ReadonlyArray<string>, typed: string): string | null {
  if (typed.trim().length < MIN_COMPLETION_PREFIX_LENGTH) return null;
  const typedLower = typed.toLowerCase();
  const match = corpus.find(
    (prompt) =>
      prompt.length > typed.length && prompt.slice(0, typed.length).toLowerCase() === typedLower,
  );
  return match === undefined ? null : match.slice(typed.length);
}

/** fzf-style: every space-separated term must match, contiguous matches rank higher. */
export function searchPromptSuggestions(
  corpus: ReadonlyArray<string>,
  query: string,
  limit: number,
): string[] {
  const terms = normalizeSearchQuery(query).split(/\s+/).filter(Boolean);
  if (terms.length === 0) return corpus.slice(0, limit);
  const ranked: RankedSearchResult<string>[] = [];
  corpus.forEach((prompt, index) => {
    const value = prompt.toLowerCase();
    let score = 0;
    for (const term of terms) {
      const termScore = scoreQueryMatch({
        value,
        query: term,
        exactBase: 0,
        prefixBase: 0,
        boundaryBase: 10,
        includesBase: 20,
        fuzzyBase: 100,
        ignorePosition: true,
      });
      if (termScore === null) return;
      score += termScore;
    }
    // Equal scores keep recency order.
    const tieBreaker = String(index).padStart(6, "0");
    insertRankedSearchResult(ranked, { item: prompt, score, tieBreaker }, limit);
  });
  return ranked.map((result) => result.item);
}
