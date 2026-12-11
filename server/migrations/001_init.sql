-- TalkTranslate 初始表结构
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  phone TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_users_phone ON users(phone);

CREATE TABLE IF NOT EXISTS calls (
  call_id TEXT PRIMARY KEY,
  caller_phone TEXT NOT NULL,
  callee_phone TEXT NOT NULL,
  state TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  accepted_at TIMESTAMPTZ,
  ended_at TIMESTAMPTZ,
  end_reason TEXT
);

CREATE INDEX IF NOT EXISTS idx_calls_caller ON calls(caller_phone);
CREATE INDEX IF NOT EXISTS idx_calls_callee ON calls(callee_phone);

CREATE TABLE IF NOT EXISTS ice_metrics (
  id BIGSERIAL PRIMARY KEY,
  phone TEXT NOT NULL,
  call_id TEXT,
  connected BOOLEAN NOT NULL,
  relay_used BOOLEAN NOT NULL,
  host_candidates INT NOT NULL DEFAULT 0,
  srflx_candidates INT NOT NULL DEFAULT 0,
  relay_candidates INT NOT NULL DEFAULT 0,
  duration_sec INT NOT NULL DEFAULT 0,
  state TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_ice_metrics_created ON ice_metrics(created_at);

CREATE TABLE IF NOT EXISTS audit_logs (
  id BIGSERIAL PRIMARY KEY,
  phone TEXT,
  action TEXT NOT NULL,
  detail TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_phone ON audit_logs(phone);
