import { describe, expect, it } from "vite-plus/test";

import {
  claudeRateLimitEventToUpdate,
  claudeUsageResponseToLimits,
  parseClaudeUnifiedRateLimitHeaders,
} from "./claudeUsageLimits.ts";

const checkedAt = "2026-07-18T10:00:00.000Z";
const noNames = { overageIncluded: undefined } as const;

describe("claudeUsageResponseToLimits", () => {
  it("maps the session, weekly, and model-scoped weekly windows", () => {
    expect(
      claudeUsageResponseToLimits({
        checkedAt,
        response: {
          rate_limits_available: true,
          rate_limits: {
            five_hour: { utilization: 54, resets_at: "2026-07-18T14:39:00Z" },
            seven_day: { utilization: 18.4, resets_at: "2026-07-24T08:59:00+00:00" },
            seven_day_opus: { utilization: 3, resets_at: null },
            ...({
              model_scoped: [
                { display_name: "Fable", utilization: 73, resets_at: "2026-07-24T08:59:00Z" },
                { display_name: "Ghost", utilization: null, resets_at: null },
              ],
            } as object),
            extra_usage: {
              is_enabled: false,
              monthly_limit: null,
              used_credits: null,
              utilization: null,
            },
          },
        },
      }),
    ).toEqual({
      names: { overageIncluded: "Fable" },
      limits: {
        checkedAt,
        windows: [
          {
            id: "five_hour",
            kind: "session",
            label: "Session",
            usedPercent: 54,
            windowDurationMins: 300,
            resetsAt: "2026-07-18T14:39:00.000Z",
          },
          {
            id: "seven_day",
            kind: "weekly",
            label: "Weekly",
            usedPercent: 18.4,
            windowDurationMins: 10080,
            resetsAt: "2026-07-24T08:59:00.000Z",
          },
          {
            id: "seven_day_fable",
            kind: "weekly",
            label: "Fable",
            usedPercent: 73,
            windowDurationMins: 10080,
            resetsAt: "2026-07-24T08:59:00.000Z",
          },
        ],
      },
    });
  });

  const enterpriseResponse = {
    rate_limits_available: true,
    rate_limits: {
      five_hour: null,
      seven_day: null,
      spend: {
        enabled: true,
        used: { amount_minor: 4_631, currency: "USD", exponent: 2 },
        limit: { amount_minor: 50_000, currency: "USD", exponent: 2 },
        percent: 9,
      },
      extra_usage: {
        is_enabled: true,
        used_credits: 4_631,
        monthly_limit: 50_000,
        utilization: 9.261999999999999,
        currency: "USD",
        decimal_places: 2,
      },
    },
  };
  const monthlyWindow = {
    id: "monthly_spend",
    kind: "monthly",
    label: "Monthly spend",
    usedPercent: expect.closeTo(9.262, 10),
  };

  it("maps the captured Enterprise budget precisely, preferring spend beside rolling windows", () => {
    expect(claudeUsageResponseToLimits({ checkedAt, response: enterpriseResponse }).limits).toEqual(
      {
        checkedAt,
        windows: [monthlyWindow],
      },
    );
    const response = {
      ...enterpriseResponse,
      rate_limits: {
        ...enterpriseResponse.rate_limits,
        five_hour: { utilization: 12, resets_at: null },
        extra_usage: {
          ...enterpriseResponse.rate_limits.extra_usage,
          used_credits: 30_000,
          utilization: 60,
        },
      },
    };
    expect(claudeUsageResponseToLimits({ checkedAt, response }).limits.windows).toEqual([
      {
        id: "five_hour",
        kind: "session",
        label: "Session",
        usedPercent: 12,
        windowDurationMins: 300,
      },
      monthlyWindow,
    ]);
  });
});

describe("claudeRateLimitEventToUpdate", () => {
  it("scales the 0–1 utilization and epoch-second reset onto the probe's window id", () => {
    expect(
      claudeRateLimitEventToUpdate(
        {
          status: "allowed_warning",
          rateLimitType: "seven_day",
          utilization: 0.85,
          resetsAt: 1_784_000_000,
        },
        noNames,
      ),
    ).toEqual({
      windows: [
        {
          id: "seven_day",
          kind: "weekly",
          label: "Weekly",
          usedPercent: 85,
          windowDurationMins: 10080,
          resetsAt: "2026-07-14T03:33:20.000Z",
        },
      ],
    });
  });
});

