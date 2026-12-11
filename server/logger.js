/**
 * 極簡結構化日誌：每行一個 JSON，方便 Loki / ELK / CloudWatch 收集。
 *
 * LOG_LEVEL=debug|info|warn|error（默認 info）。
 * 可透過欄位遮罩避免把手機號、token 等敏感資料寫入日誌。
 */
const LEVELS = { debug: 10, info: 20, warn: 30, error: 40 };

function threshold() {
  const level = String(process.env.LOG_LEVEL || "info").toLowerCase();
  return LEVELS[level] ?? LEVELS.info;
}

export function log(level, event, fields = {}) {
  const numeric = LEVELS[level] ?? LEVELS.info;
  if (numeric < threshold()) return;

  const entry = {
    ts: new Date().toISOString(),
    level,
    event,
    ...fields,
  };

  const line = JSON.stringify(entry, (_key, value) =>
    value === undefined ? undefined : value,
  );
  if (numeric >= LEVELS.warn) {
    console.error(line);
  } else {
    console.log(line);
  }
}

export function createLogger(base = {}) {
  return {
    debug: (event, fields) => log("debug", event, { ...base, ...fields }),
    info: (event, fields) => log("info", event, { ...base, ...fields }),
    warn: (event, fields) => log("warn", event, { ...base, ...fields }),
    error: (event, fields) => log("error", event, { ...base, ...fields }),
  };
}

export function errorFields(err) {
  if (err instanceof Error) {
    return { error: err.message, errorStack: err.stack };
  }
  return { error: String(err) };
}

/** 手機號只保留前 3 後 2 位，例如 +86138****10。 */
export function maskPhone(phone) {
  const value = String(phone ?? "");
  if (value.length <= 6) return value;
  return `${value.slice(0, 3)}****${value.slice(-2)}`;
}
