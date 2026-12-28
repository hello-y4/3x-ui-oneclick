#!/usr/bin/env bash
# VPS 系统优化（Debian/Ubuntu，root 运行）
#   bash <(curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/vps-optimize.sh)
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "请用 root 运行"; exit 1; }
command -v apt-get >/dev/null || { echo "只支持 Debian/Ubuntu（apt）"; exit 1; }

log() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }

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

do_bbr() {
  log "开启 BBR"
  modprobe tcp_bbr 2>/dev/null || true
  cat > /etc/sysctl.d/99-bbr.conf <<'SYSCTL'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
SYSCTL
  sysctl -p /etc/sysctl.d/99-bbr.conf >/dev/null 2>&1 || true
  log "拥塞控制: $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 未知)"
}

do_upgrade() {
  log "系统更新 apt update + upgrade"
  apt-get update -y
  apt-get upgrade -y -o Dpkg::Options::=--force-confold
}

do_tz() {
  log "设置上海时区与时间同步"
  timedatectl set-timezone Asia/Shanghai 2>/dev/null \
    || ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
  systemctl enable --now systemd-timesyncd >/dev/null 2>&1 || true
  timedatectl set-ntp true 2>/dev/null || true
  log "当前时间: $(date '+%F %T %Z')"
}

do_swap_add() {
  if swapon --show --noheadings 2>/dev/null | grep -q .; then
    log "已有 Swap，跳过: $(swapon --show --noheadings | awk '{print $1, $3}')"
    return
  fi
  local size="${SWAP_SIZE:-}"
  if [[ -z "$size" ]]; then
    ui_ask "Swap 大小 GB"
    printf ' %s（自定义输入 / 回车 2G）%s: ' "$C_DIM" "$C_RESET"
    read -r size || true
    size="${size:-2}"
  fi
  [[ "$size" =~ ^[0-9]+$ ]] && (( size >= 1 && size <= 64 )) \
    || { echo "Swap 大小应为 1-64 的整数 GB"; return 1; }
  log "添加 Swap ${size}G"
  rm -f /swapfile
  fallocate -l "${size}G" /swapfile 2>/dev/null \
    || dd if=/dev/zero of=/swapfile bs=1M count=$((size*1024)) status=none
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  log "Swap 已启用: $(free -h | awk '/Swap/{print $2}')"
}

do_swap_del() {
  log "删除 Swap"
  swapoff -a 2>/dev/null || true
  sed -i '/^\/swapfile /d' /etc/fstab
  rm -f /swapfile
  log "Swap 已删除"
}

do_firewall() {
  log "开放本机全部端口（iptables/ip6tables INPUT+FORWARD ACCEPT，重启自动恢复）"
  for ipt in iptables ip6tables; do
    command -v "$ipt" >/dev/null || continue
    for chain in INPUT FORWARD; do
      "$ipt" -C "$chain" -j ACCEPT 2>/dev/null || "$ipt" -I "$chain" 1 -j ACCEPT || true
    done
    "$ipt" -P INPUT ACCEPT 2>/dev/null || true
    "$ipt" -P FORWARD ACCEPT 2>/dev/null || true
    "$ipt" -P OUTPUT ACCEPT 2>/dev/null || true
  done
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow 1:65535/tcp >/dev/null 2>&1 || true
    ufw allow 1:65535/udp >/dev/null 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=1-65535/tcp >/dev/null 2>&1 || true
    firewall-cmd --permanent --add-port=1-65535/udp >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  cat >/etc/systemd/system/open-all-ports.service <<'UNIT'
[Unit]
Description=Open all local firewall ports
After=network-pre.target
Before=network.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for ipt in iptables ip6tables; do command -v $ipt >/dev/null || continue; for c in INPUT FORWARD; do $ipt -C $c -j ACCEPT 2>/dev/null || $ipt -I $c 1 -j ACCEPT; done; $ipt -P INPUT ACCEPT; $ipt -P FORWARD ACCEPT; $ipt -P OUTPUT ACCEPT; done'

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable open-all-ports >/dev/null 2>&1 || true
  log "本机端口已全开；云安全组不在机器内，仍需在云控制台放行对应端口"
}

while true; do
  ui_title "VPS 系统优化"
  ui_opt 1 "开启 BBR" ""
  ui_opt 2 "系统更新" "apt upgrade"
  ui_opt 3 "上海时区 + 时间同步" ""
  ui_opt 4 "添加 Swap 虚拟内存" ""
  ui_opt 5 "删除 Swap 虚拟内存" ""
  ui_opt 6 "开放本机防火墙全部端口" ""
  ui_opt 7 "全部执行" "1+2+3+6，Swap 除外" "" "$C_GREEN"
  ui_opt 0 "退出" ""
  ui_line
  ui_ask "输入 0-7"
  printf ': '
  read -r ans || break
  case "$ans" in
    1) do_bbr ;;
    2) do_upgrade ;;
    3) do_tz ;;
    4) do_swap_add ;;
    5) do_swap_del ;;
    6) do_firewall ;;
    7) do_bbr; do_upgrade; do_tz; do_firewall ;;
    0) break ;;
    *) printf '  %s请输入 0-7%s\n' "$C_RED" "$C_RESET" ;;
  esac
done
