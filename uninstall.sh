#!/usr/bin/env bash
# 卸载 3x-ui + cloudflared + Web UI（可选）
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
set -u
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }

echo "将卸载: x-ui 面板、cloudflared、节点证书、搭建汇总"
read -r -p "确认卸载 y=卸载 / n=取消 [y/N]: " ans
[ "$ans" = "y" ] || [ "$ans" = "Y" ] || { echo "已取消"; exit 0; }

systemctl disable --now x-ui 2>/dev/null || true
systemctl disable --now cloudflared 2>/dev/null || true
cloudflared service uninstall 2>/dev/null || true
rm -rf /usr/local/x-ui /etc/x-ui /usr/bin/x-ui /etc/systemd/system/x-ui.service
rm -rf /etc/cloudflared /root/.cloudflared
rm -rf /etc/ssl/node /root/3x-ui-dual-summary.txt
rm -f /etc/apt/sources.list.d/cloudflared.list

read -r -p "同时卸载 Web UI y=卸载 / n=保留 [y/N]: " ans2
if [ "$ans2" = "y" ] || [ "$ans2" = "Y" ]; then
  systemctl disable --now 3x-ui-web 2>/dev/null || true
  rm -rf /root/3x-ui-oneclick /etc/systemd/system/3x-ui-web.service
fi

systemctl daemon-reload
echo "卸载完成。Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。"
