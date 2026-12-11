/**
 * TalkTranslate 信令服务器 — 可测试核心
 *
 * 由 index.js 注入 Redis 客户端后启动；
 * 测试可注入内存 Redis 替身，在无外部依赖的情况下跑双端呼叫流程。
 */
import { WebSocketServer } from "ws";
import { v4 as uuid } from "uuid";
import express from "express";
import bcrypt from "bcryptjs";
import jwt from "jsonwebtoken";
import { createServer } from "http";
import { createHash, createHmac, randomInt } from "crypto";
import { createDataStore } from "./data_store.js";

/**
 * @param {object} options
 * @param {object} options.redis        Redis 客户端（或测试替身）
 * @param {object} [options.pub]        发布客户端（跨实例广播预留）
 * @param {string} options.jwtSecret    JWT 签名密钥
 * @param {string} [options.instanceId] 实例标识
 * @param {boolean} [options.exposeResetCode] 是否在响应中返回重置码（仅限本地开发）
 * @param {number} [options.callTimeoutMs]    呼叫超时时间
 * @param {string} [options.turnSecret]       coturn static-auth-secret（未配置则只下发 STUN）
 * @param {string|string[]} [options.turnUrls] 客户端可达的 TURN 地址
 * @param {number} [options.turnTtlSeconds]   TURN 短期凭证有效期
 * @param {string|string[]} [options.stunUrls] STUN 地址
 * @param {object} [options.pool] PostgreSQL 连接池（可选，未提供时用户数据走 Redis）
 * @param {object} [options.smsProvider] 短信发送实现（未提供时仅打印日志）
 * @param {boolean} [options.smsExposeCode] 是否在响应中返回验证码（仅限本地开发）
 */
