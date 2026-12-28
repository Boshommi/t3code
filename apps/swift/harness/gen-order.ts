// Fuzz cases for ThreadOrder.swift vs threadSort.ts `planPinnedReorder`.
import * as NodeFS from "node:fs";
import {
  activeOrderKeyAt,
  planPinnedReorder,
  generateSpreadPinOrderKeys,
} from "@t3tools/client-runtime/state/thread-sort";

let seed = Number(process.argv[3] ?? 1);
const random = () => ((seed = (seed * 1103515245 + 12345) % 2147483648), seed / 2147483648);
const int = (n: number) => Math.floor(random() * n);
const out = new URL("../fixtures/order/", import.meta.url);
NodeFS.rmSync(out, { recursive: true, force: true });
NodeFS.mkdirSync(out, { recursive: true });
const count = Number(process.argv[2] ?? 500);
for (let index = 0; index < count; index += 1) {
  const visible = 1 + int(8);
  const hidden = int(4);
  const spread = generateSpreadPinOrderKeys(visible + hidden);
  const ids = Array.from({ length: visible + hidden }, (_, i) => `t${i}`);
  const keys = ids.map((_, i) => {
    const r = random();
    if (r < 0.1) return null;
    if (r < 0.15) return "a"; // corrupt: trailing minimum digit
    if (r < 0.2) return "Zz"; // corrupt: invalid digits
    if (r < 0.35) return "m".repeat(1 + int(3)) + "b"; // deep keys
    if (r < 0.45) return spread[int(spread.length)]; // duplicates
    if (r < 0.6) return activeOrderKeyAt(int(3) * 1000); // rows nobody arranged, some tied
    return spread[i];
  });
  const visibleIds = ids.slice(0, visible);
  // Sort visible rows by key, as the sidebar shows them, then move one.
  const ordered = [...visibleIds].sort((a, b) =>
    (keys[+a.slice(1)] ?? "~") < (keys[+b.slice(1)] ?? "~") ? -1 : 1,
  );
  const movedId = ordered[int(ordered.length)]!;
  const from = ordered.indexOf(movedId);
  ordered.splice(from, 1);
  ordered.splice(int(ordered.length + 1), 0, movedId);
  const keysById = ids.map((id, i) => [id, keys[i]] as const);
  const options = {
    ...(int(2) ? { writableIds: visibleIds.filter(() => random() < 0.8) } : {}),
    ...(int(2) ? { topKey: activeOrderKeyAt(int(5) * 1000) } : {}),
  };
  let expected;
  try {
    expected = planPinnedReorder({
      orderedIds: ordered,
      keysById: new Map(keysById),
      movedId,
      ...(options.topKey === undefined ? {} : { topKey: options.topKey }),
      ...(options.writableIds ? { writableIds: new Set(options.writableIds) } : {}),
    });
  } catch (error) {
    expected = { error: String(error) };
  }
  const name = String(index).padStart(5, "0");
  NodeFS.writeFileSync(
    new URL(`${name}.json`, out),
    JSON.stringify({ orderedIds: ordered, keysById, movedId, ...options }),
  );
  NodeFS.writeFileSync(new URL(`${name}.expected`, out), JSON.stringify(expected));
}
console.log(`${count} order cases written`);
