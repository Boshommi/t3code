#!/usr/bin/env node
// macOS ties privacy permissions to an app's signature, and an unsigned build gets a new one every
// time. Signing local builds with one certificate keeps their permissions across rebuilds.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime";
import * as NodeServices from "@effect/platform-node/NodeServices";
import * as Clock from "effect/Clock";
import * as Config from "effect/Config";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Layer from "effect/Layer";
import * as Logger from "effect/Logger";
import * as Option from "effect/Option";
import * as Path from "effect/Path";
import * as Schema from "effect/Schema";
import * as Command from "effect/cli/Command";
import * as Flag from "effect/cli/Flag";
import * as ChildProcess from "effect/process/ChildProcess";
import * as ChildProcessSpawner from "effect/process/ChildProcessSpawner";

import * as HostProcess from "@t3tools/shared/HostProcess";

const BUNDLE_ID = "com.t3tools.t3code";
const QUIT_TIMEOUT_SECONDS = 120;

class InstallDesktopError extends Schema.TaggedError<InstallDesktopError>()("InstallDesktopError", {
  reason: Schema.String,
}) {
  override get message(): string {
    return this.reason;
  }
}

class InstallDesktopCommandError extends Schema.TaggedError<InstallDesktopCommandError>()(
  "InstallDesktopCommandError",
  { command: Schema.String, exitCode: Schema.Int },
) {
  override get message(): string {
    return `${this.command} exited with code ${this.exitCode}.`;
  }
}

const fail = (reason: string) => Effect.fail(new InstallDesktopError({ reason }));

const capture = Effect.fn("installDesktop.capture")(function* (
  command: string,
  args: ReadonlyArray<string>,
) {
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  return yield* spawner.string(ChildProcess.make(command, args));
});

const run = Effect.fn("installDesktop.run")(function* (
  command: string,
  args: ReadonlyArray<string>,
  options: ChildProcess.CommandOptions = {},
) {
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  const exitCode = Number(
    yield* spawner.exitCode(
      ChildProcess.make(command, args, { stdout: "inherit", stderr: "inherit", ...options }),
    ),
  );
  if (exitCode !== 0) return yield* new InstallDesktopCommandError({ command, exitCode });
});

const listProcesses = capture("ps", ["-axo", "pid=,ppid=,comm="]).pipe(
  Effect.map((output) =>
    output.split("\n").flatMap((line) => {
      const match = /^\s*(\d+)\s+(\d+)\s+(.+)$/.exec(line);
      return match ? [{ pid: Number(match[1]), parent: Number(match[2]), path: match[3]! }] : [];
    }),
  ),
);

/** Installing quits T3 Code, which would also end this script if T3 Code started it. */
const refuseInsideApp = Effect.fn("installDesktop.refuseInsideApp")(function* (prefix: string) {
  const processes = new Map((yield* listProcesses).map((entry) => [entry.pid, entry]));
  let current = processes.get(process.pid);
  while (current) {
    if (current.path.startsWith(prefix)) {
      return yield* fail("Run this from a separate terminal, not from inside T3 Code.");
    }
    current = processes.get(current.parent);
  }
});

const resolveIdentity = Effect.fn("installDesktop.resolveIdentity")(function* (
  requested: Option.Option<string>,
) {
  const output = yield* capture("security", ["find-identity", "-v", "-p", "codesigning"]);
  const identities = [...output.matchAll(/^\s*\d+\) ([0-9A-F]{40}) "(.+)"$/gm)].map((match) => ({
    hash: match[1]!,
    name: match[2]!,
  }));
  const choices = identities.map(({ hash, name }) => `  ${hash}  ${name}`).join("\n");
  if (Option.isSome(requested)) {
    const match = identities.find(({ hash }) => hash === requested.value.toUpperCase());
    return match?.hash ?? (yield* fail(`No valid signing certificate matches. Found:\n${choices}`));
  }
  if (identities.length === 1) return identities[0]!.hash;
  return yield* fail(
    identities.length === 0
      ? "No code signing certificate found. Create an Apple Development one in Xcode > Settings > Accounts."
      : `Choose a certificate with --identity or T3CODE_DESKTOP_SIGN_IDENTITY:\n${choices}`,
  );
});

const designatedRequirement = Effect.fn("installDesktop.designatedRequirement")(function* (
  app: string,
) {
  const output = yield* capture("codesign", ["-d", "-r-", app]);
  return /designated => (.+)/.exec(output)?.[1];
});

const newestArchive = Effect.fn("installDesktop.newestArchive")(function* (releaseDir: string) {
  const fs = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const names = yield* fs.readDirectory(releaseDir).pipe(Effect.orElseSucceed(() => []));
  const archives = yield* Effect.forEach(
    names.filter((name) => /^T3-Code-.+\.zip$/.test(name)),
    (name) =>
      fs.stat(path.join(releaseDir, name)).pipe(
        Effect.map((info) => ({
          file: path.join(releaseDir, name),
          modifiedAt: Option.match(info.mtime, { onNone: () => 0, onSome: (at) => at.getTime() }),
        })),
      ),
  );
  return archives.toSorted((left, right) => right.modifiedAt - left.modifiedAt)[0];
});

