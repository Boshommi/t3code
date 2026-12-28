import type { ServerProviderUsageLimits } from "@t3tools/contracts/providerUsageLimits";
import * as Clock from "effect/Clock";
import * as DateTime from "effect/DateTime";
import * as Digest from "effect/crypto/Digest";
import * as Effect from "effect/Effect";
import * as Hex from "effect/encoding/Hex";
import * as Option from "effect/Option";
import * as Ref from "effect/Ref";
import * as Schema from "effect/Schema";
import * as HttpClient from "effect/http/HttpClient";
import * as HttpClientRequest from "effect/http/HttpClientRequest";

import {
  type ClaudeScopedLimitNames,
  recordClaudeUnifiedRateLimitHeaders,
  recordClaudeUsageResponse,
} from "./claudeUsageLimits.ts";

const ANTHROPIC_API_BASE = "https://api.anthropic.com";
const ANTHROPIC_OAUTH_BETA = "oauth-2025-04-20";
const ANTHROPIC_API_VERSION = "2023-06-01";
const CLAUDE_OAUTH_PROBE_MODEL = "claude-haiku-4-5-20251001";
const decodeUnknownJson = Schema.decodeUnknownOption(Schema.fromJsonString(Schema.Unknown));

/**
 * Cache window for lightweight `/v1/messages` header probes on `user:inference`-only OAuth tokens.
 * Active turns keep limits current via `rate_limit_event` without sending extra probe requests.
 */
export const OAUTH_MESSAGES_PROBE_TTL_MS = 15 * 60 * 1000;
/** Minimum spacing between `/v1/messages` fallback probes, even across explicit refreshes. */
export const OAUTH_MESSAGES_PROBE_MIN_INTERVAL_MS = 30 * 1000;

export const claudeOAuthTokenFingerprint = (
  token: string,
): Effect.Effect<string, never, Digest.Digest> =>
  Effect.flatMap(Digest.Digest, (digest) =>
    digest
      .digest(Digest.sha256, new TextEncoder().encode(`claude-oauth-token\0${token}`))
      .pipe(Effect.map(Hex.encode), Effect.orDie),
  );

export interface ClaudeOAuthProfile {
  readonly email?: string | undefined;
  readonly subscriptionType?: string | undefined;
  readonly workspaceId?: string | undefined;
}

function nonEmptyString(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : undefined;
}

function readHeader(
  headers: Readonly<Record<string, string | undefined>>,
  name: string,
): string | undefined {
  const lower = name.toLowerCase();
  for (const [key, value] of Object.entries(headers)) {
    if (key.toLowerCase() === lower && typeof value === "string") {
      const trimmed = value.trim();
      return trimmed.length > 0 ? trimmed : undefined;
    }
  }
  return undefined;
}

function mapOrganizationSubscriptionType(
  organizationType: string | undefined,
  rateLimitTier: string | undefined,
): string | undefined {
  const normalizedTier = rateLimitTier?.toLowerCase().replace(/[\s_-]+/gu, "");
  if (normalizedTier?.includes("max20x") || normalizedTier?.includes("20x")) {
    return "max20";
  }
  const normalizedOrg = organizationType?.toLowerCase().replace(/[\s_-]+/gu, "");
  switch (normalizedOrg) {
    case "claudemax":
    case "max":
      return "max";
    case "claudepro":
    case "pro":
      return "pro";
    case "claudeteam":
    case "team":
      return "team";
    case "claudeenterprise":
    case "enterprise":
      return "enterprise";
    case "claudefree":
    case "free":
      return "free";
    default:
      return organizationType;
  }
}

/** Parses Anthropic `/api/oauth/profile` responses defensively across nested or flat payloads. */
export function parseClaudeOAuthProfile(
  body: unknown,
  headers: Readonly<Record<string, string | undefined>> = {},
): ClaudeOAuthProfile {
  const record =
    typeof body === "object" && body !== null ? (body as Record<string, unknown>) : undefined;
  const account =
    typeof record?.account === "object" && record.account !== null
      ? (record.account as Record<string, unknown>)
      : undefined;
  const organization =
    typeof record?.organization === "object" && record.organization !== null
      ? (record.organization as Record<string, unknown>)
      : undefined;

  const email =
    nonEmptyString(account?.email) ??
    nonEmptyString(account?.email_address) ??
    nonEmptyString(record?.email);

  const explicitSubscription =
    nonEmptyString(account?.subscription_type) ??
    nonEmptyString(account?.subscriptionType) ??
    nonEmptyString(record?.subscription_type) ??
    nonEmptyString(record?.subscriptionType);

  const subscriptionType =
    explicitSubscription ??
    mapOrganizationSubscriptionType(
      nonEmptyString(organization?.organization_type) ??
        nonEmptyString(organization?.organizationType),
      nonEmptyString(organization?.rate_limit_tier) ?? nonEmptyString(organization?.rateLimitTier),
    );

  const workspaceId =
    nonEmptyString(organization?.uuid) ??
    nonEmptyString(organization?.id) ??
    nonEmptyString(record?.organization_id) ??
    nonEmptyString(record?.organizationId) ??
    readHeader(headers, "anthropic-organization-id") ??
    readHeader(headers, "anthropic-workspace-id");

  return {
    ...(email ? { email } : {}),
    ...(subscriptionType ? { subscriptionType } : {}),
    ...(workspaceId ? { workspaceId } : {}),
  };
}

