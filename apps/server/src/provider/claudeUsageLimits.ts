import type { SDKControlGetUsageResponse, SDKRateLimitInfo } from "@anthropic-ai/claude-agent-sdk";
import type {
  ProviderUsageLimitsUpdate,
  ServerProviderUsageLimits,
  ServerProviderUsageWindow,
} from "@t3tools/contracts/providerUsageLimits";
import { claudeScopedWindowId } from "@t3tools/shared/usageLimits";
import * as DateTime from "effect/DateTime";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import * as Ref from "effect/Ref";
import * as Schema from "effect/Schema";

import {
  clampPercent,
  makeUnavailableUsageLimits,
  makeUsageLimits,
} from "@t3tools/provider-core/server/usageLimits";

const SESSION_MINS = 5 * 60;
const WEEK_MINS = 7 * 24 * 60;

const WINDOWS: Readonly<
  Record<string, Pick<ServerProviderUsageWindow, "kind" | "label" | "windowDurationMins">>
> = {
  five_hour: { kind: "session", label: "Session", windowDurationMins: SESSION_MINS },
  seven_day: { kind: "weekly", label: "Weekly", windowDurationMins: WEEK_MINS },
};

/** Reuse probed display names for streamed bucket types so mid-turn updates target the same row. */
const OVERAGE_INCLUDED_EVENT_TYPE = "seven_day_overage_included";

// The SDK does not yet type the spend budget returned by `get_usage`.
const SpendMoney = Schema.Struct({
  amount_minor: Schema.Natural,
  currency: Schema.NonEmptyString,
  exponent: Schema.Natural,
});
const decodeSpendBudget = Schema.decodeUnknownOption(
  Schema.Struct({ enabled: Schema.Boolean, used: SpendMoney, limit: SpendMoney }),
);

export interface ClaudeScopedLimitNames {
  readonly overageIncluded: string | undefined;
}

export const makeClaudeScopedLimitNames = Ref.make<ClaudeScopedLimitNames>({
  overageIncluded: undefined,
});

function scopedWindow(
  displayName: string,
  usedPercent: number,
  resetsAt: string | undefined,
  overageAllowed?: boolean,
): ServerProviderUsageWindow {
  return {
    id: claudeScopedWindowId(displayName),
    kind: "weekly",
    label: displayName,
    windowDurationMins: WEEK_MINS,
    usedPercent: clampPercent(usedPercent),
    ...(resetsAt ? { resetsAt } : {}),
    ...(overageAllowed ? { overageAllowed: true } : {}),
  };
}

function percentFromAmounts(used: number | null | undefined, limit: number | null | undefined) {
  if (
    typeof used !== "number" ||
    typeof limit !== "number" ||
    !Number.isFinite(used) ||
    !Number.isFinite(limit) ||
    used < 0 ||
    limit <= 0
  ) {
    return undefined;
  }
  const percent = (used / limit) * 100;
  return Number.isFinite(percent) ? clampPercent(percent) : undefined;
}

function readSpendPercent(rateLimits: NonNullable<SDKControlGetUsageResponse["rate_limits"]>) {
  const spend = Option.getOrUndefined(
    decodeSpendBudget((rateLimits as { readonly spend?: unknown }).spend),
  );
  // Minor-unit ratios require matching currency and scale; spend.percent is rounded.
  if (
    spend?.enabled &&
    spend.used.currency.trim().length > 0 &&
    spend.used.currency.trim() === spend.limit.currency.trim() &&
    spend.used.exponent === spend.limit.exponent
  ) {
    const percent = percentFromAmounts(spend.used.amount_minor, spend.limit.amount_minor);
    if (percent !== undefined) return percent;
  }

  const extra = rateLimits.extra_usage;
  if (extra?.is_enabled !== true) return undefined;
  const percent = percentFromAmounts(extra.used_credits, extra.monthly_limit) ?? extra.utilization;
  return typeof percent === "number" && Number.isFinite(percent) && percent >= 0
    ? clampPercent(percent)
    : undefined;
}

/**
 * `model_scoped` shipped in the CLI after the SDK typings we pin, so it is
 * read structurally until the `.d.ts` catches up.
 */
interface ModelScopedWindow {
  readonly display_name: string;
  readonly utilization: number | null;
  readonly resets_at: string | null;
}

