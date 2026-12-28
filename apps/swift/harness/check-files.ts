// Checks T3Core's file links and terminal write chunks against the TS originals
// (packages/shared/src/fileLinks.ts, packages/contracts/src/terminal.ts), and which changed files
// count as tests (packages/shared/src/changedFileKind.ts).
import { runParity } from "./parity.ts";
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { chunkTerminalWrite } from "@t3tools/contracts/terminal";
import { isTestChangedFile } from "@t3tools/shared/changedFileKind";
import { resolveMarkdownLinkPath, splitFilePathPosition } from "@t3tools/shared/fileLinks";

const positions = [
  ["src/a.ts", ""],
  ["src/a.ts:12", ""],
  ["src/a.ts:12:4", ""],
  ["src/a.ts:12-20", ""],
  ["src/a.ts:20-12", ""],
  ["src/a.ts:0", ""],
  ["a:1:2:3", ""],
  ["a b/c.md", "#L3"],
  ["a.md", "#L3-L9"],
  ["a.md", "#L3C1-L9C4"],
  ["a.md", "#l3-9"],
  ["a.md:4", "#L9"],
  ["a.md", "#install"],
  ["a.md", "#L3x"],
].map(([path = "", hash = ""]) => ({ path, hash }));
// A `..` past `/` is left out: the original keeps it as written, Swift drops it, and both name one file.
const paths = ["a.ts", "./a.ts", "../b/a.ts", "x/./y/../a.ts", "/etc/hosts"].flatMap((path) =>
  ["/Users/me/repo", "/srv/repo/", "/root/x"].map((cwd) => ({ path, cwd })),
);
// This repository's own files, and names from other languages it has none of.
const changed = [
  ...NodeChildProcess.execFileSync(
    "git",
    ["-C", NodePath.join(import.meta.dirname, "../../.."), "ls-files"],
    { encoding: "utf8", maxBuffer: 1 << 26 },
  )
    .split("\n")
    .filter((path) => path && !path.startsWith('"')),
  "src/FooTest.java",
  "src/Latest.java",
  "a/user_spec.rb",
  "API_SPEC.md",
  "test_a.py",
  "Shop.Tests/A.cs",
  "t/a.t",
  "src/androidTest/kotlin/A.kt",
  "ShopUITests/A.swift",
  "unittests/a.cpp",
  "ut_host/ATest.cpp",
  "src/ATest.cpp",
  "integration-tests/a.go",
  "generators/rails/integration_test/a.rb",
  "__mocks__/generated/a.ts",
  "MockClock.ts",
];
const writes = [
  "",
  "ls\r",
  "a👍".repeat(50_000),
  "👍".repeat(40_000),
  "x".repeat(65_536),
  "x".repeat(65_537),
];

const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-files-")),
  "cases.json",
);
NodeFS.writeFileSync(file, JSON.stringify({ positions, paths, writes, changed }));
const actual = runParity("files", file);

const expected = {
  positions: positions.map(({ path, hash }) => {
    const position = splitFilePathPosition(path, hash);
    return { path: position.path, line: position.line ?? null, endLine: position.endLine ?? null };
  }),
  paths: paths.map(({ path, cwd }) => resolveMarkdownLinkPath(path, cwd)),
  changed: changed.map((path) => isTestChangedFile(path)),
  writes: writes.map((data) => (data ? chunkTerminalWrite(data).map((chunk) => chunk.length) : [])),
};
let [failed, total] = [0, 0];
for (const group of ["positions", "paths", "writes", "changed"] as const) {
  expected[group].forEach((want, index) => {
    total += 1;
    const got = actual[group][index];
    const same =
      typeof want === "object" && !Array.isArray(want)
        ? got.path === want.path && got.line === want.line && got.endLine === want.endLine
        : JSON.stringify(got) === JSON.stringify(want);
    if (same) return;
    failed += 1;
    console.log(`FAIL ${group} ${index}: want ${JSON.stringify(want)} got ${JSON.stringify(got)}`);
  });
}
console.log(
  `${total - failed}/${total} file links, terminal writes and test files match the TS originals`,
);
process.exit(failed === 0 ? 0 : 1);
