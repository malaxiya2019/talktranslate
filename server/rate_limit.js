/**
 * 固定窗口限流器（單實例記憶體版）。
 *
 * 多實例部署時每個節點各自計數；若之後需要全局限流，
 * 可把 consume() 換成 Redis INCR + PEXPIRE，介面保持不變。
 */

export function createRateLimiter({
  limit,
  windowMs,
  now = Date.now,
  maxKeys = 10000,
} = {}) {
  if (!Number.isFinite(limit) || limit <= 0) {
    throw new Error("createRateLimiter: limit 必須是正數");
  }
  if (!Number.isFinite(windowMs) || windowMs <= 0) {
    throw new Error("createRateLimiter: windowMs 必須是正數");
  }

  const buckets = new Map();

  function prune(t) {
    if (buckets.size <= maxKeys) return;
    for (const [key, bucket] of buckets) {
      if (bucket.resetAt <= t) buckets.delete(key);
    }
  }

  return {
    consume(key) {
      const t = now();
      let bucket = buckets.get(key);
      if (!bucket || bucket.resetAt <= t) {
        bucket = { count: 0, resetAt: t + windowMs };
        buckets.set(key, bucket);
      }

      if (bucket.count >= limit) {
        return {
          allowed: false,
          remaining: 0,
          resetAt: bucket.resetAt,
          retryAfterSec: Math.max(1, Math.ceil((bucket.resetAt - t) / 1000)),
        };
      }

      bucket.count += 1;
      prune(t);
      return {
        allowed: true,
        remaining: limit - bucket.count,
        resetAt: bucket.resetAt,
        retryAfterSec: 0,
      };
    },

    reset(key) {
      if (key === undefined) buckets.clear();
      else buckets.delete(key);
    },

    get size() {
      return buckets.size;
    },
  };
}

/**
 * Express 中介層。key 默認用 req.ip；反向代理部署時需 app.set('trust proxy', ...)。
 */
export function rateLimitMiddleware({
  limit,
  windowMs,
  keyGenerator = (req) => req.ip || req.socket?.remoteAddress || "unknown",
  message = "请求过于频繁，请稍后再试",
} = {}) {
  const limiter = createRateLimiter({ limit, windowMs });

  return function rateLimit(req, res, next) {
    const result = limiter.consume(keyGenerator(req));
    res.setHeader("RateLimit-Limit", String(limit));
    res.setHeader("RateLimit-Remaining", String(result.remaining));
    res.setHeader(
      "RateLimit-Reset",
      String(Math.max(0, Math.ceil((result.resetAt - Date.now()) / 1000))),
    );

    if (!result.allowed) {
      res.setHeader("Retry-After", String(result.retryAfterSec));
      return res.status(429).json({ ok: false, message });
    }

    next();
  };
}
