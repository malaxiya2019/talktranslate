/**
 * 双端信令集成测试 — 两个 WebSocket 客户端模拟主叫/被叫
 *
 * 覆盖：认证门禁、身份绑定、完整呼叫序列、SDP/ICE 路由、
 *       拒接/挂断路由、离线呼叫、验证码不回传。
 */
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { WebSocket } from "ws";
import { createTalkTranslateServer } from "../app.js";
import { createMemoryRedis } from "./memory_redis.js";

let baseUrl;
let wsUrl;
let handle;
let userSeq = 0;

const nextPhone = () =>
  `+86138${String(Date.now()).slice(-6)}${String(userSeq++).padStart(3, "0")}`;

before(async () => {
  const redis = createMemoryRedis();
  handle = createTalkTranslateServer({
    redis,
    pub: redis.duplicate(),
    jwtSecret: "test-secret",
    instanceId: "test-instance",
    exposeResetCode: false,
    callTimeoutMs: 5000,
    turnSecret: "turn-test-secret",
    turnUrls: [
      "turn:turn.example.com:3478?transport=udp",
      "turn:turn.example.com:3478?transport=tcp",
    ],
    turnTtlSeconds: 3600,
  });
  await new Promise((resolve) => handle.server.listen(0, "127.0.0.1", resolve));
  const { port } = handle.server.address();
  baseUrl = `http://127.0.0.1:${port}`;
  wsUrl = `ws://127.0.0.1:${port}`;
});

after(async () => {
  await handle.close();
});

async function registerUser(phone) {
  const resp = await fetch(`${baseUrl}/api/register`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: phone, phone, password: "secret123" }),
  });
  const data = await resp.json();
  assert.equal(data.ok, true, `注册失败: ${JSON.stringify(data)}`);
  return data.token;
}

function openClient() {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl);
    const queue = [];
    const waiters = [];

    ws.on("message", (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw.toString());
      } catch {
        return;
      }
      const idx = waiters.findIndex((w) => w.predicate(msg));
      if (idx >= 0) {
        const [waiter] = waiters.splice(idx, 1);
        clearTimeout(waiter.timer);
        waiter.resolve(msg);
      } else {
        queue.push(msg);
      }
    });

    ws.once("error", reject);
    ws.once("open", () => {
      resolve({
        ws,
        send: (obj) => ws.send(JSON.stringify(obj)),
        next: (predicate = () => true, timeoutMs = 2000) => {
          const existing = queue.findIndex(predicate);
          if (existing >= 0) {
            const [msg] = queue.splice(existing, 1);
            return Promise.resolve(msg);
          }
          return new Promise((res, rej) => {
            const waiter = { predicate, resolve: res, timer: null };
            waiter.timer = setTimeout(() => {
              const i = waiters.indexOf(waiter);
              if (i >= 0) waiters.splice(i, 1);
              rej(new Error(`等待消息超时; 已排队: ${JSON.stringify(queue)}`));
            }, timeoutMs);
            waiters.push(waiter);
          });
        },
        close: () => ws.close(),
      });
    });
  });
}

async function loginWs(phone, token) {
  const client = await openClient();
  client.send({ type: "auth", token });
  const authOk = await client.next((m) => m.type === "auth_ok");
  assert.equal(authOk.user.phone, phone);
  client.send({ type: "register", phone });
  await client.next((m) => m.type === "registered");
  return client;
}

