/**
 * Diffs relay: joins an iPhone to a Mac when neither can reach the other directly,
 * and sends the Mac's task alerts to its phones through APNs.
 *
 * Both ends connect out over WebSockets, so the Mac needs no open ports. Each Mac
 * has a room (a Durable Object named by its Mac ID):
 *
 *   GET /v1/mac/:macID            The Mac's control connection. Told of each phone,
 *                                 and carries the Mac's push requests.
 *   GET /v1/phone/:macID          A phone arriving. Gets "ready" once the Mac picks it
 *                                 up. If the Mac isn't connected, gets "offline" and
 *                                 stays open, then "connecting" when the Mac connects,
 *                                 so the phone needn't keep retrying.
 *   GET /v1/mac/:macID/data/:id   The Mac's connection for that phone.
 *
 * A Mac proves it owns its ID with a secret whose hash is the ID, so nobody else
 * can take its room. After "ready", the room forwards every message between a
 * phone and its data connection unchanged. They're end-to-end encrypted (Noise
 * NK), so the relay can neither read them nor pose as the Mac. Rooms use
 * WebSocket hibernation, so idle connections cost nothing.
 *
 * The same Worker serves the MCP gateway ChatGPT connects to (see gateway.ts),
 * which reaches a Mac through its room as one of its paired devices. Unlike
 * a phone's traffic, ChatGPT's is readable inside the gateway, which ends its
 * HTTPS; the room still only passes ciphertext.
 */

import { type APNsEnv, type APNsEnvironment, deliver } from "./apns";
import { type GatewayEnv, handleGateway, isGatewayPath } from "./gateway";

interface Env extends APNsEnv, GatewayEnv {}

/** A task alert the Mac asks the relay to send to one of its phones. */
interface PushRequest {
  type: "push";
  token: string;
  environment: APNsEnvironment;
  title: string;
  subtitle?: string;
  body: string;
  taskID: string;
  hostID?: string;
  projectIcon?: string;
}

/**
 * Clears a phone's badge and wakes it to drop its alerts, once Diffs came to
 * the front on another device.
 */
interface ClearRequest {
  type: "clear";
  token: string;
  environment: APNsEnvironment;
}

const route = /^\/v1\/(mac|phone)\/([A-Za-z0-9_-]{16,64})(?:\/data\/([A-Za-z0-9-]{1,64}))?$/;
const iconRoute = /^\/v1\/icon\/([A-Za-z0-9_-]{16,64})\/([0-9a-f-]{36})$/;
const encoder = new TextEncoder();
/** Bounds the phones one room holds open for its Mac. */
const maxWaitingPhones = 32;
const iconLifetime = 60 * 60 * 1000;
interface StoredProjectIcon { data: Uint8Array; expiresAt: number }

/** Bounds the alerts one Mac can send, should its secret ever leak. */
const maxPushesPerHour = 300;

/** Close codes that only describe a connection can't be sent in a close frame. */
function sendableCode(code: number): number {
  return code >= 1000 && code < 5000 && code !== 1005 && code !== 1006 ? code : 1000;
}

