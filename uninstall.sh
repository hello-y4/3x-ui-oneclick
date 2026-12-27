#!/usr/bin/env bash
# 卸载脚本
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
set -u
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }

echo "1) 卸载 3x-ui（面板+节点+证书+汇总）"
echo "2) 卸载 cloudflared（Tunnel）"
echo "3) 卸载 Web UI"
echo "4) 全选（全部卸载）"
echo "0) 取消"
read -r -p "选择 [0-4]: " choice

uninstall_xui() {
  systemctl disable --now x-ui 2>/dev/null || true
  rm -rf /usr/local/x-ui /etc/x-ui /usr/bin/x-ui /etc/systemd/system/x-ui.service
  # Web UI 的 HTTPS 证书也在 /etc/ssl/node，Web UI 还在时保留证书
  if [ -f /etc/systemd/system/3x-ui-web.service ]; then
    echo "保留 /etc/ssl/node（Web UI HTTPS 证书）"
  else
    rm -rf /etc/ssl/node
  fi
  rm -f /root/3x-ui-dual-summary.txt
  echo "3x-ui 已卸载"
}
uninstall_cloudflared() {
  systemctl disable --now cloudflared 2>/dev/null || true
  cloudflared service uninstall 2>/dev/null || true
  rm -rf /etc/cloudflared /root/.cloudflared
  rm -f /etc/apt/sources.list.d/cloudflared.list
  echo "cloudflared 已卸载"
}
uninstall_web() {
  systemctl disable --now 3x-ui-web 2>/dev/null || true
  rm -rf /root/3x-ui-oneclick /etc/systemd/system/3x-ui-web.service
  echo "Web UI 已卸载"
}

case "$choice" in
  1) uninstall_xui ;;
  2) uninstall_cloudflared ;;
  3) uninstall_web ;;
  4) uninstall_xui; uninstall_cloudflared; uninstall_web ;;
  *) echo "已取消"; exit 0 ;;
esac

systemctl daemon-reload
echo "卸载完成。Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。"
