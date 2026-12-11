/**
 * 短信验证码发送 — 可插拔 provider
 *
 * 生产环境必须配置 SMS_WEBHOOK_URL（由短信网关承接），
 * 本地开发使用 console provider，验证码只写服务端日志。
 */
export function createSmsProvider(env = process.env) {
  if (env.SMS_WEBHOOK_URL) {
    return {
      name: "webhook",
      async sendCode(phone, code, purpose) {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 8000);
        try {
          const resp = await fetch(env.SMS_WEBHOOK_URL, {
            method: "POST",
            headers: {
              "Content-Type": "application/json",
              ...(env.SMS_WEBHOOK_TOKEN
                ? { Authorization: `Bearer ${env.SMS_WEBHOOK_TOKEN}` }
                : {}),
            },
            body: JSON.stringify({ phone, code, purpose }),
            signal: controller.signal,
          });
          if (!resp.ok) {
            throw new Error(`短信网关返回 HTTP ${resp.status}`);
          }
        } finally {
          clearTimeout(timer);
        }
      },
    };
  }

  return {
    name: "console",
    async sendCode(phone, code, purpose) {
      console.log(`  📱 SMS(${purpose || "login"}) ${phone} → ${code}`);
    },
  };
}
