import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, randomBytes } from "node:crypto";
import worker, { PushSubscription } from "../src/index.ts";

const identity = bytes => {
  const secret = randomBytes(32);
  const key = createHash("sha256").update(secret).digest().subarray(0, bytes).toString("base64url");
  return { key, secret: secret.toString("base64url") };
};
const host = identity(32);
const device = identity(16);
const token = "01".repeat(32);
const subscription = { environment: "sandbox", token };
const message = { taskID: "thread-id", title: "Project", subtitle: "Thread", body: "Done" };

function fixture(t) {
  const rooms = new Map();
  const calls = [];
  // Exercise JWT signing with a disposable key, but never contact Apple.
  const env = {
    APNS_TOPIC: "test.topic",
    APNS_TEAM_ID: "test-team",
    APNS_KEY_ID: "test-key",
    APNS_PRIVATE_KEY: generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ type: "pkcs8", format: "pem" }),
    REQUESTS: { limit: async () => ({ success: true }) },
    SUBSCRIPTIONS: {
      idFromName: key => key,
      get: key => ({
        fetch(url, options) {
          assert.equal(new Headers(options.headers).get("authorization"), null);
          if (!rooms.has(key)) {
            const state = new Map();
            state.put = state.set;
            state.deleteAll = state.clear;
            state.setAlarm = () => {};
            rooms.set(key, new PushSubscription({ storage: state }, env));
          }
          return rooms.get(key).fetch(new Request(url, options));
        },
      }),
    },
  };
  const apns = t.mock.method(globalThis, "fetch", async (url, options) => {
    calls.push({ url, headers: options.headers, payload: JSON.parse(options.body) });
    return new Response(null, { status: 200 });
  });
  async function send(action, owner, fields = {}, recipient = device.key) {
    const body = JSON.stringify({ hostID: "host-id", ...fields });
    const request = new Request("https://push.example/v1/" + host.key + "/" + recipient + "/" + action, {
      method: "POST", body, headers: {
        "content-length": String(Buffer.byteLength(body)), authorization: "Bearer " + owner.secret,
      },
    });
    return (await worker.fetch(request, env)).status;
  }
  return { calls, apns, send, env };
}

test("each endpoint needs the right capability and a matching subscription", async t => {
  const { send, calls, env } = fixture(t);
  assert.equal(await send("subscribe", host, subscription), 401);
  assert.equal(await send("subscribe", device, { ...subscription, token: "invalid" }), 400);
  assert.equal(await send("alert", host, message), 404);
  assert.equal(await send("subscribe", device, subscription), 204);
  assert.equal(await send("alert", device, message), 401);
  assert.equal(await send("alert", host, message, identity(16).key), 404);
  assert.equal(await send("alert", host, { ...message, hostID: "wrong-host" }), 404);
  assert.equal(await send("unsubscribe", host), 401);
  assert.equal(await send("unsubscribe", device), 204);
  assert.equal(await send("clear", host), 404);
  assert.equal((await worker.fetch(new Request("https://push.example/v1/mac/test"), env)).status, 404);
  env.REQUESTS.limit = async () => ({ success: false });
  assert.equal(await send("subscribe", device, subscription), 429);
  assert.equal(calls.length, 0);
});

test("dispatches APNs alerts and clears, routing taps and replacing rotated tokens", async t => {
  const { send, calls } = fixture(t);
  assert.equal(await send("subscribe", device, subscription), 204);
  assert.equal(await send("alert", host, { ...message, body: "⌘".repeat(2400) }), 204);
  assert.equal(calls[0].url, "https://api.sandbox.push.apple.com/3/device/" + token);
  assert.equal(calls[0].headers["apns-topic"], "test.topic");
  assert.match(calls[0].headers.authorization, /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
  assert.equal(calls[0].payload.hostID, "host-id");
  assert.equal(calls[0].payload.taskID, message.taskID);
  assert.ok(Buffer.byteLength(JSON.stringify(calls[0].payload)) <= 4096);
  const next = "ab".repeat(32);
  assert.equal(await send("subscribe", device, { token: next, environment: "production" }), 204);
  assert.equal(await send("clear", host), 204);
  assert.equal(calls[1].url, "https://api.push.apple.com/3/device/" + next);
  assert.equal(calls[1].payload.aps.badge, 0);
  assert.equal(calls[1].payload.clear, true);
});

test("retire invalidated APNs subscriptions", async t => {
  const { send, apns } = fixture(t);
  apns.mock.mockImplementation(async () => Response.json({ reason: "Unregistered" }, { status: 410 }));
  await send("subscribe", device, subscription);
  assert.equal(await send("alert", host, message), 410);
  assert.equal(await send("alert", host, message), 404);
});
