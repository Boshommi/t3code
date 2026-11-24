import * as Schema from "effect/Schema";
import * as Struct from "effect/Struct";
import { EnvironmentId, ForwardCompatibleArray } from "./baseSchemas.ts";
import { PastedTextAttachmentSource, SnapShotSource } from "./chatAttachment.ts";
import { ComposerContextRecord } from "./composerContext.ts";

// Servers keep entries and summaries as JSON in `prompt_stash`, and browsers keep entries in
// localStorage. Keep changes backward compatible: stored rows must decode with these schemas.

export const PromptStashImage = Schema.Struct({
  id: Schema.String,
  name: Schema.String,
  mimeType: Schema.String,
  sizeBytes: Schema.Number,
  source: Schema.optional(SnapShotSource),
  dataUrl: Schema.String,
});
export type PromptStashImage = typeof PromptStashImage.Type;

/** An upload owned by one environment; restoring elsewhere cannot reach its bytes. */
export const PromptStashFile = Schema.Struct({
  id: Schema.String,
  name: Schema.String,
  mimeType: Schema.String,
  sizeBytes: Schema.Number,
  attachmentId: Schema.String,
  environmentId: EnvironmentId,
  source: Schema.optional(PastedTextAttachmentSource),
});
export type PromptStashFile = typeof PromptStashFile.Type;

export const PromptStashEntry = Schema.Struct({
  id: Schema.String,
  createdAt: Schema.String,
  prompt: Schema.String,
  secretEnvironmentId: Schema.optionalKey(EnvironmentId),
  attachments: Schema.Array(PromptStashImage),
  files: Schema.optionalKey(Schema.Array(PromptStashFile)),
  /** Images over the size budget when the prompt was saved. */
  droppedImageNames: Schema.Array(Schema.String),
  /** Images that could not be read when the prompt was saved. */
  unreadableImageNames: Schema.optionalKey(Schema.Array(Schema.String)),
  /** Images still encoding in an entry older builds wrote before its images finished. */
  pendingImageCount: Schema.optionalKey(Schema.Number),
  /** Payloads behind the prompt's context links. */
  records: Schema.optionalKey(ForwardCompatibleArray(ComposerContextRecord)),
});
export type PromptStashEntry = typeof PromptStashEntry.Type;

/** List updates carry metadata only; image bytes and context records load on restore. */
export const PromptStashSummary = Schema.Struct({
  ...Struct.omit(PromptStashEntry.fields, ["attachments", "records"]),
  imageCount: Schema.Number,
});
export type PromptStashSummary = typeof PromptStashSummary.Type;

export function summarizePromptStashEntry(entry: PromptStashEntry): PromptStashSummary {
  const { attachments, records: _records, ...summary } = entry;
  return { ...summary, imageCount: attachments.length };
}

export class PromptStashError extends Schema.TaggedError<PromptStashError>()("PromptStashError", {
  message: Schema.String,
}) {}
