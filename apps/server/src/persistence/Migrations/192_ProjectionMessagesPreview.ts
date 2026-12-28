import * as Effect from "effect/Effect";
import * as SqlClient from "effect/sql/SqlClient";

import { visibleMessagePreview } from "../../orchestration-v2/visibleMessagePreview.ts";

// How many replies per thread the backfill may read before it finds one with text.
const CANDIDATES_PER_THREAD = 3;

/**
 * Thread shells show the start of the latest finished reply. The column follows the message body,
 * so reading it from the row would walk the body's pages; the index holds a copy instead.
 * Only the reply each thread shows now is backfilled. Later replies store their own.
 */
export default Effect.gen(function* () {
  const sql = yield* SqlClient.SqlClient;

  // A fork build added this column in its own migration 70, which startup no longer counts as run.
  const columns = yield* sql`
    SELECT 1 FROM pragma_table_info('orchestration_v2_projection_messages') WHERE name = 'preview'
  `;
  if (columns.length === 0) {
    yield* sql`ALTER TABLE orchestration_v2_projection_messages ADD COLUMN preview TEXT`;
  }

  // Ranks on the columns before the body. Bodies are read below, one row at a time. NOT INDEXED
  // keeps one pass in table order; through the thread index every message is its own seek.
  const candidates = yield* sql<{ readonly cursor: string; readonly thread_id: string }>`
    SELECT CAST(message_rowid AS TEXT) AS cursor, thread_id
    FROM (
      SELECT message.rowid AS message_rowid, message.thread_id,
        ROW_NUMBER() OVER (
          PARTITION BY message.thread_id
          ORDER BY message.updated_at DESC, message.message_id DESC
        ) AS position
      FROM orchestration_v2_projection_messages message NOT INDEXED
      LEFT JOIN orchestration_v2_projection_runs run ON run.run_id = message.run_id
      WHERE message.role = 'assistant'
        AND message.streaming = 0
        AND run.status IS NOT 'rolled_back'
    )
    WHERE position <= ${CANDIDATES_PER_THREAD}
    ORDER BY thread_id, position
  `;
  let filledThread: string | undefined;
  for (const { cursor, thread_id: threadId } of candidates) {
    if (threadId === filledThread) continue;
    const [message] = yield* sql<{ readonly text: string | null }>`
      SELECT CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.text') END AS text
      FROM orchestration_v2_projection_messages
      WHERE rowid = ${cursor}
    `;
    const preview = visibleMessagePreview(message?.text ?? "");
    if (preview === null) continue;
    filledThread = threadId;
    yield* sql`
      UPDATE orchestration_v2_projection_messages SET preview = ${preview} WHERE rowid = ${cursor}
    `;
  }

  // Keep the predicate aligned with latestVisibleMessage in ProjectionStore. Its columns are
  // listed too, or SQLite does not treat the index as covering.
  yield* sql`
    CREATE INDEX IF NOT EXISTS orchestration_v2_projection_messages_visible_preview_idx
    ON orchestration_v2_projection_messages(
      thread_id, updated_at DESC, message_id DESC, run_id, role, streaming, preview
    )
    WHERE role = 'assistant' AND streaming = 0 AND preview IS NOT NULL
  `;
});