export function isOAuthScopeInsufficient(status: number, bodyText: string): boolean {
  if (status !== 403) return false;
  if (bodyText.includes("oauth_scope_insufficient")) return true;
  try {
    const parsed = JSON.parse(bodyText) as {
      readonly error?: { readonly type?: unknown; readonly message?: unknown };
    };
    const errorType = typeof parsed?.error?.type === "string" ? parsed.error.type : "";
    const message = typeof parsed?.error?.message === "string" ? parsed.error.message : "";
    return (
      errorType === "permission_error" &&
      (message.toLowerCase().includes("scope") || message.includes("user:profile"))
    );
  } catch {
    return false;
  }
}

interface ProbeCacheState {
  readonly lacksProfileScope: boolean;
  readonly profile: ClaudeOAuthProfile | undefined;
  readonly profileCheckedAtMs: number | undefined;
  readonly lastLimits: ServerProviderUsageLimits | undefined;
  readonly lastLimitsFetchedAtMs: number | undefined;
  readonly lastWorkspaceId: string | undefined;
  readonly lastMessagesAttemptAtMs: number | undefined;
  readonly lastRateLimitEventAtMs: number | undefined;
}

const INITIAL_CACHE_STATE: ProbeCacheState = {
  lacksProfileScope: false,
  profile: undefined,
  profileCheckedAtMs: undefined,
  lastLimits: undefined,
  lastLimitsFetchedAtMs: undefined,
  lastWorkspaceId: undefined,
  lastMessagesAttemptAtMs: undefined,
  lastRateLimitEventAtMs: undefined,
};

export interface ClaudeOAuthTokenProbeResult {
  readonly tokenRejected: boolean;
  readonly profile: ClaudeOAuthProfile;
  readonly usageLimits: ServerProviderUsageLimits | undefined;
}

export interface ClaudeOAuthTokenProbe {
  readonly tokenFingerprint: string;
  readonly noteRateLimitEvent: Effect.Effect<void>;
  readonly invalidateCache: Effect.Effect<void>;
  readonly probe: (input: {
    readonly version?: string | undefined;
    readonly hasSdkUsage: boolean;
    readonly needsProfile: boolean;
    readonly forceRefresh: boolean;
    readonly currentLimits?: ServerProviderUsageLimits | undefined;
  }) => Effect.Effect<ClaudeOAuthTokenProbeResult>;
}

const oauthHeaders = (token: string, version: string | undefined): Record<string, string> => ({
  authorization: `Bearer ${token}`,
  "anthropic-beta": ANTHROPIC_OAUTH_BETA,
  ...(version ? { "user-agent": `claude-cli/${version} (external, cli)` } : {}),
});

