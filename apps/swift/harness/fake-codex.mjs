#!/usr/bin/env node
// A stand-in `codex` binary for energy benchmarks: identical, free, repeatable
// agent output. `app-server` answers each JSON-RPC request with the result
// recorded for that method in the repo's Codex replay transcripts, and every
// turn streams a long markdown answer.
//
//   FAKE_CODEX_TOKENS  deltas per turn (default 3000)
//   FAKE_CODEX_RATE    deltas per second (default 60)
import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeCrypto from "node:crypto";
import * as NodeReadline from "node:readline";

const args = process.argv.slice(2);
const logFile = process.env.FAKE_CODEX_LOG ?? "/tmp/t3seed/fake-codex.log";
const log = (line) => {
  try {
    NodeFS.appendFileSync(logFile, `${new Date().toISOString()} ${process.pid} ${line}\n`);
  } catch {}
};
log(`start ${JSON.stringify(args)} cwd=${process.cwd()}`);
process.on("uncaughtException", (error) => {
  log(`crash ${error?.stack ?? error}`);
  process.exit(1);
});
process.on("exit", (code) => log(`exit ${code}`));
if (args.includes("--version")) {
  console.log("codex-cli 0.156.1");
  process.exit(0);
}
if (!args.includes("app-server")) {
  console.log(args[0] === "login" ? "Logged in using ChatGPT" : "");
  process.exit(0);
}

const fixtures = new URL("../../server/src/orchestration-v2/testkit/fixtures/", import.meta.url);
const results = new Map();
for (const scenario of NodeFS.readdirSync(fixtures)) {
  let text;
  try {
    text = NodeFS.readFileSync(new URL(`${scenario}/codex_transcript.ndjson`, fixtures), "utf8");
  } catch {
    continue;
  }
  const methodById = new Map();
  for (const line of text.split("\n")) {
    if (!line) continue;
    const entry = JSON.parse(line);
    const frame = entry.frame;
    if (!frame) continue;
    if (entry.type === "expect_outbound" && frame.method && frame.id !== undefined)
      methodById.set(frame.id, frame.method);
    if (entry.type === "emit_inbound" && frame.id !== undefined && "result" in frame) {
      const method = methodById.get(frame.id);
      if (method && !results.has(method)) results.set(method, frame.result);
    }
  }
}

// Probe responses captured from a real `codex app-server` (see harness
// notes); the recorded transcripts do not contain them.
try {
  const probe = JSON.parse(
    NodeFS.readFileSync(
      process.env.FAKE_CODEX_PROBE ?? "/tmp/t3seed/codex-probe-results.json",
      "utf8",
    ),
  );
  for (const [method, result] of Object.entries(probe)) if (result) results.set(method, result);
} catch {
  results.set("account/read", { account: null, requiresOpenaiAuth: false });
}

const TOKENS = Number(process.env.FAKE_CODEX_TOKENS ?? 3000);
const RATE = Number(process.env.FAKE_CODEX_RATE ?? 60);
const WORDS = (
  "The adapter translates provider events into orchestration events. Each turn ends with a " +
  "checkpoint, so the client can diff and restore. `ThreadState.apply` folds stream items, and " +
  "**sequence numbers** make replays idempotent."
).split(" ");
function* deltas() {
  for (let index = 0; index < TOKENS; index += 1) {
    if (index % 120 === 0 && index > 0) yield "\n\n## Section " + index / 120 + "\n\n";
    else if (index % 40 === 0 && index > 0) yield "\n- ";
    else if (index % 300 === 150) yield "\n\n```ts\nconst value = apply(state, event);\n```\n\n";
    yield (index % 40 === 1 ? "" : " ") + WORDS[index % WORDS.length];
  }
}

const send = (frame) => process.stdout.write(JSON.stringify(frame) + "\n");
// Requests this fake sends to the client (approvals, questions), by id.
const awaiting = new Map();
let nextRequestId = 0;
const request = (method, params) =>
  new Promise((resolve) => {
    const id = nextRequestId++;
    awaiting.set(id, resolve);
    send({ method, id, params });
  });
const notify = (method, params) => send({ method, params });
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
let threadId = NodeCrypto.randomUUID();
const threadOf = (base) => ({ ...(base?.thread ?? {}), id: threadId, sessionId: threadId });
// Turns can overlap on one process (title generation runs beside a user turn).
const turns = new Map();
let turnCwd = null;