function readModelScoped(rateLimits: object): ReadonlyArray<ModelScopedWindow> {
  const raw = (rateLimits as { readonly model_scoped?: unknown }).model_scoped;
  if (!Array.isArray(raw)) return [];
  return raw.filter(
    (entry): entry is ModelScopedWindow =>
      typeof entry === "object" &&
      entry !== null &&
      typeof (entry as ModelScopedWindow).display_name === "string",
  );
}

function isoFromEpochSeconds(value: number | undefined): string | undefined {
  if (value === undefined || !Number.isFinite(value) || value <= 0) return undefined;
  const dt = DateTime.make(value * 1000);
  return Option.isSome(dt) ? DateTime.formatIso(dt.value) : undefined;
}

function isoFromString(value: string | null | undefined): string | undefined {
  if (!value) return undefined;
  const dt = DateTime.make(value);
  return Option.isSome(dt) ? DateTime.formatIso(dt.value) : undefined;
}

function isoFromUnknownReset(value: unknown): string | undefined {
  if (typeof value === "number") return isoFromEpochSeconds(value);
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  if (!trimmed) return undefined;
  if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
    return isoFromEpochSeconds(Number(trimmed));
  }
  return isoFromString(trimmed);
}

function makeWindow(
  id: keyof typeof WINDOWS & string,
  usedPercent: number,
  resetsAt: string | undefined,
  overageAllowed?: boolean,
): ServerProviderUsageWindow {
  const window = WINDOWS[id]!;
  return {
    id,
    ...window,
    usedPercent: clampPercent(usedPercent),
    ...(resetsAt ? { resetsAt } : {}),
    ...(overageAllowed ? { overageAllowed: true } : {}),
  };
}

/** Stream utilization is 0-1. Drop unnamed overage buckets until probed to avoid unreconcilable rows. */
export function claudeRateLimitEventToUpdate(
  info: SDKRateLimitInfo,
  names: ClaudeScopedLimitNames,
): ProviderUsageLimitsUpdate | undefined {
  const type: string | undefined = info.rateLimitType;
  if (!type || typeof info.utilization !== "number") {
    return undefined;
  }
  const usedPercent = info.utilization * 100;
  const resetsAt = isoFromEpochSeconds(info.resetsAt);
  if (type in WINDOWS) {
    return { windows: [makeWindow(type, usedPercent, resetsAt)] };
  }
  if (type === OVERAGE_INCLUDED_EVENT_TYPE && names.overageIncluded) {
    return { windows: [scopedWindow(names.overageIncluded, usedPercent, resetsAt)] };
  }
  return undefined;
}

/** get_usage percentages are already 0-100. */
export function claudeUsageResponseToLimits(input: {
  readonly response: Pick<SDKControlGetUsageResponse, "rate_limits_available" | "rate_limits">;
  readonly checkedAt: string;
}): { readonly limits: ServerProviderUsageLimits; readonly names: ClaudeScopedLimitNames } {
  const { response, checkedAt } = input;
  if (!response.rate_limits_available || !response.rate_limits) {
    return {
      limits: makeUnavailableUsageLimits({
        checkedAt,
        reason: response.rate_limits_available ? "probeFailed" : "unsupported",
      }),
      names: { overageIncluded: undefined },
    };
  }
  const windows: ServerProviderUsageWindow[] = [];
  for (const id of Object.keys(WINDOWS)) {
    const window = response.rate_limits[id as "five_hour" | "seven_day"];
    if (!window || typeof window.utilization !== "number") continue;
    windows.push(makeWindow(id, window.utilization, isoFromString(window.resets_at)));
  }
  // The CLI's overage allowlist currently has one model; events refer to its first entry.
  let overageIncluded: string | undefined;
  for (const entry of readModelScoped(response.rate_limits)) {
    if (typeof entry.utilization !== "number") continue;
    windows.push(
      scopedWindow(entry.display_name, entry.utilization, isoFromString(entry.resets_at)),
    );
    overageIncluded ??= entry.display_name;
  }
  const spendPercent = readSpendPercent(response.rate_limits);
  const extra = response.rate_limits.extra_usage;
  if (spendPercent !== undefined) {
    windows.push({
      id: "monthly_spend",
      kind: "monthly",
      label: "Monthly spend",
      usedPercent: spendPercent,
    });
  }
  return {
    limits: {
      ...makeUsageLimits({ checkedAt, windows }),
      ...(extra?.is_enabled && extra.monthly_limit === 0 ? { zeroSpendCap: true } : {}),
    },
    names: { overageIncluded },
  };
}

