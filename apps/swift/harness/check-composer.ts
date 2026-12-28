// Compares the composer's Swift ports with the TS they come from, and decodes
// the composer's RPC payloads. Run after building t3-parity.
import { runParity } from "./parity.ts";
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";
import { resolveModelShortName } from "@t3tools/client-runtime/provider-clients";
import { detectPastedSecrets } from "@t3tools/client-runtime/secret-request";
import { WsRpcGroup } from "@t3tools/contracts/rpc";
import {
  isClearComposerCommand,
  isForkComposerCommand,
  parseShellCommand,
  parseSideChatCommand,
  serializeComposerFileLink,
} from "@t3tools/shared/composerTrigger";
import {
  formatComposerContextHref,
  threadContextRecord,
} from "@t3tools/shared/composerContextReferences";
import { quotaAlert } from "@t3tools/shared/usageLimits";
import * as Schema from "effect/Schema";

const files = NodeChildProcess.execFileSync("git", ["ls-files"], {
  encoding: "utf8",
  cwd: NodeURL.fileURLToPath(new URL("../../..", import.meta.url)),
  maxBuffer: 64 * 1024 * 1024,
})
  .split("\n")
  .filter(Boolean)
  .filter((_, index) => index % 7 === 0);
const random = (length: number) => "aB3dEFgh1JKlmn0PqRStuV".repeat(12).slice(0, length);
const key = `gsk_${random(52)}`;
const now = Date.parse("2026-12-28T10:00:00.000Z");
const window = (usedPercent: number, resetsAt?: string) => ({
  id: "w",
  kind: "weekly",
  label: "Weekly",
  usedPercent,
  ...(resetsAt === undefined ? {} : { resetsAt }),
});
const limits = (...windows: ReadonlyArray<unknown>) => ({
  source: "x",
  checkedAt: "2026-12-28T09:00:00.000Z",
  windows,
});
const later = "2026-12-28T13:05:00.000Z";

const cases = {
  commands: [
    "/clear", " /CLEAR ", "/clear now", "/fork", "/Fork\n", "/forks", "/side", "/side why?", "/btw /btw what",
    "/btw\nwhat is\nthis", "/btwx", "/side /btw route", "!ls", "! ls -la ", "!1 thing", "!", "!!", "hello", "!\nls", "a !ls",
  ], // prettier-ignore
  paths: [
    ...files, "src", "src/", "README", "a b/c d.ts", "it's (1).md", "we_ird*[x]~`<&.ts", "notes:12", "a/b:12", "c++/x#y?z.ts",
    "C:\\x\\y.ts", "/tmp/a.ts", "~/x", "./x", "../x/y", ".gitignore", "mailto:x", "線性代數/考試.pdf", "a/.../b", "50%/x.ts", "x=1/y.ts",
  ], // prettier-ignore
  threads: [
    { id: "5b0f3a5e-8a5e-4d53-9f7f-0f5b9a4a1c11", title: "Fix [the]\n login \\ page" },
    { id: "odd id/with:marks", title: "" },
    { id: "x".repeat(200), title: "é👩‍👩‍👧 ".repeat(80) },
  ],
  secrets: [
    key, `GROQ=${key}`, `export MY_KEY="${key}" # prod\nHOST=localhost\n`, `VITE_KEY=${key}`, `use ${key} now`,
    `gsk_${"a".repeat(52)}`, `ghp_${random(36)}\r\nsk-or-v1-${"0f".repeat(32)}`, `sk-proj-${random(74)}T3BlbkFJ${random(74)}`,
    `sk-ant-api03-${random(93)}AA`, `sk_live_${random(30)}`, `xoxb-123456-1234567-${random(24)}`, `SG.${random(22)}.${random(43)}`,
    "just some ordinary prose that is long enough", `hf_${"abCDefGHij".repeat(4).slice(0, 34)}`,
  ], // prettier-ignore
  names: [
    ["claudeAgent", "Claude Opus 5.6"], ["codex", "GPT-6.1-Codex Max"], ["codex", "GPT-6.1"], ["opencode", "GPT-6.1"], ["opencode", "Claude Sonnet 5.6"],
    ["antigravity", "Gemini 4 Pro"], ["opencode", "Gemini 4 Pro"], ["opencode", "Anthropic: Claude Opus 5.6"], ["cursor", "Grok 5 Fast"], ["cursor", "Composer 2"],
  ].map(([driver, name]) => ({ driver, name })), // prettier-ignore
  quotas: [
    limits(window(10)), limits(window(80)), limits(window(79)), limits(window(99.6)), limits(window(100)), limits(window(100, later)),
    limits(window(100, "2026-12-28T09:00:00.000Z")), limits(window(100, later), window(100)), limits(window(100, later), window(85)),
    limits(), { ...limits(window(100)), unavailable: { reason: "probeFailed" } }, { ...limits(window(100)), needsUsageAccess: true },
  ].map((value) => ({ limits: value, now })), // prettier-ignore
};

