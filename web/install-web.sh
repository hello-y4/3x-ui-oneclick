#!/usr/bin/env bash
# 3x-ui Web UI 一键安装（VPS，Node + systemd）
# 用法: bash <(curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/web/install-web.sh)
# 修改端口: PORT=端口 sudo -E bash install-web.sh；不填默认 8787；登录密码首次打开网页设置
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }
PORT="${PORT:-8787}"
DIR="${DIR:-/root/3x-ui-oneclick}"
[[ "$PORT" =~ ^[0-9]+$ ]] && (( 10#$PORT >= 1 && 10#$PORT <= 65535 )) \
  || { echo "PORT 应为 1-65535"; exit 1; }
# DIR 会写进 systemd unit，限定为无空格/换行的绝对路径，防 unit 注入与路径穿越
[[ "$DIR" =~ ^/[A-Za-z0-9._/-]+$ && "$DIR" != *".."* ]] \
  || { echo "DIR 应为无空格的绝对路径"; exit 1; }
if [[ -e "$DIR" && ! -d "$DIR/.git" ]] && [[ -n "$(ls -A "$DIR" 2>/dev/null)" ]]; then
  echo "$DIR 已存在且不是本仓库，换 DIR 或手动处理"; exit 1
fi
rm -f /etc/apt/sources.list.d/cloudflared.list
apt-get update
apt-get install -y nodejs npm git
node_major="$(node -v 2>/dev/null | sed 's/^v\([0-9]*\).*/\1/')"
[[ "$node_major" =~ ^[0-9]+$ ]] && (( node_major >= 18 )) \
  || { echo "Node 版本过低（$(node -v 2>/dev/null || echo 无)，需 >=18），装新版 Node 后重跑"; exit 1; }
if [[ -d "$DIR/.git" ]]; then git -C "$DIR" pull --ff-only
else git clone https://github.com/hello-y4/3x-ui-oneclick.git "$DIR"; fi
cd "$DIR/web"
if [[ -f package-lock.json ]]; then npm ci --omit=dev; else npm install --omit=dev; fi
cat > /etc/systemd/system/3x-ui-web.service <<EOF
[Unit]
Description=3x-ui oneclick web
After=network.target
[Service]
WorkingDirectory=$DIR/web
Environment=PORT=$PORT
Environment=HOST=0.0.0.0
ExecStart=/usr/bin/node server.js
Restart=always
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable 3x-ui-web
systemctl restart 3x-ui-web
for _ in 1 2 3 4 5; do systemctl is-active --quiet 3x-ui-web && break; sleep 1; done
systemctl is-active --quiet 3x-ui-web || { systemctl --no-pager -n 20 status 3x-ui-web || true
  echo "Web UI 启动失败，看上面日志" >&2; exit 1; }
echo
echo "Web UI 已启动: http://127.0.0.1:$PORT"
echo "下一步: Cloudflare Tunnel 路由 你的域名 -> http://localhost:$PORT，再加 Access。"
