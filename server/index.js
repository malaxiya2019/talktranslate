/**
 * TalkTranslate v2 信令服务器 — 启动入口
 *
 * 仅负责连接 Redis 与监听端口；协议逻辑在 app.js。
 */
import { createClient } from "redis";
import { createTalkTranslateServer } from "./app.js";
import { createPoolFromEnv, migrate } from "./db.js";
import { createSmsProvider } from "./sms.js";
import { errorFields, log } from "./logger.js";

const PORT = process.env.PORT || 3459;
const INSTANCE_ID = process.env.INSTANCE_ID || `node_${Date.now()}_${Math.random().toString(36).slice(2, 6)}`;
const DEFAULT_JWT_SECRET = "talktranslate_dev_secret_2026";
const JWT_SECRET = process.env.JWT_SECRET || DEFAULT_JWT_SECRET;

if (process.env.NODE_ENV === "production" && JWT_SECRET === DEFAULT_JWT_SECRET) {
  log.error("startup_rejected", { reason: "default_jwt_secret" });
  process.exit(1);
}

// 默认不泄露重置验证码；本地联调可设置 EXPOSE_RESET_CODE=true
const EXPOSE_RESET_CODE = process.env.EXPOSE_RESET_CODE === "true";

// ── 短信服务 ──
const smsProvider = createSmsProvider();
if (process.env.NODE_ENV === "production" && smsProvider.name === "console") {
  log.error("startup_rejected", {
    reason: "console_sms_provider_in_production",
  });
  process.exit(1);
}
// 仅非生产环境允许把验证码回传给客户端，方便本地联调
const SMS_EXPOSE_CODE =
  process.env.SMS_EXPOSE_CODE === "true" &&
  process.env.NODE_ENV !== "production";

// ── Redis ──
const redisUrl = process.env.REDIS_URL || "redis://localhost:6379";
const redis = createClient({ url: redisUrl });
const pub = redis.duplicate();

await redis.connect();
await pub.connect();

// ── PostgreSQL（可选）──
let pool = null;
if (process.env.PG_HOST) {
  try {
    pool = createPoolFromEnv();
    await migrate(pool);
    log.info("postgres_ready");
  } catch (e) {
    log.error("postgres_init_failed", errorFields(e));
    if (process.env.NODE_ENV === "production") process.exit(1);
    pool = null;
  }
} else {
  log.warn("postgres_disabled", { fallback: "redis" });
}

const TURN_SECRET = process.env.TURN_SECRET || "";
const TURN_URLS = process.env.TURN_URLS || "";
const TURN_TTL = Number(process.env.TURN_TTL || 3600);

if (!TURN_SECRET || !TURN_URLS) {
  log.warn("turn_not_configured", { fallback: "stun_only" });
}

const { server } = createTalkTranslateServer({
  redis,
  pub,
  jwtSecret: JWT_SECRET,
  instanceId: INSTANCE_ID,
  pool,
  exposeResetCode: EXPOSE_RESET_CODE,
  smsProvider,
  smsExposeCode: SMS_EXPOSE_CODE,
  turnSecret: TURN_SECRET,
  turnUrls: TURN_URLS,
  turnTtlSeconds: TURN_TTL,
});

server.listen(PORT, "0.0.0.0", () => {
  log.info("server_started", {
    port: Number(PORT),
    instanceId: INSTANCE_ID,
    jwtSecretConfigured: Boolean(process.env.JWT_SECRET),
    // 遮掉 Redis URL 中可能存在的帳號密碼。
    redis: redisUrl.replace(/\/\/[^@/]*@/, "//***@"),
    smsProvider: smsProvider.name,
    exposeResetCode: EXPOSE_RESET_CODE,
    smsExposeCode: SMS_EXPOSE_CODE,
  });
});
