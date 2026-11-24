import {
  type ChatImageAttachment,
  isProviderSendTurnSupportedImageMimeType,
  PROVIDER_SEND_TURN_MAX_IMAGE_BYTES,
} from "@t3tools/contracts";
import * as ProviderHost from "@t3tools/provider-core/server/ProviderHost";
import { attachmentIdFromDigest } from "@t3tools/shared/attachmentIds";
import { markdownImageDestination } from "@t3tools/shared/generatedImageMarkdown";
import { markdownDestinationHostPath } from "@t3tools/shared/markdownLinks";
import { mediaMimeTypeFromExtension } from "@t3tools/shared/mediaPreview";
import * as Digest from "effect/crypto/Digest";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";

const MARKDOWN_IMAGE_PATTERN =
  /!\[([^\]\n]*)\]\(\s*(?:<([^>\n]+)>|([^\s)]+))((?:\s+"[^"\n]*"|\s+'[^'\n]*')?)\s*\)/g;

/**
 * Copies the images a completed assistant message shows from Grok's session folders into the
 * thread's attachment store and points the markdown at the copies, so they outlive Grok's
 * cleanup and stay with the thread. Ids come from the bytes, so a repeat completion reuses them.
 */
export const persistGrokSessionImages = Effect.fn("persistGrokSessionImages")(function* (input: {
  /** `<grok home>/sessions`; images anywhere else are left alone. */
  readonly sessionsDirectory: string;
  readonly threadId: string;
  readonly text: string;
}) {
  const attachments = new Map<string, ChatImageAttachment>();
  if (!input.text.includes("![")) return { text: input.text, attachments: [] };
  const fileSystem = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const host = yield* ProviderHost.ProviderHost;
  const digest = yield* Effect.service(Digest.Digest).pipe(Effect.provide(Digest.layerWebCrypto));
  const sessionsDirectory = path.resolve(input.sessionsDirectory);

  const copy = Effect.fnUntraced(function* (destination: string) {
    const hostPath = markdownDestinationHostPath(destination);
    if (hostPath === null || !path.isAbsolute(hostPath)) return null;
    const source = path.resolve(hostPath);
    const relative = path.relative(sessionsDirectory, source);
    if (relative.startsWith("..") || path.isAbsolute(relative)) return null;
    const mimeType = mediaMimeTypeFromExtension(path.extname(source));
    if (mimeType === null || !isProviderSendTurnSupportedImageMimeType(mimeType)) return null;
    const bytes = yield* fileSystem.readFile(source);
    if (bytes.length === 0 || bytes.length > PROVIDER_SEND_TURN_MAX_IMAGE_BYTES) return null;
    const id = attachmentIdFromDigest(
      input.threadId,
      yield* digest.digestHex(Digest.sha256, bytes),
    );
    if (id === null) return null;
    const attachment: ChatImageAttachment = {
      type: "image",
      id,
      name: path.basename(source),
      mimeType,
      sizeBytes: bytes.length,
    };
    const target = host.resolveAttachmentPath(attachment);
    if (target === null) return null;
    if (!(yield* fileSystem.exists(target))) {
      yield* fileSystem.makeDirectory(path.dirname(target), { recursive: true });
      yield* fileSystem.writeFile(target, bytes);
    }
    attachments.set(id, attachment);
    return target;
  });

  const copies = new Map<string, string | null>();
  let text = "";
  let cursor = 0;
  for (const match of input.text.matchAll(MARKDOWN_IMAGE_PATTERN)) {
    const [markup, alt = "", angleDestination, bareDestination, title = ""] = match;
    const destination = (angleDestination ?? bareDestination ?? "").trim();
    let target = copies.get(destination);
    if (target === undefined) {
      // Anything that cannot be copied keeps its original destination.
      target = yield* copy(destination).pipe(Effect.orElseSucceed(() => null));
      copies.set(destination, target);
    }
    if (target === null) continue;
    text += `${input.text.slice(cursor, match.index)}![${alt}](${markdownImageDestination(target)}${title})`;
    cursor = match.index + markup.length;
  }
  return { text: text + input.text.slice(cursor), attachments: [...attachments.values()] };
});
