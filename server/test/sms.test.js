/**
 * 短信验证码登录测试 — 使用假 provider 捕获验证码
 */
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createTalkTranslateServer } from "../app.js";
import { createMemoryRedis } from "./memory_redis.js";

let baseUrl;
let handle;
let sent = [];
let userSeq = 0;

const nextPhone = () => `+86136${String(Date.now()).slice(-6)}${userSeq++}`;

before(async () => {
  const redis = createMemoryRedis();
  handle = createTalkTranslateServer({
    redis,
    pub: redis.duplicate(),
    jwtSecret: "sms-test-secret",
    smsProvider: {
      name: "fake",
      async sendCode(phone, code, purpose) {
        sent.push({ phone, code, purpose });
      },
    },
    smsExposeCode: false,
  });
  await new Promise((resolve) => handle.server.listen(0, "127.0.0.1", resolve));
  const { port } = handle.server.address();
  baseUrl = `http://127.0.0.1:${port}`;
});

after(async () => {
  await handle.close();
});

const post = (path, body) =>
  fetch(`${baseUrl}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });

async function registerUser(phone, password = "secret123") {
  const resp = await post("/api/register", {
    username: phone,
    phone,
    password,
  });
  const data = await resp.json();
  assert.equal(data.ok, true, JSON.stringify(data));
  return data.token;
}

test("发送验证码 → 校验 → 换取 JWT", async () => {
  const phone = nextPhone();
  await registerUser(phone);
  sent = [];

  const sendResp = await post("/api/sms/send-code", { phone, purpose: "login" });
  const sendData = await sendResp.json();
  assert.equal(sendData.ok, true);
  assert.equal(sendData.devCode, undefined, "非本地开发模式不应回传验证码");
  assert.equal(sent.length, 1);
  assert.equal(sent[0].phone, phone);
  assert.equal(sent[0].purpose, "login");

  const wrong = await (await post("/api/sms/verify-code", { phone, code: "000000" })).json();
  assert.equal(wrong.ok, false);

  const okResp = await (
    await post("/api/sms/verify-code", { phone, code: sent[0].code })
  ).json();
  assert.equal(okResp.ok, true);
  assert.ok(okResp.token);

  const me = await (
    await fetch(`${baseUrl}/api/me`, {
      headers: { Authorization: `Bearer ${okResp.token}` },
    })
  ).json();
  assert.equal(me.ok, true);
  assert.equal(me.user.phone, phone);

  // 验证码一次性使用
  const reuse = await (
    await post("/api/sms/verify-code", { phone, code: sent[0].code })
  ).json();
  assert.equal(reuse.ok, false);
});

test("未注册手机号发送成功但不真正发短信", async () => {
  const phone = nextPhone();
  sent = [];

  const sendData = await (
    await post("/api/sms/send-code", { phone, purpose: "login" })
  ).json();
  assert.equal(sendData.ok, true);
  assert.equal(sent.length, 0);

  const verify = await (
    await post("/api/sms/verify-code", { phone, code: "123456" })
  ).json();
  assert.equal(verify.ok, false);
});

test("连续错误验证码触发锁定", async () => {
  const phone = nextPhone();
  await registerUser(phone);

  await post("/api/sms/send-code", { phone, purpose: "login" });

  for (let i = 0; i < 5; i++) {
    const data = await (
      await post("/api/sms/verify-code", { phone, code: "000000" })
    ).json();
    assert.equal(data.ok, false);
  }

  // 再次校验必须被锁
  const lockedVerify = await post("/api/sms/verify-code", {
    phone,
    code: "000000",
  });
  assert.equal(lockedVerify.status, 429);
});

test("发送频率限制", async () => {
  const phone = nextPhone();
  await registerUser(phone);

  for (let i = 0; i < 5; i++) {
    const resp = await post("/api/sms/send-code", { phone });
    assert.equal(resp.status, 200);
  }
  const sixth = await post("/api/sms/send-code", { phone });
  assert.equal(sixth.status, 429);
});

test("忘记密码通过短信网关发送 reset 验证码", async () => {
  const phone = nextPhone();
  await registerUser(phone, "oldpass123");
  sent = [];

  const forgot = await (await post("/api/forgot-password", { phone })).json();
  assert.equal(forgot.ok, true);
  assert.equal(forgot.code, undefined);

  const resetCode = sent.find((item) => item.purpose === "reset");
  assert.ok(resetCode, "应通过短信 provider 发送重置码");

  const reset = await (
    await post("/api/reset-password", {
      phone,
      code: resetCode.code,
      newPassword: "newpass456",
    })
  ).json();
  assert.equal(reset.ok, true);

  const login = await (
    await post("/api/login", { phone, password: "newpass456" })
  ).json();
  assert.equal(login.ok, true);
});
