// Verifies Swift DPoP proofs (DPoP.swift) with the server's own verifier, then
// exercises a proof-bound token against the dev server.
//
//   node harness/check-dpop.ts [count]    (after swift build -c release --product t3-parity)
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import { verifyDpopProof } from "@t3tools/shared/dpop";

const binary = new URL("../.build/release/t3-parity", import.meta.url).pathname;
const cases = JSON.parse(
  NodeChildProcess.execFileSync(binary, ["dpop", process.argv[2] ?? "200"], { encoding: "utf8" }),
) as Array<{
  proof: string;
  method: string;
  url: string;
  accessToken: string | null;
  thumbprint: string;
  now: number;
}>;

let failed = 0;
for (const testCase of cases) {
  // The server sees a WebSocket upgrade as the HTTP request it arrives as.
  const url = testCase.url.replace(/^ws/, "http");
  const result = verifyDpopProof({
    proof: testCase.proof,
    method: testCase.method,
    url,
    nowEpochSeconds: testCase.now,
    expectedThumbprint: testCase.thumbprint,
    ...(testCase.accessToken ? { expectedAccessToken: testCase.accessToken } : {}),
  });
  const payload = JSON.parse(Buffer.from(testCase.proof.split(".")[1]!, "base64url").toString());
  if (!result.ok || (!testCase.accessToken && "ath" in payload)) {
    failed += 1;
    if (failed <= 5) console.log("FAIL", testCase.url, result);
  }
}
console.log(`${cases.length - failed}/${cases.length} Swift DPoP proofs pass verifyDpopProof`);

const [port] = NodeFS.readFileSync("/tmp/t3seed/ports", "utf8").trim().split(/\s+/);
const server = process.env.T3_SERVER ?? `http://127.0.0.1:${port}`;
const bearer = process.env.T3_BEARER ?? NodeFS.readFileSync("/tmp/t3seed/bearer", "utf8").trim();
const pairing = await fetch(`${server}/api/auth/pairing-token`, {
  method: "POST",
  headers: { authorization: `Bearer ${bearer}`, "content-type": "application/json" },
  body: JSON.stringify({ label: "swift dpop check" }),
});
if (!pairing.ok) {
  console.log(`live check skipped: pairing-token HTTP ${pairing.status}`);
  process.exit(failed === 0 ? 0 : 1);
}
const { credential } = (await pairing.json()) as { credential: string };
try {
  console.log(
    NodeChildProcess.execFileSync(binary, ["dpop-live", server, credential], {
      encoding: "utf8",
    }).trimEnd(),
  );
} catch (error) {
  console.log(String((error as { stdout?: string }).stdout ?? error));
  failed += 1;
}
process.exit(failed === 0 ? 0 : 1);
