import * as HostProcess from "@t3tools/shared/HostProcess";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";

import { expandHomePath } from "@t3tools/provider-core/server/pathExpansion";

import * as ServerConfig from "./config.ts";
import * as ServerSettings from "./serverSettings.ts";

/**
 * The empty setting (the default) puts a project's worktrees inside its main checkout, in
 * `<checkout>/.t3/worktrees/<branch>`. That folder stays managed after the setting changes.
 */
export function projectWorktreesDirectory(checkout: string, path: Path.Path): string {
  return path.join(checkout, ".t3", "worktrees");
}

/** `info/exclude` text that keeps in-project worktrees out of the main checkout's status. */
export function withProjectWorktreesExcluded(excludeText: string): string {
  const covered = excludeText
    .split(/\r?\n/)
    .some((line) => [".t3", ".t3/worktrees"].includes(line.trim().replace(/^\/|\/$/g, "")));
  if (covered) return excludeText;
  const separator = excludeText === "" || excludeText.endsWith("\n") ? "" : "\n";
  return `${excludeText}${separator}/.t3/worktrees/\n`;
}

/**
 * Where a custom setting puts worktrees, or `defaultDir` (the T3 home folder) for the empty
 * setting when a repository has no main checkout to hold them.
 * Null for filesystem roots or settings not absolute on this host, including synced foreign-platform paths.
 */
export function resolveWorktreesDirectory(
  setting: string,
  defaultDir: string,
  path: Path.Path,
  home: string,
): string | null {
  if (setting === "") return defaultDir;
  const expanded = expandHomePath(setting, home);
  if (!path.isAbsolute(expanded)) return null;
  const resolved = path.resolve(expanded);
  return isFilesystemRoot(resolved, path) ? null : resolved;
}

/** Callers re-check after resolving symlinks: a link can point at a root. */
export function isFilesystemRoot(directory: string, path: Path.Path): boolean {
  return path.dirname(directory) === directory;
}

export function managedWorktreesDirectories(
  settings: {
    readonly worktreesDirectory: string;
    readonly previousWorktreesDirectories: ReadonlyArray<string>;
  },
  defaultDir: string,
  path: Path.Path,
  home: string,
): ReadonlyArray<string> {
  const directories = new Set([defaultDir]);
  for (const setting of [settings.worktreesDirectory, ...settings.previousWorktreesDirectories]) {
    const directory = resolveWorktreesDirectory(setting, defaultDir, path, home);
    if (directory !== null) directories.add(directory);
  }
  return [...directories];
}

// Client paths/branches are untrusted; recreate only real paths matching managed-folder/repo/branch,
// or `<project>/.t3/worktrees/<branch>` for the thread's own project, read from the server's store.
export const makeIsManagedWorktreePath = Effect.gen(function* () {
  const fileSystem = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const serverConfig = yield* ServerConfig.ServerConfig;
  const serverSettings = yield* ServerSettings.ServerSettingsService;

  // Match Git's symlink-following location: nearest real ancestor plus missing path components.
  const realLocation = (target: string): Effect.Effect<string> =>
    fileSystem.realPath(target).pipe(
      Effect.catch(() => {
        const parent = path.dirname(target);
        return parent === target
          ? Effect.succeed(target)
          : Effect.map(realLocation(parent), (real) => path.join(real, path.basename(target)));
      }),
    );

  const isWithin = (root: string, candidate: string, depth: number) => {
    if (isFilesystemRoot(root, path)) return false;
    const relative = path.relative(root, candidate);
    const segments = relative.split(path.sep);
    return (
      !path.isAbsolute(relative) &&
      segments.length === depth &&
      segments.every((segment) => segment !== "" && segment !== "..")
    );
  };

  return Effect.fn("worktreesDirectory.isManagedWorktreePath")(function* (
    worktreePath: string,
    projectRoot: string,
  ) {
    // git resolves a relative path against the project, not the server cwd.
    if (!path.isAbsolute(worktreePath)) return false;
    // Require normalized paths; Git and realPath disagree on .. after symlink traversal.
    if (path.resolve(worktreePath) !== worktreePath) return false;
    const settings = yield* serverSettings.getSettings.pipe(
      Effect.orElseSucceed(() => ({
        worktreesDirectory: "",
        previousWorktreesDirectories: [],
      })),
    );
    const roots = yield* Effect.forEach(
      managedWorktreesDirectories(
        settings,
        serverConfig.worktreesDir,
        path,
        yield* HostProcess.HomeDirectory,
      ),
      realLocation,
    );
    const candidate = yield* realLocation(worktreePath);
    if (roots.some((root) => isWithin(root, candidate, 2))) return true;
    if (!path.isAbsolute(projectRoot)) return false;
    // Lexical below the project's real root, so a `.t3` symlink in the repository cannot redirect it.
    const realProjectRoot = yield* realLocation(path.resolve(projectRoot));
    return isWithin(projectWorktreesDirectory(realProjectRoot, path), candidate, 1);
  });
});
