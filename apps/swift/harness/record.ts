// Records the raw shell snapshot and every active thread's raw snapshot from a
// running dev server into apps/swift/fixtures.
import * as NodeFS from "node:fs";
import { connect } from "./rpc.ts";

const out = new URL("../fixtures/", import.meta.url);
NodeFS.mkdirSync(new URL("threads/", out), { recursive: true });

const client = await connect();
let shell: any;
await client.stream("orchestration.subscribeShell", {}, (item) => {
  if (item.kind !== "snapshot") return false;
  shell = item;
  return true;
});
NodeFS.writeFileSync(new URL("shell.json", out), JSON.stringify(shell));
console.log(
  `shell: ${shell.snapshot.projects.length} projects, ${shell.snapshot.threads.length} threads`,
);

for (const thread of shell.snapshot.threads) {
  let snapshot: any;
  await client.stream("orchestration.subscribeThread", { threadId: thread.id }, (item) => {
    if (item.kind !== "snapshot") return false;
    snapshot = item;
    return true;
  });
  NodeFS.writeFileSync(new URL(`threads/${thread.id}.json`, out), JSON.stringify(snapshot));
  console.log(`thread ${thread.id}: ${snapshot.projection.turnItems.length} turn items`);
}
client.close();