function base64url(bytes: ArrayBuffer | Uint8Array): string {
  return btoa(String.fromCharCode(...new Uint8Array(bytes)))
    .replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

function decodeBase64url(text: string): Uint8Array | undefined {
  try {
    const padded = text.replaceAll("-", "+").replaceAll("_", "/") + "=".repeat((4 - (text.length % 4)) % 4);
    return Uint8Array.from(atob(padded), char => char.charCodeAt(0));
  } catch {
    return undefined;
  }
}

/** The Mac ID is the first 16 bytes of the SHA-256 of the Mac's relay secret. */
async function isOwner(request: Request, macID: string): Promise<boolean> {
  const secret = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(request.headers.get("Authorization") ?? "")?.[1];
  const bytes = secret ? decodeBase64url(secret) : undefined;
  if (!bytes || bytes.length !== 32) return false;
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return base64url(new Uint8Array(digest).slice(0, 16)) === macID;
}

function isDeviceRequest(value: unknown): value is { token: string; environment: APNsEnvironment } {
  const request = value as ClearRequest;
  return !!request && typeof request.token === "string" && /^[0-9a-f]{32,256}$/i.test(request.token)
    && (request.environment === "sandbox" || request.environment === "production");
}

function isClearRequest(value: unknown): value is ClearRequest {
  return isDeviceRequest(value) && (value as ClearRequest).type === "clear";
}

function isPushRequest(value: unknown): value is PushRequest {
  const push = value as PushRequest;
  return isDeviceRequest(value) && push.type === "push"
    && typeof push.title === "string" && push.title.length <= 1000
    && (push.subtitle === undefined || (typeof push.subtitle === "string" && push.subtitle.length <= 1000))
    && typeof push.body === "string" && push.body.length > 0 && push.body.length <= 1000
    && typeof push.taskID === "string" && push.taskID.length <= 256
    && (push.projectIcon === undefined || (typeof push.projectIcon === "string" && push.projectIcon.length <= 87_384));
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const pathname = new URL(request.url).pathname;
    if (isGatewayPath(pathname)) return handleGateway(request, env);
    const icon = pathname.match(iconRoute);
    if (icon && request.method === "GET") {
      return env.ROOMS.get(env.ROOMS.idFromName(icon[1])).fetch(request);
    }
    const match = pathname.match(route);
    if (!match || (match[1] === "phone" && match[3])) {
      return new Response("Diffs relay", { status: 404 });
    }
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected a WebSocket", { status: 426 });
    }
    if (match[1] === "mac" && !(await isOwner(request, match[2]))) {
      return new Response("Unauthorized", { status: 401 });
    }
    const room = env.ROOMS.get(env.ROOMS.idFromName(match[2]));
    return room.fetch(request);
  },
};

export class Room implements DurableObject {
  private pushWindow = { start: 0, count: 0 };