describe("parseClaudeUnifiedRateLimitHeaders", () => {
  it("maps 5h, 7d, opaque hex usage-scopes, overage status, and organization/workspace ids", () => {
    const parsed = parseClaudeUnifiedRateLimitHeaders({
      checkedAt,
      headers: {
        "anthropic-ratelimit-unified-5h-utilization": "0.25",
        "anthropic-ratelimit-unified-5h-reset": "1784383200",
        "anthropic-ratelimit-unified-7d-utilization": "0.4",
        "anthropic-ratelimit-unified-7d-reset": "1784901600",
        "anthropic-ratelimit-unified-overage-status": "allowed",
        "anthropic-ratelimit-unified-usage-scopes": JSON.stringify({
          others: {
            "264d05e766ec": {
              utilization: 0.125,
              resets_at: 1784901600,
              at_limit: false,
            },
          },
        }),
        "anthropic-organization-id": "org-123",
        "anthropic-workspace-id": "ws-456",
      },
      existingNames: noNames,
    });

    expect(parsed.organizationId).toBe("org-123");
    expect(parsed.workspaceId).toBe("ws-456");
    expect(parsed.limits).toEqual({
      checkedAt,
      windows: [
        {
          id: "five_hour",
          kind: "session",
          label: "Session",
          usedPercent: 25,
          windowDurationMins: 300,
          resetsAt: "2026-07-18T14:00:00.000Z",
          overageAllowed: true,
        },
        {
          id: "seven_day",
          kind: "weekly",
          label: "Weekly",
          usedPercent: 40,
          windowDurationMins: 10080,
          resetsAt: "2026-07-24T14:00:00.000Z",
          overageAllowed: true,
        },
        {
          id: "seven_day_model_allowance",
          kind: "weekly",
          label: "Model allowance",
          usedPercent: 12.5,
          windowDurationMins: 10080,
          resetsAt: "2026-07-24T14:00:00.000Z",
          overageAllowed: true,
        },
      ],
    });
  });

  it("reuses existing scoped limit names so opaque hex scopes align with rate_limit_event updates", () => {
    const parsed = parseClaudeUnifiedRateLimitHeaders({
      checkedAt,
      headers: {
        "anthropic-ratelimit-unified-usage-scopes": JSON.stringify({
          others: {
            "264d05e766ec": { utilization: 0.3, resets_at: 1784901600, at_limit: false },
          },
        }),
      },
      existingNames: { overageIncluded: "Fable" },
    });

    expect(parsed.limits?.windows).toEqual([
      {
        id: "seven_day_fable",
        kind: "weekly",
        label: "Fable",
        usedPercent: 30,
        windowDurationMins: 10080,
        resetsAt: "2026-07-24T14:00:00.000Z",
      },
    ]);
    expect(
      claudeRateLimitEventToUpdate(
        {
          status: "allowed",
          rateLimitType: "seven_day_overage_included" as never,
          utilization: 0.35,
        },
        parsed.names,
      )?.windows[0]?.id,
    ).toBe("seven_day_fable");
  });

  it("falls back to representative-claim and rejected status when prefixed window headers are absent", () => {
    const parsed = parseClaudeUnifiedRateLimitHeaders({
      checkedAt,
      headers: {
        "anthropic-ratelimit-unified-representative-claim": "seven_day",
        "anthropic-ratelimit-unified-status": "rejected",
        "anthropic-ratelimit-unified-reset": "1784901600",
      },
      existingNames: noNames,
    });

    expect(parsed.limits).toEqual({
      checkedAt,
      windows: [
        {
          id: "seven_day",
          kind: "weekly",
          label: "Weekly",
          usedPercent: 100,
          windowDurationMins: 10080,
          resetsAt: "2026-07-24T14:00:00.000Z",
        },
      ],
    });
  });
});
