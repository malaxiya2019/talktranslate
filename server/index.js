/**
 * TalkTranslate v2 信令服务器 — 启动入口
 *
 * 仅负责连接 Redis 与监听端口；协议逻辑在 app.js。
 */
import { createClient } from "redis";
import { createTalkTranslateServer } from "./app.js";
import { createPoolFromEnv, migrate } from "./db.js";
import { createSmsProvider } from "./sms.js";

const PORT = process.env.PORT || 3459;
const INSTANCE_ID = process.env.INSTANCE_ID || `node_${Date.now()}_${Math.random().toString(36).slice(2, 6)}`;
const DEFAULT_JWT_SECRET = "talktranslate_dev_secret_2026";
const JWT_SECRET = process.env.JWT_SECRET || DEFAULT_JWT_SECRET;

if (process.env.NODE_ENV === "production" && JWT_SECRET === DEFAULT_JWT_SECRET) {
  console.error("✖ 生产环境禁止使用默认 JWT_SECRET，请设置环境变量 JWT_SECRET");
  process.exit(1);
}

// 默认不泄露重置验证码；本地联调可设置 EXPOSE_RESET_CODE=true
const EXPOSE_RESET_CODE = process.env.EXPOSE_RESET_CODE === "true";

// ── 短信服务 ──
const smsProvider = createSmsProvider();
if (process.env.NODE_ENV === "production" && smsProvider.name === "console") {
  console.error("✖ 生产环境必须配置 SMS_WEBHOOK_URL（短信网关），禁止使用 console provider");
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
    console.log("  🗄️  PostgreSQL 已连接并完成迁移");
  } catch (e) {
    console.error("  ✖ PostgreSQL 初始化失败:", e.message);
    if (process.env.NODE_ENV === "production") process.exit(1);
    pool = null;
  }
} else {
  console.warn("  ⚠️  未设置 PG_HOST，用户数据回退 Redis（重启会丢失）");
}

const TURN_SECRET = process.env.TURN_SECRET || "";
const TURN_URLS = process.env.TURN_URLS || "";
const TURN_TTL = Number(process.env.TURN_TTL || 3600);

if (!TURN_SECRET || !TURN_URLS) {
  console.warn("  ⚠️  未配置 TURN_SECRET / TURN_URLS，仅下发 STUN（跨 NAT 可能不通）");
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
  console.log(`\n  🗣️  TalkTranslate 信令服务器 (轻量版)`);
  console.log(`  🌐  http://0.0.0.0:${PORT}`);
  console.log(`  🆔  ${INSTANCE_ID}`);
  console.log(`  🔑  JWT_SECRET: ${JWT_SECRET.slice(0, 8)}...`);
  console.log(`  📡  Redis: ${redisUrl}`);
  if (EXPOSE_RESET_CODE) {
    console.log(`  ⚠️  EXPOSE_RESET_CODE=true（仅限本地开发）`);
  }
  console.log(`  📱  短信服务: ${smsProvider.name}`);
  if (SMS_EXPOSE_CODE) {
    console.log(`  ⚠️  SMS_EXPOSE_CODE=true（仅限本地开发）`);
  }
  console.log(`  \n  ${new Date().toISOString()}\n`);
});
