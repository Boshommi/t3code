import { parse as parseYaml } from "yaml";
import * as NodeServices from "@effect/platform-node/NodeServices";
import { assert, describe, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";

import { parseClaudeAgentDefinition, resolveClaudeSubagentRun } from "./ClaudeAgentDefinitions.ts";

describe("parseClaudeAgentDefinition", () => {
  it("reads name, model and effort, tolerating Claude Code's unquoted descriptions", () => {
    assert.deepEqual(
      parseClaudeAgentDefinition(
        "---\nname: scout\ndescription: Use this agent when: scouting\nmodel: sonnet\neffort: max\n---\nYou scout.\n",
        parseYaml,
      ),
      { name: "scout", model: "sonnet", effort: "max" },
    );
  });

  it("drops unknown efforts and needs a name", () => {
    assert.deepEqual(parseClaudeAgentDefinition("---\nname: a\neffort: ultra\n---\n", parseYaml), {
      name: "a",
    });
    assert.isUndefined(parseClaudeAgentDefinition("---\nmodel: sonnet\n---\n", parseYaml));
    assert.isUndefined(parseClaudeAgentDefinition("no frontmatter here", parseYaml));
  });
});

it.layer(NodeServices.layer)("resolveClaudeSubagentRun", (it) => {
  const setup = Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const path = yield* Path.Path;
    const root = yield* fs.makeTempDirectoryScoped({ prefix: "t3-claude-agents-" });
    const repository = path.join(root, "repo");
    const cwd = path.join(repository, "packages", "app");
    const configDir = path.join(root, "config");
    yield* fs.makeDirectory(path.join(repository, ".git"), { recursive: true });
    yield* fs.makeDirectory(path.join(cwd, ".claude", "agents"), { recursive: true });
    yield* fs.makeDirectory(path.join(repository, ".claude", "agents"), { recursive: true });
    yield* fs.makeDirectory(path.join(root, ".claude", "agents"), { recursive: true });
    yield* fs.makeDirectory(path.join(configDir, "agents"), { recursive: true });
    const write = (directory: string, file: string, frontmatter: string) =>
      fs.writeFileString(path.join(directory, file), `---\n${frontmatter}\n---\nPrompt.\n`);
    yield* write(path.join(configDir, "agents"), "scout.md", "name: scout\nmodel: user-model");
    yield* write(
      path.join(repository, ".claude", "agents"),
      "scout.md",
      "name: scout\nmodel: repo",
    );
    yield* write(path.join(cwd, ".claude", "agents"), "s.md", "name: scout\nmodel: closest");
    yield* write(
      path.join(repository, ".claude", "agents"),
      "r.md",
      "name: reviewer\neffort: high",
    );
    yield* write(path.join(configDir, "agents"), "follower.md", "name: follower\nmodel: inherit");
    // Above the repository root, so never read.
    yield* write(path.join(root, ".claude", "agents"), "outside.md", "name: outside\nmodel: x");
    return (
      subagentType: string,
      environment: NodeJS.ProcessEnv = {},
      requested: { model?: string; effort?: string } = {},
    ) => resolveClaudeSubagentRun({ subagentType, cwd, configDir, environment, requested });
  });

  it.effect("follows Claude Code's model order", () =>
    Effect.gen(function* () {
      const resolve = yield* setup;
      const environment = { CLAUDE_CODE_SUBAGENT_MODEL: "env-model" };
      assert.deepEqual(yield* resolve("scout", environment), { model: "closest" });
      assert.deepEqual(yield* resolve("scout", environment, { model: "opus" }), { model: "opus" });
      assert.deepEqual(yield* resolve("reviewer", environment), {
        model: "env-model",
        effort: "high",
      });
      // `inherit` pins the parent's model over the environment.
      assert.deepEqual(yield* resolve("follower", environment), {});
      assert.deepEqual(yield* resolve("outside"), {});
      assert.deepEqual(yield* resolve("general-purpose"), {});
      // Forks always run as the parent does.
      assert.deepEqual(yield* resolve("fork", environment), {});
    }),
  );

  it.effect("lets the forcing environment variables win", () =>
    Effect.gen(function* () {
      const resolve = yield* setup;
      assert.deepEqual(
        yield* resolve(
          "scout",
          {
            CLAUDE_CODE_SUBAGENT_MODEL: "env-model",
            CLAUDE_CODE_SUBAGENT_MODEL_FORCE: "1",
            CLAUDE_CODE_EFFORT_LEVEL: "low",
          },
          { model: "opus", effort: "max" },
        ),
        { model: "env-model", effort: "low" },
      );
      assert.deepEqual(yield* resolve("scout", { CLAUDE_CODE_SUBAGENT_MODEL_FORCE: "true" }), {});
    }),
  );
});
