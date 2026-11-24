import { describe, expect, it, vi } from "vite-plus/test";

import { LONG_PRESS_MS, installTouchContextMenu } from "./touchContextMenu";

class FakeMouseEvent {
  defaultPrevented = false;
  readonly isTrusted = false;
  constructor(
    readonly type: string,
    readonly init: { clientX: number; clientY: number },
  ) {}
  preventDefault() {
    this.defaultPrevented = true;
  }
}

type Listener = (event: unknown) => void;

function setup(options: { menuHandled: boolean }) {
  vi.useFakeTimers();
  vi.stubGlobal("MouseEvent", FakeMouseEvent);
  const listeners = new Map<string, Listener>();
  const doc = {
    addEventListener: (type: string, listener: Listener) => listeners.set(type, listener),
    removeEventListener: (type: string) => listeners.delete(type),
  };
  const dispatched: FakeMouseEvent[] = [];
  const pressTarget = {
    dispatchEvent: (event: FakeMouseEvent) => {
      dispatched.push(event);
      if (options.menuHandled) event.preventDefault();
      return !event.defaultPrevented;
    },
  };
  const uninstall = installTouchContextMenu(doc as unknown as Document);
  const fire = (type: string, init: Record<string, unknown> = {}) => {
    const event = {
      pointerType: "touch",
      isPrimary: true,
      isTrusted: true,
      clientX: 0,
      clientY: 0,
      target: pressTarget,
      defaultPrevented: false,
      propagationStopped: false,
      preventDefault() {
        this.defaultPrevented = true;
      },
      stopPropagation() {
        this.propagationStopped = true;
      },
      stopImmediatePropagation() {
        this.propagationStopped = true;
      },
      ...init,
    };
    listeners.get(type)?.(event);
    return event;
  };
  return {
    dispatched,
    fire,
    [Symbol.dispose]() {
      uninstall();
      vi.useRealTimers();
      vi.unstubAllGlobals();
    },
  };
}

describe("installTouchContextMenu", () => {
  it("opens the context menu at the press origin and swallows the trailing tap", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown", { clientX: 40, clientY: 80 });
    touch.fire("pointermove", { clientX: 44, clientY: 82 });
    vi.advanceTimersByTime(LONG_PRESS_MS);

    expect(touch.dispatched).toHaveLength(1);
    expect(touch.dispatched[0]?.type).toBe("contextmenu");
    expect(touch.dispatched[0]?.init).toMatchObject({ clientX: 40, clientY: 80 });

    touch.fire("pointerup");
    expect(touch.fire("click").defaultPrevented).toBe(true);
    expect(touch.fire("click").defaultPrevented).toBe(false);
  });

  it("lets a click through once the trailing window passes", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown");
    vi.advanceTimersByTime(LONG_PRESS_MS);
    touch.fire("pointerup");
    vi.runAllTimers();

    expect(touch.fire("click").defaultPrevented).toBe(false);
  });

  it("leaves the tap alone when nothing handled the menu", () => {
    using touch = setup({ menuHandled: false });
    touch.fire("pointerdown");
    vi.advanceTimersByTime(LONG_PRESS_MS);
    touch.fire("pointerup");

    expect(touch.dispatched).toHaveLength(1);
    expect(touch.fire("click").defaultPrevented).toBe(false);
  });

  it("treats a moving finger as a scroll, not a long press", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown", { clientX: 0, clientY: 0 });
    touch.fire("pointermove", { clientX: 0, clientY: 30 });
    vi.advanceTimersByTime(LONG_PRESS_MS);

    expect(touch.dispatched).toHaveLength(0);
  });

  it("ignores mouse presses", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown", { pointerType: "mouse" });
    vi.advanceTimersByTime(LONG_PRESS_MS);

    expect(touch.dispatched).toHaveLength(0);
  });

  it("defers to a native long-press menu that arrives first", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown");
    touch.fire("contextmenu");
    vi.advanceTimersByTime(LONG_PRESS_MS);

    expect(touch.dispatched).toHaveLength(0);
  });

  it("drops a native menu that arrives after the synthesized one", () => {
    using touch = setup({ menuHandled: true });
    touch.fire("pointerdown");
    vi.advanceTimersByTime(LONG_PRESS_MS);
    const nativeAfter = touch.fire("contextmenu");

    expect(touch.dispatched).toHaveLength(1);
    expect(nativeAfter.defaultPrevented).toBe(true);
    expect(nativeAfter.propagationStopped).toBe(true);
  });
});
