import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const SOUND_SECONDS = 0.6;

const audio = { currentTime: 0, started: 0 };

class FakeAudioContext {
  state = "running";
  destination = {};
  get currentTime() {
    return audio.currentTime;
  }
  resume() {
    return Promise.resolve();
  }
  decodeAudioData() {
    return Promise.resolve({ duration: SOUND_SECONDS });
  }
  createBufferSource() {
    return {
      buffer: null,
      connect() {},
      start() {
        audio.started += 1;
      },
    };
  }
}

async function loadUnlocked() {
  const notifications = await import("./threadNotifications");
  notifications.unlockNotificationAudio();
  return notifications;
}

beforeEach(() => {
  vi.resetModules();
  audio.currentTime = 0;
  audio.started = 0;
  vi.stubGlobal("AudioContext", FakeAudioContext);
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => ({ arrayBuffer: async () => new ArrayBuffer(0) })),
  );
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("playNotificationSound", () => {
  it("preloads both sounds on unlock and reuses them for playback", async () => {
    const { unlockNotificationAudio, playNotificationSound } = await loadUnlocked();
    expect(fetch).toHaveBeenCalledTimes(2);
    unlockNotificationAudio();
    await playNotificationSound("completion", () => true);
    await playNotificationSound("input", () => true);
    expect(fetch).toHaveBeenCalledTimes(2);
    expect(audio.started).toBe(2);
  });
});

describe("showSystemNotification", () => {
  it("shows through the controlling service worker, which installed Android apps require", async () => {
    const shown = { tag: "thread-tag", close: vi.fn() } as unknown as Notification;
    const registration = {
      showNotification: vi.fn(async () => undefined),
      getNotifications: vi.fn(async () => [shown]),
    };
    vi.stubGlobal("navigator", {
      serviceWorker: { controller: {}, ready: Promise.resolve(registration) },
    });
    try {
      const { showSystemNotification } = await import("./threadNotifications");
      const onShown = vi.fn();
      const delivered = new Promise<void>((resolve) => {
        onShown.mockImplementation(() => resolve());
      });
      showSystemNotification(
        {
          title: "Thread completed",
          body: "Fix",
          tag: "thread-tag",
          url: "/env/thread",
          onClick() {},
        },
        onShown,
      );
      await delivered;

      expect(registration.showNotification).toHaveBeenCalledWith("Thread completed", {
        body: "Fix",
        tag: "thread-tag",
        silent: true,
        requireInteraction: false,
        data: { url: "/env/thread" },
      });
      expect(onShown).toHaveBeenCalledWith(shown);
    } finally {
      vi.unstubAllGlobals();
    }
  });
});
