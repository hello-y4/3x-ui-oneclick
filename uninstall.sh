#!/usr/bin/env bash
# 卸载脚本
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
set -u
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m' C_BOLD=$'\033[1m' C_DIM=$'\033[2m'
  C_CYAN=$'\033[1;36m' C_GREEN=$'\033[1;32m' C_YELLOW=$'\033[1;33m' C_RED=$'\033[1;31m'
else
  C_RESET="" C_BOLD="" C_DIM="" C_CYAN="" C_GREEN="" C_YELLOW="" C_RED=""
fi
ui_line()  { printf '%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$C_CYAN" "$C_RESET"; }
ui_title() { printf '\n'; ui_line; printf '  %s%s%s\n' "$C_BOLD" "$1" "$C_RESET"; ui_line; }
ui_opt() { # $1=编号 $2=标题 $3=说明 $4=徽标(可空) $5=编号颜色(默认黄)
  printf '  %s[%s]%s %s%s%s' "${5:-$C_YELLOW}" "$1" "$C_RESET" "$C_BOLD" "$2" "$C_RESET"
  [[ -n "${4:-}" ]] && printf ' %s（%s）%s' "$C_GREEN" "$4" "$C_RESET"
  printf '\n'
  if [[ -n "${3:-}" ]]; then printf '      %s%s%s\n' "$C_DIM" "$3" "$C_RESET"; fi
  return 0
}
ui_ask() { printf '  %s›%s %s%s%s' "$C_CYAN" "$C_RESET" "$C_BOLD" "$1" "$C_RESET"; }

ui_title "请选择卸载项"
ui_opt 1 "卸载 3x-ui" "面板+节点+证书+汇总"
ui_opt 2 "卸载 cloudflared" "Tunnel"
ui_opt 3 "卸载 Web UI" ""
ui_opt 4 "全选" "全部卸载" "" "$C_RED"
ui_opt 0 "取消" "" "默认" "$C_GREEN"
ui_line
ui_ask "选择"
printf ' %s[0-4]%s: ' "$C_GREEN" "$C_RESET"
read -r choice

uninstall_xui() {
  if command -v ufw >/dev/null && [ -f /etc/3x-ui-oneclick/ufw-rules.txt ]; then
    while read -r _rule; do
      [ -n "$_rule" ] && ufw delete allow "$_rule" >/dev/null 2>&1 || true
    done </etc/3x-ui-oneclick/ufw-rules.txt
    rm -f /etc/3x-ui-oneclick/ufw-rules.txt
    echo "ufw 放行规则已清理（只删脚本新建记录）"
  fi
  systemctl disable --now x-ui 2>/dev/null || true
  rm -rf /usr/local/x-ui /etc/x-ui /usr/bin/x-ui /etc/systemd/system/x-ui.service
  # 恢复安装前被接管的原 unit（持久备份）
  if [ -f /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig ]; then
    cp -a /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig /etc/systemd/system/x-ui.service && echo "已恢复安装前的 x-ui.service"
  fi
  # Web UI 的 HTTPS 证书也在 /etc/ssl/node，Web UI 还在时保留证书
  if [ -f /etc/systemd/system/3x-ui-web.service ]; then
    echo "保留 /etc/ssl/node（Web UI HTTPS 证书）"
  else
    rm -rf /etc/ssl/node
  fi
  rm -f /etc/3x-ui-oneclick/ufw-ports-pending.txt
  rm -f /root/3x-ui-dual-summary.txt
  printf '%s[+]%s 3x-ui 已卸载\n' "$C_GREEN" "$C_RESET"
}
uninstall_cloudflared() {
  # 复用已有 Tunnel 安装时写了标记：cloudflared 是原有服务，卸载不删
  if [ -f /etc/3x-ui-oneclick/reused-tunnel ]; then
    echo "检测到复用已有 Tunnel：保留 cloudflared 服务与 /etc/cloudflared 不动"
    printf '%s[+]%s cloudflared 已保留（复用已有 Tunnel）\n' "$C_GREEN" "$C_RESET"
    return 0
  fi
  systemctl disable --now cloudflared 2>/dev/null || true
  cloudflared service uninstall 2>/dev/null || true
  rm -rf /etc/cloudflared /root/.cloudflared
  if [ -f /etc/3x-ui-oneclick/unit-backup/cloudflared.service.orig ]; then
    cp -a /etc/3x-ui-oneclick/unit-backup/cloudflared.service.orig /etc/systemd/system/cloudflared.service && echo "已恢复安装前的 cloudflared.service"
  fi
  rm -f /etc/apt/sources.list.d/cloudflared.list
  printf '%s[+]%s cloudflared 已卸载\n' "$C_GREEN" "$C_RESET"
}
uninstall_web() {
  systemctl disable --now 3x-ui-web 2>/dev/null || true
  rm -rf /root/3x-ui-oneclick /etc/systemd/system/3x-ui-web.service
  printf '%s[+]%s Web UI 已卸载\n' "$C_GREEN" "$C_RESET"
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
