#!/usr/bin/env bash
# VPS 系统优化（Debian/Ubuntu，root 运行）
#   bash <(curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/vps-optimize.sh)
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "请用 root 运行"; exit 1; }
command -v apt-get >/dev/null || { echo "只支持 Debian/Ubuntu（apt）"; exit 1; }
if [[ -t 1 ]]; then C_R=$'\033[0m' C_B=$'\033[1m' C_D=$'\033[2m' C_C=$'\033[1;36m' C_G=$'\033[1;32m' C_Y=$'\033[1;33m' C_RED=$'\033[1;31m'
else C_R="" C_B="" C_D="" C_C="" C_G="" C_Y="" C_RED=""; fi
log()  { printf '%s[+]%s %s\n' "$C_G" "$C_R" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_R" "$*" >&2; }
ui_title() { printf '\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n  %s%s%s\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' \
  "$C_C" "$C_R" "$C_B" "$1" "$C_R" "$C_C" "$C_R"; }
ui_opt() { printf '  %s[%s]%s %s%s%s' "${4:-$C_Y}" "$1" "$C_R" "$C_B" "$2" "$C_R"
  [[ -n "${3:-}" ]] && printf '      %s%s%s' "$C_D" "$3" "$C_R"; printf '\n'; }
ui_ask() { printf '  %s›%s %s%s%s' "$C_C" "$C_R" "$C_B" "$1" "$C_R"; }
do_bbr() {
  log "开启 BBR"
  modprobe tcp_bbr 2>/dev/null || true
  printf 'net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\n' \
    > /etc/sysctl.d/99-bbr.conf || { warn "写 99-bbr.conf 失败"; return 1; }
  sysctl -p /etc/sysctl.d/99-bbr.conf >/dev/null 2>&1 || true
  local cur; cur="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 未知)"
  [[ "$cur" == bbr ]] || { warn "BBR 未生效（当前 $cur，内核可能不支持）"; return 1; }
  log "拥塞控制: $cur"
}
do_upgrade() { log "系统更新 apt update + upgrade"
  apt-get update -y || { warn "apt update 失败"; return 1; }
  apt-get upgrade -y -o Dpkg::Options::=--force-confold || { warn "apt upgrade 失败"; return 1; }; }
do_tz() {
  log "设置上海时区与时间同步"
  timedatectl set-timezone Asia/Shanghai 2>/dev/null \
    || ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
    || { warn "设置时区失败"; return 1; }
  local tz; tz="$(timedatectl show -p Timezone --value 2>/dev/null || readlink /etc/localtime 2>/dev/null || echo 未知)"
  [[ "$tz" == *Asia/Shanghai ]] || { warn "时区实测不符（$tz）"; return 1; }
  systemctl enable --now systemd-timesyncd >/dev/null 2>&1 || true
  timedatectl set-ntp true 2>/dev/null \
    || warn "NTP 未开启（可能已用 chrony 等其它同步服务）"
  log "当前时间: $(date '+%F %T %Z')"
}
do_swap_add() {
  swapon --show --noheadings 2>/dev/null | grep -q . && { log "已有 Swap，跳过: $(swapon --show --noheadings | awk '{print $1, $3}')"; return 0; }
  local size="${SWAP_SIZE:-}"
  if [[ -z "$size" ]]; then
    ui_ask "Swap 大小 GB"; printf ' %s（自定义输入 / 回车 2G）%s: ' "$C_D" "$C_R"
    read -r size || size=""; size="${size:-2}"
  fi
  [[ "$size" =~ ^[1-9][0-9]?$ ]] && (( 10#$size <= 64 )) \
    || { warn "Swap 大小应为 1-64 的整数 GB"; return 1; }
  log "添加 Swap ${size}G"
  [[ -d /swapfile && ! -L /swapfile ]] && { warn "/swapfile 是目录，未动"; return 1; }
  rm -f /swapfile || { warn "删除旧 /swapfile 失败"; return 1; }
  if ! { fallocate -l "${size}G" /swapfile 2>/dev/null \
      || dd if=/dev/zero of=/swapfile bs=1M count=$((10#$size*1024)) status=none; } \
      || ! chmod 600 /swapfile || ! mkswap /swapfile >/dev/null || ! swapon /swapfile; then
    rm -f /swapfile; warn "Swap 创建/启用失败，已清理半成品"; return 1
  fi
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab \
    || { warn "Swap 已启用但写 fstab 失败（重启后不自动挂载）"; return 1; }
  log "Swap 已启用: $(free -h | awk '/Swap/{print $2}')"
}
do_swap_del() {
  log "删除 Swap（只删 /swapfile，其它 swap 分区不动）"
  awk '$1=="/swapfile"{f=1} END{exit !f}' /proc/swaps 2>/dev/null && { swapoff /swapfile || { warn "swapoff 失败（仍在用），未删除"; return 1; }; }
  sed -i '/^\/swapfile /d' /etc/fstab || { warn "改 fstab 失败"; return 1; }
  rm -f /swapfile || { warn "删除 /swapfile 失败"; return 1; }
  log "Swap 已删除"
}
do_firewall() {
  log "开放本机全部端口（iptables/ip6tables INPUT+FORWARD ACCEPT，重启自动恢复）"
  local rc=0 ipt chain
  for ipt in iptables ip6tables; do
    command -v "$ipt" >/dev/null || continue
    for chain in INPUT FORWARD; do
      "$ipt" -C "$chain" -j ACCEPT 2>/dev/null || "$ipt" -I "$chain" 1 -j ACCEPT \
        || { warn "$ipt $chain 放行失败"; rc=1; }
    done
    for chain in INPUT FORWARD OUTPUT; do "$ipt" -P "$chain" ACCEPT 2>/dev/null || true; done
  done
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow 1:65535/tcp >/dev/null 2>&1 && ufw allow 1:65535/udp >/dev/null 2>&1 \
      || { warn "ufw 放行失败"; rc=1; }
  fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=1-65535/tcp >/dev/null 2>&1 \
      && firewall-cmd --permanent --add-port=1-65535/udp >/dev/null 2>&1 \
      && firewall-cmd --reload >/dev/null 2>&1 || { warn "firewalld 放行失败"; rc=1; }
  fi
  cat >/etc/systemd/system/open-all-ports.service <<'UNIT' || { warn "写 open-all-ports.service 失败"; return 1; }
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
  systemctl daemon-reload || { warn "daemon-reload 失败"; return 1; }
  systemctl enable open-all-ports >/dev/null 2>&1 \
    && [[ "$(systemctl is-enabled open-all-ports 2>/dev/null)" == enabled ]] \
    || { warn "open-all-ports 开机自启未生效"; rc=1; }
  (( rc == 0 )) && log "本机端口已全开；云安全组不在机器内，仍需在云控制台放行对应端口"
  return $rc
}
run() { "$@" || warn "上一步未完全成功（见上）"; }
while true; do
  ui_title "VPS 系统优化"
  ui_opt 1 "开启 BBR"; ui_opt 2 "系统更新" "apt upgrade"
  ui_opt 3 "上海时区 + 时间同步"; ui_opt 4 "添加 Swap 虚拟内存"
  ui_opt 5 "删除 Swap 虚拟内存"; ui_opt 6 "开放本机防火墙全部端口"
  ui_opt 7 "全部执行" "1+2+3+6，Swap 除外" "$C_G"; ui_opt 0 "退出"
  printf '%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$C_C" "$C_R"
  ui_ask "输入 0-7"; printf ': '
  read -r ans || break
  case "$ans" in
    1) run do_bbr ;; 2) run do_upgrade ;; 3) run do_tz ;;
    4) run do_swap_add ;; 5) run do_swap_del ;; 6) run do_firewall ;;
    7) run do_bbr; run do_upgrade; run do_tz; run do_firewall ;;
    0) break ;;
    *) printf '  %s请输入 0-7%s\n' "$C_RED" "$C_R" ;;
  esac
done
