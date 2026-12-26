#!/usr/bin/env bash
# VPS 系统优化（Debian/Ubuntu，root 运行）
#   bash <(curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/vps-optimize.sh)
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "请用 root 运行"; exit 1; }
command -v apt-get >/dev/null || { echo "只支持 Debian/Ubuntu（apt）"; exit 1; }

log() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }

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
    read -r -p "Swap 大小 GB（自定义输入 / 回车 2G）: " size || true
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
  echo
  echo "VPS 系统优化："
  echo "  1) 开启 BBR"
  echo "  2) 系统更新 apt upgrade"
  echo "  3) 上海时区 + 时间同步"
  echo "  4) 添加 Swap 虚拟内存"
  echo "  5) 删除 Swap 虚拟内存"
  echo "  6) 开放本机防火墙全部端口"
  echo "  7) 全部执行（1+2+3+6，Swap 除外）"
  echo "  0) 退出"
  read -r -p "输入 0-7: " ans || break
  case "$ans" in
    1) do_bbr ;;
    2) do_upgrade ;;
    3) do_tz ;;
    4) do_swap_add ;;
    5) do_swap_del ;;
    6) do_firewall ;;
    7) do_bbr; do_upgrade; do_tz; do_firewall ;;
    0) break ;;
    *) echo "请输入 0-7" ;;
  esac
done
