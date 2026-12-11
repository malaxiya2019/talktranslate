/**
 * 数据访问层 — PostgreSQL 优先，未配置时回退 Redis。
 *
 * 用户数据：PG 持久化；Redis 仅保留在线状态与短期验证码。
 * 呼叫记录 / ICE 指标 / 审计日志：PG 可用时落库，否则保持内存/Redis 行为。
 */
export function createDataStore({
  pool = null,
  redis = null,
  usersKey = "tt:users",
  auditKey = "tt:audit:logs",
} = {}) {
  const usePg = !!pool;

  async function getUser(phone) {
    if (usePg) {
      const { rows } = await pool.query(
        "SELECT id, username, phone, password_hash FROM users WHERE phone = $1",
        [phone],
      );
      if (!rows[0]) return null;
      const row = rows[0];
      return {
        id: row.id,
        username: row.username,
        phone: row.phone,
        password: row.password_hash,
      };
    }
    const raw = await redis.hGet(usersKey, phone);
    if (!raw) return null;
    try {
      return JSON.parse(raw);
    } catch {
      return null;
    }
  }

  async function createUser({ id, username, phone, passwordHash, createdAt = Date.now() }) {
    if (usePg) {
      await pool.query(
        `INSERT INTO users (id, username, phone, password_hash)
         VALUES ($1, $2, $3, $4)`,
        [id, username, phone, passwordHash],
      );
      return;
    }
    await redis.hSet(
      usersKey,
      phone,
      JSON.stringify({ id, username, phone, password: passwordHash, createdAt }),
    );
  }

  async function updatePassword(phone, passwordHash) {
    if (usePg) {
      const result = await pool.query(
        `UPDATE users SET password_hash = $2, updated_at = NOW()
         WHERE phone = $1`,
        [phone, passwordHash],
      );
      return result.rowCount > 0;
    }
    const raw = await redis.hGet(usersKey, phone);
    if (!raw) return false;
    const user = JSON.parse(raw);
    user.password = passwordHash;
    await redis.hSet(usersKey, phone, JSON.stringify(user));
    return true;
  }

  async function recordCallStart(callId, callerPhone, calleePhone) {
    if (!usePg) return;
    await pool.query(
      `INSERT INTO calls (call_id, caller_phone, callee_phone, state)
       VALUES ($1, $2, $3, 'ringing')
       ON CONFLICT (call_id) DO NOTHING`,
      [callId, callerPhone, calleePhone],
    );
  }

  async function markCallAccepted(callId) {
    if (!usePg) return;
    await pool.query(
      `UPDATE calls SET state = 'accepted', accepted_at = NOW()
       WHERE call_id = $1`,
      [callId],
    );
  }

  async function endCall(callId, reason) {
    if (!usePg) return;
    await pool.query(
      `UPDATE calls SET state = 'ended', ended_at = NOW(), end_reason = $2
       WHERE call_id = $1 AND ended_at IS NULL`,
      [callId, reason || "unknown"],
    );
  }

  async function insertIceMetrics(sample) {
    if (!usePg) return;
    await pool.query(
      `INSERT INTO ice_metrics
         (phone, call_id, connected, relay_used, host_candidates,
          srflx_candidates, relay_candidates, duration_sec, state)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)`,
      [
        sample.phone,
        sample.callId,
        sample.connected,
        sample.relayUsed,
        sample.host,
        sample.srflx,
        sample.relay,
        sample.durationSec,
        sample.state,
      ],
    );
  }

  async function audit(phone, action, detail = null) {
    const text = typeof detail === "string" ? detail : JSON.stringify(detail);
    if (usePg) {
      await pool.query(
        `INSERT INTO audit_logs (phone, action, detail) VALUES ($1, $2, $3)`,
        [phone || null, action, text],
      );
      return;
    }
    await redis.lPush(auditKey, JSON.stringify({ phone, action, detail: text, at: Date.now() }));
    await redis.lTrim(auditKey, 0, 999);
  }

  return {
    kind: usePg ? "postgres" : "redis",
    getUser,
    createUser,
    updatePassword,
    recordCallStart,
    markCallAccepted,
    endCall,
    insertIceMetrics,
    audit,
  };
}