const command = (text: string) => {
  if (isClearComposerCommand(text)) return { type: "clear" };
  if (isForkComposerCommand(text)) return { type: "fork" };
  const side = parseSideChatCommand(text);
  if (side) return { type: "side", prompt: side.prompt };
  const shell = parseShellCommand(text);
  return shell === null ? null : { type: "shell", command: shell };
};
const expected: Record<string, ReadonlyArray<unknown>> = {
  commands: cases.commands.map(command),
  paths: cases.paths.map(serializeComposerFileLink),
  threads: cases.threads.map(({ id, title }) => {
    const record = threadContextRecord({ environmentId: "env", threadId: id } as never, title);
    return {
      link: `[${record.label}](${formatComposerContextHref("thread", record.contextId)})`,
      record,
    };
  }),
  secrets: cases.secrets.map((text) => detectPastedSecrets(text)),
  names: cases.names.map(
    ({ driver, name }) => resolveModelShortName({ name: name! }, driver as never) ?? name,
  ),
  quotas: cases.quotas.map((item) => quotaAlert(item.limits as never, item.now)),
};

const directory = NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-composer-"));
const input = NodePath.join(directory, "cases.json");
NodeFS.writeFileSync(input, JSON.stringify(cases));
const actual = runParity("composer", input);
NodeFS.rmSync(directory, { recursive: true });

const canonical = (value: unknown): string =>
  JSON.stringify(value, (_, item) =>
    item !== null && typeof item === "object" && !Array.isArray(item)
      ? Object.fromEntries(Object.entries(item).toSorted(([a], [b]) => (a < b ? -1 : 1)))
      : item,
  );
let failed = 0;
for (const [group, results] of Object.entries(expected)) {
  let matching = 0;
  results.forEach((want, index) => {
    if (canonical(want) === canonical(actual[group][index])) {
      matching += 1;
      return;
    }
    failed += 1;
    console.log(
      `FAIL ${group} ${JSON.stringify((cases as any)[group][index]).slice(0, 120)}\n  TS    ${canonical(want)}\n  Swift ${canonical(actual[group][index])}`,
    );
  });
  console.log(`${matching}/${results.length} composer ${group} match`);
}

const payloads = runParity("composer-payloads");
for (const { method, payload } of payloads) {
  try {
    const rpc = WsRpcGroup.requests.get(method);
    if (!rpc) throw new Error("no such RPC");
    Schema.decodeUnknownSync(Schema.toCodecJson(rpc.payloadSchema as Schema.Codec<unknown>))(
      payload,
    );
  } catch (error: any) {
    failed += 1;
    console.log(`FAIL ${method}: ${String(error.message).split("\n").slice(0, 2).join(" ")}`);
  }
}
console.log(`${payloads.length} composer payloads checked`);
process.exit(failed === 0 ? 0 : 1);
