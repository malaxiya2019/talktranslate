import { test } from "node:test";
import assert from "node:assert/strict";
import { createRateLimiter } from "../rate_limit.js";

test("達到上限後阻擋，並給出重試秒數", () => {
  let now = 1000;
  const limiter = createRateLimiter({
    limit: 3,
    windowMs: 1000,
    now: () => now,
  });

  assert.equal(limiter.consume("ip-a").allowed, true);
  assert.equal(limiter.consume("ip-a").allowed, true);
  assert.equal(limiter.consume("ip-a").allowed, true);

  const blocked = limiter.consume("ip-a");
  assert.equal(blocked.allowed, false);
  assert.equal(blocked.remaining, 0);
  assert.ok(blocked.retryAfterSec >= 1);
});

test("不同 key 互不影響", () => {
  const limiter = createRateLimiter({ limit: 1, windowMs: 1000 });
  assert.equal(limiter.consume("a").allowed, true);
  assert.equal(limiter.consume("a").allowed, false);
  assert.equal(limiter.consume("b").allowed, true);
});

test("窗口過後自動重置", () => {
  let now = 0;
  const limiter = createRateLimiter({
    limit: 1,
    windowMs: 1000,
    now: () => now,
  });

  assert.equal(limiter.consume("k").allowed, true);
  assert.equal(limiter.consume("k").allowed, false);

  now += 1001;
  assert.equal(limiter.consume("k").allowed, true);
});

test("reset 可清空單一 key 或全部", () => {
  const limiter = createRateLimiter({ limit: 1, windowMs: 1000 });
  limiter.consume("a");
  limiter.consume("b");
  assert.equal(limiter.size, 2);

  limiter.reset("a");
  assert.equal(limiter.consume("a").allowed, true);
  assert.equal(limiter.consume("b").allowed, false);

  limiter.reset();
  assert.equal(limiter.size, 0);
});
