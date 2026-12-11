import { test } from "node:test";
import assert from "node:assert/strict";
import { createTalkTranslateServer } from "../app.js";
import { createMemoryRedis } from "./memory_redis.js";

async function startServer(options = {}) {
  const redis = createMemoryRedis();
  const handle = createTalkTranslateServer({
    redis,
    pub: redis.duplicate(),
    jwtSecret: "test-secret",
    instanceId: "http-test",
    ...options,
  });
  await new Promise((resolve) =>
    handle.server.listen(0, "127.0.0.1", resolve),
  );
  const { port } = handle.server.address();
  return {
    baseUrl: `http://127.0.0.1:${port}`,
    close: () => handle.close(),
  };
}

test("健康檢查帶 request id 與限流標頭", async () => {
  const srv = await startServer();
  try {
    const res = await fetch(`${srv.baseUrl}/api/health`, {
      headers: { "x-request-id": "req-abc-123" },
    });
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("x-request-id"), "req-abc-123");
    assert.equal(res.headers.get("ratelimit-limit"), "300");

    const generated = await fetch(`${srv.baseUrl}/api/health`);
    const id = generated.headers.get("x-request-id");
    assert.ok(id && id.length > 0);
    assert.notEqual(id, "req-abc-123");
  } finally {
    await srv.close();
  }
});

test("API 超過上限回 429 並附 Retry-After", async () => {
  const srv = await startServer({ apiRateLimit: 2, authRateLimit: 100 });
  try {
    assert.equal((await fetch(`${srv.baseUrl}/api/health`)).status, 200);
    assert.equal((await fetch(`${srv.baseUrl}/api/health`)).status, 200);

    const blocked = await fetch(`${srv.baseUrl}/api/health`);
    assert.equal(blocked.status, 429);
    assert.ok(Number(blocked.headers.get("retry-after")) >= 1);
    const body = await blocked.json();
    assert.equal(body.ok, false);
  } finally {
    await srv.close();
  }
});

test("認證端點使用更嚴格的獨立限流", async () => {
  const srv = await startServer({ apiRateLimit: 100, authRateLimit: 1 });
  try {
    const first = await fetch(`${srv.baseUrl}/api/login`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({}),
    });
    assert.equal(first.status, 200);

    const second = await fetch(`${srv.baseUrl}/api/login`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({}),
    });
    assert.equal(second.status, 429);
  } finally {
    await srv.close();
  }
});
