// Minimal Effect RPC (JSON) client used by the harness. It records frames
// exactly as the server sends them, before any schema decoding.
import * as NodeFS from "node:fs";

export const SERVER = process.env.T3_SERVER ?? "http://localhost:14449";
const BEARER = process.env.T3_BEARER ?? NodeFS.readFileSync("/tmp/t3seed/bearer", "utf8").trim();

export async function connect() {
  const ticket = await fetch(`${SERVER}/api/auth/websocket-ticket`, {
    method: "POST",
    headers: { authorization: `Bearer ${BEARER}` },
  }).then((response) => response.json() as Promise<{ ticket: string }>);
  const url = `${SERVER.replace(/^http/, "ws")}/ws?orchestrationProtocol=2&wsTicket=${encodeURIComponent(ticket.ticket)}`;
  const socket = new WebSocket(url);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = reject;
  });
  let nextId = 1;
  const handlers = new Map<string, (frame: any) => void>();
  socket.onmessage = (message) => {
    const frame = JSON.parse(String(message.data));
    for (const item of Array.isArray(frame) ? frame : [frame]) {
      if (item._tag === "Chunk")
        socket.send(JSON.stringify({ _tag: "Ack", requestId: item.requestId }));
      handlers.get(String(item.requestId))?.(item);
    }
  };

  function stream(tag: string, payload: unknown, onValue: (value: any) => boolean | void) {
    const id = String(nextId++);
    return new Promise<void>((resolve, reject) => {
      handlers.set(id, (frame) => {
        if (frame._tag === "Chunk") {
          for (const value of frame.values) {
            if (onValue(value) === true) {
              socket.send(JSON.stringify({ _tag: "Interrupt", requestId: id, interruptors: [] }));
              handlers.delete(id);
              resolve();
              return;
            }
          }
        } else if (frame._tag === "Exit") {
          handlers.delete(id);
          if (frame.exit._tag === "Success") resolve();
          else reject(new Error(JSON.stringify(frame.exit)));
        }
      });
      socket.send(JSON.stringify({ _tag: "Request", id, tag, payload, headers: [] }));
    });
  }

  function call(tag: string, payload: unknown) {
    const id = String(nextId++);
    return new Promise<any>((resolve, reject) => {
      handlers.set(id, (frame) => {
        if (frame._tag !== "Exit") return;
        handlers.delete(id);
        if (frame.exit._tag === "Success") resolve(frame.exit.value);
        else reject(new Error(JSON.stringify(frame.exit)));
      });
      socket.send(JSON.stringify({ _tag: "Request", id, tag, payload, headers: [] }));
    });
  }

  return { stream, call, close: () => socket.close() };
}