export const recordClaudeUsageResponse = (
  namesRef: Ref.Ref<ClaudeScopedLimitNames>,
  input: Parameters<typeof claudeUsageResponseToLimits>[0],
): Effect.Effect<ServerProviderUsageLimits> => {
  const { limits, names } = claudeUsageResponseToLimits(input);
  return Ref.set(namesRef, names).pipe(Effect.as(limits));
};

const OPAQUE_HEX_SCOPE_ID = /^[0-9a-f]{8,}$/iu;

function readHeader(
  headers: Readonly<Record<string, string | undefined>>,
  name: string,
): string | undefined {
  const direct = headers[name];
  if (typeof direct === "string") {
    const trimmed = direct.trim();
    return trimmed.length > 0 ? trimmed : undefined;
  }
  const lower = name.toLowerCase();
  for (const [key, value] of Object.entries(headers)) {
    if (key.toLowerCase() === lower && typeof value === "string") {
      const trimmed = value.trim();
      return trimmed.length > 0 ? trimmed : undefined;
    }
  }
  return undefined;
}

function parseUtilizationRatio(value: unknown, rejected: boolean): number | undefined {
  if (typeof value === "number" && Number.isFinite(value) && value >= 0) {
    return clampPercent(value * 100);
  }
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (trimmed.length > 0) {
      const parsed = Number(trimmed);
      if (Number.isFinite(parsed) && parsed >= 0) {
        return clampPercent(parsed * 100);
      }
    }
  }
  return rejected ? 100 : undefined;
}

function formatReadableScopeKey(key: string): string {
  const stripped = key.replace(/^seven_day_/iu, "");
  return stripped
    .split(/[\s_-]+/u)
    .filter((part) => part.length > 0)
    .map((part) => part[0]!.toUpperCase() + part.slice(1).toLowerCase())
    .join(" ");
}

interface ParsedUnifiedScopeEntry {
  readonly key: string;
  readonly displayName: string | undefined;
  readonly usedPercent: number;
  readonly resetsAt: string | undefined;
}

function parseUnifiedUsageScopesHeader(
  raw: string | undefined,
): ReadonlyArray<ParsedUnifiedScopeEntry> {
  if (!raw) return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return [];
  }
  if (typeof parsed !== "object" || parsed === null) return [];

  const entries: Array<ParsedUnifiedScopeEntry> = [];
  const collectMap = (record: Record<string, unknown>) => {
    for (const [key, value] of Object.entries(record)) {
      if (typeof value !== "object" || value === null) continue;
      const item = value as {
        readonly utilization?: unknown;
        readonly resets_at?: unknown;
        readonly at_limit?: unknown;
        readonly display_name?: unknown;
        readonly name?: unknown;
      };
      const usedPercent = parseUtilizationRatio(item.utilization, item.at_limit === true);
      if (usedPercent === undefined) continue;
      const explicitName =
        typeof item.display_name === "string" && item.display_name.trim().length > 0
          ? item.display_name.trim()
          : typeof item.name === "string" && item.name.trim().length > 0
            ? item.name.trim()
            : undefined;
      entries.push({
        key,
        displayName: explicitName,
        usedPercent,
        resetsAt: isoFromUnknownReset(item.resets_at),
      });
    }
  };

  const root = parsed as Record<string, unknown>;
  if (typeof root.others === "object" && root.others !== null && !Array.isArray(root.others)) {
    collectMap(root.others as Record<string, unknown>);
  } else if (!Array.isArray(root)) {
    collectMap(root);
  }
  return entries;
}

export interface ParsedClaudeUnifiedRateLimitHeaders {
  readonly limits: ServerProviderUsageLimits | undefined;
  readonly names: ClaudeScopedLimitNames;
  readonly organizationId: string | undefined;
  readonly workspaceId: string | undefined;
}

/**
 * Parses Anthropic's `anthropic-ratelimit-unified-*` response headers returned on `/v1/messages`
 * responses (used for `user:inference`-only `CLAUDE_CODE_OAUTH_TOKEN` accounts where
 * `/api/oauth/usage` returns 403 `oauth_scope_insufficient`).
 */