  constructor(private readonly state: DurableObjectState, private readonly env: Env) {
    // Keep-alive pings are answered without waking the room.
    state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request: Request): Promise<Response> {
    const pathname = new URL(request.url).pathname;
    const icon = pathname.match(iconRoute);
    if (icon && request.method === "GET") return this.projectIconResponse(icon[2]);
    const [, role, hostID, dataID] = pathname.match(route) ?? [];
    const { 0: client, 1: server } = new WebSocketPair();

    if (role === "mac" && !dataID) {
      // A Mac reconnecting replaces its previous control connection.
      for (const old of this.state.getWebSockets("control")) {
        if (old.readyState === WebSocket.OPEN) old.close(1000, "Replaced");
      }
      this.state.acceptWebSocket(server, ["control", `host:${hostID}`]);
      // Phones still waiting, whether for the Mac to come online or on a control
      // connection that died before it picked them up.
      for (const [id, phone] of this.unjoinedPhones()) {
        server.send(JSON.stringify({ type: "connect", id }));
        try { phone.send("connecting"); } catch { /* Left while the Mac connected. */ }
      }
    } else if (role === "mac" && dataID) {
      const [phone] = this.state.getWebSockets(`phone:${dataID}`);
      if (!phone || phone.readyState !== WebSocket.OPEN) return new Response("No phone is waiting", { status: 404 });
      if (this.state.getWebSockets(`data:${dataID}`).length) return new Response("Already joined", { status: 409 });
      this.state.acceptWebSocket(server, [`data:${dataID}`]);
      phone.send("ready");
    } else {
      const id = crypto.randomUUID();
      const notified = this.notifyMac(id);
      if (!notified && this.unjoinedPhones().length >= maxWaitingPhones) {
        return new Response("Too many phones waiting", { status: 503 });
      }
      this.state.acceptWebSocket(server, [`phone:${id}`]);
      if (!notified) server.send("offline");
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  /** A replaced control can still be listed while its close handshake is pending. */
  private notifyMac(id: string): boolean {
    for (const control of this.state.getWebSockets("control")) {
      if (control.readyState !== WebSocket.OPEN) continue;
      try {
        control.send(JSON.stringify({ type: "connect", id }));
        return true;
      } catch {
        // Let the Mac reconnect and pick up waiting phones.
        control.close(1011, "Control connection lost");
      }
    }
    return false;
  }

  /** Phones the Mac hasn't opened a data connection for yet, by ID. */
  private unjoinedPhones(): [string, WebSocket][] {
    return this.state.getWebSockets().flatMap(socket => {
      const id = this.state.getTags(socket).find(tag => tag.startsWith("phone:"))?.slice("phone:".length);
      const isUnjoined = id && socket.readyState === WebSocket.OPEN && this.state.getWebSockets(`data:${id}`).length === 0;
      return isUnjoined ? [[id, socket] as [string, WebSocket]] : [];
    });
  }

  async webSocketMessage(socket: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (this.state.getTags(socket).includes("control")) {
      await this.handleControl(socket, message);
      return;
    }
    const peer = this.peer(socket);
    if (peer && peer.readyState === WebSocket.OPEN) peer.send(message);
  }

  webSocketClose(socket: WebSocket, code: number, reason: string): void {
    this.closePeer(socket, code, reason);
    // Answer the close, so a phone that left stops counting as waiting.
    try { socket.close(sendableCode(code), reason); } catch { /* Already closed. */ }
  }

  webSocketError(socket: WebSocket): void {
    this.closePeer(socket, 1011, "Connection error");
  }

  /** The Mac's control connection only carries push requests. */
  private async handleControl(socket: WebSocket, message: string | ArrayBuffer): Promise<void> {
    let push: unknown;
    try {
      push = JSON.parse(typeof message === "string" ? message : new TextDecoder().decode(message));
    } catch {
      return;
    }
    if (isClearRequest(push) && this.allowPush()) {
      // The badge resets on arrival; content-available wakes the app to empty Notification Center.
      await this.send(socket, push, { aps: { badge: 0, "content-available": 1 }, clear: true });
      return;
    }
    if (!isPushRequest(push) || !this.allowPush()) return;
    // Bind routing to the authenticated control socket. Older live sockets
    // predate the host tag, so updated Macs also supply their identity.
    const hostID = this.state.getTags(socket).find(tag => tag.startsWith("host:"))?.slice(5)
      ?? (typeof push.hostID === "string" && /^[A-Za-z0-9_-]{16,64}$/.test(push.hostID) ? push.hostID : undefined);
    const destination = hostID ? `${hostID}:${push.taskID}` : push.taskID;
    const collapseID = base64url(await crypto.subtle.digest("SHA-256", encoder.encode(destination)));
    let projectIconURL: string | undefined;
    if (hostID && push.projectIcon) {
      try { projectIconURL = await this.storeProjectIcon(push.projectIcon, hostID); }
      catch { console.error("Could not prepare the project notification icon"); }
    }
    const payload = {
      aps: {
        alert: { title: push.title, ...(push.subtitle ? { subtitle: push.subtitle } : {}), body: push.body }, sound: "default", badge: 1, "thread-id": destination,
        ...(projectIconURL ? { "mutable-content": 1 } : {}),
      },
      taskID: push.taskID,
      hostID,
      ...(projectIconURL ? { projectIconURL } : {}),
    };
    // Chat titles can be long. Fit APNs' byte limit by shortening the chat
    // title (the subtitle, or the heading from older Macs), preserving the
    // body and routing and whole code points.
    const alert: { title: string; subtitle?: string } = payload.aps.alert;
    const key = alert.subtitle ? "subtitle" : "title";
    const heading = Array.from(alert[key] ?? "");
    while (encoder.encode(JSON.stringify(payload)).length > 4096 && heading.length) {
      heading.pop();
      alert[key] = heading.join("");
    }
    await this.send(socket, push, payload, collapseID);
  }

  /** Delivers to one phone, telling the Mac when APNs no longer knows its token. */
  private async send(
    socket: WebSocket, device: { token: string; environment: APNsEnvironment }, payload: object, collapseID?: string,
  ): Promise<void> {
    try {
      const result = await deliver(this.env, device.token, device.environment, payload, collapseID);
      if (result === "unregistered" && socket.readyState === WebSocket.OPEN) {
        socket.send(JSON.stringify({ type: "pushUnregistered", token: device.token }));
      }
    } catch (error) {
      console.error("Push failed", error instanceof Error ? error.message : "unknown");
    }
  }

  /** Short-lived, unguessable image URLs keep image bytes out of the APNs payload. */
  private async storeProjectIcon(encoded: string, hostID: string): Promise<string | undefined> {
    let data: Uint8Array;
    try { data = Uint8Array.from(atob(encoded), value => value.charCodeAt(0)); }
    catch { return undefined; }
    const png = [137, 80, 78, 71, 13, 10, 26, 10];
    if (data.length > 65_536 || !png.every((byte, index) => data[index] === byte)) return undefined;
    const icons = await this.state.storage.list<StoredProjectIcon>({ prefix: "icon:" });
    const live = [...icons].filter(([, icon]) => icon.expiresAt > Date.now()).sort((a, b) => a[1].expiresAt - b[1].expiresAt);
    const remove = [...icons].filter(([, icon]) => icon.expiresAt <= Date.now()).map(([key]) => key);
    // Bound storage even if a host generates many notifications in a burst.
    remove.push(...live.slice(0, Math.max(0, live.length - 63)).map(([key]) => key));
    if (remove.length) await this.state.storage.delete(remove);
    const id = crypto.randomUUID();
    const expiresAt = Date.now() + iconLifetime;
    await this.state.storage.put(`icon:${id}`, { data, expiresAt } satisfies StoredProjectIcon);
    if (await this.state.storage.getAlarm() === null) await this.state.storage.setAlarm(expiresAt);
    return `https://atrium-relay.lynksphere.com/v1/icon/${hostID}/${id}`;
  }

  private async projectIconResponse(id: string): Promise<Response> {
    const icon = await this.state.storage.get<StoredProjectIcon>(`icon:${id}`);
    if (!icon || icon.expiresAt <= Date.now()) {
      if (icon) await this.state.storage.delete(`icon:${id}`);
      return new Response("Not found", { status: 404 });
    }
    return new Response(icon.data, { headers: {
      "Content-Type": "image/png", "Cache-Control": "private, max-age=300", "X-Content-Type-Options": "nosniff",
    } });
  }

  async alarm(): Promise<void> {
    const icons = await this.state.storage.list<StoredProjectIcon>({ prefix: "icon:" });
    const expired = [...icons].filter(([, icon]) => icon.expiresAt <= Date.now()).map(([key]) => key);
    if (expired.length) await this.state.storage.delete(expired);
    const live = [...icons.values()].filter(icon => icon.expiresAt > Date.now());
    if (live.length) await this.state.storage.setAlarm(Math.min(...live.map(icon => icon.expiresAt)));
  }

  private allowPush(): boolean {
    const now = Date.now();
    if (now - this.pushWindow.start > 3_600_000) this.pushWindow = { start: now, count: 0 };
    this.pushWindow.count += 1;
    return this.pushWindow.count <= maxPushesPerHour;
  }

  /** A phone's data connection, or a data connection's phone. */
  private peer(socket: WebSocket): WebSocket | undefined {
    for (const tag of this.state.getTags(socket)) {
      const [kind, id] = tag.split(":");
      if (kind === "phone") return this.state.getWebSockets(`data:${id}`)[0];
      if (kind === "data") return this.state.getWebSockets(`phone:${id}`)[0];
    }
    return undefined;
  }

  private closePeer(socket: WebSocket, code: number, reason: string): void {
    const peer = this.peer(socket);
    if (peer && peer.readyState === WebSocket.OPEN) {
      peer.close(sendableCode(code), reason);
    }
  }
}
