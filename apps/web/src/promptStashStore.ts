import { type EnvironmentId, PromptStashEntry } from "@t3tools/contracts";
import * as Schema from "effect/Schema";
import { create } from "zustand";

import { type PersistedComposerImageAttachment } from "./composerDraftStore";
import { createMemoryStorage, type StateStorage } from "./lib/storage";

export type { PromptStashEntry };

export const PROMPT_STASH_STORAGE_KEY = "t3code:prompt-stash:v2";
const LEGACY_PROMPT_STASH_STORAGE_KEY = "t3code:prompt-stash:v1";
const PROMPT_STASH_STORAGE_VERSION = 2;
/** Which server each browser entry is migrating to. The desktop app merges it like the stash. */
const PROMPT_STASH_MIGRATION_TARGETS_STORAGE_KEY = "t3code:prompt-stash:migration-targets:v1";

export const MAX_STASH_ENTRIES = 20;
// Share localStorage's ~5MB quota with drafts; record oversized attachments in droppedImageNames.
// Server-stored prompts keep the same budget, which bounds what each restore carries.
export const MAX_STASH_ENTRY_ATTACHMENT_CHARS = 2_700_000;

// Prompts live on the server when it stores them. This browser store keeps them for servers that
// do not, and keeps prompts saved before the server did until they migrate.
const PersistedPromptStashState = Schema.Struct({
  entries: Schema.Array(PromptStashEntry),
});
type PersistedPromptStashState = typeof PersistedPromptStashState.Type;

const decodePersistedPromptStashState = Schema.decodeUnknownSync(PersistedPromptStashState);
const decodeMigrationTargets = Schema.decodeUnknownSync(
  Schema.fromJsonString(Schema.Record(Schema.String, Schema.String)),
);

// Older builds wrote entries before their images finished encoding; settle any left pending.
function clearOrphanedPendingImages(entry: PromptStashEntry): PromptStashEntry {
  if (!entry.pendingImageCount) return entry;
  return {
    ...entry,
    pendingImageCount: 0,
    unreadableImageNames: [
      ...(entry.unreadableImageNames ?? []),
      ...Array.from(
        { length: entry.pendingImageCount },
        (_, index) => `image ${index + 1} (not saved before reload)`,
      ),
    ],
  };
}

export function partitionStashAttachments(
  attachments: ReadonlyArray<PersistedComposerImageAttachment>,
): {
  kept: PersistedComposerImageAttachment[];
  droppedNames: string[];
} {
  const kept: PersistedComposerImageAttachment[] = [];
  const droppedNames: string[] = [];
  let usedChars = 0;
  for (const attachment of attachments) {
    if (usedChars + attachment.dataUrl.length > MAX_STASH_ENTRY_ATTACHMENT_CHARS) {
      droppedNames.push(attachment.name);
      continue;
    }
    usedChars += attachment.dataUrl.length;
    kept.push(attachment);
  }
  return { kept, droppedNames };
}

// Accessing localStorage itself can throw SecurityError before get/set.
function resolveBaseStorage(): { storage: StateStorage; durable: boolean } {
  try {
    if (typeof localStorage !== "undefined") {
      return { storage: localStorage, durable: true };
    }
  } catch {}
  return { storage: createMemoryStorage(), durable: false };
}

const { storage: baseStashStorage, durable: storageIsDurable } = resolveBaseStorage();

// Clear the composer only after a durable write; debounce cannot confirm durability.
function persistEntries(entries: ReadonlyArray<PromptStashEntry>): {
  written: boolean;
  durable: boolean;
} {
  try {
    baseStashStorage.setItem(
      PROMPT_STASH_STORAGE_KEY,
      JSON.stringify({
        version: PROMPT_STASH_STORAGE_VERSION,
        state: { entries } satisfies PersistedPromptStashState,
      }),
    );
    return { written: true, durable: storageIsDurable };
  } catch (error) {
    console.error("[PROMPT-STASH] Could not persist stash (storage quota?).", error);
    return { written: false, durable: false };
  }
}

function readStoredEntries(): ReadonlyArray<PromptStashEntry> | null {
  try {
    const raw = baseStashStorage.getItem(PROMPT_STASH_STORAGE_KEY);
    if (typeof raw !== "string" || raw.length === 0) return null;
    const parsed: unknown = JSON.parse(raw);
    const state = (parsed as { state?: unknown } | null)?.state;
    if (!state) return null;
    return decodePersistedPromptStashState(state).entries;
  } catch {
    return null;
  }
}

function readPersistedEntries(): ReadonlyArray<PromptStashEntry> | null {
  return readStoredEntries()?.map(clearOrphanedPendingImages) ?? null;
}

// Starts each write from storage, so other tabs' stashes and deletes survive this tab's write.
function latestEntries(memory: ReadonlyArray<PromptStashEntry>): ReadonlyArray<PromptStashEntry> {
  return readPersistedEntries() ?? memory;
}

