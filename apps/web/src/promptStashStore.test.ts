import { EnvironmentId } from "@t3tools/contracts/baseSchemas";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import { removeLocalStorageItem } from "./hooks/useLocalStorage";
import { createMemoryStorage } from "./lib/storage";

import {
  PROMPT_STASH_STORAGE_KEY,
  MAX_STASH_ENTRY_ATTACHMENT_CHARS,
  localPromptStashEntriesForEnvironment,
  migrateLocalPromptStash,
  partitionStashAttachments,
  usePromptStashStore,
  writePromptStashStorageForTest,
  type PromptStashEntry,
} from "./promptStashStore";

function makeEntry(input: {
  id: string;
  prompt?: string;
  attachmentChars?: number;
}): PromptStashEntry {
  return {
    id: input.id,
    createdAt: "2026-07-24T12:00:00.000Z",
    prompt: input.prompt ?? `prompt ${input.id}`,
    attachments:
      input.attachmentChars !== undefined
        ? [
            {
              id: `${input.id}-img`,
              name: "shot.png",
              mimeType: "image/png",
              sizeBytes: input.attachmentChars,
              dataUrl: "x".repeat(input.attachmentChars),
            },
          ]
        : [],
    droppedImageNames: [],
  };
}

function resetPromptStashStore() {
  usePromptStashStore.setState({ entries: [] });
  writePromptStashStorageForTest("");
  removeLocalStorageItem(PROMPT_STASH_STORAGE_KEY);
}

describe("partitionStashAttachments", () => {
  it("keeps attachments within the budget and reports dropped names in order", () => {
    const small = {
      id: "a",
      name: "small.png",
      mimeType: "image/png",
      sizeBytes: 10,
      dataUrl: "x".repeat(10),
    };
    const huge = {
      id: "b",
      name: "huge.png",
      mimeType: "image/png",
      sizeBytes: MAX_STASH_ENTRY_ATTACHMENT_CHARS,
      dataUrl: "x".repeat(MAX_STASH_ENTRY_ATTACHMENT_CHARS),
    };
    const alsoSmall = {
      id: "c",
      name: "also-small.png",
      mimeType: "image/png",
      sizeBytes: 10,
      dataUrl: "x".repeat(10),
    };
    const { kept, droppedNames } = partitionStashAttachments([small, huge, alsoSmall]);
    expect(kept.map((attachment) => attachment.id)).toEqual(["a", "c"]);
    expect(droppedNames).toEqual(["huge.png"]);
  });
});

describe("promptStashStore", () => {
  beforeEach(() => {
    resetPromptStashStore();
  });

  afterEach(() => {
    resetPromptStashStore();
  });

  // regression: #4787 stashed prompts were lost when switching providers
  it("distinguishes a memory-only write (written, not durable) from a failed one", () => {
    const store = usePromptStashStore.getState();
    const result = store.stashEntry(makeEntry({ id: "memory-only" }));
    expect(result.written).toBe(true);
    expect(result.durable).toBe(false);
    expect(usePromptStashStore.getState().entries.map((entry) => entry.id)).toEqual([
      "memory-only",
    ]);
  });

  it("preserves uploaded file references without storing file contents", () => {
    const file = {
      id: "file-1",
      name: "report.pdf",
      mimeType: "application/pdf",
      sizeBytes: 42,
      attachmentId: "pending-report-pdf",
      environmentId: EnvironmentId.make("environment-1"),
    };

    writePromptStashStorageForTest(
      JSON.stringify({
        version: 2,
        state: { entries: [{ ...makeEntry({ id: "with-file" }), files: [file] }] },
      }),
    );

    expect(usePromptStashStore.getState().entries[0]?.files).toEqual([file]);
  });

  it("settles a pending count left behind by a crashed or closed session and drops inline image refs", () => {
    writePromptStashStorageForTest(
      JSON.stringify({
        version: 2,
        state: {
          entries: [
            {
              ...makeEntry({
                id: "orphan",
                prompt:
                  "Compare ![shot.png](t3-context://v1/image/image_img-1) with [Terminal 1](t3-context://v1/terminal/ctx-1) here",
              }),
              pendingImageCount: 2,
            },
          ],
        },
      }),
    );

    const entry = usePromptStashStore.getState().entries[0];
    expect(entry?.pendingImageCount).toBe(0);
    expect(entry?.unreadableImageNames).toHaveLength(2);
    expect(entry?.prompt).toBe("Compare with [Terminal 1](t3-context://v1/terminal/ctx-1) here");
  });

  it("ignores an unreadable v1 payload seeded under the current key", () => {
    writePromptStashStorageForTest(
      JSON.stringify({
        version: 1,
        state: { queuesByScopeKey: { "provider:claudeAgent": [] } },
      }),
    );
    expect(usePromptStashStore.getState().entries).toEqual([]);
  });

  // regression: #35010 stashing in one tab erased what another tab stashed after it loaded
  it("keeps an entry another tab stashed after this tab loaded", async () => {
    const sharedStorage = createMemoryStorage();
    vi.stubGlobal("localStorage", sharedStorage);
    vi.stubGlobal("window", new EventTarget());
    vi.resetModules();
    try {
      const thisTab = await import("./promptStashStore");
      sharedStorage.setItem(
        PROMPT_STASH_STORAGE_KEY,
        JSON.stringify({ version: 2, state: { entries: [makeEntry({ id: "other-tab" })] } }),
      );
      window.dispatchEvent(Object.assign(new Event("storage"), { key: PROMPT_STASH_STORAGE_KEY }));

      thisTab.usePromptStashStore.getState().stashEntry(makeEntry({ id: "this-tab" }));

      const saved = JSON.parse(sharedStorage.getItem(PROMPT_STASH_STORAGE_KEY) as string);
      expect(saved.state.entries.map((entry: PromptStashEntry) => entry.id)).toEqual([
        "this-tab",
        "other-tab",
      ]);
    } finally {
      vi.unstubAllGlobals();
      vi.resetModules();
    }
  });

  it("drops entries another tab cleared from storage but keeps them when storage cannot be read", async () => {
    const sharedStorage = createMemoryStorage();
    vi.stubGlobal("localStorage", sharedStorage);
    vi.stubGlobal("window", new EventTarget());
    vi.resetModules();
    try {
      const thisTab = await import("./promptStashStore");
      thisTab.usePromptStashStore.getState().stashEntry(makeEntry({ id: "kept" }));
      const getItem = vi.spyOn(sharedStorage, "getItem").mockImplementation(() => {
        throw new DOMException("denied", "SecurityError");
      });
      window.dispatchEvent(Object.assign(new Event("storage"), { key: PROMPT_STASH_STORAGE_KEY }));
      expect(thisTab.usePromptStashStore.getState().entries.map((entry) => entry.id)).toEqual([
        "kept",
      ]);
      getItem.mockRestore();

      sharedStorage.removeItem(PROMPT_STASH_STORAGE_KEY);
      window.dispatchEvent(Object.assign(new Event("storage"), { key: null }));
      expect(thisTab.usePromptStashStore.getState().entries).toEqual([]);

      thisTab.usePromptStashStore.getState().stashEntry(makeEntry({ id: "new" }));
      const saved = JSON.parse(sharedStorage.getItem(PROMPT_STASH_STORAGE_KEY) as string);
      expect(saved.state.entries.map((entry: PromptStashEntry) => entry.id)).toEqual(["new"]);
    } finally {
      vi.unstubAllGlobals();
      vi.resetModules();
    }
  });
});

