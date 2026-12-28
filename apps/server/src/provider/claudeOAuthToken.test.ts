import * as NodeCrypto from "@effect/platform-node/NodeCrypto";
import * as NodeServices from "@effect/platform-node/NodeServices";
import { it as effectIt } from "@effect/vitest";
import { ClaudeSettings } from "@t3tools/contracts/settings";
import * as Duration from "effect/Duration";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Layer from "effect/Layer";
import * as Path from "effect/Path";
import * as Ref from "effect/Ref";
import * as Schema from "effect/Schema";
import * as HttpClient from "effect/http/HttpClient";
import * as HttpClientError from "effect/http/HttpClientError";
import * as HttpClientResponse from "effect/http/HttpClientResponse";
import * as TestClock from "effect/testing/TestClock";
import { describe, expect, it } from "vite-plus/test";

import { checkClaudeProviderStatus, claudeAuthMetadata } from "./ClaudeProvider.ts";
import {
  claudeOAuthTokenFingerprint,
  isOAuthScopeInsufficient,
  makeClaudeOAuthTokenProbe,
  OAUTH_MESSAGES_PROBE_MIN_INTERVAL_MS,
  OAUTH_MESSAGES_PROBE_TTL_MS,
  parseClaudeOAuthProfile,
} from "./claudeOAuthToken.ts";
import type { ClaudeScopedLimitNames } from "./claudeUsageLimits.ts";

const EMPTY_CLAUDE_SCOPED_LIMIT_NAMES: ClaudeScopedLimitNames = { overageIncluded: undefined };

const hostPath = process.env.PATH;
const decodeClaudeSettings = Schema.decodeEffect(ClaudeSettings);
const cryptoAndNodeLayer = Layer.mergeAll(NodeServices.layer, NodeCrypto.layer);

const makeFakeVersionCli = Effect.fn("claudeOAuthToken.test.makeFakeVersionCli")(function* () {
  const fs = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const dir = yield* fs.makeTempDirectoryScoped();
  const scriptPath = path.join(dir, "claude.mjs");
  yield* fs.writeFileString(
    scriptPath,
    '#!/usr/bin/env node\nif (process.argv.includes("--version")) { console.log("2.1.80 (Claude Code)"); process.exit(0); }\nprocess.exit(0);\n',
  );
  yield* fs.chmod(scriptPath, 0o755);
  return { dir, scriptPath };
});

describe("parseClaudeOAuthProfile", () => {
  it("extracts email, subscription type, and workspaceId from nested profile responses", () => {
    expect(
      parseClaudeOAuthProfile(
        {
          account: { email: "will@example.com" },
          organization: {
            uuid: "org-will-123",
            organization_type: "claude_max",
          },
        },
        {},
      ),
    ).toEqual({
      email: "will@example.com",
      subscriptionType: "max",
      workspaceId: "org-will-123",
    });
  });

  it("falls back to response headers for organization/workspace id", () => {
    expect(
      parseClaudeOAuthProfile(
        { email: "team@example.com", subscription_type: "pro" },
        { "anthropic-organization-id": "org-header-456" },
      ),
    ).toEqual({
      email: "team@example.com",
      subscriptionType: "pro",
      workspaceId: "org-header-456",
    });
  });
});

describe("isOAuthScopeInsufficient", () => {
  it("detects HTTP 403 oauth_scope_insufficient responses only", () => {
    expect(
      isOAuthScopeInsufficient(
        403,
        JSON.stringify({
          type: "error",
          error: {
            type: "permission_error",
            message: "OAuth token does not meet scope requirement user:profile",
            code: "oauth_scope_insufficient",
          },
        }),
      ),
    ).toBe(true);
    expect(
      isOAuthScopeInsufficient(
        403,
        JSON.stringify({ error: { type: "permission_error", message: "missing user:profile" } }),
      ),
    ).toBe(true);
    expect(isOAuthScopeInsufficient(401, "oauth_scope_insufficient")).toBe(false);
    expect(isOAuthScopeInsufficient(403, "unrelated forbidden")).toBe(false);
  });
});

