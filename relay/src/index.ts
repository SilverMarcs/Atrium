import { deliver, type APNsEnv, type APNsEnvironment } from "./apns.ts";

interface Env extends APNsEnv {
  SUBSCRIPTIONS: DurableObjectNamespace;
  REQUESTS: RateLimit;
}

interface Subscription {
  token: string;
  environment: APNsEnvironment;
  hostID: string;
  expires: number;
}

const route = /^\/v1\/([\w-]{43})\/([\w-]{22})\/(subscribe|unsubscribe|alert|clear)$/;
const encoder = new TextEncoder();
const lifetime = 31 * 86_400_000;

function base64url(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

// A phone can change only its subscription. A Mac can deliver to it, but
// cannot read or change its APNs token. Neither side sends a T3 credential.
async function authorized(request: Request, expected: string) {
  const secret = /^Bearer ([\w-]{43})$/.exec(request.headers.get("Authorization") ?? "")?.[1];
  if (!secret) return false;
  const raw = atob(secret.replaceAll("-", "+").replaceAll("_", "/") + "=");
  const hash = await crypto.subtle.digest("SHA-256", Uint8Array.from(raw, c => c.charCodeAt(0)));
  return base64url(new Uint8Array(hash).slice(0, expected.length === 22 ? 16 : 32)) === expected;
}

function status(code: number) { return new Response(null, { status: code }); }

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const match = route.exec(new URL(request.url).pathname);
    if (!match || request.method !== "POST") return status(404);
    // Cap subscription creation before allocating any Durable Object.
    const key = request.headers.get("CF-Connecting-IP") ?? "unknown";
    if (!(await env.REQUESTS.limit({ key })).success) return status(429);
    const [, host, device, action] = match;
    const owner = action === "subscribe" || action === "unsubscribe" ? device : host;
    if (!await authorized(request, owner)) return status(401);
    const length = Number(request.headers.get("Content-Length") ?? -1);
    if (length < 0 || length > 16_384) return status(413);
    const id = env.SUBSCRIPTIONS.idFromName(host + ":" + device);
    // Keep secrets out of storage and internal requests.
    return env.SUBSCRIPTIONS.get(id).fetch("https://push.internal/" + action, {
      method: "POST", body: await request.arrayBuffer(),
    });
  },
};

function field(value: unknown, max: number): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= max;
}

// Keep complete Unicode scalars, including when JSON escapes take several bytes.
function fit(text: string, bytes: number): string {
  let result = "";
  for (const char of text) {
    bytes -= encoder.encode(JSON.stringify(char)).byteLength - 2;
    if (bytes < 0) break;
    result += char;
  }
  return result;
}

export class PushSubscription implements DurableObject {
  private readonly storage: DurableObjectStorage;
  private readonly env: Env;

  constructor(state: DurableObjectState, env: Env) {
    this.storage = state.storage;
    this.env = env;
  }

  async fetch(request: Request): Promise<Response> {
    const action = new URL(request.url).pathname;
    const data = await request.json<Record<string, unknown>>().catch(() => null);
    if (!data || !field(data.hostID, 160)) return status(400);
    const hostID = data.hostID;
    if (action === "/subscribe") {
      const { token, environment } = data;
      if (!field(token, 256) || !/^(?:[0-9a-f]{2}){16,128}$/.test(token)
          || (environment !== "sandbox" && environment !== "production")) return status(400);
      const expires = Date.now() + lifetime;
      await this.storage.put("subscription", { token, environment, hostID, expires } satisfies Subscription);
      await this.storage.setAlarm(expires);
      return status(204);
    }
    const sub = await this.storage.get<Subscription>("subscription");
    if (!sub || sub.hostID !== hostID || sub.expires <= Date.now()) return status(404);
    if (action === "/unsubscribe") {
      await this.storage.deleteAll();
      return status(204);
    }
    let payload: object;
    let collapseID: string | undefined;
    if (action === "/clear") {
      payload = { aps: { badge: 0, "content-available": 1 }, clear: true, hostID };
    } else if (action === "/alert") {
      const { title, subtitle, body, taskID } = data;
      if (!field(title, 2048) || !field(subtitle, 2048) || !field(body, 4096) || !field(taskID, 256)) return status(400);
      const digest = await crypto.subtle.digest("SHA-256", encoder.encode(JSON.stringify([hostID, taskID])));
      collapseID = base64url(new Uint8Array(digest));
      payload = {
        aps: {
          alert: { title: fit(title, 384), subtitle: fit(subtitle, 640), body: fit(body, 2048) },
          sound: "default", badge: 1, "thread-id": collapseID,
        },
        hostID, taskID,
      };
      if (encoder.encode(JSON.stringify(payload)).length > 4096) return status(413);
    } else return status(404);

    const hour = Math.floor(Date.now() / 3_600_000);
    const bucket = await this.storage.get<{ hour: number; count: number }>("rate");
    const count = bucket?.hour === hour ? bucket.count + 1 : 1;
    if (count > 300) return status(429);
    await this.storage.put("rate", { hour, count });
    const result = await deliver(this.env, sub.token, sub.environment, payload, collapseID);
    if (result === "unregistered") {
      // A subscription can be replaced while APNs is processing the request.
      if ((await this.storage.get<Subscription>("subscription"))?.token === sub.token) {
        await this.storage.deleteAll();
      }
      return status(410);
    }
    return status(result === "sent" ? 204 : 502);
  }

  async alarm() {
    const current = await this.storage.get<Subscription>("subscription");
    if (!current || current.expires <= Date.now()) await this.storage.deleteAll();
    else await this.storage.setAlarm(current.expires);
  }
}