export function parseClaudeUnifiedRateLimitHeaders(input: {
  readonly headers: Readonly<Record<string, string | undefined>>;
  readonly checkedAt: string;
  readonly existingNames?: ClaudeScopedLimitNames | undefined;
}): ParsedClaudeUnifiedRateLimitHeaders {
  const { headers, checkedAt, existingNames } = input;
  const organizationId = readHeader(headers, "anthropic-organization-id");
  const workspaceId = readHeader(headers, "anthropic-workspace-id");
  const overageStatus = readHeader(headers, "anthropic-ratelimit-unified-overage-status");
  const overageAllowed =
    overageStatus === "allowed" || overageStatus === "allowed_warning" ? true : undefined;

  const windows: ServerProviderUsageWindow[] = [];
  const seenIds = new Set<string>();

  const tryUnifiedWindow = (id: "five_hour" | "seven_day", prefix: "5h" | "7d") => {
    const status = readHeader(headers, `anthropic-ratelimit-unified-${prefix}-status`);
    const usedPercent = parseUtilizationRatio(
      readHeader(headers, `anthropic-ratelimit-unified-${prefix}-utilization`),
      status === "rejected",
    );
    if (usedPercent === undefined) return;
    const resetsAt = isoFromUnknownReset(
      readHeader(headers, `anthropic-ratelimit-unified-${prefix}-reset`),
    );
    windows.push(makeWindow(id, usedPercent, resetsAt, overageAllowed));
    seenIds.add(id);
  };

  tryUnifiedWindow("five_hour", "5h");
  tryUnifiedWindow("seven_day", "7d");

  const representativeClaim = readHeader(
    headers,
    "anthropic-ratelimit-unified-representative-claim",
  );
  if (
    (representativeClaim === "five_hour" || representativeClaim === "seven_day") &&
    !seenIds.has(representativeClaim)
  ) {
    const status = readHeader(headers, "anthropic-ratelimit-unified-status");
    const usedPercent = parseUtilizationRatio(
      readHeader(headers, "anthropic-ratelimit-unified-utilization"),
      status === "rejected",
    );
    if (usedPercent !== undefined) {
      const resetsAt = isoFromUnknownReset(
        readHeader(headers, "anthropic-ratelimit-unified-reset"),
      );
      windows.push(makeWindow(representativeClaim, usedPercent, resetsAt, overageAllowed));
      seenIds.add(representativeClaim);
    }
  }

  let overageIncluded = existingNames?.overageIncluded;
  const scopeEntries = parseUnifiedUsageScopesHeader(
    readHeader(headers, "anthropic-ratelimit-unified-usage-scopes"),
  );
  const opaqueEntries = scopeEntries.filter(
    (entry) => entry.displayName === undefined && OPAQUE_HEX_SCOPE_ID.test(entry.key),
  );
  for (const entry of scopeEntries) {
    let displayName = entry.displayName;
    if (displayName === undefined) {
      if (OPAQUE_HEX_SCOPE_ID.test(entry.key)) {
        if (opaqueEntries.length === 1) {
          displayName = existingNames?.overageIncluded ?? "Model allowance";
        } else {
          displayName = `Model allowance ${entry.key.slice(0, 6)}`;
        }
      } else {
        displayName = formatReadableScopeKey(entry.key);
      }
    }
    if (!displayName) continue;
    const window = scopedWindow(displayName, entry.usedPercent, entry.resetsAt, overageAllowed);
    if (seenIds.has(window.id)) continue;
    windows.push(window);
    seenIds.add(window.id);
    overageIncluded ??= displayName;
  }

  return {
    limits: windows.length > 0 ? makeUsageLimits({ checkedAt, windows }) : undefined,
    names: { overageIncluded },
    organizationId,
    workspaceId,
  };
}

export const recordClaudeUnifiedRateLimitHeaders = Effect.fn(
  "claudeUsageLimits.recordClaudeUnifiedRateLimitHeaders",
)(function* (
  namesRef: Ref.Ref<ClaudeScopedLimitNames>,
  input: Omit<Parameters<typeof parseClaudeUnifiedRateLimitHeaders>[0], "existingNames">,
) {
  const existingNames = yield* Ref.get(namesRef);
  const parsed = parseClaudeUnifiedRateLimitHeaders({ ...input, existingNames });
  if (parsed.names.overageIncluded !== undefined) {
    yield* Ref.set(namesRef, parsed.names);
  }
  return parsed;
});
