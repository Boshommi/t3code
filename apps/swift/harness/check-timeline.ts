// Checks the transcript's T3Core ports against the TypeScript they come from:
// question answers, approval text, provider errors and links.
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { runParity } from "./parity.ts";

const runtime = new URL("../../../packages/client-runtime/src/", import.meta.url).href;
const shared = new URL("../../../packages/shared/src/", import.meta.url).href;
await import(`${shared}testing/i18n.ts`);
const { buildPendingUserInputAnswers } = await import(`${runtime}state/pendingUserInput.ts`);
const { approvalTextParts } = await import(`${runtime}state/threadRequests.ts`);
const { providerErrorPresentation } = await import(`${runtime}work-log/presentation.ts`);
const { hostedThreadLink } = await import(`${shared}threadLinks.ts`);
const { collectComposerContextReferences } = await import(`${shared}composerContextReferences.ts`);
const { formatContextWindowTokens } = await import(
  new URL("../../web/src/lib/contextWindow.ts", import.meta.url).href
);
const onePassword = await import(
  new URL("../../../packages/secret-provider-onepassword/src/shared/definition.ts", import.meta.url)
    .href
);

type Case = { kind: string; input: any; expected: unknown };
const cases: Case[] = [];

const options = [{ label: "Yes", value: "y", description: "" }, { label: "No" }];
const drafts = [
  undefined,
  {},
  { selectedOptionValues: ["y"] },
  { selectedOptionValues: ["No", "y", "No"] },
  { selectedOptionValues: ["gone"] },
  { selectedOptionValues: ["y"], customAnswer: "  typed  " },
  { customAnswer: "   " },
  { customAnswer: "" },
];
for (const multiSelect of [undefined, false, true])
  for (const required of [undefined, false, true])
    for (const minSelections of [undefined, 1, 2])
      for (const allowCustomAnswer of [undefined, false])
        for (const initialAnswer of [undefined, "start"])
          for (const offered of [options, []])
            for (const draft of drafts) {
              const question: any = {
                id: "q",
                header: "Topic",
                question: "Which?",
                options: offered,
              };
              if (multiSelect !== undefined) question.multiSelect = multiSelect;
              if (required !== undefined) question.required = required;
              if (minSelections !== undefined) question.minSelections = minSelections;
              if (allowCustomAnswer !== undefined) question.allowCustomAnswer = allowCustomAnswer;
              if (initialAnswer !== undefined) question.initialAnswer = initialAnswer;
              const input = { questions: [question], drafts: draft ? { q: draft } : {} };
              cases.push({
                kind: "answers",
                input,
                expected: buildPendingUserInputAnswers(input.questions, input.drafts),
              });
            }

for (const text of [
  "ls -la",
  "rm\u200b -rf /\u202e",
  "echo 👨‍👩‍👧 ❤️ 1️⃣ 👍🏽",
  "a\r\nb\tc\u001b[0m\u0008",
  // Not leading: Foundation's JSON reader drops a U+FEFF that starts a string.
  "\u00ad\ufeff\u2028end",
  "a\ufeffb",
  "x".repeat(20_001),
  "🙂".repeat(12_000),
]) {
  // The app's own limits: a native text view lays out less at once.
  const scan = approvalTextParts(text, {
    length: 20_000,
    namedRuns: 1e9,
    tailLength: 4_000,
    tailNamedRuns: 1e9,
  });
  const shown = (parts: any[]) => parts.map(({ text, named = false }) => ({ text, named }));
  const expected = { head: shown(scan.parts), hidden: scan.hiddenLength, tail: shown(scan.tail) };
  cases.push({ kind: "approval", input: { text }, expected });
}

for (const status of ["running", "completed", "failed", "cancelled"])
  for (const retry of [
    undefined,
    { attempt: 1, maxAttempts: null, retryDelayMs: 0 },
    { attempt: 1, maxAttempts: 5, retryDelayMs: 750 },
    { attempt: 3, maxAttempts: 5, retryDelayMs: 2_340 },
  ]) {
    const item: any = {
      type: "error",
      status,
      title: null,
      failure: { class: "transport", message: "Lost it." },
    };
    if (retry) item.retry = retry;
    const shown = providerErrorPresentation(item);
    cases.push({
      kind: "failure",
      input: item,
      expected: { title: shown.label, message: shown.detail },
    });
  }

for (const [environmentId, threadId] of [
  ["env-1", "thread"],
  ["a/b", "c d.(e)~!*'"],
])
  cases.push({
    kind: "threadLink",
    input: { environmentId, threadId },
    expected: hostedThreadLink({ environmentId, threadId }),
  });

for (const value of [
  0, 999, 1_000, 1_049, 1_050, 9_949, 9_999, 10_400, 182_000, 999_499, 999_500, 1_250_000,
])
  cases.push({
    kind: "tokens",
    input: { value },
    expected: formatContextWindowTokens(value, "en"),
  });

for (const text of [
  "plain",
  "see [app.ts](t3-context://v1/review-comment/c_1) now",
  "![shot](t3-context://v1/image/i1)[b](t3-context://v1/file/f-2)",
  "[bad](t3-context://v2/file/f) [x](https://a.b)",
])
  cases.push({
    kind: "references",
    input: { text },
    expected: collectComposerContextReferences(text).map((found: any) => ({
      kind: found.kind,
      id: found.contextId,
      label: found.label,
    })),
  });

for (const text of [
  "op://vault/item/field",
  "op://My Vault/item name/section/field",
  "op://vault/item/otp?attribute=otp",
  "op://vault/item",
  "op:// vault/item/field",
  "op://a/b/c/d/e",
  "https://vault/item/field",
])
  cases.push({
    kind: "secret",
    input: { text },
    expected: onePassword.definition.isReference(text),
  });

const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-timeline-")),
  "cases.json",
);
NodeFS.writeFileSync(file, JSON.stringify(cases));
const answers = runParity("timeline", file);

/** Key order and absent keys do not matter; values do. */
const normal = (value: any): any =>
  Array.isArray(value)
    ? value.map(normal)
    : value && typeof value === "object"
      ? Object.fromEntries(
          Object.keys(value)
            .filter((key) => value[key] !== undefined)
            .sort()
            .map((key) => [key, normal(value[key])]),
        )
      : value;
const totals = new Map<string, [number, number]>();
let failed = 0;
cases.forEach((test, index) => {
  const [expected, actual] = [test.expected, answers[index]].map((value) =>
    JSON.stringify(normal(value)),
  );
  const total = totals.get(test.kind) ?? [0, 0];
  total[1] += 1;
  if (expected === actual) total[0] += 1;
  else if (++failed <= 12)
    console.log(
      `FAIL ${test.kind} ${JSON.stringify(test.input).slice(0, 220)}\n  web   ${expected?.slice(0, 220)}\n  swift ${actual?.slice(0, 220)}`,
    );
  totals.set(test.kind, total);
});
for (const [kind, [passed, total]] of totals)
  console.log(`${passed}/${total} ${kind} cases match the web`);
process.exit(failed === 0 ? 0 : 1);
