// iOS and iPadOS Safari never turn a long press into a `contextmenu` event, so every right-click
// menu in the app is unreachable there. This synthesizes one after a still long press, so each
// `onContextMenu` handler serves touch without knowing about it. Android fires its own event;
// whichever arrives first for a press wins and the other is dropped.
export const LONG_PRESS_MS = 500;
const MOVE_TOLERANCE_PX = 10;
// The click after a lifted finger can trail by a frame or two; a later click is a new tap.
const CLICK_SUPPRESS_MS = 400;

export function installTouchContextMenu(target: Document = document): () => void {
  let pressTimer: ReturnType<typeof setTimeout> | null = null;
  let suppressTimer: ReturnType<typeof setTimeout> | null = null;
  let start: { x: number; y: number } | null = null;
  let synthesized = false;
  let nativeFired = false;
  // "held" until the finger lifts, then "trailing" for one click or CLICK_SUPPRESS_MS.
  let suppressClick: "none" | "held" | "trailing" = "none";

  const cancelPress = () => {
    if (pressTimer !== null) clearTimeout(pressTimer);
    pressTimer = null;
    start = null;
  };
  const stopSuppressing = () => {
    if (suppressTimer !== null) clearTimeout(suppressTimer);
    suppressTimer = null;
    suppressClick = "none";
  };

  const onPointerDown = (event: PointerEvent) => {
    cancelPress();
    stopSuppressing();
    synthesized = false;
    nativeFired = false;
    if (event.pointerType !== "touch" || !event.isPrimary) return;
    const pressTarget = event.target;
    if (!pressTarget) return;
    const origin = { x: event.clientX, y: event.clientY };
    start = origin;
    pressTimer = setTimeout(() => {
      pressTimer = null;
      start = null;
      if (nativeFired) return;
      synthesized = true;
      const menuEvent = new MouseEvent("contextmenu", {
        bubbles: true,
        cancelable: true,
        button: 2,
        clientX: origin.x,
        clientY: origin.y,
      });
      pressTarget.dispatchEvent(menuEvent);
      // Only a press that opened a menu is consumed; otherwise the tap stands.
      if (menuEvent.defaultPrevented) suppressClick = "held";
    }, LONG_PRESS_MS);
  };

  const onPointerMove = (event: PointerEvent) => {
    if (!start || event.pointerType !== "touch") return;
    if (Math.hypot(event.clientX - start.x, event.clientY - start.y) > MOVE_TOLERANCE_PX) {
      cancelPress();
    }
  };

  const onPointerUp = () => {
    cancelPress();
    if (suppressClick !== "held") return;
    suppressClick = "trailing";
    suppressTimer = setTimeout(stopSuppressing, CLICK_SUPPRESS_MS);
  };

  const onContextMenu = (event: MouseEvent) => {
    if (!event.isTrusted) return;
    if (synthesized) {
      event.preventDefault();
      event.stopImmediatePropagation();
      return;
    }
    nativeFired = true;
    cancelPress();
  };

  const onClick = (event: MouseEvent) => {
    if (suppressClick === "none") return;
    stopSuppressing();
    event.preventDefault();
    event.stopPropagation();
  };

  const capture = { capture: true } as const;
  const passiveCapture = { capture: true, passive: true } as const;
  target.addEventListener("pointerdown", onPointerDown, passiveCapture);
  target.addEventListener("pointermove", onPointerMove, passiveCapture);
  target.addEventListener("pointerup", onPointerUp, passiveCapture);
  target.addEventListener("pointercancel", cancelPress, passiveCapture);
  target.addEventListener("contextmenu", onContextMenu, capture);
  target.addEventListener("click", onClick, capture);
  return () => {
    cancelPress();
    stopSuppressing();
    target.removeEventListener("pointerdown", onPointerDown, passiveCapture);
    target.removeEventListener("pointermove", onPointerMove, passiveCapture);
    target.removeEventListener("pointerup", onPointerUp, passiveCapture);
    target.removeEventListener("pointercancel", cancelPress, passiveCapture);
    target.removeEventListener("contextmenu", onContextMenu, capture);
    target.removeEventListener("click", onClick, capture);
  };
}