test("完整呼叫序列：call → accept → offer/answer/ice → hangup", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const tokenA = await registerUser(phoneA);
  const tokenB = await registerUser(phoneB);
  const a = await loginWs(phoneA, tokenA);
  const b = await loginWs(phoneB, tokenB);
  t.after(() => { a.close(); b.close(); });

  // 主叫发起
  a.send({ type: "call", to: phoneB });
  const incoming = await b.next((m) => m.type === "incoming");
  const calling = await a.next((m) => m.type === "calling");
  assert.equal(incoming.from, phoneA);
  assert.equal(incoming.callId, calling.callId);
  const callId = incoming.callId;

  // 被叫接听 → 主叫收到 accepted
  b.send({ type: "accept", callId });
  const accepted = await a.next((m) => m.type === "accepted");
  assert.equal(accepted.callId, callId);
  assert.equal(accepted.from, phoneB);

  // 被叫发送 Offer（故意不带 to，服务端应按呼叫关系推导接收方）
  b.send({ type: "offer", callId, sdp: "v=0 offer" });
  const offer = await a.next((m) => m.type === "offer");
  assert.equal(offer.sdp, "v=0 offer");
  assert.equal(offer.from, phoneB);

  // 主叫回 Answer
  a.send({ type: "answer", callId, sdp: "v=0 answer" });
  const answer = await b.next((m) => m.type === "answer");
  assert.equal(answer.sdp, "v=0 answer");
  assert.equal(answer.from, phoneA);

  // ICE 双向
  a.send({ type: "ice", callId, candidate: { candidate: "candidate:1 1 UDP" } });
  const iceForB = await b.next((m) => m.type === "ice");
  assert.equal(iceForB.from, phoneA);
  b.send({ type: "ice", callId, candidate: { candidate: "candidate:2 1 UDP" } });
  const iceForA = await a.next((m) => m.type === "ice");
  assert.equal(iceForA.from, phoneB);

  // 字幕
  a.send({ type: "subtitle", callId, text: "你好", translated: "Hello" });
  const subtitle = await b.next((m) => m.type === "subtitle");
  assert.equal(subtitle.text, "你好");
  assert.equal(subtitle.from, phoneA);

  // 挂断 → 对端收到
  a.send({ type: "hangup", callId });
  const hangup = await b.next((m) => m.type === "hangup");
  assert.equal(hangup.callId, callId);
});

test("未认证不能 register，且手机号必须与 JWT 身份一致", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const tokenA = await registerUser(phoneA);
  const c = await openClient();
  t.after(() => c.close());

  c.send({ type: "register", phone: phoneA });
  const notAuthed = await c.next((m) => m.type === "error");
  assert.match(notAuthed.message, /auth/);

  c.send({ type: "auth", token: tokenA });
  await c.next((m) => m.type === "auth_ok");

  c.send({ type: "register", phone: phoneB });
  const mismatch = await c.next((m) => m.type === "error");
  assert.match(mismatch.message, /不一致/);
});

test("呼叫离线用户返回 call_failed", async (t) => {
  const phoneA = nextPhone();
  const tokenA = await registerUser(phoneA);
  const a = await loginWs(phoneA, tokenA);
  t.after(() => a.close());

  a.send({ type: "call", to: nextPhone() });
  const failed = await a.next((m) => m.type === "call_failed");
  assert.equal(failed.reason, "offline");
});

test("拒接通知主叫，而非被叫", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const tokenA = await registerUser(phoneA);
  const tokenB = await registerUser(phoneB);
  const a = await loginWs(phoneA, tokenA);
  const b = await loginWs(phoneB, tokenB);
  t.after(() => { a.close(); b.close(); });

  a.send({ type: "call", to: phoneB });
  const incoming = await b.next((m) => m.type === "incoming");
  b.send({ type: "reject", callId: incoming.callId });

  const rejected = await a.next((m) => m.type === "rejected");
  assert.equal(rejected.callId, incoming.callId);
  assert.equal(rejected.from, phoneB);
});

test("主叫无权替被叫 accept", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const tokenA = await registerUser(phoneA);
  const tokenB = await registerUser(phoneB);
  const a = await loginWs(phoneA, tokenA);
  const b = await loginWs(phoneB, tokenB);
  t.after(() => { a.close(); b.close(); });

  a.send({ type: "call", to: phoneB });
  const incoming = await b.next((m) => m.type === "incoming");
  a.send({ type: "accept", callId: incoming.callId });

  const err = await a.next((m) => m.type === "error");
  assert.match(err.message, /无权接听/);
});