async function runTurn(turnId, input) {
  const turn = {
    id: turnId,
    items: [],
    itemsView: "notLoaded",
    status: "inProgress",
    error: null,
    startedAt: Math.floor(Date.now() / 1000),
    completedAt: null,
    durationMs: null,
  };
  const activeTurn = { id: turnId, interrupted: false };
  turns.set(turnId, activeTurn);
  notify("turn/started", { threadId, turn });
  const userItem = {
    type: "userMessage",
    id: NodeCrypto.randomUUID(),
    clientId: null,
    content: input,
  };
  notify("item/started", { item: userItem, threadId, turnId });
  notify("item/completed", { item: userItem, threadId, turnId });
  // `[approval]` / `[question]` in the prompt block the turn on a request,
  // shaped like the recorded subagent_v2_nested_approval and plan_questions.
  const prompt = input.map((part) => part.text ?? "").join(" ");
  let preface = "";
  if (prompt.includes("[approval]")) {
    const response = await request("item/commandExecution/requestApproval", {
      kind: "command",
      threadId,
      turnId,
      itemId: `exec-${NodeCrypto.randomUUID()}`,
      startedAtMs: Date.now(),
      environmentId: "local",
      command: '/bin/bash -lc "echo fake approval"',
      cwd: process.cwd(),
      commandActions: [{ type: "unknown", command: "echo fake approval" }],
      availableDecisions: ["accept", "acceptForSession", "decline", "cancel"],
    });
    preface += `Approval decision: **${JSON.stringify(response?.decision)}**\n\n`;
  }
  if (prompt.includes("[question]")) {
    const response = await request("item/tool/requestUserInput", {
      threadId,
      turnId,
      itemId: `call_${NodeCrypto.randomUUID()}`,
      isBlocking: true,
      autoResolutionMs: null,
      questions: [
        {
          id: "color",
          header: "Preference",
          question: "Which color should the fake use?",
          isOther: true,
          isSecret: false,
          options: [
            { label: "Blue", description: "Calm and cool." },
            { label: "Orange", description: "Warm and loud." },
          ],
        },
      ],
    });
    preface += `Answers: \`${JSON.stringify(response?.answers)}\`\n\n`;
  }
  // `[edit]` changes files in the workspace, so the turn's checkpoint has a diff.
  if (prompt.includes("[edit]") && turnCwd) {
    const stamp = new Date().toISOString();
    NodeFS.writeFileSync(
      NodePath.join(turnCwd, `fake-${turnId.slice(0, 8)}.md`),
      `# Fake edit\n\nWritten at ${stamp}.\n`,
    );
    NodeFS.appendFileSync(
      NodePath.join(turnCwd, "NOTES.md"),
      `- turn ${turnId.slice(0, 8)} at ${stamp}\n`,
    );
    preface += "Edited `NOTES.md` and added a new file.\n\n";
  }
  const itemId = `msg_${NodeCrypto.randomUUID().replaceAll("-", "")}`;
  const agent = {
    type: "agentMessage",
    id: itemId,
    text: "",
    phase: "final_answer",
    memoryCitation: null,
    delivery: null,
    questions: null,
  };
  notify("item/started", { item: agent, threadId, turnId });
  let text = "";
  if (preface) {
    text += preface;
    notify("item/agentMessage/delta", { threadId, turnId, itemId, delta: preface });
  }
  for (const delta of deltas()) {
    if (activeTurn.interrupted) break;
    text += delta;
    notify("item/agentMessage/delta", { threadId, turnId, itemId, delta });
    await sleep(1000 / RATE);
  }
  notify("item/completed", { item: { ...agent, text }, threadId, turnId });
  const status = activeTurn.interrupted ? "interrupted" : "completed";
  notify("turn/completed", {
    threadId,
    turn: {
      ...turn,
      status,
      items: [{ ...agent, text }],
      completedAt: Math.floor(Date.now() / 1000),
    },
  });
  turns.delete(turnId);
}

const lines = NodeReadline.createInterface({ input: process.stdin });
lines.on("line", (line) => {
  let frame;
  try {
    frame = JSON.parse(line);
  } catch {
    return;
  }
  if (frame.id !== undefined && !frame.method && awaiting.has(frame.id)) {
    awaiting.get(frame.id)(frame.result ?? frame.error);
    awaiting.delete(frame.id);
    return;
  }
  if (frame.id === undefined || !frame.method) return;
  const { id, method, params } = frame;
  if (method === "thread/start" || method === "thread/resume" || method === "thread/fork") {
    turnCwd = params?.cwd ?? turnCwd;
    if (method !== "thread/start" && params?.threadId) threadId = params.threadId;
    const base = results.get("thread/start");
    send({ id, result: { ...base, thread: threadOf(base) } });
    notify("thread/started", { thread: threadOf(base) });
    return;
  }
  if (method === "turn/start") {
    turnCwd = params?.cwd ?? turnCwd;
    const turnId = NodeCrypto.randomUUID();
    send({
      id,
      result: {
        turn: {
          id: turnId,
          items: [],
          itemsView: "notLoaded",
          status: "inProgress",
          error: null,
          startedAt: null,
          completedAt: null,
          durationMs: null,
        },
      },
    });
    const input = (params?.input ?? []).map((part) => ({ ...part, text_elements: [] }));
    void runTurn(turnId, input);
    return;
  }
  if (method === "turn/interrupt") {
    const target = params?.turnId ? turns.get(params.turnId) : [...turns.values()].at(-1);
    if (target) target.interrupted = true;
    send({ id, result: {} });
    return;
  }
  send({ id, result: results.get(method) ?? {} });
});
