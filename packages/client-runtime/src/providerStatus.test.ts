import { ProviderDriverKind, ProviderInstanceId } from "@t3tools/contracts/providerInstance";
import type { ServerProvider } from "@t3tools/contracts/server";
import { describe, expect, it } from "vite-plus/test";

import { getProviderSummary } from "./providerStatus.ts";

const provider: ServerProvider = {
  instanceId: ProviderInstanceId.make("codex"),
  driver: ProviderDriverKind.make("codex"),
  enabled: true,
  installed: true,
  version: "1.0.0",
  status: "ready",
  auth: { status: "authenticated", label: "ChatGPT" },
  checkedAt: "2026-08-23T00:00:00.000Z",
  models: [],
  slashCommands: [],
  skills: [],
};

describe("getProviderSummary", () => {
  it("does not hide a provider error behind a previous authenticated state", () => {
    expect(
      getProviderSummary({
        ...provider,
        status: "error",
        message: "The provider process failed to start.",
      }),
    ).toEqual({
      headline: "Unavailable",
      detail: "The provider process failed to start.",
    });
  });

  it("keeps authentication failures actionable when their provider status is error", () => {
    expect(
      getProviderSummary({
        ...provider,
        status: "error",
        auth: { status: "unauthenticated" },
        message: "Run codex login.",
      }),
    ).toEqual({
      headline: "Not signed in",
      detail: "Run codex login.",
    });
  });

  it("shows Claude OAuth Token in the provider summary for authenticated and rejected tokens", () => {
    const claudeOAuthProvider: ServerProvider = {
      ...provider,
      instanceId: ProviderInstanceId.make("claude_will"),
      driver: ProviderDriverKind.make("claudeAgent"),
      auth: {
        status: "authenticated",
        type: "oauthToken",
        label: "Claude OAuth Token",
        workspaceId: "org-will",
      },
    };
    expect(getProviderSummary(claudeOAuthProvider)).toEqual({
      headline: "Signed in · Claude OAuth Token",
      detail: null,
      account: "Claude OAuth Token",
    });
    expect(
      getProviderSummary({
        ...claudeOAuthProvider,
        status: "error",
        auth: { status: "unauthenticated", type: "oauthToken", label: "Claude OAuth Token" },
        message: "Claude rejected the configured OAuth token.",
      }),
    ).toEqual({
      headline: "Not signed in · Claude OAuth Token",
      detail: "Claude rejected the configured OAuth token.",
    });
  });
});