test("非呼叫参与者不能发送 offer", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const phoneC = nextPhone();
  const tokenA = await registerUser(phoneA);
  const tokenB = await registerUser(phoneB);
  const tokenC = await registerUser(phoneC);
  const a = await loginWs(phoneA, tokenA);
  const b = await loginWs(phoneB, tokenB);
  const c = await loginWs(phoneC, tokenC);
  t.after(() => { a.close(); b.close(); c.close(); });

  a.send({ type: "call", to: phoneB });
  const incoming = await b.next((m) => m.type === "incoming");
  b.send({ type: "accept", callId: incoming.callId });
  await a.next((m) => m.type === "accepted");

  c.send({ type: "offer", callId: incoming.callId, sdp: "v=0 forged" });
  const err = await c.next((m) => m.type === "error");
  assert.match(err.message, /无权操作/);
});

test("TURN 短期凭证：需认证且 HMAC 签名正确", async () => {
  const phone = nextPhone();
  const token = await registerUser(phone);

  const unauth = await fetch(`${baseUrl}/api/turn-credentials`);
  assert.equal(unauth.status, 401);

  const resp = await fetch(`${baseUrl}/api/turn-credentials`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  const data = await resp.json();
  assert.equal(data.ok, true);
  assert.equal(data.turn, true);
  assert.equal(data.ttl, 3600);
  assert.match(data.username, /^\d+:/);

  const expected = createHmac("sha1", "turn-test-secret")
    .update(data.username)
    .digest("base64");
  assert.equal(data.credential, expected);

  const turnServer = data.iceServers.find((server) => {
    const urls = Array.isArray(server.urls) ? server.urls : [server.urls];
    return urls.some((url) => url.startsWith("turn:"));
  });
  assert.ok(turnServer, "应下发 TURN 服务器");
  assert.equal(turnServer.username, data.username);
  assert.equal(turnServer.credential, data.credential);

  const stunServer = data.iceServers.find((server) => {
    const urls = Array.isArray(server.urls) ? server.urls : [server.urls];
    return urls.some((url) => url.startsWith("stun:"));
  });
  assert.ok(stunServer, "应同时下发 STUN");
});

test("ICE 指标上报与聚合", async () => {
  const phone = nextPhone();
  const token = await registerUser(phone);
  const authHeaders = {
    Authorization: `Bearer ${token}`,
    "Content-Type": "application/json",
  };

  const unauth = await fetch(`${baseUrl}/api/ice-metrics`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: "{}",
  });
  assert.equal(unauth.status, 401);

  const beforeResp = await fetch(`${baseUrl}/api/ice-summary`, {
    headers: authHeaders,
  });
  const before = (await beforeResp.json()).summary;

  const post = (body) =>
    fetch(`${baseUrl}/api/ice-metrics`, {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify(body),
    });

  const relayResp = await post({
    callId: "c-relay",
    connected: true,
    relayUsed: true,
    host: 2,
    srflx: 1,
    relay: 2,
    durationSec: 60,
    state: "idle",
  });
  assert.equal(relayResp.status, 200);

  const failResp = await post({
    callId: "c-fail",
    connected: false,
    relayUsed: false,
    host: 1,
    srflx: 0,
    relay: 0,
    durationSec: 0,
    state: "failed",
  });
  assert.equal(failResp.status, 200);

  const afterResp = await fetch(`${baseUrl}/api/ice-summary`, {
    headers: authHeaders,
  });
  const after = await afterResp.json();

  assert.equal(after.summary.calls, before.calls + 2);
  assert.equal(after.summary.connected, before.connected + 1);
  assert.equal(after.summary.relayUsed, before.relayUsed + 1);
  assert.equal(after.summary.hostCandidates, before.hostCandidates + 3);
  assert.equal(after.summary.relayCandidates, before.relayCandidates + 2);
  assert.equal(after.recent[0].callId, "c-fail");
  assert.equal(after.recent[1].callId, "c-relay");

  const expectedRate =
    Math.round((after.summary.connected / after.summary.calls) * 1000) / 10;
  assert.equal(after.summary.connectRatePct, expectedRate);
});

test("forgot-password 默认不回传验证码", async () => {
  const phone = nextPhone();
  await registerUser(phone);

  const resp = await fetch(`${baseUrl}/api/forgot-password`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone }),
  });
  const data = await resp.json();
  assert.equal(data.ok, true);
  assert.equal(data.code, undefined);
});
