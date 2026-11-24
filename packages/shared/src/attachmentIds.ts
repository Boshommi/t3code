export const PENDING_ATTACHMENT_THREAD_SEGMENT = "pending";
export const ATTACHMENT_ID_THREAD_SEGMENT_MAX_CHARS = 80;

export function toSafeThreadAttachmentSegment(threadId: string): string | null {
  const segment = threadId
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/gi, "-")
    .replace(/-+/g, "-")
    .replace(/^[-_]+|[-_]+$/g, "")
    .slice(0, ATTACHMENT_ID_THREAD_SEGMENT_MAX_CHARS)
    .replace(/[-_]+$/g, "");
  if (segment.length === 0) {
    return null;
  }
  return segment === PENDING_ATTACHMENT_THREAD_SEGMENT ? "_pending" : segment;
}

/** A thread attachment id from a hex digest, so a provider package can mint ids the server accepts. */
export function attachmentIdFromDigest(threadId: string, hexDigest: string): string | null {
  const threadSegment = toSafeThreadAttachmentSegment(threadId);
  const hash = hexDigest.toLowerCase().slice(0, 32);
  if (!threadSegment || !/^[0-9a-f]{32}$/.test(hash)) return null;
  return `${threadSegment}-${hash.slice(0, 8)}-${hash.slice(8, 12)}-${hash.slice(12, 16)}-${hash.slice(16, 20)}-${hash.slice(20)}`;
}
