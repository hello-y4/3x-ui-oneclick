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

# 恢复失败收集：任一失败都保留对应备份，不无条件删恢复依据，最后非零退出
UNINSTALL_FAILS=()
ufail() { UNINSTALL_FAILS+=("$1"); printf '%s[!]%s 卸载恢复失败: %s\n' "$C_YELLOW" "$C_RESET" "$1" >&2; }

# 恢复安装前被接管的原 unit：文件 + 原 enabled/active 状态。
# $1=服务名。成功（含原本不存在且已清脚本 unit）返回 0；失败保留备份返回 1。
restore_unit_orig() {
  local svc="$1" bak_dir=/etc/3x-ui-oneclick/unit-backup
  local orig="$bak_dir/$svc.service.orig" state="$bak_dir/$svc.service.state"
  local unit="/etc/systemd/system/$svc.service"
  local en="" ac="" frag=""
  if [[ -f "$state" ]]; then
    IFS=$'\t' read -r en ac frag <"$state" || true
  fi
  # 无备份也无状态记录：旧版本安装的，unit 按脚本自有处理（调用方已删/将删）
  [[ -e "$orig" || -L "$orig" || -n "$en" ]] || return 0
  local ok=1
  if [[ -e "$orig" || -L "$orig" ]]; then
    # 先复制到同目录临时名验证，再原子替换，避免复制失败把现 unit 也弄没
    if cp -a "$orig" "$unit.restore-tmp" 2>/dev/null && mv "$unit.restore-tmp" "$unit"; then
      echo "已恢复安装前的 $svc.service 文件"
    else
      rm -f "$unit.restore-tmp"
      ufail "恢复原 unit 文件 $unit（备份保留 $orig）"; ok=0
    fi
  else
    # 原本无 unit 文件（not-found/masked/linked 等）：删脚本 unit，按状态重建
    rm -f "$unit" || { ufail "删除脚本 unit $unit"; ok=0; }
  fi
  systemctl daemon-reload >/dev/null 2>&1 || { ufail "systemctl daemon-reload（$svc）"; ok=0; }
  # 恢复原 enabled 状态
  case "$en" in
    enabled) systemctl unmask "$svc" >/dev/null 2>&1 || true
      systemctl enable "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc enabled"; ok=0; } ;;
    enabled-runtime) systemctl enable --runtime "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc enabled-runtime"; ok=0; } ;;
    disabled) systemctl disable "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc disabled"; ok=0; } ;;
    masked) systemctl mask "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc masked"; ok=0; } ;;
    masked-runtime) systemctl mask --runtime "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc masked-runtime"; ok=0; } ;;
    linked|linked-runtime)
      local link_dir=/etc/systemd/system
      [[ "$en" == linked-runtime ]] && link_dir=/run/systemd/system
      if [[ -n "$frag" && -f "$frag" && "$frag" != "$link_dir/$svc.service" ]]; then
        ln -sf "$frag" "$link_dir/$svc.service" || { ufail "恢复 $svc $en 链接"; ok=0; }
        systemctl daemon-reload >/dev/null 2>&1 || true
      elif [[ -e "$orig" || -L "$orig" ]]; then
        : # 原链接文件已由 orig 恢复
      else
        ufail "恢复 $svc $en：FragmentPath 不可用（${frag:-空}）"; ok=0
      fi ;;
    not-found|"") systemctl disable "$svc" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/multi-user.target.wants/$svc.service" ;;
    *) ufail "服务 $svc 原状态 $en 无完整恢复策略（static/indirect/generated/transient，未强行改动）"; ok=0 ;;
  esac
  # 恢复原 active 状态（failed 无法精确还原，按 stop + 清标记）
  case "$ac" in
    active|activating) systemctl restart "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc 运行状态（原 active）"; ok=0; } ;;
    inactive|failed|deactivating|"") systemctl stop "$svc" >/dev/null 2>&1 || true
      [[ "$ac" == failed ]] && systemctl reset-failed "$svc" >/dev/null 2>&1 || true ;;
    *) ufail "服务 $svc 原运行状态 $ac 无法精确恢复"; ok=0 ;;
  esac
  if [[ "$ok" == 1 ]]; then
    # 全部恢复成功才删备份
    rm -f "$orig" "$state"
    rmdir "$bak_dir" 2>/dev/null || true
    echo "已恢复 $svc 原状态（${en:-not-found}/${ac:-inactive}）"
    return 0
  fi
  echo "保留 $svc 恢复备份：$bak_dir（修复后可手动恢复，勿删）" >&2
  return 1
}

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
    local _ufw_ok=1 _rule
    while read -r _rule; do
      [ -n "$_rule" ] || continue
      ufw delete allow "$_rule" >/dev/null 2>&1 || { ufail "ufw 删除规则 $_rule"; _ufw_ok=0; }
    done </etc/3x-ui-oneclick/ufw-rules.txt
    if [[ "$_ufw_ok" == 1 ]]; then
      rm -f /etc/3x-ui-oneclick/ufw-rules.txt
      echo "ufw 放行规则已清理（只删脚本新建记录）"
    else
      echo "保留 UFW 规则记录 /etc/3x-ui-oneclick/ufw-rules.txt（有规则未删成功）" >&2
    fi
  fi
  # unit 所有权：有接管备份或带脚本标记才删；无法确认归属的保留并告警
  local _unit_ok=1
  if [[ -e /etc/systemd/system/x-ui.service || -L /etc/systemd/system/x-ui.service ]]; then
    if [[ -e /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig \
       || -L /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig \
       || -f /etc/3x-ui-oneclick/unit-backup/x-ui.service.state ]] \
       || grep -q '3x-ui-oneclick managed' /etc/systemd/system/x-ui.service 2>/dev/null; then
      systemctl disable --now x-ui 2>/dev/null || true
      rm -f /etc/systemd/system/x-ui.service || { ufail "删除脚本 unit x-ui.service"; _unit_ok=0; }
    else
      ufail "x-ui.service 无法确认归属（无接管备份、无脚本标记），保留不动"
      _unit_ok=0
    fi
  else
    systemctl disable --now x-ui 2>/dev/null || true
  fi
  rm -rf /usr/local/x-ui /etc/x-ui || ufail "删除 x-ui 程序/配置目录"
  if [ -f /etc/3x-ui-oneclick/bin-backup/x-ui.orig ]; then
    cp -a /etc/3x-ui-oneclick/bin-backup/x-ui.orig /usr/bin/x-ui && echo "已恢复安装前的 /usr/bin/x-ui" && rm -f /etc/3x-ui-oneclick/x-ui-bin.sha256 || ufail "恢复原 /usr/bin/x-ui"
  else
    rm -f /usr/bin/x-ui || ufail "删除 /usr/bin/x-ui"
  fi
  # 恢复安装前原 unit 文件与状态（失败保留备份，见 restore_unit_orig）
  [[ "$_unit_ok" == 1 ]] && restore_unit_orig x-ui || true
  # Web UI 的 HTTPS 证书也在 /etc/ssl/node，Web UI 还在时保留证书
  if [ -f /etc/systemd/system/3x-ui-web.service ]; then
    echo "保留 /etc/ssl/node（Web UI HTTPS 证书）"
  else
    rm -rf /etc/ssl/node || ufail "删除证书目录 /etc/ssl/node"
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
  rm -rf /etc/cloudflared /root/.cloudflared || ufail "删除 cloudflared 配置目录"
  restore_unit_orig cloudflared || true
  rm -f /etc/apt/sources.list.d/cloudflared.list
  printf '%s[+]%s cloudflared 已卸载\n' "$C_GREEN" "$C_RESET"
}
uninstall_web() {
  systemctl disable --now 3x-ui-web 2>/dev/null || true
  rm -rf /root/3x-ui-oneclick /etc/systemd/system/3x-ui-web.service || ufail "删除 Web UI 文件"
  printf '%s[+]%s Web UI 已卸载\n' "$C_GREEN" "$C_RESET"
}

case "$choice" in
  1) uninstall_xui ;;
  2) uninstall_cloudflared ;;
  3) uninstall_web ;;
  4) uninstall_xui; uninstall_cloudflared; uninstall_web ;;
  *) echo "已取消"; exit 0 ;;
esac

systemctl daemon-reload >/dev/null 2>&1 || ufail "systemctl daemon-reload"
if (( ${#UNINSTALL_FAILS[@]} > 0 )); then
  printf '%s[!]%s 卸载有 %d 项未完全恢复，相关备份已保留（勿删）：\n' "$C_YELLOW" "$C_RESET" "${#UNINSTALL_FAILS[@]}" >&2
  printf '  - %s\n' "${UNINSTALL_FAILS[@]}" >&2
  echo "Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。" >&2
  exit 1
fi
echo "卸载完成。Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。"
