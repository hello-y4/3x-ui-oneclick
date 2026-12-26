#!/usr/bin/env bash
# 3x-ui Web UI 一键安装（VPS，Node + systemd）
# 用法: bash <(curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/web/install-web.sh)
# 自定义端口: PORT=8443 bash <(curl -fsSL .../install-web.sh)
set -euo pipefail
PORT="${PORT:-8443}"
DIR="${DIR:-/root/3x-ui-oneclick}"

rm -f /etc/apt/sources.list.d/cloudflared.list
apt-get update
apt-get install -y nodejs npm git
if [[ -d "$DIR/.git" ]]; then
  git -C "$DIR" pull --ff-only
else
  git clone https://github.com/hello-y4/3x-ui-oneclick.git "$DIR"
fi
cd "$DIR/web"
npm install --omit=dev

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
sleep 1
systemctl --no-pager -n 5 status 3x-ui-web || true
echo
echo "Web UI 已启动: http://127.0.0.1:$PORT"
echo "ADMIN_TOKEN: $(cat "$DIR/web/.admin-token" 2>/dev/null || echo '看 journalctl -u 3x-ui-web')"
echo "下一步: Cloudflare Tunnel 路由 你的域名 -> http://localhost:$PORT，再加 Access。"