describe("claudeAuthMetadata", () => {
  it("returns Claude OAuth Token when authenticated via CLAUDE_CODE_OAUTH_TOKEN without subscriptionType", () => {
    expect(
      claudeAuthMetadata({
        subscriptionType: undefined,
        authMethod: undefined,
        apiKeySource: "none",
        usesOAuthToken: true,
      }),
    ).toEqual({
      type: "oauthToken",
      label: "Claude OAuth Token",
    });
  });

  it("prefers subscriptionType when a full-scope OAuth token provides profile metadata", () => {
    expect(
      claudeAuthMetadata({
        subscriptionType: "max",
        authMethod: "oauth_token",
        apiKeySource: "none",
        usesOAuthToken: true,
      }),
    ).toEqual({
      type: "max",
      label: "Claude Max Subscription",
    });
  });

  it("prefers API key metadata when an API key is configured", () => {
    expect(
      claudeAuthMetadata({
        subscriptionType: undefined,
        authMethod: "oauth_token",
        apiKeySource: "ANTHROPIC_API_KEY",
        usesOAuthToken: true,
      }),
    ).toEqual({
      type: "apiKey",
      label: "Claude API Key",
    });
  });
});

effectIt.layer(cryptoAndNodeLayer)("claudeOAuthTokenFingerprint", (it) => {
  it.effect("produces deterministic non-reversible fingerprints per token", () =>
    Effect.gen(function* () {
      const a1 = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-secret-alpha");
      const a2 = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-secret-alpha");
      const b = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-secret-beta");
      expect(a1).toBe(a2);
      expect(a1).not.toBe(b);
      expect(a1).toMatch(/^[0-9a-f]{64}$/);
      expect(a1).not.toContain("secret-alpha");
    }),
  );
});

