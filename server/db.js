/**
 * PostgreSQL 连接与迁移
 */
import { readFileSync } from "fs";
import pg from "pg";

export function createPoolFromEnv(env = process.env) {
  return new pg.Pool({
    host: env.PG_HOST,
    port: Number(env.PG_PORT || 5432),
    database: env.PG_DB || "talktranslate",
    user: env.PG_USER || "talktranslate",
    password: env.PG_PASSWORD || "",
    max: Number(env.PG_POOL_MAX || 10),
    idleTimeoutMillis: Number(env.PG_POOL_IDLE || 30000),
    connectionTimeoutMillis: Number(env.PG_CONNECT_TIMEOUT || 5000),
  });
}

export async function migrate(pool) {
  const sql = readFileSync(
    new URL("./migrations/001_init.sql", import.meta.url),
    "utf8",
  );
  await pool.query(sql);
}