interface PromptStashStoreState {
  entries: ReadonlyArray<PromptStashEntry>;
  stashEntry: (entry: PromptStashEntry) => {
    evicted: PromptStashEntry | null;
    /** False when the write failed outright (e.g. quota); nothing was kept. */
    written: boolean;
    /** False for failed writes or in-memory fallback; the entry will not survive reload. */
    durable: boolean;
  };
  /** durable=false means removal was not persisted and reload would restore the entry. */
  takeEntry: (entryId: string) => { entry: PromptStashEntry | null; durable: boolean };
}

export const usePromptStashStore = create<PromptStashStoreState>()((set, get) => ({
  entries: [],
  stashEntry: (entry) => {
    const nextEntries = [entry, ...latestEntries(get().entries)];
    const evicted = nextEntries.length > MAX_STASH_ENTRIES ? (nextEntries.pop() ?? null) : null;
    const { written, durable } = persistEntries(nextEntries);
    // Failed writes must not duplicate the intact composer; eviction also commits only on success.
    if (!written) {
      return { evicted: null, written: false, durable: false };
    }
    set(() => ({ entries: nextEntries }));
    return { evicted, written: true, durable };
  },
  takeEntry: (entryId) => {
    const entries = latestEntries(get().entries);
    const entry = entries.find((candidate) => candidate.id === entryId) ?? null;
    if (!entry) return { entry: null, durable: true };
    const nextEntries = entries.filter((candidate) => candidate.id !== entryId);
    const { durable } = persistEntries(nextEntries);
    set(() => ({ entries: nextEntries }));
    return { entry, durable };
  },
}));

{
  try {
    baseStashStorage.removeItem(LEGACY_PROMPT_STASH_STORAGE_KEY);
  } catch {}
  const persisted = readPersistedEntries();
  if (persisted) {
    usePromptStashStore.setState({ entries: persisted });
  }
}

export function writePromptStashStorageForTest(raw: string): void {
  baseStashStorage.setItem(PROMPT_STASH_STORAGE_KEY, raw);
  baseStashStorage.removeItem(PROMPT_STASH_MIGRATION_TARGETS_STORAGE_KEY);
  usePromptStashStore.setState({ entries: readPersistedEntries() ?? [] });
}

function readMigrationTargets(): Record<string, string> {
  try {
    const raw = baseStashStorage.getItem(PROMPT_STASH_MIGRATION_TARGETS_STORAGE_KEY);
    return typeof raw === "string" && raw.length > 0 ? decodeMigrationTargets(raw) : {};
  } catch {
    return {};
  }
}

function writeMigrationTargets(targets: Record<string, string>): void {
  baseStashStorage.setItem(PROMPT_STASH_MIGRATION_TARGETS_STORAGE_KEY, JSON.stringify(targets));
}

// The server an entry already went to, else the one holding its uploads, else whichever asks.
function migrationTarget(
  entry: PromptStashEntry,
  targets: Record<string, string>,
  environmentId: EnvironmentId,
): string {
  return targets[entry.id] ?? entry.files?.[0]?.environmentId ?? environmentId;
}

/** Browser entries stay listed in their target environment until its server confirms them. */
export function localPromptStashEntriesForEnvironment(
  entries: ReadonlyArray<PromptStashEntry>,
  environmentId: EnvironmentId,
): ReadonlyArray<PromptStashEntry> {
  if (entries.length === 0) return entries;
  const targets = readMigrationTargets();
  return entries.filter(
    (entry) => migrationTarget(entry, targets, environmentId) === environmentId,
  );
}

const migrationsInFlight = new Set<string>();

/**
 * Sends browser entries to `environmentId`'s server one at a time, dropping each local copy only
 * once the server confirms it. Each entry is pinned to its server before sending, so an
 * interrupted migration resumes there instead of copying the prompt to a second environment.
 */
export async function migrateLocalPromptStash(
  environmentId: EnvironmentId,
  save: (entry: PromptStashEntry) => Promise<boolean>,
): Promise<void> {
  for (const entry of usePromptStashStore.getState().entries) {
    if (migrationsInFlight.has(entry.id)) continue;
    // Uploads from several environments cannot all be restored from one server.
    const fileEnvironmentId = entry.files?.[0]?.environmentId;
    if (entry.files?.some((file) => file.environmentId !== fileEnvironmentId)) continue;
    const targets = readMigrationTargets();
    if (migrationTarget(entry, targets, environmentId) !== environmentId) continue;
    migrationsInFlight.add(entry.id);
    try {
      writeMigrationTargets({ ...targets, [entry.id]: environmentId });
      if (!(await save(entry))) continue;
      if (usePromptStashStore.getState().takeEntry(entry.id).durable) {
        const { [entry.id]: _migrated, ...remaining } = readMigrationTargets();
        writeMigrationTargets(remaining);
      }
    } catch {
      // Keep the local copy; the next list update retries.
    } finally {
      migrationsInFlight.delete(entry.id);
    }
  }
}
