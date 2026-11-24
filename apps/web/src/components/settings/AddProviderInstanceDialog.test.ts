import { describe, expect, it } from "vite-plus/test";

import {
  resolveWizardNavigation,
  withClaudeAccountDirectory,
} from "./AddProviderInstanceDialog.logic";

describe("withClaudeAccountDirectory", () => {
  it("gives a new Claude account its own directory on the shared home", () => {
    expect(withClaudeAccountDirectory({}, "claudeAgent_work")).toEqual({
      shadowHomePath: "~/.claude-t3/claudeAgent_work",
    });
  });

  it("keeps a folder the user chose", () => {
    expect(withClaudeAccountDirectory({ homePath: "~/.claude_personal" }, "x")).toEqual({
      homePath: "~/.claude_personal",
    });
    expect(withClaudeAccountDirectory({ shadowHomePath: "~/accounts/work" }, "x")).toEqual({
      shadowHomePath: "~/accounts/work",
    });
  });
});

describe("resolveWizardNavigation", () => {
  const invalidId = { instanceIdError: "Instance ID is required." };

  // regression: #2813 the wizard advanced past an invalid instance id
  it("blocks Next from Identity to Config while the instance id is invalid", () => {
    expect(resolveWizardNavigation(1, 2, 3, invalidId)).toEqual({
      kind: "blocked",
      step: 1,
      error: "Instance ID is required.",
    });
  });
});
