import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";

import {
  findRepositoryRoot,
  parseClaudeFrontmatter,
  type ParseYamlDocument,
} from "./ClaudeSkills.ts";

const EFFORT_LEVELS: ReadonlySet<string> = new Set(["low", "medium", "high", "xhigh", "max"]);

function effortLevel(value: unknown): string | undefined {
  const level = typeof value === "string" ? value.trim().toLowerCase() : "";
  return EFFORT_LEVELS.has(level) ? level : undefined;
}

// Claude Code's isEnvTruthy.
function isEnvTruthy(value: string | undefined): boolean {
  return value !== undefined && ["1", "true", "yes", "on"].includes(value.trim().toLowerCase());
}

export interface ClaudeAgentDefinition {
  readonly name: string;
  /** May be `inherit`, which pins the parent's model over `CLAUDE_CODE_SUBAGENT_MODEL`. */
  readonly model?: string;
  readonly effort?: string;
}

export function parseClaudeAgentDefinition(
  contents: string,
  parseYamlDocument: ParseYamlDocument,
): ClaudeAgentDefinition | undefined {
  const frontmatter = parseClaudeFrontmatter(contents, parseYamlDocument);
  if (frontmatter.kind !== "parsed") return undefined;
  const { name, model, effort } = frontmatter.record;
  const trimmedName = typeof name === "string" ? name.trim() : "";
  if (trimmedName.length === 0) return undefined;
  const trimmedModel = typeof model === "string" ? model.trim() : "";
  const level = effortLevel(effort);
  return {
    name: trimmedName,
    ...(trimmedModel.length > 0 ? { model: trimmedModel } : {}),
    ...(level === undefined ? {} : { effort: level }),
  };
}

/**
 * Claude Code's agent directories in priority order: every project `.claude/agents` from the
 * cwd up to the repository root (closest wins), then the config dir's. Plugin, managed and
 * `--agents` definitions are not read.
 */
const claudeAgentDirectories = Effect.fnUntraced(function* (
  cwd: string | null,
  configDir: string,
): Effect.fn.Return<ReadonlyArray<string>, never, FileSystem.FileSystem | Path.Path> {
  const path = yield* Path.Path;
  const directories: Array<string> = [];
  if (cwd !== null) {
    const root = yield* findRepositoryRoot(cwd);
    let current = path.resolve(cwd);
    while (true) {
      directories.push(path.join(current, ".claude", "agents"));
      const parent = path.dirname(current);
      if (root === undefined || current === root || parent === current) break;
      current = parent;
    }
  }
  directories.push(path.join(configDir, "agents"));
  return directories;
});

const findClaudeAgentDefinition = Effect.fn("findClaudeAgentDefinition")(function* (
  name: string,
  cwd: string | null,
  configDir: string,
): Effect.fn.Return<ClaudeAgentDefinition | undefined, never, FileSystem.FileSystem | Path.Path> {
  const fileSystem = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  let parseYamlDocument: ParseYamlDocument | undefined;
  for (const directory of yield* claudeAgentDirectories(cwd, configDir)) {
    // Scanned recursively; identity is the frontmatter `name`, not the file path.
    const entries = yield* fileSystem
      .readDirectory(directory, { recursive: true })
      .pipe(Effect.orElseSucceed((): ReadonlyArray<string> => []));
    for (const entry of [...entries].filter((file) => file.endsWith(".md")).toSorted()) {
      const contents = yield* fileSystem
        .readFileString(path.join(directory, entry))
        .pipe(Effect.orElseSucceed(() => ""));
      parseYamlDocument ??= (yield* Effect.promise(() => import("yaml"))).parse;
      const definition = parseClaudeAgentDefinition(contents, parseYamlDocument);
      if (definition?.name === name) return definition;
    }
  }
  return undefined;
});

/**
 * What Claude Code runs a new subagent with; `task_started` carries neither. Follows Claude
 * Code's documented order (call, definition, `CLAUDE_CODE_SUBAGENT_MODEL`, forcing env vars
 * first). `undefined` falls back to the parent's.
 */
export const resolveClaudeSubagentRun = Effect.fn("resolveClaudeSubagentRun")(function* (input: {
  readonly subagentType: string | undefined;
  readonly cwd: string | null;
  readonly configDir: string;
  readonly environment: NodeJS.ProcessEnv;
  readonly requested: { readonly model?: string; readonly effort?: string };
}): Effect.fn.Return<
  { readonly model?: string; readonly effort?: string },
  never,
  FileSystem.FileSystem | Path.Path
> {
  const name = input.subagentType?.trim() ?? "";
  if (name === "fork") return input.requested;
  const environmentModel = input.environment.CLAUDE_CODE_SUBAGENT_MODEL?.trim() || undefined;
  const forceModel = isEnvTruthy(input.environment.CLAUDE_CODE_SUBAGENT_MODEL_FORCE);
  const environmentEffort = effortLevel(input.environment.CLAUDE_CODE_EFFORT_LEVEL);
  const needsDefinition =
    name.length > 0 &&
    ((!forceModel && input.requested.model === undefined) ||
      (environmentEffort === undefined && input.requested.effort === undefined));
  const definition = needsDefinition
    ? yield* findClaudeAgentDefinition(name, input.cwd, input.configDir)
    : undefined;
  const model = forceModel
    ? environmentModel
    : (input.requested.model ??
      (definition?.model === undefined
        ? environmentModel
        : definition.model === "inherit"
          ? undefined
          : definition.model));
  const effort = environmentEffort ?? input.requested.effort ?? definition?.effort;
  return {
    ...(model === undefined ? {} : { model }),
    ...(effort === undefined ? {} : { effort }),
  };
});