effectIt.layer(cryptoAndNodeLayer)("makeClaudeOAuthTokenProbe", (it) => {
  it.effect(
    "uses /api/oauth/profile and /api/oauth/usage for full-scope OAuth tokens without calling /v1/messages",
    () =>
      Effect.gen(function* () {
        const calls: Array<{ readonly method: string; readonly url: string }> = [];
        const client = HttpClient.make((request) => {
          calls.push({ method: request.method, url: request.url });
          expect(request.headers.authorization).toBe("Bearer sk-ant-oat01-full-scope");
          expect(request.headers["anthropic-beta"]).toBe("oauth-2025-04-20");
          if (request.url.endsWith("/api/oauth/profile")) {
            return Effect.succeed(
              HttpClientResponse.fromWeb(
                request,
                Response.json({
                  account: { email: "full@example.com" },
                  organization: { uuid: "org-full", organization_type: "claude_max" },
                }),
              ),
            );
          }
          if (request.url.endsWith("/api/oauth/usage")) {
            return Effect.succeed(
              HttpClientResponse.fromWeb(
                request,
                Response.json(
                  {
                    five_hour: { utilization: 24, resets_at: "2026-07-18T14:00:00Z" },
                    seven_day: { utilization: 11, resets_at: "2026-07-24T08:00:00Z" },
                  },
                  { headers: { "anthropic-organization-id": "org-full" } },
                ),
              ),
            );
          }
          return Effect.die(new Error(`Unexpected request: ${request.method} ${request.url}`));
        });

        const namesRef = yield* Ref.make(EMPTY_CLAUDE_SCOPED_LIMIT_NAMES);
        const tokenFingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-full-scope");
        const probe = yield* makeClaudeOAuthTokenProbe({
          token: "sk-ant-oat01-full-scope",
          tokenFingerprint,
          scopedLimitNames: namesRef,
          httpClient: client,
        });

        const result = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: true,
          forceRefresh: false,
          currentLimits: undefined,
        });

        expect(result.tokenRejected).toBe(false);
        expect(result.profile).toEqual({
          email: "full@example.com",
          subscriptionType: "max",
          workspaceId: "org-full",
        });
        expect(result.usageLimits?.credentialFingerprint).toBe(probe.tokenFingerprint);
        expect(result.usageLimits?.windows).toEqual([
          {
            id: "five_hour",
            kind: "session",
            label: "Session",
            usedPercent: 24,
            windowDurationMins: 300,
            resetsAt: "2026-07-18T14:00:00.000Z",
          },
          {
            id: "seven_day",
            kind: "weekly",
            label: "Weekly",
            usedPercent: 11,
            windowDurationMins: 10080,
            resetsAt: "2026-07-24T08:00:00.000Z",
          },
        ]);
        expect(calls.map((c) => c.url)).toEqual([
          "https://api.anthropic.com/api/oauth/profile",
          "https://api.anthropic.com/api/oauth/usage",
        ]);
      }),
  );

  it.effect(
    "falls back to a cached /v1/messages Haiku header probe for user:inference-only setup-tokens and respects TTL, rate_limit_event freshness, and 30s cooldown",
    () =>
      Effect.gen(function* () {
        yield* TestClock.setTime(Date.parse("2026-07-18T10:00:00.000Z"));
        const calls: Array<{ readonly method: string; readonly url: string }> = [];
        let sevenDayUtilization = "0.18";
        let messagesStatus = 200;

        const client = HttpClient.make((request) => {
          calls.push({ method: request.method, url: request.url });
          if (request.url.endsWith("/api/oauth/profile")) {
            return Effect.succeed(
              HttpClientResponse.fromWeb(
                request,
                new Response(
                  JSON.stringify({
                    type: "error",
                    error: { type: "permission_error", code: "oauth_scope_insufficient" },
                  }),
                  { status: 403 },
                ),
              ),
            );
          }
          if (request.url.endsWith("/v1/messages")) {
            return Effect.succeed(
              HttpClientResponse.fromWeb(
                request,
                new Response(JSON.stringify({ id: "msg_1" }), {
                  status: messagesStatus,
                  headers: {
                    "anthropic-organization-id": "org-will",
                    "anthropic-workspace-id": "ws-will",
                    "anthropic-ratelimit-unified-5h-utilization": "0.12",
                    "anthropic-ratelimit-unified-5h-reset": "1784383200",
                    "anthropic-ratelimit-unified-7d-utilization": sevenDayUtilization,
                    "anthropic-ratelimit-unified-7d-reset": "1784901600",
                    "anthropic-ratelimit-unified-usage-scopes": JSON.stringify({
                      others: {
                        "264d05e766ec": {
                          utilization: 0.05,
                          resets_at: 1784901600,
                          at_limit: false,
                        },
                      },
                    }),
                  },
                }),
              ),
            );
          }
          return Effect.die(new Error(`Unexpected request: ${request.method} ${request.url}`));
        });

        const namesRef = yield* Ref.make(EMPTY_CLAUDE_SCOPED_LIMIT_NAMES);
        const tokenFingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-inference-only");
        const probe = yield* makeClaudeOAuthTokenProbe({
          token: "sk-ant-oat01-inference-only",
          tokenFingerprint,
          scopedLimitNames: namesRef,
          httpClient: client,
        });

        // 1. First probe: /api/oauth/profile -> 403 oauth_scope_insufficient -> skips /api/oauth/usage -> /v1/messages
        const first = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: true,
          forceRefresh: false,
          currentLimits: undefined,
        });

        expect(first.tokenRejected).toBe(false);
        expect(first.profile).toEqual({ workspaceId: "org-will" });
        expect(first.usageLimits?.credentialFingerprint).toBe(probe.tokenFingerprint);
        expect(first.usageLimits?.windows.map((w) => [w.id, w.label, w.usedPercent])).toEqual([
          ["five_hour", "Session", 12],
          ["seven_day", "Weekly", 18],
          ["seven_day_model_allowance", "Model allowance", 5],
        ]);
        expect(calls.map((c) => c.url)).toEqual([
          "https://api.anthropic.com/api/oauth/profile",
          "https://api.anthropic.com/v1/messages",
        ]);

        // 2. Second probe within 15-minute TTL: neither /api/oauth/profile nor /v1/messages is called again.
        yield* TestClock.adjust(Duration.minutes(5));
        const second = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: true,
          forceRefresh: false,
          currentLimits: first.usageLimits,
        });
        expect(second.usageLimits).toEqual(first.usageLimits);
        expect(calls).toHaveLength(2);

        // 3. After an active turn emits rate_limit_event, even after TTL expires we prefer currentLimits without probing /v1/messages.
        yield* TestClock.adjust(Duration.millis(OAUTH_MESSAGES_PROBE_TTL_MS));
        yield* probe.noteRateLimitEvent;
        const turnUpdatedLimits = {
          checkedAt: "2026-07-18T10:20:00.000Z",
          credentialFingerprint: probe.tokenFingerprint,
          windows: [
            {
              id: "five_hour",
              kind: "session" as const,
              label: "Session",
              usedPercent: 31,
              windowDurationMins: 300,
            },
          ],
        };
        const afterTurn = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: true,
          forceRefresh: false,
          currentLimits: turnUpdatedLimits,
        });
        expect(afterTurn.usageLimits).toEqual(turnUpdatedLimits);
        expect(calls).toHaveLength(2);

        // 4. Manual forceRefresh after cooldown runs a fresh /v1/messages probe (including 429 headers).
        sevenDayUtilization = "1";
        messagesStatus = 429;
        const refreshed = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: false,
          forceRefresh: true,
          currentLimits: turnUpdatedLimits,
        });
        expect(calls).toHaveLength(3);
        expect(refreshed.usageLimits?.windows.find((w) => w.id === "seven_day")?.usedPercent).toBe(
          100,
        );

        // 5. Immediate second forceRefresh within 30s cooldown does NOT hit /v1/messages again.
        yield* TestClock.adjust(Duration.millis(OAUTH_MESSAGES_PROBE_MIN_INTERVAL_MS - 1_000));
        const throttled = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: false,
          forceRefresh: true,
          currentLimits: refreshed.usageLimits,
        });
        expect(calls).toHaveLength(3);
        expect(throttled.usageLimits).toEqual(refreshed.usageLimits);
      }),
  );

  it.effect("reports tokenRejected when Anthropic rejects the OAuth token with HTTP 401", () =>
    Effect.gen(function* () {
      const calls: string[] = [];
      const client = HttpClient.make((request) => {
        calls.push(request.url);
        return Effect.succeed(
          HttpClientResponse.fromWeb(
            request,
            new Response(
              JSON.stringify({ type: "error", error: { type: "authentication_error" } }),
              { status: 401 },
            ),
          ),
        );
      });

      const namesRef = yield* Ref.make(EMPTY_CLAUDE_SCOPED_LIMIT_NAMES);
      const tokenFingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-expired");
      const probe = yield* makeClaudeOAuthTokenProbe({
        token: "sk-ant-oat01-expired",
        tokenFingerprint,
        scopedLimitNames: namesRef,
        httpClient: client,
      });

      const result = yield* probe.probe({
        version: "2.1.80",
        hasSdkUsage: false,
        needsProfile: true,
        forceRefresh: false,
        currentLimits: undefined,
      });

      expect(result).toEqual({
        tokenRejected: true,
        profile: {},
        usageLimits: undefined,
      });
      expect(calls).toEqual(["https://api.anthropic.com/api/oauth/profile"]);
    }),
  );

  it.effect(
    "preserves existing limits gracefully when /v1/messages fails with a network error",
    () =>
      Effect.gen(function* () {
        const client = HttpClient.make((request) => {
          if (request.url.endsWith("/api/oauth/profile")) {
            return Effect.succeed(
              HttpClientResponse.fromWeb(
                request,
                new Response(JSON.stringify({ code: "oauth_scope_insufficient" }), { status: 403 }),
              ),
            );
          }
          return Effect.fail(
            new HttpClientError.HttpClientError({
              reason: new HttpClientError.TransportError({
                request,
                cause: new Error("ECONNRESET"),
              }),
            }),
          );
        });

        const namesRef = yield* Ref.make(EMPTY_CLAUDE_SCOPED_LIMIT_NAMES);
        const tokenFingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-network-err");
        const probe = yield* makeClaudeOAuthTokenProbe({
          token: "sk-ant-oat01-network-err",
          tokenFingerprint,
          scopedLimitNames: namesRef,
          httpClient: client,
        });

        const existing = {
          checkedAt: "2026-07-18T09:50:00.000Z",
          windows: [
            { id: "five_hour", kind: "session" as const, label: "Session", usedPercent: 15 },
          ],
        };

        const result = yield* probe.probe({
          version: "2.1.80",
          hasSdkUsage: false,
          needsProfile: true,
          forceRefresh: false,
          currentLimits: existing,
        });

        expect(result.tokenRejected).toBe(false);
        expect(result.usageLimits).toEqual({
          ...existing,
          credentialFingerprint: probe.tokenFingerprint,
        });
      }),
  );
});