const quitApp = Effect.fn("installDesktop.quitApp")(function* (executable: string) {
  const isRunning = listProcesses.pipe(
    Effect.map((processes) => processes.some((entry) => entry.path === executable)),
  );
  if (!(yield* isRunning)) return;
  yield* Effect.log("Quitting T3 Code");
  // Fails when the terminal may not control other apps; quitting by hand works too.
  yield* run("osascript", ["-e", `tell application id "${BUNDLE_ID}" to quit`], {
    stdout: "ignore",
    stderr: "ignore",
  }).pipe(Effect.ignore);
  for (let second = 0; second < QUIT_TIMEOUT_SECONDS; second++) {
    if (!(yield* isRunning)) return;
    if (second === 10) yield* Effect.log("Still open. Quit T3 Code yourself to continue.");
    yield* Effect.sleep("1 second");
  }
  return yield* fail("T3 Code is still running, so nothing was installed.");
});

const installDesktop = Effect.fn("installDesktop")(function* (input: {
  readonly skipBuild: boolean;
  readonly identity: Option.Option<string>;
  readonly applicationsDir: string;
}) {
  const fs = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  if ((yield* HostProcess.Platform) !== "darwin") {
    return yield* fail("install:desktop supports macOS only.");
  }
  const repoRoot = yield* path.fromFileUrl(new URL("..", import.meta.url));
  const applicationsDir = path.resolve(input.applicationsDir);
  yield* refuseInsideApp(path.join(applicationsDir, "T3 Code"));
  const identity = yield* resolveIdentity(input.identity);

  const startedAt = yield* Clock.currentTimeMillis;
  if (!input.skipBuild) {
    yield* run(
      "node",
      [
        path.join(repoRoot, "scripts/build-desktop-artifact.ts"),
        "--platform",
        "mac",
        "--target",
        "dmg",
      ],
      // A local build publishes nothing, so keep GitHub tokens out of it.
      {
        cwd: repoRoot,
        env: {
          ...(yield* HostProcess.Environment),
          GH_TOKEN: undefined,
          GITHUB_TOKEN: undefined,
        },
      },
    );
  }
  const archive = yield* newestArchive(path.join(repoRoot, "release"));
  if (!archive || (!input.skipBuild && archive.modifiedAt < startedAt)) {
    return yield* fail("No new T3-Code zip in release/.");
  }

  yield* Effect.log(`Signing ${path.basename(archive.file)}`);
  const unpacked = yield* fs.makeTempDirectoryScoped({ prefix: "t3code-install-" });
  yield* run("ditto", ["-x", "-k", archive.file, unpacked]);
  const appName = (yield* fs.readDirectory(unpacked)).find((name) => name.endsWith(".app"));
  if (!appName) return yield* fail(`No app inside ${archive.file}.`);
  const app = path.join(unpacked, appName);
  yield* run("codesign", ["--force", "--deep", "--timestamp=none", "--sign", identity, app]);
  yield* run("codesign", ["--verify", "--deep", "--strict", app]);

  const target = path.join(applicationsDir, appName);
  const installed = yield* fs.exists(target);
  const previousRequirement = installed ? yield* designatedRequirement(target) : undefined;

  // Copy next to the target first, so a failed copy leaves the installed app alone.
  const staging = yield* fs.makeTempDirectoryScoped({
    directory: applicationsDir,
    prefix: ".t3code-install-",
  });
  const staged = path.join(staging, appName);
  yield* run("ditto", [app, staged]);
  yield* quitApp(path.join(target, "Contents/MacOS", path.basename(appName, ".app")));

  yield* Effect.log(`Installing ${target}`);
  if (installed) yield* run("trash", [target]);
  yield* fs.rename(staged, target);

  if ((yield* designatedRequirement(target)) !== previousRequirement) {
    // macOS keeps the old signature on this entry, so its Settings switch would do nothing.
    yield* run("tccutil", ["reset", "SystemPolicyAppDataDetailed", BUNDLE_ID]).pipe(Effect.ignore);
    yield* Effect.log(
      "The app's signature changed, so macOS may ask for its permissions again. Access to other apps' data is under Privacy & Security > Files & Folders.",
    );
  }
  yield* run("open", [target]);
  yield* Effect.log(installed ? "Done. The previous version is in the Trash." : "Done.");
}, Effect.scoped);

const command = Command.make(
  "install-desktop",
  {
    skipBuild: Flag.Boolean("skip-build").pipe(
      Flag.withDescription("Install the newest build in release/ instead of building."),
      Flag.withDefault(false),
    ),
    identity: Flag.String("identity").pipe(
      Flag.withDescription(
        "SHA-1 of the signing certificate (env: T3CODE_DESKTOP_SIGN_IDENTITY). Optional when only one is installed.",
      ),
      Flag.withFallbackConfig(Config.String("T3CODE_DESKTOP_SIGN_IDENTITY")),
      Flag.optional,
    ),
    applicationsDir: Flag.String("applications-dir").pipe(
      Flag.withDescription("Folder to install into."),
      Flag.withDefault("/Applications"),
    ),
  },
  installDesktop,
).pipe(Command.withDescription("Build, sign, and install the macOS app from this checkout."));

if (import.meta.main) {
  Command.run(command, { version: "0.0.0" }).pipe(
    Effect.provide(Layer.mergeAll(Logger.layer([Logger.consolePretty()]), NodeServices.layer)),
    NodeRuntime.runMain,
  );
}
