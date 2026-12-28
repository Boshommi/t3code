import { assert, describe, it } from "@effect/vitest";
import * as NodeSqliteClient from "@t3tools/shared/nodeSqliteClient";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as SqlClient from "effect/sql/SqlClient";

import { migrationManifest, runMigrations } from "./Migrations.ts";
import PromptStash from "./Migrations/191_PromptStash.ts";

// What the fork's side-message migration created; this build leaves the table alone.
const createForkSideMessages = Effect.gen(function* () {
  const sql = yield* SqlClient.SqlClient;
  yield* sql`
    CREATE TABLE projection_thread_side_messages (
      message_id TEXT PRIMARY KEY,
      thread_id TEXT NOT NULL,
      side_thread_id TEXT NOT NULL,
      role TEXT NOT NULL,
      text TEXT NOT NULL,
      anchor_message_id TEXT,
      created_at TEXT NOT NULL
    )
  `;
});

const seedForkDatabase = (
  migratedThrough: number,
  history: ReadonlyArray<readonly [number, string]>,
) =>
  Effect.gen(function* () {
    const sql = yield* SqlClient.SqlClient;
    yield* runMigrations({ toMigrationInclusive: migratedThrough });
    yield* createForkSideMessages;
    yield* PromptStash;
    for (const [id, name] of history) {
      yield* sql`INSERT INTO effect_sql_migrations (migration_id, name) VALUES (${id}, ${name})`;
    }
    yield* sql`
      INSERT INTO prompt_stash (id, created_at, entry_json, summary_json)
      VALUES ('saved-1', '2026-10-01', '{}', '{}')
    `;
    yield* sql`
      INSERT INTO projection_thread_side_messages
        (message_id, thread_id, side_thread_id, role, text, created_at)
      VALUES ('side-1', 'thread-1', 'side-thread-1', 'user', 'hi', '2026-10-01')
    `;
  });

const expectUpstreamHistoryWithForkData = Effect.gen(function* () {
  const sql = yield* SqlClient.SqlClient;
  assert.deepStrictEqual(yield* runMigrations(), []);
  const recorded = yield* sql<{ readonly migration_id: number; readonly name: string }>`
    SELECT migration_id, name FROM effect_sql_migrations ORDER BY migration_id
  `;
  assert.deepStrictEqual(
    recorded.map((row) => [row.migration_id, row.name] as const),
    migrationManifest,
  );
  assert.deepStrictEqual(yield* sql`SELECT id FROM prompt_stash`, [{ id: "saved-1" }]);
  assert.deepStrictEqual(yield* sql`SELECT message_id FROM projection_thread_side_messages`, [
    { message_id: "side-1" },
  ]);
  // Upstream's 68 and 69 ran.
  assert.strictEqual(
    (yield* sql`
      SELECT name FROM sqlite_master
      WHERE name = 'orchestration_v2_projection_turn_items_stop_request_idx'
    `).length,
    1,
  );
});

describe("fork database upgrade", () => {
  it.effect("runs upstream's 68 onward on a fork database that recorded its own 68 and 69", () =>
    Effect.gen(function* () {
      yield* seedForkDatabase(67, [
        [68, "ProjectionThreadSideMessages"],
        [69, "PromptStash"],
      ]);

      const executed = yield* runMigrations();

      assert.deepStrictEqual(
        executed,
        migrationManifest.filter(([id]) => id >= 68),
      );
      yield* expectUpstreamHistoryWithForkData;
    }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );

  it.effect("runs upstream's 70 on a fork database that recorded its message previews there", () =>
    Effect.gen(function* () {
      const sql = yield* SqlClient.SqlClient;
      yield* seedForkDatabase(67, [
        [68, "ProjectionThreadSideMessages"],
        [69, "PromptStash"],
        [70, "ProjectionMessagesPreview"],
      ]);
      yield* sql`ALTER TABLE orchestration_v2_projection_messages ADD COLUMN preview TEXT`;
      yield* sql`
        INSERT INTO orchestration_v2_projection_messages (
          message_id, thread_id, role, streaming, created_at, updated_at, payload_json, preview
        ) VALUES (
          'reply', 'thread-1', 'assistant', 0, '2026-10-01', '2026-10-01',
          '{"text":"Done"}', 'Done'
        )
      `;

      const executed = yield* runMigrations();

      assert.deepStrictEqual(
        executed,
        migrationManifest.filter(([id]) => id >= 68),
      );
      assert.deepStrictEqual(yield* sql`SELECT * FROM peer_environment_links`, []);
      assert.deepStrictEqual(
        yield* sql`SELECT preview FROM orchestration_v2_projection_messages`,
        [{ preview: "Done" }],
      );
      yield* expectUpstreamHistoryWithForkData;
    }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );

  it.effect.each([
    [
      "with the renumbered fork migrations",
      53,
      [
        [53, "ProjectionThreadSideMessages"],
        [54, "PromptStash"],
        [55, "ProjectionThreadSideMessages"],
        [56, "PromptStash"],
        [57, "ReapplyMigrationsSkippedByFork"],
      ],
    ],
    [
      "created after upstream's 53 and 54",
      55,
      [
        [55, "ProjectionThreadSideMessages"],
        [56, "PromptStash"],
      ],
    ],
  ] as const)(
    "upgrades an older fork database %s and keeps its data",
    ([, firstExecuted, history]) =>
      Effect.gen(function* () {
        const sql = yield* SqlClient.SqlClient;
        yield* seedForkDatabase(firstExecuted - 1, history);

        const executed = yield* runMigrations();

        assert.deepStrictEqual(
          executed,
          migrationManifest.filter(([id]) => id >= firstExecuted),
        );
        assert.strictEqual((yield* sql`SELECT * FROM pull_request_files_viewed`).length, 0);
        yield* expectUpstreamHistoryWithForkData;
      }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );

  it.effect("creates the saved prompts table on a fresh database", () =>
    Effect.gen(function* () {
      const sql = yield* SqlClient.SqlClient;
      assert.deepStrictEqual(yield* runMigrations(), migrationManifest);
      assert.deepStrictEqual(yield* sql`SELECT * FROM prompt_stash`, []);
    }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );

  it.effect.each([112, 169])(
    "runs upstream's %i onward on a fork database that recorded PromptStash there",
    (forkId) =>
      Effect.gen(function* () {
        yield* seedForkDatabase(forkId - 1, [[forkId, "PromptStash"]]);

        const executed = yield* runMigrations();

        assert.deepStrictEqual(
          executed,
          migrationManifest.filter(([id]) => id >= forkId),
        );
        yield* expectUpstreamHistoryWithForkData;
      }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );

  it.effect.each([
    ["older", 52, [55, "ProjectionThreadSideMessages"], [58, "SomethingElse"]],
    ["newer", 67, [68, "ProjectionThreadSideMessages"], [70, "SomethingElse"]],
    ["preview", 67, [70, "ProjectionMessagesPreview"], [71, "SomethingElse"]],
    ["112", 111, [112, "PromptStash"], [113, "SomethingElse"]],
    ["169", 168, [169, "PromptStash"], [170, "SomethingElse"]],
  ] as const)(
    "refuses a %s fork database with migrations it does not recognize",
    ([, migratedThrough, forkRow, unknownRow]) =>
      Effect.gen(function* () {
        yield* seedForkDatabase(migratedThrough, [forkRow, unknownRow]);
        const exit = yield* Effect.exit(runMigrations());
        assert.isTrue(Exit.isFailure(exit));
      }).pipe(Effect.provide(NodeSqliteClient.layer({ filename: ":memory:" }))),
  );
});