export function createTalkTranslateServer({
  redis,
  pub = redis,
  jwtSecret,
  pool = null,
  smsProvider = null,
  smsExposeCode = false,
  instanceId = `node_${Date.now()}_${Math.random().toString(36).slice(2, 6)}`,
  exposeResetCode = false,
  callTimeoutMs = 60000,
  turnSecret = "",
  turnUrls = [],
  turnTtlSeconds = 3600,
  stunUrls = ["stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"],
} = {}) {
  const normalizeUrls = (value) =>
    (Array.isArray(value) ? value : String(value ?? "").split(","))
      .map((item) => item.trim())
      .filter(Boolean);
  const turnUrlList = normalizeUrls(turnUrls);
  const stunUrlList = normalizeUrls(stunUrls);
  const turnTtl = Math.max(60, Number(turnTtlSeconds) || 3600);
  const data = createDataStore({ pool, redis });
  if (!redis) throw new Error("createTalkTranslateServer: redis 客户端必填");
  if (!jwtSecret) throw new Error("createTalkTranslateServer: jwtSecret 必填");

  const KEY = {
    online: "tt:online",
    users: "tt:users",
    instance: `tt:inst:${instanceId}`,
    iceSummary: "tt:ice:summary",
    iceSamples: "tt:ice:samples",
  };
  const RESET_CODE_PREFIX = "tt:reset:";
  const RESET_ATTEMPT_PREFIX = "tt:reset:attempts:";
  const RESET_CODE_TTL = 600;
  const RESET_MAX_ATTEMPTS = 5;

  const SMS_CODE_PREFIX = "tt:sms:code:";
  const SMS_ATTEMPT_PREFIX = "tt:sms:attempt:";
  const SMS_SEND_PREFIX = "tt:sms:send:";
  const SMS_CODE_TTL = 300;
  const SMS_MAX_ATTEMPTS = 5;
  const SMS_MAX_SENDS = 5;
  const hashSmsCode = (phone, code) =>
    createHash("sha256").update(`${phone}:${code}`).digest("hex");

  // ── JWT ──
  function authenticateToken(req, res, next) {
    const authHeader = req.headers["authorization"];
    const token = authHeader && authHeader.split(" ")[1];
    if (!token) return res.status(401).json({ ok: false, message: "缺少 token" });
    jwt.verify(token, jwtSecret, (err, user) => {
      if (err) return res.status(403).json({ ok: false, message: "token 无效或已过期" });
      req.user = user;
      next();
    });
  }

  function generateToken(payload) {
    return jwt.sign(payload, jwtSecret, { expiresIn: "7d" });
  }

  // ── Express API ──
  const app = express();
  app.use(express.json());
  app.use((req, res, next) => {
    res.header("Access-Control-Allow-Origin", "*");
    res.header("Access-Control-Allow-Headers", "Content-Type, Authorization");
    res.header("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
    if (req.method === "OPTIONS") return res.sendStatus(200);
    next();
  });

  app.get("/api/health", (req, res) => {
    res.json({ ok: true, instance: instanceId, uptime: process.uptime() });
  });

  app.post("/api/register", async (req, res) => {
    try {
      const { username, phone, password } = req.body;
      if (!username || !phone || !password)
        return res.json({ ok: false, message: "缺少必填字段" });
      if (password.length < 6)
        return res.json({ ok: false, message: "密码至少6位" });

      const exist = await data.getUser(phone);
      if (exist) return res.json({ ok: false, message: "该手机号已注册" });

      const hash = await bcrypt.hash(password, 10);
      const id = uuid();
      await data.createUser({ id, username, phone, passwordHash: hash });

      data.audit(phone, "register").catch(() => {});
      const token = generateToken({ id, username, phone });
      console.log(`  📝 注册: ${username} (${phone})`);
      res.json({ ok: true, token, user: { id, username, phone } });
    } catch (e) {
      console.error("注册错误:", e.message);
      res.json({ ok: false, message: "注册失败" });
    }
  });

  app.post("/api/login", async (req, res) => {
    try {
      const { phone, password } = req.body;
      if (!phone || !password)
        return res.json({ ok: false, message: "缺少手机号或密码" });

      const user = await data.getUser(phone);
      if (!user) return res.json({ ok: false, message: "用户不存在" });

      const match = await bcrypt.compare(password, user.password);
      if (!match) return res.json({ ok: false, message: "密码错误" });

      data.audit(phone, "login").catch(() => {});
      const token = generateToken({ id: user.id, username: user.username, phone: user.phone });
      console.log(`  🔑 登录: ${user.username} (${phone})`);
      res.json({ ok: true, token, user: { id: user.id, username: user.username, phone: user.phone } });
    } catch (e) {
      console.error("登录错误:", e.message);
      res.json({ ok: false, message: "登录失败" });
    }
  });

  // ── 短信验证码登录 ──
  app.post("/api/sms/send-code", async (req, res) => {
    try {
      const { phone } = req.body || {};
      const purpose = typeof req.body?.purpose === "string"
        ? req.body.purpose.slice(0, 16)
        : "login";
      if (!phone) return res.json({ ok: false, message: "缺少手机号" });

      const sendKey = `${SMS_SEND_PREFIX}${phone}`;
      const sent = Number((await redis.get(sendKey)) || "0");
      if (sent >= SMS_MAX_SENDS) {
        return res.status(429).json({ ok: false, message: "发送过于频繁，请稍后再试" });
      }
      await redis.setEx(sendKey, 600, String(sent + 1));

      // 防账号枚举：未注册手机号也返回成功，但不实际发送
      const user = await data.getUser(phone);
      let code = null;
      if (user) {
        code = String(randomInt(100000, 1000000));
        await redis.setEx(
          `${SMS_CODE_PREFIX}${phone}`,
          SMS_CODE_TTL,
          hashSmsCode(phone, code),
        );
        await redis.del(`${SMS_ATTEMPT_PREFIX}${phone}`);

        if (smsProvider) {
          await smsProvider.sendCode(phone, code, purpose);
        } else {
          console.log(`  📱 SMS(${purpose}) ${phone} → ${code}`);
        }
        data.audit(phone, "sms_send", purpose).catch(() => {});
      }

      const payload = { ok: true, message: "验证码已发送" };
      if (smsExposeCode && code) payload.devCode = code;
      res.json(payload);
    } catch (e) {
      console.error("短信发送错误:", e.message);
      res.status(500).json({ ok: false, message: "验证码发送失败" });
    }
  });

  app.post("/api/sms/verify-code", async (req, res) => {
    try {
      const { phone, code } = req.body || {};
      if (!phone || !code) {
        return res.json({ ok: false, message: "缺少手机号或验证码" });
      }

      const codeKey = `${SMS_CODE_PREFIX}${phone}`;
      const attemptKey = `${SMS_ATTEMPT_PREFIX}${phone}`;
      const attempts = Number((await redis.get(attemptKey)) || "0");
      if (attempts >= SMS_MAX_ATTEMPTS) {
        await redis.del(codeKey);
        return res.status(429).json({ ok: false, message: "尝试次数过多，请重新获取验证码" });
      }

      const stored = await redis.get(codeKey);
      if (!stored || stored !== hashSmsCode(phone, String(code))) {
        await redis.setEx(attemptKey, SMS_CODE_TTL, String(attempts + 1));
        data.audit(phone, "sms_verify_failed").catch(() => {});
        return res.json({ ok: false, message: "验证码无效或已过期" });
      }

      const user = await data.getUser(phone);
      if (!user) {
        await redis.del(codeKey);
        return res.json({ ok: false, message: "用户不存在" });
      }

      await redis.del(codeKey);
      await redis.del(attemptKey);

      data.audit(phone, "sms_login").catch(() => {});
      const token = generateToken({
        id: user.id,
        username: user.username,
        phone: user.phone,
      });
      res.json({
        ok: true,
        token,
        user: { id: user.id, username: user.username, phone: user.phone },
      });
    } catch (e) {
      console.error("验证码校验错误:", e.message);
      res.status(500).json({ ok: false, message: "验证码校验失败" });
    }
  });

  // ── 密码重置 ──
  app.post("/api/forgot-password", async (req, res) => {
    try {
      const { phone } = req.body;
      if (!phone) return res.json({ ok: false, message: "缺少手机号" });

      // 频率限制：同一手机号 10 分钟内最多 5 次
      const attemptKey = `${RESET_ATTEMPT_PREFIX}${phone}`;
      const attempts = Number((await redis.get(attemptKey)) || "0");
      if (attempts >= RESET_MAX_ATTEMPTS) {
        return res.status(429).json({ ok: false, message: "请求过于频繁，请稍后再试" });
      }
      await redis.setEx(attemptKey, RESET_CODE_TTL, String(attempts + 1));

      const user = await data.getUser(phone);
      if (!user) return res.json({ ok: false, message: "该手机号未注册" });

      const code = String(randomInt(100000, 1000000));
      await redis.setEx(`${RESET_CODE_PREFIX}${phone}`, RESET_CODE_TTL, code);

      // 默认不把验证码回传给客户端；本地开发可显式开启
      if (smsProvider) {
        await smsProvider.sendCode(phone, code, "reset");
      } else if (exposeResetCode) {
        console.log(`  🔐 密码重置码: ${phone} → ${code}`);
      }
      const payload = { ok: true, message: "重置码已发送" };
      if (exposeResetCode) payload.code = code;
      res.json(payload);
    } catch (e) {
      console.error("忘记密码错误:", e.message);
      res.json({ ok: false, message: "操作失败" });
    }
  });

  app.post("/api/reset-password", async (req, res) => {
    try {
      const { phone, code, newPassword } = req.body;
      if (!phone || !code || !newPassword)
        return res.json({ ok: false, message: "缺少必填字段" });
      if (newPassword.length < 6)
        return res.json({ ok: false, message: "密码至少6位" });

      const stored = await redis.get(`${RESET_CODE_PREFIX}${phone}`);
      if (!stored || stored !== code)
        return res.json({ ok: false, message: "验证码无效或已过期" });

      const user = await data.getUser(phone);
      if (!user) return res.json({ ok: false, message: "用户不存在" });

      const hash = await bcrypt.hash(newPassword, 10);
      await data.updatePassword(phone, hash);
      await redis.del(`${RESET_CODE_PREFIX}${phone}`);

      data.audit(phone, "password_reset").catch(() => {});
      const token = generateToken({ id: user.id, username: user.username, phone: user.phone });
      console.log(`  🔑 密码已重置: ${phone}`);
      res.json({ ok: true, message: "密码已重置", token });
    } catch (e) {
      console.error("重置密码错误:", e.message);
      res.json({ ok: false, message: "操作失败" });
    }
  });

  app.get("/api/me", authenticateToken, async (req, res) => {
    res.json({ ok: true, user: req.user });
  });

  /**
   * TURN 短期凭证（coturn REST API 规范）
   * username = "<过期时间戳>:<用户标识>"
   * credential = base64(HMAC-SHA1(static-auth-secret, username))
   */
  app.get("/api/turn-credentials", authenticateToken, (req, res) => {
    const iceServers = [];
    if (stunUrlList.length > 0) iceServers.push({ urls: stunUrlList });

    if (turnSecret && turnUrlList.length > 0) {
      const expiresAt = Math.floor(Date.now() / 1000) + turnTtl;
      const identity = req.user.id || req.user.phone || "user";
      const username = `${expiresAt}:${identity}`;
      const credential = createHmac("sha1", turnSecret)
        .update(username)
        .digest("base64");
      iceServers.push({ urls: turnUrlList, username, credential });
      return res.json({
        ok: true,
        turn: true,
        ttl: turnTtl,
        username,
        credential,
        iceServers,
      });
    }

    // 未配置 TURN：客户端回落 STUN，跨 NAT 成功率有限
    res.json({ ok: true, turn: false, ttl: 0, iceServers });
  });

  // ── ICE / 通話質量指標 ──
  const toBoundedInt = (value, max) => {
    const n = Number(value);
    if (!Number.isFinite(n) || n < 0) return 0;
    return Math.min(Math.floor(n), max);
  };

  app.post("/api/ice-metrics", authenticateToken, async (req, res) => {
    try {
      const body = req.body || {};
      const sample = {
        phone: req.user.phone || "",
        callId: typeof body.callId === "string" ? body.callId.slice(0, 64) : "",
        connected: body.connected === true,
        relayUsed: body.relayUsed === true,
        host: toBoundedInt(body.host, 1000),
        srflx: toBoundedInt(body.srflx, 1000),
        relay: toBoundedInt(body.relay, 1000),
        durationSec: toBoundedInt(body.durationSec, 86400),
        state: typeof body.state === "string" ? body.state.slice(0, 16) : "",
        createdAt: new Date().toISOString(),
      };

      await redis.hIncrBy(KEY.iceSummary, "calls", 1);
      await redis.hIncrBy(KEY.iceSummary, "connected", sample.connected ? 1 : 0);
      await redis.hIncrBy(KEY.iceSummary, "relayUsed", sample.relayUsed ? 1 : 0);
      await redis.hIncrBy(KEY.iceSummary, "host", sample.host);
      await redis.hIncrBy(KEY.iceSummary, "srflx", sample.srflx);
      await redis.hIncrBy(KEY.iceSummary, "relay", sample.relay);
      await redis.hIncrBy(KEY.iceSummary, "duration", sample.durationSec);
      await redis.lPush(KEY.iceSamples, JSON.stringify(sample));
      await redis.lTrim(KEY.iceSamples, 0, 999);
      await persist("ice_metrics", data.insertIceMetrics(sample));
      res.json({ ok: true });
    } catch (e) {
      console.error("ICE 指标上报错误:", e.message);
      res.status(500).json({ ok: false, message: "上报失败" });
    }
  });

  app.get("/api/ice-summary", authenticateToken, async (req, res) => {
    try {
      const raw = (await redis.hGetAll(KEY.iceSummary)) || {};
      const num = (key) => Number(raw[key] ?? 0) || 0;
      const calls = num("calls");
      const connected = num("connected");
      const relayUsed = num("relayUsed");
      const pct = (part, total) =>
        total > 0 ? Math.round((part / total) * 1000) / 10 : 0;

      const recentRaw = await redis.lRange(KEY.iceSamples, 0, 19);
      const recent = recentRaw
        .map((item) => {
          try {
            return JSON.parse(item);
          } catch {
            return null;
          }
        })
        .filter(Boolean);

      res.json({
        ok: true,
        summary: {
          calls,
          connected,
          relayUsed,
          connectRatePct: pct(connected, calls),
          relaySharePct: pct(relayUsed, connected),
          avgDurationSec:
            connected > 0 ? Math.round(num("duration") / connected) : 0,
          hostCandidates: num("host"),
          srflxCandidates: num("srflx"),
          relayCandidates: num("relay"),
        },
        recent,
      });
    } catch (e) {
      console.error("ICE 聚合查询错误:", e.message);
      res.status(500).json({ ok: false, message: "查询失败" });
    }
  });

  // ── WebSocket ──
  const server = createServer(app);
  const wss = new WebSocketServer({ server });

  const clients = new Map();  // phone → {ws, user}
  const calls = new Map();    // callId → {from, to, state, timer}

  const sendTo = (targetPhone, payload) => {
    const client = clients.get(targetPhone);
    if (!client) return false;
    try {
      client.ws.send(JSON.stringify(payload));
      return true;
    } catch (_) {
      return false;
    }
  };

  const send = (ws, payload) => {
    try {
      ws.send(JSON.stringify(payload));
    } catch (_) {}
  };

  /// 持久化失败不影响信令主流程，但记录日志便于排查
  const persist = async (label, promise) => {
    try {
      await promise;
    } catch (e) {
      console.warn(`  持久化失败(${label}):`, e.message);
    }
  };

  const otherParty = (call, who) => {
    if (call.from === who) return call.to;
    if (call.to === who) return call.from;
    return null;
  };

  const deleteCall = async (callId, reason = "ended") => {
    const call = calls.get(callId);
    if (call?.timer) clearTimeout(call.timer);
    calls.delete(callId);
    if (call) await persist("call_end", data.endCall(callId, reason));
  };

  const armCallTimeout = (callId) => {
    const call = calls.get(callId);
    if (!call) return;
    call.timer = setTimeout(() => {
      const current = calls.get(callId);
      if (!current || current.state !== "ringing") return;
      sendTo(current.from, { type: "call_failed", callId, reason: "timeout" });
      sendTo(current.to, { type: "hangup", callId, reason: "missed" });
      deleteCall(callId, "timeout");
    }, callTimeoutMs);
    call.timer.unref?.();
  };

  async function _broadcastOnline() {
    const online = await redis.hKeys(KEY.online);
    const msg = JSON.stringify({ type: "online", users: online });
    for (const [, c] of clients) {
      try { c.ws.send(msg); } catch (_) {}
    }
  }

  wss.on("connection", (ws) => {
    let authed = false;
    let phone = null;
    let userInfo = null;

    ws.on("message", async (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw.toString());
      } catch (e) {
        send(ws, { type: "error", message: `消息解析失败: ${e.message}` });
        return;
      }

      try {
        // ── Auth ──
        if (msg.type === "auth") {
          try {
            const decoded = jwt.verify(msg.token, jwtSecret);
            authed = true;
            userInfo = decoded;
            send(ws, { type: "auth_ok", user: decoded });
          } catch (e) {
            authed = false;
            send(ws, { type: "auth_error", message: "token 无效" });
          }
          return;
        }

        // 未认证连接不得发送任何业务消息（包括 register）
        if (!authed) {
          send(ws, { type: "error", message: "请先 auth" });
          return;
        }

        // ── Register ──
        if (msg.type === "register") {
          if (typeof msg.phone !== "string" || msg.phone.length === 0) {
            send(ws, { type: "error", message: "缺少手机号" });
            return;
          }
          // 注册手机号必须与 JWT 身份一致，防止冒用他人号码上线
          if (!userInfo?.phone || msg.phone !== userInfo.phone) {
            send(ws, { type: "error", message: "手机号与认证身份不一致" });
            return;
          }
          if (phone && phone !== msg.phone) {
            send(ws, { type: "error", message: "已注册其他手机号" });
            return;
          }
          phone = msg.phone;

          // 踢掉旧连接（同一账号仅保留最新连接）
          const old = clients.get(phone);
          if (old && old.ws !== ws) {
            try { old.ws.close(); } catch (_) {}
          }
          clients.set(phone, { ws, user: userInfo });

          await redis.hSet(KEY.online, phone, instanceId);
          await pub.publish(
            "tt:online",
            JSON.stringify({ type: "online", phone, instance: instanceId }),
          );

          send(ws, { type: "registered", phone, instance: instanceId });
          await _broadcastOnline();
          return;
        }

        if (!phone) {
          send(ws, { type: "error", message: "请先 register" });
          return;
        }

        // ── 通话信令 ──
        switch (msg.type) {
          case "call": {
            if (typeof msg.to !== "string" || msg.to.length === 0) {
              send(ws, { type: "error", message: "缺少呼叫目标" });
              break;
            }
            if (msg.to === phone) {
              send(ws, { type: "error", message: "不能呼叫自己" });
              break;
            }
            if (!clients.has(msg.to)) {
              send(ws, { type: "call_failed", reason: "offline" });
              break;
            }
            const callId = uuid();
            calls.set(callId, { from: phone, to: msg.to, state: "ringing", timer: null });
            await persist(
              "call_start",
              data.recordCallStart(callId, phone, msg.to),
            );
            armCallTimeout(callId);
            sendTo(msg.to, { type: "incoming", callId, from: phone });
            send(ws, { type: "calling", callId });
            break;
          }
          case "accept": {
            const call = calls.get(msg.callId);
            if (!call || call.to !== phone) {
              send(ws, { type: "error", message: "呼叫不存在或无权接听" });
              break;
            }
            if (call.state === "accepted") {
              // 重复消息幂等处理
              sendTo(call.from, { type: "accepted", callId: msg.callId, from: phone });
              break;
            }
            call.state = "accepted";
            if (call.timer) {
              clearTimeout(call.timer);
              call.timer = null;
            }
            await persist("call_accept", data.markCallAccepted(msg.callId));
            sendTo(call.from, { type: "accepted", callId: msg.callId, from: phone });
            break;
          }
          case "reject": {
            const call = calls.get(msg.callId);
            if (!call || call.to !== phone) {
              send(ws, { type: "error", message: "呼叫不存在或无权拒接" });
              break;
            }
            sendTo(call.from, { type: "rejected", callId: msg.callId, from: phone });
            await deleteCall(msg.callId, "rejected");
            break;
          }
          case "offer":
          case "answer": {
            const call = calls.get(msg.callId);
            if (!call) {
              send(ws, { type: "error", message: "呼叫不存在或已结束" });
              break;
            }
            const peer = otherParty(call, phone);
            if (!peer) {
              send(ws, { type: "error", message: "无权操作该呼叫" });
              break;
            }
            if (typeof msg.sdp !== "string" || msg.sdp.length === 0) {
              send(ws, { type: "error", message: "缺少 SDP" });
              break;
            }
            // 接收方由服务端按呼叫双方推导，忽略客户端自带的 to
            sendTo(peer, {
              type: msg.type, callId: msg.callId, sdp: msg.sdp, from: phone,
            });
            break;
          }
          case "ice": {
            const call = calls.get(msg.callId);
            const peer = call ? otherParty(call, phone) : null;
            if (!peer) break; // 呼叫已结束的迟到 ICE 直接丢弃
            sendTo(peer, {
              type: "ice", callId: msg.callId, candidate: msg.candidate, from: phone,
            });
            break;
          }
          case "subtitle": {
            const call = calls.get(msg.callId);
            const peer = call ? otherParty(call, phone) : null;
            if (!peer) break;
            sendTo(peer, {
              type: "subtitle", callId: msg.callId,
              text: msg.text, translated: msg.translated, from: phone,
            });
            break;
          }
          case "hangup": {
            const call = calls.get(msg.callId);
            if (!call) break; // 已结束，幂等
            const peer = otherParty(call, phone);
            if (!peer) {
              send(ws, { type: "error", message: "无权操作该呼叫" });
              break;
            }
            sendTo(peer, { type: "hangup", callId: msg.callId, from: phone });
            await deleteCall(msg.callId, "hangup");
            break;
          }
          case "ping": {
            send(ws, { type: "pong", time: msg.time });
            break;
          }
          default:
            send(ws, { type: "error", message: `未知消息类型: ${msg.type}` });
        }
      } catch (e) {
        send(ws, { type: "error", message: `消息处理失败: ${e.message}` });
      }
    });

    ws.on("close", async () => {
      if (!phone) return;
      // 只有当前映射仍是这条连接时才清理，避免踢旧连接时误删新连接
      if (clients.get(phone)?.ws === ws) {
        clients.delete(phone);
        try {
          await redis.hDel(KEY.online, phone);
          await _broadcastOnline();
        } catch (_) {}
      }
      for (const [callId, call] of [...calls]) {
        if (call.from !== phone && call.to !== phone) continue;
        const peer = otherParty(call, phone);
        if (peer) sendTo(peer, { type: "hangup", callId, reason: "peer_disconnected" });
        await deleteCall(callId, "peer_disconnected");
      }
    });
  });

  const close = () =>
    new Promise((resolve) => {
      for (const call of calls.values()) {
        if (call.timer) clearTimeout(call.timer);
      }
      calls.clear();
      for (const [, c] of clients) {
        try { c.ws.terminate(); } catch (_) {}
      }
      clients.clear();
      wss.close(() => server.close(() => resolve()));
    });

  return { app, server, wss, clients, calls, instanceId, close };
}
