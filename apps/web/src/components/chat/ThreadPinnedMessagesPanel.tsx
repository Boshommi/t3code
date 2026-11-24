import { scopeThreadRef } from "@t3tools/client-runtime/environment";
import type { EnvironmentId, ThreadId } from "@t3tools/contracts";
import { useNavigate } from "@tanstack/react-router";
import { T, useGT, useMessages } from "gt-react";
import { PinIcon, XIcon } from "lucide-react";

import { useClientSettings } from "../../hooks/useSettings";
import { assistantCitationNavigation } from "../../lib/assistantCitationNavigation";
import {
  usePinnedMessagesStore,
  useThreadPins,
  type PinnedMessage,
} from "../../pinnedMessagesStore";
import { useRightPanelStore } from "../../rightPanelStore";
import { useQuietThreadShell } from "../../state/entities";
import { formatDayAwareTimestamp } from "../../timestampFormat";
import { Tooltip, TooltipPopup, TooltipTrigger } from "../ui/tooltip";
import { ThreadDetailsControl } from "./ThreadDetailsControl";
import { ThreadDetailsSection } from "./ThreadDetailsSection";
import { THREAD_DETAILS_PANEL_ICON_CLASS } from "./threadDetailsPanelStyles";

function pinnedMessagePreview(pin: PinnedMessage): string {
  return (
    pin.citation.text
      .split("\n")
      .map((line) => line.trim())
      .find((line) => line.length > 0) ?? ""
  );
}

export function ThreadPinnedMessagesPanel(props: {
  readonly environmentId: EnvironmentId;
  readonly threadId: ThreadId;
}) {
  const threadRef = scopeThreadRef(props.environmentId, props.threadId);
  const pins = useThreadPins(threadRef);
  const sourceThread = useQuietThreadShell(threadRef);
  const timestampFormat = useClientSettings((settings) => settings.timestampFormat);
  const navigate = useNavigate();
  const gt = useGT();
  const m = useMessages();

  if (pins.length === 0) return null;

  const jumpTo = (pin: PinnedMessage) => {
    // The popover card covers the timeline; the inline card sits beside it.
    useRightPanelStore.getState().setThreadPanelOpen(threadRef, "popover", false);
    void navigate(assistantCitationNavigation(pin.citation, sourceThread));
  };

  return (
    <ThreadDetailsSection
      headingId="thread-details-pinned-heading"
      title={gt("Pinned", { $context: "thread details section: pinned assistant responses" })}
      data-thread-pinned-messages-list
    >
      <ul className="m-0 max-h-[13.5rem] list-none overflow-y-auto p-0">
        {pins.map((pin) => {
          const preview = pinnedMessagePreview(pin);
          return (
            <li key={pin.citation.messageId} className="group/pin flex items-center gap-1">
              <Tooltip>
                <TooltipTrigger
                  render={
                    <ThreadDetailsControl
                      multiline
                      className="w-auto min-w-0 flex-1 shrink"
                      onClick={() => jumpTo(pin)}
                    />
                  }
                >
                  <PinIcon className={THREAD_DETAILS_PANEL_ICON_CLASS} />
                  <span className="flex min-w-0 flex-1 flex-col">
                    <span className="truncate">{preview}</span>
                    <span className="text-2xs font-normal text-muted-foreground">
                      {formatDayAwareTimestamp(
                        pin.messageCreatedAt,
                        timestampFormat,
                        undefined,
                        undefined,
                        m,
                      )}
                    </span>
                  </span>
                </TooltipTrigger>
                <TooltipPopup side="left" className="max-w-80">
                  <p className="line-clamp-4 whitespace-pre-line">{pin.citation.text}</p>
                </TooltipPopup>
              </Tooltip>
              <span className="me-1 opacity-0 group-focus-within/pin:opacity-100 group-hover/pin:opacity-100 pointer-coarse:opacity-100">
                <Tooltip>
                  <TooltipTrigger
                    render={
                      <ThreadDetailsControl
                        size="icon-xs"
                        variant="ghost"
                        part="icon"
                        aria-label={gt("Unpin {preview}", { preview })}
                        onClick={() =>
                          usePinnedMessagesStore.getState().unpin(threadRef, pin.citation.messageId)
                        }
                      >
                        <XIcon className="size-3.5" />
                      </ThreadDetailsControl>
                    }
                  />
                  <TooltipPopup>
                    <T>Unpin</T>
                  </TooltipPopup>
                </Tooltip>
              </span>
            </li>
          );
        })}
      </ul>
    </ThreadDetailsSection>
  );
}
