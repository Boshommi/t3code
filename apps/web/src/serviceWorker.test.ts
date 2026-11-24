import { expect, it, vi } from "vite-plus/test";

const ORIGIN = "https://app.example";
const T3_SHELL =
  '<html><head><meta name="t3code-shell" /></head><body><div id="root"></div></body></html>';

type Listener = (event: unknown) => void;

function createCacheStorage() {
  const stores = new Map<string, Map<string, Response>>();
  const keyOf = (request: string | { url: string }) =>
    new URL(typeof request === "string" ? request : request.url, ORIGIN).pathname;
  const open = async (name: string) => {
    const store = stores.get(name) ?? new Map<string, Response>();
    stores.set(name, store);
    return {
      match: async (request: string | { url: string }) => store.get(keyOf(request))?.clone(),
      put: async (request: string | { url: string }, response: Response) => {
        store.set(keyOf(request), response);
      },
      keys: async () => Array.from(store.keys(), (path) => ({ url: `${ORIGIN}${path}` })),
      delete: async (request: { url: string }) => store.delete(keyOf(request)),
    };
  };
  return {
    stores,
    open,
    keys: async () => Array.from(stores.keys()),
    delete: async (name: string) => stores.delete(name),
    match: async (request: string, options: { cacheName: string }) =>
      stores.get(options.cacheName)?.get(keyOf(request))?.clone(),
  };
}

async function setup() {
  const listeners = new Map<string, Listener>();
  const unregister = vi.fn(async () => true);
  const caches = createCacheStorage();
  const fetch = vi.fn<(request: unknown) => Promise<Response>>();
  vi.stubGlobal("self", {
    location: { origin: ORIGIN },
    registration: { unregister },
    addEventListener: (type: string, listener: Listener) => listeners.set(type, listener),
  });
  vi.stubGlobal("caches", caches);
  vi.stubGlobal("fetch", fetch);
  vi.resetModules();
  // @ts-expect-error -- a plain worker script with no types; it only registers listeners.
  await import("../public/sw.js");

  const dispatchFetch = (
    url: string,
    init: { method?: string; mode?: string; destination?: string } = {},
  ) => {
    const waits: Promise<unknown>[] = [];
    let response = null as Promise<Response> | null;
    listeners.get("fetch")?.({
      request: {
        url,
        method: init.method ?? "GET",
        mode: init.mode ?? "cors",
        destination: init.destination ?? "",
        headers: new Headers(),
      },
      preloadResponse: Promise.resolve(undefined),
      respondWith: (value: Promise<Response>) => {
        response = value;
      },
      waitUntil: (value: Promise<unknown>) => waits.push(value),
    });
    return { response, settled: () => Promise.all(waits) };
  };
  const navigate = (path: string) =>
    dispatchFetch(`${ORIGIN}${path}`, { mode: "navigate", destination: "document" });
  return {
    caches,
    fetch,
    unregister,
    dispatchFetch,
    navigate,
    [Symbol.dispose]: () => vi.unstubAllGlobals(),
  };
}

it("leaves server routes, other origins, frames and writes to the network", async () => {
  using worker = await setup();
  for (const path of ["/api/assets/a.png", "/ws", "/.well-known/t3/x", "/oauth/x", "/mcp"]) {
    expect(worker.dispatchFetch(`${ORIGIN}${path}`).response).toBeNull();
    expect(worker.navigate(path).response).toBeNull();
  }
  expect(worker.dispatchFetch("https://remote.example/assets/a.js").response).toBeNull();
  expect(
    worker.dispatchFetch(`${ORIGIN}/preview`, { mode: "navigate", destination: "iframe" }).response,
  ).toBeNull();
  expect(worker.dispatchFetch(`${ORIGIN}/assets/a.js`, { method: "POST" }).response).toBeNull();
});

it("opens the last good shell when the network is unreachable", async () => {
  using worker = await setup();
  worker.fetch.mockResolvedValue(
    new Response(T3_SHELL, { headers: { "Content-Type": "text/html" } }),
  );
  const online = worker.navigate("/");
  await online.response;
  await online.settled();

  worker.fetch.mockRejectedValue(new TypeError("Failed to fetch"));
  const offline = await worker.navigate("/settings").response;
  expect(await offline?.text()).toBe(T3_SHELL);
});

it("serves hashed build assets from the cache after the first load", async () => {
  using worker = await setup();
  worker.fetch.mockImplementation(async () => new Response("chunk"));
  await worker.dispatchFetch(`${ORIGIN}/assets/index-abc123.js`).response;
  const cached = await worker.dispatchFetch(`${ORIGIN}/assets/index-abc123.js`).response;

  expect(await cached?.text()).toBe("chunk");
  expect(worker.fetch).toHaveBeenCalledOnce();
});

it("retires itself when another app now serves the origin", async () => {
  using worker = await setup();
  worker.caches.stores.set("t3code-assets-v1", new Map([["/assets/a.js", new Response("old")]]));
  worker.fetch.mockResolvedValue(
    new Response('<div id="root"></div>', { headers: { "Content-Type": "text/html" } }),
  );
  const navigation = worker.navigate("/");
  expect(await (await navigation.response)?.text()).toBe('<div id="root"></div>');
  await navigation.settled();

  expect(worker.unregister).toHaveBeenCalledOnce();
  expect(worker.caches.stores.size).toBe(0);
});
