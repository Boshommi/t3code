import type { ServerProvider } from "@t3tools/contracts";
import {
  type QuotaAlert,
  quotaAlert,
  remainingPercent,
  tightestLimitWindow,
} from "@t3tools/shared/usageLimits";
import { formatResetsIn, quotaAlertLabel } from "@t3tools/shared/usageLimitsCopy";
import { useGT, useMessages } from "gt-react";

import { cn } from "~/lib/utils";
import { useNowMinute } from "../../hooks/useNowMinute";
import { Badge } from "../ui/badge";
import { Tooltip, TooltipPopup, TooltipTrigger } from "../ui/tooltip";
import { barColor } from "../usage/UsageLimits";

/** Minute precision is enough for quota, and every reader shares one timer. */
export function useQuotaNow(): number {
  return Date.parse(`${useNowMinute()}:00Z`);
}

/** Marks an account icon that is running low or out. Healthy accounts get nothing. */
export function AccountQuotaDot({ alert }: { readonly alert: QuotaAlert }) {
  return (
    <span
      aria-hidden
      className={cn(
        "absolute top-1 right-1 z-40 size-1.5 rounded-full",
        alert.level === "empty" ? "bg-destructive" : "bg-warning",
      )}
    />
  );
}

/**
 * Next to the composer's model name, only once the account needs attention. It owns the minute
 * timer so the countdown re-renders this badge instead of the whole picker trigger.
 */
export function AccountQuotaBadge({
  id,
  provider,
}: {
  readonly id: string;
  readonly provider: ServerProvider | undefined;
}) {
  const m = useMessages();
  const now = useQuotaNow();
  const alert = quotaAlert(provider?.usageLimits, now);
  if (!alert) return null;
  return (
    <Badge id={id} variant={alert.level === "empty" ? "error" : "warning"} size="sm">
      {quotaAlertLabel(alert, now, m)}
    </Badge>
  );
}

/** One line for the selected account's tightest window; hovering lists every window. */
export function AccountQuotaFooter({ provider }: { readonly provider: ServerProvider }) {
  const gt = useGT();
  const m = useMessages();
  const now = useQuotaNow();
  const tightest = tightestLimitWindow(provider.usageLimits, now);
  if (!tightest) return null;
  const alert = quotaAlert(provider.usageLimits, now);
  const windows = provider.usageLimits?.windows ?? [];
  const remaining = tightest.remaining;
  const resetsIn = remaining < 100 ? formatResetsIn(tightest.window, now, m) : null;
  const summary = [
    gt("{remaining}% left", { remaining }),
    windows.length > 1 ? tightest.window.label : null,
    resetsIn,
  ]
    .filter(Boolean)
    .join(" · ");
  return (
    <Tooltip>
      <TooltipTrigger
        render={
          <div className="flex h-7 shrink-0 items-center gap-2 border-t border-border/70 px-3 text-xs text-muted-foreground" />
        }
      >
        <span aria-hidden className="block h-1 w-8 shrink-0 overflow-hidden rounded-full bg-muted">
          <span
            className={cn(
              "block h-full rounded-full",
              alert?.level === "low" && "bg-warning",
              alert?.level === "empty" && "bg-destructive",
            )}
            style={{
              width: `${remaining}%`,
              ...(alert ? {} : { backgroundColor: barColor(provider.driver) }),
            }}
          />
        </span>
        <span
          className={cn(
            "min-w-0 truncate tabular-nums",
            alert?.level === "low" && "text-warning-foreground",
            alert?.level === "empty" && "text-destructive-foreground",
          )}
        >
          {summary}
        </span>
      </TooltipTrigger>
      <TooltipPopup side="bottom">
        <div className="grid grid-cols-[auto_auto_auto] gap-x-3 gap-y-0.5 text-xs">
          {windows.map((window) => {
            const resetsAt = window.resetsAt ? Date.parse(window.resetsAt) : Number.NaN;
            const refilled = resetsAt <= now;
            return (
              <div key={window.id} className="contents">
                <span>{window.label}</span>
                <span className="text-right tabular-nums">
                  {gt("{remaining}% left", {
                    remaining: refilled ? 100 : remainingPercent(window),
                  })}
                </span>
                <span className="text-muted-foreground">
                  {refilled ? "" : (formatResetsIn(window, now, m) ?? "")}
                </span>
              </div>
            );
          })}
        </div>
      </TooltipPopup>
    </Tooltip>
  );
}