export const makeClaudeOAuthTokenProbe = Effect.fn("makeClaudeOAuthTokenProbe")(function* (input: {
  readonly token: string;
  readonly tokenFingerprint: string;
  readonly scopedLimitNames: Ref.Ref<ClaudeScopedLimitNames>;
  readonly httpClient: HttpClient.HttpClient;
}): Effect.fn.Return<ClaudeOAuthTokenProbe> {
  const { token, tokenFingerprint, scopedLimitNames, httpClient } = input;
  const stateRef = yield* Ref.make<ProbeCacheState>(INITIAL_CACHE_STATE);

  const stampFingerprint = (limits: ServerProviderUsageLimits): ServerProviderUsageLimits => ({
    ...limits,
    credentialFingerprint: tokenFingerprint,
  });

  const noteRateLimitEvent = Effect.gen(function* () {
    const nowMs = yield* Clock.currentTimeMillis;
    yield* Ref.update(stateRef, (state) => ({
      ...state,
      lastRateLimitEventAtMs: nowMs,
    }));
  });

  const invalidateCache = Ref.update(stateRef, (state) => ({
    ...state,
    profileCheckedAtMs: undefined,
    lastLimitsFetchedAtMs: undefined,
  }));

  const fetchOAuthProfile = (version: string | undefined) =>
    httpClient
      .execute(
        HttpClientRequest.get(`${ANTHROPIC_API_BASE}/api/oauth/profile`).pipe(
          HttpClientRequest.setHeaders(oauthHeaders(token, version)),
        ),
      )
      .pipe(
        Effect.flatMap((response) =>
          response.text.pipe(
            Effect.map((text) => ({
              status: response.status,
              headers: response.headers as Readonly<Record<string, string | undefined>>,
              text,
            })),
          ),
        ),
        Effect.timeout("10 seconds"),
        Effect.result,
      );

  const fetchOAuthUsage = (version: string | undefined) =>
    httpClient
      .execute(
        HttpClientRequest.get(`${ANTHROPIC_API_BASE}/api/oauth/usage`).pipe(
          HttpClientRequest.setHeaders(oauthHeaders(token, version)),
        ),
      )
      .pipe(
        Effect.flatMap((response) =>
          response.text.pipe(
            Effect.map((text) => ({
              status: response.status,
              headers: response.headers as Readonly<Record<string, string | undefined>>,
              text,
            })),
          ),
        ),
        Effect.timeout("10 seconds"),
        Effect.result,
      );

  const fetchUnifiedRateLimitHeaders = (version: string | undefined) =>
    httpClient
      .execute(
        HttpClientRequest.post(`${ANTHROPIC_API_BASE}/v1/messages`).pipe(
          HttpClientRequest.setHeaders({
            ...oauthHeaders(token, version),
            "anthropic-version": ANTHROPIC_API_VERSION,
          }),
          HttpClientRequest.bodyJsonUnsafe({
            model: CLAUDE_OAUTH_PROBE_MODEL,
            max_tokens: 1,
            messages: [{ role: "user", content: "." }],
          }),
        ),
      )
      .pipe(
        Effect.flatMap((response) =>
          // Drain the tiny response body so connections return cleanly to the pool.
          response.text.pipe(
            Effect.orElseSucceed(() => ""),
            Effect.as({
              status: response.status,
              headers: response.headers as Readonly<Record<string, string | undefined>>,
            }),
          ),
        ),
        Effect.timeout("10 seconds"),
        Effect.result,
      );

  const probe: ClaudeOAuthTokenProbe["probe"] = Effect.fn("ClaudeOAuthTokenProbe.probe")(
    function* ({ version, hasSdkUsage, needsProfile, forceRefresh, currentLimits }) {
      const nowMs = yield* Clock.currentTimeMillis;
      const checkedAt = DateTime.formatIso(yield* DateTime.now);
      let state = yield* Ref.get(stateRef);
      let profile: ClaudeOAuthProfile = state.profile ?? {};
      let workspaceId = profile.workspaceId ?? state.lastWorkspaceId;

      // 1. Try `/api/oauth/profile` when profile metadata is missing and token may have `user:profile`.
      const profileStale =
        state.profileCheckedAtMs === undefined ||
        forceRefresh ||
        nowMs - state.profileCheckedAtMs >= OAUTH_MESSAGES_PROBE_TTL_MS;
      if (needsProfile && !state.lacksProfileScope && profileStale) {
        const result = yield* fetchOAuthProfile(version);
        if (result._tag === "Success") {
          const { status, headers, text } = result.success;
          if (status === 401) {
            return { tokenRejected: true, profile: {}, usageLimits: undefined };
          }
          if (isOAuthScopeInsufficient(status, text)) {
            state = yield* Ref.updateAndGet(stateRef, (current) => ({
              ...current,
              lacksProfileScope: true,
              profileCheckedAtMs: nowMs,
            }));
          } else if (status >= 200 && status < 300) {
            const parsedBody = Option.getOrUndefined(decodeUnknownJson(text));
            const parsedProfile = parseClaudeOAuthProfile(parsedBody, headers);
            profile = { ...profile, ...parsedProfile };
            workspaceId = profile.workspaceId ?? workspaceId;
            state = yield* Ref.updateAndGet(stateRef, (current) => ({
              ...current,
              profile,
              profileCheckedAtMs: nowMs,
              ...(workspaceId ? { lastWorkspaceId: workspaceId } : {}),
            }));
          }
        }
      }

      if (hasSdkUsage) {
        return {
          tokenRejected: false,
          profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
          usageLimits: undefined,
        };
      }

      // 2. Try `/api/oauth/usage` directly when token may have `user:profile` scope.
      if (!state.lacksProfileScope) {
        const result = yield* fetchOAuthUsage(version);
        if (result._tag === "Success") {
          const { status, headers, text } = result.success;
          if (status === 401) {
            return { tokenRejected: true, profile: {}, usageLimits: undefined };
          }
          if (isOAuthScopeInsufficient(status, text)) {
            state = yield* Ref.updateAndGet(stateRef, (current) => ({
              ...current,
              lacksProfileScope: true,
            }));
          } else if (status >= 200 && status < 300) {
            const parsedBody = Option.getOrUndefined(decodeUnknownJson(text));
            if (typeof parsedBody === "object" && parsedBody !== null) {
              const limits = stampFingerprint(
                yield* recordClaudeUsageResponse(scopedLimitNames, {
                  response: {
                    rate_limits_available: true,
                    rate_limits: parsedBody as Record<string, unknown>,
                  } as Parameters<typeof recordClaudeUsageResponse>[1]["response"],
                  checkedAt,
                }),
              );
              const headerWorkspaceId =
                readHeader(headers, "anthropic-organization-id") ??
                readHeader(headers, "anthropic-workspace-id");
              workspaceId = headerWorkspaceId ?? workspaceId;
              yield* Ref.update(stateRef, (current) => ({
                ...current,
                lastLimits: limits,
                lastLimitsFetchedAtMs: nowMs,
                ...(workspaceId ? { lastWorkspaceId: workspaceId } : {}),
              }));
              return {
                tokenRejected: false,
                profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
                usageLimits: limits,
              };
            }
          }
        }
      }

      // 3. Fallback for `user:inference`-only tokens (e.g. `claude setup-token`):
      //    Prefer fresh `rate_limit_event` windows or cached probe results to avoid unnecessary
      //    `/v1/messages` calls, and enforce a cooldown even across manual refreshes.
      const reusableCurrent =
        currentLimits && !currentLimits.unavailable && currentLimits.windows.length > 0
          ? stampFingerprint(currentLimits)
          : undefined;
      const recentEvent =
        state.lastRateLimitEventAtMs !== undefined &&
        nowMs - state.lastRateLimitEventAtMs < OAUTH_MESSAGES_PROBE_TTL_MS;
      if (!forceRefresh && reusableCurrent && recentEvent) {
        return {
          tokenRejected: false,
          profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
          usageLimits: reusableCurrent,
        };
      }
      const cachedFresh =
        state.lastLimits !== undefined &&
        state.lastLimitsFetchedAtMs !== undefined &&
        nowMs - state.lastLimitsFetchedAtMs < OAUTH_MESSAGES_PROBE_TTL_MS;
      if (!forceRefresh && cachedFresh) {
        return {
          tokenRejected: false,
          profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
          usageLimits: state.lastLimits,
        };
      }
      const withinCooldown =
        state.lastMessagesAttemptAtMs !== undefined &&
        nowMs - state.lastMessagesAttemptAtMs < OAUTH_MESSAGES_PROBE_MIN_INTERVAL_MS;
      if (withinCooldown) {
        return {
          tokenRejected: false,
          profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
          usageLimits: reusableCurrent ?? state.lastLimits,
        };
      }

      yield* Ref.update(stateRef, (current) => ({
        ...current,
        lastMessagesAttemptAtMs: nowMs,
      }));
      const messagesResult = yield* fetchUnifiedRateLimitHeaders(version);
      if (messagesResult._tag === "Success") {
        const { status, headers } = messagesResult.success;
        if (status === 401) {
          return { tokenRejected: true, profile: {}, usageLimits: undefined };
        }
        if ((status >= 200 && status < 300) || status === 429) {
          const parsed = yield* recordClaudeUnifiedRateLimitHeaders(scopedLimitNames, {
            headers,
            checkedAt,
          });
          workspaceId = parsed.organizationId ?? parsed.workspaceId ?? workspaceId;
          const limits = parsed.limits ? stampFingerprint(parsed.limits) : undefined;
          yield* Ref.update(stateRef, (current) => ({
            ...current,
            ...(limits ? { lastLimits: limits, lastLimitsFetchedAtMs: nowMs } : {}),
            ...(workspaceId ? { lastWorkspaceId: workspaceId } : {}),
          }));
          return {
            tokenRejected: false,
            profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
            usageLimits: limits ?? reusableCurrent ?? state.lastLimits,
          };
        }
      }

      return {
        tokenRejected: false,
        profile: { ...profile, ...(workspaceId ? { workspaceId } : {}) },
        usageLimits: reusableCurrent ?? state.lastLimits,
      };
    },
  );

  return {
    tokenFingerprint,
    noteRateLimitEvent,
    invalidateCache,
    probe,
  };
});
