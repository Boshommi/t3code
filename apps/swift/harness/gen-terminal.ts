// Fuzz cases for the Swift port of packages/shared/src/terminalOutput.ts.
//   node harness/gen-terminal.ts [cases=400] [seed=1]
import * as NodeFS from "node:fs";
import { appendTerminalOutput, EMPTY_TERMINAL_OUTPUT } from "@t3tools/shared/terminalOutput";

const count = Number(process.argv[2] ?? 400);
let seed = Number(process.argv[3] ?? 1);
const random = () => ((seed = (seed * 1103515245 + 12345) % 2147483648), seed / 2147483648);
const int = (n: number) => Math.floor(random() * n);
const pick = <T>(items: ReadonlyArray<T>) => items[int(items.length)]!;
const E = "\u001b";

const words = ["build", "ok", "✓", "δοκιμή", "日本", "😀", "a\tb", "progress", "x".repeat(30)];
const pieces: Array<() => string> = [
  () => pick(words),
  () => " ",
  () => "\n",
  () => "\r",
  () => "\b",
  () =>
    `${E}[${pick(["", "0", "1", "2;3", "31", "92", "1;34", "38;5;" + int(300), "48;2;" + int(300) + ";" + int(300) + ";" + int(300), "38:2::1:2:3", "22", "39", "49", "7", "27", "9", "x", ";;"])}m`,
  () => `${E}[${pick(["", "1", "3", "0"])}${pick(["A", "B", "C", "D", "E", "F", "G"])}`,
  () => `${E}[${int(5)};${int(20)}H`,
  () => `${E}[${pick(["", "0", "1", "2"])}K`,
  () => `${E}[${pick(["", "0", "1", "2", "3"])}J`,
  () => pick([`${E}[4:3m`, `${E}[58;5;9m`, `${E}[38;2;1;2m`, `${E}[012m`, `${E}[${int(400)}C\t`]),
  () => `${E}_${pick(["x", "a\nb", ""])}${pick([`${E}\\`, E, `${E}[1m`, "\u0007"])}`,
  () => `${E}[${pick([" ", "?", "0"]).repeat(int(90))}${pick(["", "é", "J"])}`,
  () => `${E}${pick([" ", "#", "("]).repeat(int(4))}${pick(["", "8", "\n", "日"])}`,
  () => "\r\n",
  () => pick([`${E}[s`, `${E}[u`, `${E}7`, `${E}8`, `${E}M`, `${E}(B`, `${E}[?25l`, `${E}[>1c`]),
  () => `${E}]0;title${pick(["\u0007", `${E}\\`, "\n", ""])}`,
  () => `${E}P${"z".repeat(int(80))}`,
  () => String.fromCharCode(int(32)),
  () => "\u0085\u007f",
  () => `${int(100)}%${"\r"}`,
  () => "\ud83d", // lone high surrogate
  () => "\ude00", // lone low surrogate
  () => "y".repeat(int(400)),
  () => "line\n".repeat(int(90)),
  () => `${E}[${int(90)}A${pick(words)}`,
  () => `${E}[${int(90)};${int(10)}H`,
];

const out = new URL("../fixtures/terminal/", import.meta.url);
NodeFS.rmSync(out, { recursive: true, force: true });
NodeFS.mkdirSync(out, { recursive: true });
for (let index = 0; index < count; index += 1) {
  let text = "";
  const length = 5 + int(index % 5 === 0 ? 2000 : 200);
  for (let piece = 0; piece < length; piece += 1) text += pick(pieces)();
  const chunks: string[] = [];
  for (let cursor = 0; cursor < text.length;) {
    const size = 1 + int(index % 3 === 0 ? 8 : 400);
    chunks.push(text.slice(cursor, cursor + size));
    cursor += size;
  }
  const maxChars = pick([64, 200, 1000, 64 * 1024]);
  let state = EMPTY_TERMINAL_OUTPUT;
  for (const chunk of chunks) state = appendTerminalOutput(state, chunk, maxChars);
  // UTF-16 code units, so lone surrogates survive the trip to Swift.
  const units = (text: string) => Array.from({ length: text.length }, (_, i) => text.charCodeAt(i));
  const expected = {
    text: units(state.text),
    truncated: state.truncated,
    pending: units(state.pending),
    linePen: Object.fromEntries(Object.entries(state.linePen).filter(([, value]) => value)),
  };
  const name = String(index).padStart(5, "0");
  NodeFS.writeFileSync(
    new URL(`${name}.json`, out),
    JSON.stringify({ maxChars, chunks: chunks.map(units) }),
  );
  NodeFS.writeFileSync(new URL(`${name}.expected`, out), JSON.stringify(expected));
}
console.log(`${count} terminal cases written`);
