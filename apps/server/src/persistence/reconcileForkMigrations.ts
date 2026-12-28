import * as Effect from "effect/Effect";
import * as Migrator from "effect/sql/Migrator";
import * as SqlClient from "effect/sql/SqlClient";

import PullRequestFilesViewed from "./Migrations/053_PullRequestFilesViewed.ts";
import AutoSettleDisabledAt from "./Migrations/054_ProjectionThreadsAutoSettleDisabledAt.ts";

type MigrationRow = { readonly id: number; readonly name: string };

// Fork builds recorded their own migrations at ids upstream later took. Older ones used 53-57;
// newer ones used 68-70 after replaying upstream's 53-67. Their tables and columns stay in place,
// and the fork's migrations run again under free ids, where they skip what already exists.
const OLD_FORK_NAMES = new Set([
  "ProjectionThreadSideMessages",
  "PromptStash",
  "ReapplyMigrationsSkippedByFork",
]);
const isOldForkRow = (row: MigrationRow) =>
  row.id >= 53 && row.id <= 57 && OLD_FORK_NAMES.has(row.name);
const isUpstream53Or54 = (row: MigrationRow) =>
  (row.id === 53 && row.name === "PullRequestFilesViewed") ||
  (row.id === 54 && row.name === "ProjectionThreadsAutoSettleDisabledAt");
const isNewForkRow = (row: MigrationRow) =>
  (row.id === 68 && row.name === "ProjectionThreadSideMessages") ||
  (row.id === 69 && row.name === "PromptStash") ||
  (row.id === 70 && row.name === "ProjectionMessagesPreview");
// Later builds moved the saved prompts past upstream's newest id at each sync.
const isMovedForkRow = (row: MigrationRow) =>
  (row.id === 112 || row.id === 169) && row.name === "PromptStash";

/** The history as startup's fork reconciliation leaves it, or null when startup rejects it. */
export function reconciledForkHistory(
  history: ReadonlyArray<MigrationRow>,
): ReadonlyArray<MigrationRow> | null {
  if (history.some(isOldForkRow)) {
    const later = history.filter((row) => row.id >= 53);
    if (!later.every((row) => isOldForkRow(row) || isUpstream53Or54(row))) return null;
    return [
      ...history.filter((row) => row.id < 53),
      { id: 53, name: "PullRequestFilesViewed" },
      { id: 54, name: "ProjectionThreadsAutoSettleDisabledAt" },
    ];
  }
  if (history.some(isNewForkRow)) {
    if (!history.filter((row) => row.id >= 68).every(isNewForkRow)) return null;
    return history.filter((row) => !isNewForkRow(row));
  }
  const moved = history.find(isMovedForkRow);
  if (moved !== undefined) {
    if (!history.filter((row) => row.id >= moved.id).every(isMovedForkRow)) return null;
    return history.filter((row) => !isMovedForkRow(row));
  }
  return history;
}

export const reconcileForkMigrations = Effect.fn("reconcileForkMigrations")(function* () {
  const sql = yield* SqlClient.SqlClient;
  return yield* sql.withTransaction(
    Effect.gen(function* () {
      const tables = yield* sql`
        SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'effect_sql_migrations'
      `;
      if (tables.length === 0) return [];
      const history = (yield* sql<{ readonly migration_id: number; readonly name: string }>`
        SELECT migration_id, name FROM effect_sql_migrations
      `).map((row) => ({ id: row.migration_id, name: row.name }));
      const reconciled = reconciledForkHistory(history);
      if (reconciled === null) {
        return yield* new Migrator.MigrationError({
          kind: "BadState",
          message: "Cannot upgrade a fork database with unexpected later migrations.",
        });
      }
      if (reconciled === history) return [];
      const sameRow = (a: MigrationRow) => (b: MigrationRow) => a.id === b.id && a.name === b.name;
      const removed = history.filter((row) => !reconciled.some(sameRow(row)));
      const added = reconciled.filter((row) => !history.some(sameRow(row)));
      for (const row of removed) {
        yield* sql`DELETE FROM effect_sql_migrations WHERE migration_id = ${row.id}`;
      }
      // Both are idempotent; older fork builds may or may not have replayed them.
      const executed: Array<readonly [number, string]> = [];
      for (const row of added) {
        yield* row.id === 53 ? PullRequestFilesViewed : AutoSettleDisabledAt;
        yield* sql`INSERT INTO effect_sql_migrations (migration_id, name) VALUES (${row.id}, ${row.name})`;
        executed.push([row.id, row.name]);
      }
      return executed;
    }),
  );
});
