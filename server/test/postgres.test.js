/**
 * PostgreSQL 持久化测试 — 使用 pg-mem 在内存中执行真实 SQL。
 */
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { newDb } from "pg-mem";
import { WebSocket } from "ws";
import { createTalkTranslateServer } from "../app.js";
import { createMemoryRedis } from "./memory_redis.js";

let baseUrl;
let wsUrl;
let handle;
let pool;
let userSeq = 0;

const nextPhone = () => `+86137${String(Date.now()).slice(-6)}${userSeq++}`;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

before(async () => {
  const redis = createMemoryRedis();

  const db = newDb();
  const migration = readFileSync(
    new URL("../migrations/001_init.sql", import.meta.url),
    "utf8",
  );
  db.public.none(migration);
  const { Pool } = db.adapters.createPg();
  pool = new Pool();

  handle = createTalkTranslateServer({
    redis,
    pub: redis.duplicate(),
    jwtSecret: "pg-test-secret",
    pool,
    instanceId: "pg-test",
    exposeResetCode: true,
    turnSecret: "turn-secret",
    turnUrls: "turn:turn.example.com:3478",
  });
  await new Promise((resolve) => handle.server.listen(0, "127.0.0.1", resolve));
  const { port } = handle.server.address();
  baseUrl = `http://127.0.0.1:${port}`;
  wsUrl = `ws://127.0.0.1:${port}`;
});

after(async () => {
  await handle.close();
  await pool.end();
});

async function registerUser(phone, password = "secret123") {
  const resp = await fetch(`${baseUrl}/api/register`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: phone, phone, password }),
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
  await client.next((m) => m.type === "auth_ok");
  client.send({ type: "register", phone });
  await client.next((m) => m.type === "registered");
  return client;
}

test("用户写入 PostgreSQL，密码以哈希保存且可登录", async () => {
  const phone = nextPhone();
  await registerUser(phone, "secret123");

  const { rows } = await pool.query(
    "SELECT id, username, phone, password_hash FROM users WHERE phone = $1",
    [phone],
  );
  assert.equal(rows.length, 1);
  assert.equal(rows[0].phone, phone);
  assert.notEqual(rows[0].password_hash, "secret123");
  assert.ok(rows[0].password_hash.startsWith("$2"));

  const login = await fetch(`${baseUrl}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone, password: "secret123" }),
  });
  const data = await login.json();
  assert.equal(data.ok, true);
  assert.ok(data.token);
});

test("呼叫生命周期写入 calls 表", async (t) => {
  const phoneA = nextPhone();
  const phoneB = nextPhone();
  const tokenA = await registerUser(phoneA);
  const tokenB = await registerUser(phoneB);
  const a = await loginWs(phoneA, tokenA);
  const b = await loginWs(phoneB, tokenB);
  t.after(() => { a.close(); b.close(); });

  a.send({ type: "call", to: phoneB });
  const incoming = await b.next((m) => m.type === "incoming");
  await a.next((m) => m.type === "calling");

  b.send({ type: "accept", callId: incoming.callId });
  await a.next((m) => m.type === "accepted");

  a.send({ type: "hangup", callId: incoming.callId });
  await b.next((m) => m.type === "hangup");

  const { rows } = await pool.query(
    "SELECT * FROM calls WHERE call_id = $1",
    [incoming.callId],
  );
  assert.equal(rows.length, 1);
  assert.equal(rows[0].caller_phone, phoneA);
  assert.equal(rows[0].callee_phone, phoneB);
  assert.equal(rows[0].state, "ended");
  assert.ok(rows[0].accepted_at);
  assert.ok(rows[0].ended_at);
  assert.equal(rows[0].end_reason, "hangup");
});

test("ICE 指标写入 ice_metrics 表", async () => {
  const phone = nextPhone();
  const token = await registerUser(phone);

  const resp = await fetch(`${baseUrl}/api/ice-metrics`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${token}`,
    },
    body: JSON.stringify({
      callId: "pg-call-1",
      connected: true,
      relayUsed: true,
      host: 1,
      srflx: 2,
      relay: 3,
      durationSec: 45,
      state: "idle",
    }),
  });
  assert.equal(resp.status, 200);

  const { rows } = await pool.query(
    "SELECT * FROM ice_metrics WHERE call_id = $1",
    ["pg-call-1"],
  );
  assert.equal(rows.length, 1);
  assert.equal(rows[0].relay_used, true);
  assert.equal(rows[0].duration_sec, 45);
  assert.equal(rows[0].relay_candidates, 3);
});

test("密码重置更新 PostgreSQL 中的密码哈希", async () => {
  const phone = nextPhone();
  await registerUser(phone, "oldpass123");

  const forgot = await fetch(`${baseUrl}/api/forgot-password`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone }),
  });
  const forgotData = await forgot.json();
  assert.equal(forgotData.ok, true);
  assert.ok(forgotData.code, "测试模式应返回重置码");

  const before = await pool.query(
    "SELECT password_hash FROM users WHERE phone = $1",
    [phone],
  );

  const reset = await fetch(`${baseUrl}/api/reset-password`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      phone,
      code: forgotData.code,
      newPassword: "newpass456",
    }),
  });
  const resetData = await reset.json();
  assert.equal(resetData.ok, true);

  const after = await pool.query(
    "SELECT password_hash FROM users WHERE phone = $1",
    [phone],
  );
  assert.notEqual(after.rows[0].password_hash, before.rows[0].password_hash);

  const login = await fetch(`${baseUrl}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone, password: "newpass456" }),
  });
  assert.equal((await login.json()).ok, true);
});

test("注册与登录写入 audit_logs", async () => {
  const phone = nextPhone();
  await registerUser(phone);
  await fetch(`${baseUrl}/api/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone, password: "secret123" }),
  });

  await sleep(50);
  const { rows } = await pool.query(
    "SELECT action FROM audit_logs WHERE phone = $1 ORDER BY id",
    [phone],
  );
  const actions = rows.map((row) => row.action);
  assert.ok(actions.includes("register"));
  assert.ok(actions.includes("login"));
});
