// Runs the built t3-parity: `T3_PARITY`, else the newest of the debug and release builds.
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodeURL from "node:url";

const modifiedAt = (file: string) => NodeFS.statSync(file, { throwIfNoEntry: false })?.mtimeMs ?? 0;

export const parityBinary =
  process.env.T3_PARITY ??
  ["debug", "release"]
    .map((build) =>
      NodeURL.fileURLToPath(new URL(`../.build/${build}/t3-parity`, import.meta.url)),
    )
    .toSorted((left, right) => modifiedAt(right) - modifiedAt(left))[0]!;

/** The JSON a `t3-parity` mode prints. */
export const runParity = (...args: ReadonlyArray<string>): any =>
  JSON.parse(
    NodeChildProcess.execFileSync(parityBinary, args, {
      encoding: "utf8",
      maxBuffer: 256 * 1024 * 1024,
    }),
  );