effectIt.layer(cryptoAndNodeLayer)(
  "checkClaudeProviderStatus with CLAUDE_CODE_OAUTH_TOKEN",
  (it) => {
    it.effect(
      "populates Claude OAuth Token label, workspaceId, and unified usageLimits for inference-only tokens",
      () =>
        Effect.gen(function* () {
          const { dir, scriptPath } = yield* makeFakeVersionCli();
          const settings = yield* decodeClaudeSettings({ binaryPath: scriptPath });
          const fingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-will");
          const usageLimits = {
            checkedAt: "2026-07-18T10:00:00.000Z",
            credentialFingerprint: fingerprint,
            windows: [
              {
                id: "seven_day",
                kind: "weekly" as const,
                label: "Weekly",
                usedPercent: 14,
                windowDurationMins: 10080,
              },
            ],
          };

          const snapshot = yield* checkClaudeProviderStatus(
            settings,
            () =>
              Effect.succeed({
                models: [],
                slashCommands: [],
                skills: [],
                email: undefined,
                subscriptionType: undefined,
                workspaceId: "org-will",
                authMethod: undefined,
                tokenSource: "CLAUDE_CODE_OAUTH_TOKEN",
                apiKeySource: "none",
                apiProvider: "firstParty",
                oauthTokenFingerprint: fingerprint,
                oauthTokenUsageLimits: usageLimits,
              }),
            {
              PATH: hostPath,
              HOME: dir,
              CLAUDE_CODE_OAUTH_TOKEN: "sk-ant-oat01-will",
            },
          );

          expect(snapshot.status).toBe("ready");
          expect(snapshot.auth).toEqual({
            status: "authenticated",
            type: "oauthToken",
            label: "Claude OAuth Token",
            workspaceId: "org-will",
          });
          expect(snapshot.usageLimits).toEqual(usageLimits);
        }),
    );

    it.effect("surfaces rejected OAuth tokens as an actionable unauthenticated error", () =>
      Effect.gen(function* () {
        const { dir, scriptPath } = yield* makeFakeVersionCli();
        const settings = yield* decodeClaudeSettings({ binaryPath: scriptPath });
        const fingerprint = yield* claudeOAuthTokenFingerprint("sk-ant-oat01-bad");

        const snapshot = yield* checkClaudeProviderStatus(
          settings,
          () =>
            Effect.succeed({
              models: [],
              slashCommands: [],
              skills: [],
              email: undefined,
              subscriptionType: undefined,
              authMethod: undefined,
              tokenSource: "CLAUDE_CODE_OAUTH_TOKEN",
              apiKeySource: "none",
              apiProvider: "firstParty",
              oauthTokenFingerprint: fingerprint,
              oauthTokenRejected: true,
            }),
          {
            PATH: hostPath,
            HOME: dir,
            CLAUDE_CODE_OAUTH_TOKEN: "sk-ant-oat01-bad",
          },
        );

        expect(snapshot.status).toBe("error");
        expect(snapshot.auth).toEqual({
          status: "unauthenticated",
          type: "oauthToken",
          label: "Claude OAuth Token",
        });
        expect(snapshot.message).toContain("claude setup-token");
      }),
    );
  },
);
