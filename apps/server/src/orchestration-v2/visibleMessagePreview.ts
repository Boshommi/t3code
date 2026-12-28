const PREVIEW_MAX_CHARS = 200;

/** What a thread shell shows of an assistant message, or null when the message has no text. */
export function visibleMessagePreview(text: string): string | null {
  const collapsed = text.replace(/\s+/g, " ").trim();
  if (collapsed.length <= PREVIEW_MAX_CHARS) return collapsed || null;
  // Dropping a leading surrogate left at the end keeps the cut from splitting a character.
  return `${collapsed.slice(0, PREVIEW_MAX_CHARS).replace(/[\uD800-\uDBFF]$/, "")}…`;
}