describe("prompt stash context records", () => {
  it("restores the records behind a persisted prompt's chips", () => {
    const records = [
      {
        version: 1 as const,
        contextId: "ctx-1" as never,
        kind: "terminal" as const,
        label: "Terminal 1 line 4",
        terminalId: "default",
        terminalLabel: "Terminal 1",
        lineStart: 4,
        lineEnd: 4,
        text: "boom",
      },
    ];
    writePromptStashStorageForTest(
      JSON.stringify({
        version: 2,
        state: {
          entries: [
            {
              id: "entry-records",
              createdAt: "2026-01-01T00:00:00.000Z",
              prompt: "see [Terminal 1 line 4](t3-context://v1/terminal/ctx-1)",
              attachments: [],
              droppedImageNames: [],
              records,
            },
          ],
        },
      }),
    );
    const taken = usePromptStashStore.getState().takeEntry("entry-records");
    expect(taken.entry?.records).toEqual(records);
  });
});

describe("server migration", () => {
  beforeEach(resetPromptStashStore);
  afterEach(resetPromptStashStore);

  it("removes only entries the server acknowledged", async () => {
    const environmentId = EnvironmentId.make("migration-server");
    usePromptStashStore.getState().stashEntry(makeEntry({ id: "migration-fail" }));
    usePromptStashStore.getState().stashEntry(makeEntry({ id: "migration-ok" }));
    const saved: string[] = [];
    await migrateLocalPromptStash(environmentId, async (entry) => {
      saved.push(entry.id);
      return entry.id === "migration-ok";
    });
    expect(saved).toEqual(["migration-ok", "migration-fail"]);
    expect(usePromptStashStore.getState().entries.map((entry) => entry.id)).toEqual([
      "migration-fail",
    ]);
    await migrateLocalPromptStash(environmentId, async () => true);
    expect(usePromptStashStore.getState().entries).toEqual([]);
  });

  it("pins an interrupted migration to its server and routes uploaded files to their owner", async () => {
    const first = EnvironmentId.make("migration-first");
    const second = EnvironmentId.make("migration-second");
    usePromptStashStore.getState().stashEntry(makeEntry({ id: "migration-pinned" }));
    await migrateLocalPromptStash(first, async () => false);
    const saved: string[] = [];
    const record = async (entry: PromptStashEntry) => {
      saved.push(entry.id);
      return true;
    };
    await migrateLocalPromptStash(second, record);
    expect(saved).toEqual([]);
    const entries = () => usePromptStashStore.getState().entries;
    expect(localPromptStashEntriesForEnvironment(entries(), first).map(({ id }) => id)).toEqual([
      "migration-pinned",
    ]);
    expect(localPromptStashEntriesForEnvironment(entries(), second)).toEqual([]);

    usePromptStashStore.getState().stashEntry({
      ...makeEntry({ id: "migration-file" }),
      files: [
        {
          id: "file",
          name: "a.pdf",
          mimeType: "application/pdf",
          sizeBytes: 1,
          attachmentId: "upload",
          environmentId: second,
        },
      ],
    });
    await migrateLocalPromptStash(first, record);
    expect(saved).toEqual(["migration-pinned"]);
    await migrateLocalPromptStash(second, record);
    expect(saved).toEqual(["migration-pinned", "migration-file"]);
  });

  it("does not send one entry twice when several composers start migrating", async () => {
    usePromptStashStore.getState().stashEntry(makeEntry({ id: "migration-concurrent" }));
    const environmentId = EnvironmentId.make("migration-concurrent-server");
    let resolveSave!: (saved: boolean) => void;
    let calls = 0;
    const save = () => {
      calls++;
      return new Promise<boolean>((resolve) => {
        resolveSave = resolve;
      });
    };
    const first = migrateLocalPromptStash(environmentId, save);
    await migrateLocalPromptStash(environmentId, save);
    expect(calls).toBe(1);
    resolveSave(true);
    await first;
    expect(usePromptStashStore.getState().entries).toEqual([]);
  });
});
