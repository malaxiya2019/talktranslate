# TalkTranslate 信令服务器部署指南

## 目录
- [方式一：直接部署 (VPS)](#方式一直接部署-vps)
- [方式二：Docker 部署](#方式二docker-部署)
- [方式三：docker-compose (推荐)](#方式三docker-compose-推荐)
- [PostgreSQL 持久化](#postgresql-持久化)
- [短信验证码登录](#短信验证码登录)
- [TURN 中继（coturn）](#turn-中继coturn)
- [Nginx 反代 + WSS](#nginx-反代--wss)
- [防火墙配置](#防火墙配置)
- [验证部署](#验证部署)
- [客户端配置](#客户端配置)
- [生产环境建议](#生产环境建议)

---

## 方式一：直接部署 (VPS)

```bash
# 1. 上传到服务器
scp -r talktranslate/server user@your-vps:~/talktranslate-server

# 2. 安装依赖
cd ~/talktranslate-server
npm install

# 3. 启动（前台）
JWT_SECRET=your_strong_secret node index.js

# 4. 后台运行（推荐）
npm install -g pm2
JWT_SECRET=your_strong_secret pm2 start index.js --name talktranslate --env JWT_SECRET=your_strong_secret
pm2 save
pm2 startup
```

## 方式二：Docker 部署

```bash
# 1. 构建镜像
docker build -t talktranslate-server talktranslate/server

# 2. 运行
docker run -d \
  --name talktranslate \
  -p 3459:3459 \
  -e JWT_SECRET=your_strong_secret \
  -e REDIS_URL=redis://your-redis:6380 \
  -e PG_HOST=your-postgres \
  --restart unless-stopped \
  talktranslate-server

# 3. 查看日志
docker logs -f talktranslate
```

## 方式三：docker-compose (推荐)

```bash
# 必填环境变量（缺失时 compose 会直接报错）
export JWT_SECRET=$(openssl rand -hex 32)
export TURN_SECRET=$(openssl rand -hex 32)
export TURN_URLS="turn:turn.example.com:3478?transport=udp,turn:turn.example.com:3478?transport=tcp"
export SMS_WEBHOOK_URL="https://sms-gateway.example.com/send"
export SMS_WEBHOOK_TOKEN="your-gateway-token"   # 可选

# 项目根目录执行（自动启动 Redis + PostgreSQL + coturn + 信令服务器）
docker compose -f server/docker-compose.yml up -d

# 公网部署建议同时叠加 Nginx/TLS（详见「Nginx 反代 + WSS」）
# docker compose -f server/docker-compose.yml \
#                -f server/docker-compose.tls.yml up -d

# 查看日志
docker compose -f server/docker-compose.yml logs -f signaling

# 停止
docker compose -f server/docker-compose.yml down
```

## PostgreSQL 持久化

设置 `PG_HOST` 后，服务端启动时自动执行 `migrations/001_init.sql` 建表：

| 表 | 内容 |
|------|------|
| `users` | 用户账号（密码 bcrypt 哈希） |
| `calls` | 呼叫生命周期（ringing/accepted/ended、结束原因） |
| `ice_metrics` | 每次通话的 ICE 候选、是否走中继、时长 |
| `audit_logs` | 注册、登录、短信、密码重置审计 |

未设置 `PG_HOST` 时用户数据回退 Redis（仅适合本地开发，重启丢失）。`NODE_ENV=production` 下 PostgreSQL 初始化失败会直接退出，避免带病运行。

## 短信验证码登录

登录流程：

1. `POST /api/sms/send-code` `{"phone":"+8613800138000"}`
2. `POST /api/sms/verify-code` `{"phone":"...","code":"123456"}` → 返回 JWT

安全策略：

- 6 位验证码，5 分钟有效，一次性使用
- 连续错误 5 次锁定，需重新获取
- 同一号码 10 分钟内最多发送 5 次
- 未注册号码也返回成功（防账号枚举），但不会实际发送

生产环境必须设置 `SMS_WEBHOOK_URL`。服务端会向该地址 POST：

```json
{"phone": "+8613800138000", "code": "123456", "purpose": "login"}
```

可选 `Authorization: Bearer $SMS_WEBHOOK_TOKEN`。本地开发未配置网关时，验证码打印在服务端日志；设置 `SMS_EXPOSE_CODE=true`（仅非生产）会通过接口返回 `devCode`，客户端自动填入。

> `docker-compose.yml` 中 `SMS_WEBHOOK_URL` 为必填；生产环境使用 console provider 会拒绝启动。

验证：

```bash
curl -X POST http://localhost:3459/api/sms/send-code \
  -H "Content-Type: application/json" -d '{"phone":"+8613800138000"}'

curl -X POST http://localhost:3459/api/sms/verify-code \
  -H "Content-Type: application/json" \
  -d '{"phone":"+8613800138000","code":"<收到的验证码>"}'
```

## TURN 中继（coturn）

信令服务器内置 TURN 短期凭证签发：客户端登录后请求 `GET /api/turn-credentials`（Bearer JWT），服务端用 `TURN_SECRET` 做 HMAC-SHA1 生成 `username`/`credential`。coturn 使用同一个 secret 校验，凭证默认 1 小时过期。

### 必填环境变量

| 变量 | 说明 |
|------|------|
| `TURN_SECRET` | 与 coturn `static-auth-secret` 一致，至少 32 位随机字符串 |
| `TURN_URLS` | 手机可达的中继地址，逗号分隔：`turn:turn.example.com:3478?transport=udp,turn:turn.example.com:3478?transport=tcp` |
| `TURN_TTL` | 凭证有效期（秒），默认 `3600` |
| `TURN_REALM` | coturn realm，默认 `talktranslate` |
| `TURN_EXTERNAL_IP` | 云主机「私网 IP + NAT 公网 IP」时填公网 IP |

启动示例：

```bash
export JWT_SECRET=$(openssl rand -hex 32)
export TURN_SECRET=$(openssl rand -hex 32)
export TURN_URLS="turn:turn.example.com:3478?transport=udp,turn:turn.example.com:3478?transport=tcp"
docker compose -f server/docker-compose.yml up -d
```

> `TURN_URLS` 必须填手机能访问的公网地址，不能填容器名或 `localhost`。

### 防火墙

```bash
ufw allow 3478/tcp
ufw allow 3478/udp
ufw allow 49160:49200/udp   # coturn 中继端口范围
```

### 云主机 NAT

若云主机使用私网 IP、由云平台映射公网 IP，取消 `docker-compose.yml` 中这一行注释并填公网 IP：

```yaml
- "--external-ip=${TURN_EXTERNAL_IP}"
```

### 启用 TLS（推荐公网使用）

1. 准备证书（如 Let's Encrypt `fullchain.pem` / `privkey.pem`）。
2. 在 coturn 服务挂载证书，并修改 command：去掉 `--no-tls`、`--no-dtls`，追加：

```yaml
- "--cert=/etc/coturn/cert.pem"
- "--pkey=/etc/coturn/key.pem"
- "--tls-listening-port=5349"
```

3. 暴露 `5349/tcp` 与 `5349/udp`，并把 `TURN_URLS` 改为 `turns:turn.example.com:5349?transport=tcp`。

### 验证

```bash
# 用注册/登录拿到的 token 请求
curl -H "Authorization: Bearer <token>" http://<host>:3459/api/turn-credentials
# 期望: {"ok":true,"turn":true,...}

# 客户端侧可查看 CallService.iceStats：
# relay 候选数量及 relayUsed=true 表示媒体确实走了中继
```

客户端登录后自动拉取；拉取失败或服务端未配置 TURN 时回落 STUN，不阻断通话。

## 可观测性与限流

服務端日誌為 **每行一個 JSON**，便於 Loki / ELK / CloudWatch 收集。

| 變量 | 說明 |
|------|------|
| `LOG_LEVEL` | `debug` / `info` / `warn` / `error`，默認 `info` |

- 每個 HTTP 回應都帶 `X-Request-Id`（客戶端可自帶同名標頭覆蓋），日誌含 method、path、status、耗時、IP，手機號只保留前 3 後 2 位。
- WebSocket 連線有獨立的 `connectionId`，記錄連接、認證、註冊、斷開與消息處理失敗。
- 內建限流（單實例記憶體計數）：
  - 全部 `/api/*`：每 IP **300 次/分鐘**
  - 認證端點（register/login/sms/forgot-password/reset-password）：每 IP **60 次/分鐘**
  - 每條 WebSocket 連線：**120 條消息/10 秒**
- 超限回 `429`，附 `Retry-After`、`RateLimit-Limit`、`RateLimit-Remaining`、`RateLimit-Reset` 標頭。
- 多實例部署時各節點獨立計數；若需要全局限流，可把 `rate_limit.js` 的儲存換成 Redis INCR。

## Nginx 反代 + WSS

仓库提供两份配置：

| 文件 | 用途 |
|------|------|
| `server/nginx.conf` | 主机直接安装 Nginx |
| `server/nginx.compose.conf.template` + `server/docker-compose.tls.yml` | Docker Compose 叠加 |

两者都会：

- 80 → 443 跳转，保留 `/.well-known/acme-challenge/` 校验路径
- `/ws` WebSocket 升级、关闭缓冲、3600s 读写超时
- `/api/` 反代 REST
- TLS 1.2+、HSTS、安全响应头

### 前置条件

- 域名 A 记录已指向服务器公网 IP
- 防火墙放行 80/443
- 信令服务 3459 建议只对 Nginx 本机/内网开放

### 先签发证书（两种方式通用）

```bash
sudo apt install certbot
sudo systemctl stop nginx 2>/dev/null || true
sudo certbot certonly --standalone -d call.example.com
sudo mkdir -p /var/www/certbot
```

证书位于 `/etc/letsencrypt/live/call.example.com/`。

### 方式 A：主机 Nginx

```bash
sudo apt install nginx
sudo sed 's/call.example.com/你的域名/g' server/nginx.conf \
  | sudo tee /etc/nginx/sites-available/talktranslate
sudo ln -sf /etc/nginx/sites-available/talktranslate /etc/nginx/sites-enabled/talktranslate
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

### 方式 B：Docker Compose

```bash
export SERVER_NAME=call.example.com
export LETSENCRYPT_DIR=/etc/letsencrypt
docker compose -f server/docker-compose.yml \
               -f server/docker-compose.tls.yml up -d
```

容器把 `server/certbot-webroot` 挂载到 `/var/www/certbot`，续期可直接使用 webroot 校验。

### 证书续期

```bash
# 主机 Nginx
sudo certbot renew --webroot -w /var/www/certbot \
  --deploy-hook "systemctl reload nginx"

# Docker 方式
sudo certbot renew --webroot -w <仓库路径>/server/certbot-webroot \
  --deploy-hook "docker exec talktranslate-nginx nginx -s reload"
```

Let's Encrypt 证书有效期 90 天，certbot 安装时通常已带 systemd timer；请确认 `systemctl list-timers | grep certbot`。

### 客户端配置

- App 服务器地址填 `wss://call.example.com/ws`
- REST 地址由客户端自动推导为 `https://call.example.com/api/...`
- 不要再使用 `ws://IP:3459`（明文且暴露信令端口）

### 验证

```bash
curl -I https://call.example.com/api/health
# 期望 HTTP/2 200，并带 strict-transport-security

# WebSocket 握手（需要 websocat）
websocat wss://call.example.com/ws
```

## 防火墙配置

```bash
# 开放端口
ufw allow 80
ufw allow 443
# TURN（如启用）
ufw allow 3478/tcp
ufw allow 3478/udp
ufw allow 49160:49200/udp

# 信令服务只给本机 Nginx 使用，禁止公网直连明文 WebSocket
ufw deny 3459
# 或云服务商安全组: 只放行 TCP 80/443 与 TURN 端口
```

## 验证部署

```bash
# 健康检查
curl http://localhost:3459/api/health
# 输出: {"ok":true,"instance":"node_...","uptime":...}

# 注册测试用户
curl -X POST http://localhost:3459/api/register \
  -H "Content-Type: application/json" \
  -d '{"username":"test","phone":"13800000000","password":"123456"}'

# 登录获取 JWT token
curl -X POST http://localhost:3459/api/login \
  -H "Content-Type: application/json" \
  -d '{"phone":"13800000000","password":"123456"}'
# 返回中包含 token 字段

# 验证 token
curl http://localhost:3459/api/me \
  -H "Authorization: Bearer <你的token>"
```

## WebSocket 认证流程

客户端连接后，第一条消息必须发送 auth：

```json
{"type": "auth", "token": "<登录时获取的JWT token>"}
```

成功响应：
```json
{"type": "auth_ok", "user": {"id": "...", "username": "...", "phone": "..."}}
```

认证成功后，再发送 `register` 注册手机号在线。`register.phone` 必须与 JWT 中的 `phone` 完全一致，否则服务端拒绝。

> 本地联调如需查看密码重置验证码，可设置 `EXPOSE_RESET_CODE=true` 启动服务端；生产环境禁止开启，也不应回传验证码。

## 客户端配置

手机端 App 中：
1. 打开 App → 连续点击 Logo 5 次 → 开发者模式
2. 输入服务器地址: `ws://<你的VPS公网IP>:3459`
3. 或使用 WSS: `wss://<你的域名>/ws`

## 生产环境建议

| 配置 | 建议 |
|------|------|
| JWT 密钥 | 环境变量 `JWT_SECRET`，至少 32 位随机字符串；`NODE_ENV=production` 时拒绝默认密钥启动 |
| 短信 | `SMS_WEBHOOK_URL` 指向短信网关；生产禁用 console provider |
| 反向代理 | Nginx + WSS (WebSocket Secure) |
| SSL | Let's Encrypt (certbot) |
| 数据库 | PostgreSQL 独立部署（非 Docker）做持久化；启动自动迁移 |
| Redis | 独立部署 + 密码认证 |
| 监控 | PM2 + 系统监控 |
| 日志 | PM2 日志 + logrotate |
| 端口 | 443 (WSS) / 3459 (WS 内网) |
