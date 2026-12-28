#!/usr/bin/env bash
# 一键清理 VPS：卸载后装软件、自定义服务、残留文件，保留系统与 SSH
# 用法: sudo bash clean-vps.sh        先预览清单，确认后清理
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

# 系统必需包白名单（前缀匹配），不在此列的手动安装包会被卸载
KEEP='^(ubuntu-|debian-|linux-|grub|initramfs|systemd|udev|dbus|apt|dpkg|bash|coreutils|util-linux|sudo|openssh|ssh|netplan|networkd|cloud-init|snapd|ca-certificates|openssl|gnupg|libc|gcc|perl|python3|tzdata|locales|keyboard|console|kmod|iproute|iputils|net-tools|dhcp|isc-dhcp|resolvconf|hostname|passwd|login|adduser|base-|dash|grep|sed|gawk|mawk|findutils|tar|gzip|xz|bzip2|procps|psmisc|mount|e2fsprogs|fdisk|parted|cron$|rsyslog|logrotate|ufw$|iptables|nftables|apparmor|unattended|pollinate|landscape|motd|update-notifier|fwupd|thermald|multipath|open-iscsi|mdadm|lvm2|btrfs|zfs|ntfs|dosfstools|efibootmgr|shim|mokutil|secureboot|vbetool|dmidecode|pciutils|usbutils|lshw|ethtool|wireless|wpasupplicant|avahi|bind9|dnsmasq|chrony|ntp|systemd-timesyncd)'

PKGS=$(apt-mark showmanual 2>/dev/null | grep -Ev "$KEEP" || true)
SVCS=$(ls /etc/systemd/system/*.service 2>/dev/null | xargs -r -n1 basename | grep -Ev '^(ssh|sshd|cloud-|snap|systemd-|dbus|cron|rsyslog|ufw|apparmor|networkd|resolved|timesyncd|getty|serial-getty|multipath|iscsi|mdmonitor|fwupd|thermald|unattended|apt-|dpkg|e2scrub|fstrim|logrotate|man-db|motd|update-notifier|pollinate|landscape|plymouth|grub|kmod|udev|finalrd|open-vm|qemu|amazon|google|walinux|hv-|waagent)' || true)

ui_title "将卸载的软件包"; echo "${PKGS:-（无）}"
ui_title "将删除的自定义服务"; echo "${SVCS:-（无）}"
ui_title "将删除的残留"
echo "/opt/* /usr/local/*（保留系统目录结构） /root 下文件（保留 .ssh） /home/* 下文件"
echo "Docker 数据 /var/lib/docker、定时任务、日志、缓存、swapfile"
echo
ui_line
ui_ask "确认清理？"
printf ' %s输入 yes 继续，其它取消%s: ' "$C_YELLOW" "$C_RESET"
read -r ans
[ "$ans" = "yes" ] || { echo "已取消"; exit 0; }

# 停自定义服务
for s in $SVCS; do systemctl disable --now "$s" 2>/dev/null || true; rm -f "/etc/systemd/system/$s"; done

# 卸载软件包
if [ -n "$PKGS" ]; then
  DEBIAN_FRONTEND=noninteractive apt-get purge -y $PKGS 2>&1 | tail -5
fi
DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y 2>&1 | tail -3
apt-get clean

# Docker 残留
rm -rf /var/lib/docker /var/lib/containerd /etc/docker

# 残留文件（保留 .ssh 和系统骨架）
rm -rf /opt/* /usr/local/bin/* /usr/local/lib/* /usr/local/share/* /usr/local/etc/* 2>/dev/null
find /root -mindepth 1 -maxdepth 1 ! -name '.ssh' -exec rm -rf {} + 2>/dev/null
find /home -mindepth 2 -maxdepth 2 ! -name '.ssh' -exec rm -rf {} + 2>/dev/null
rm -rf /tmp/* /var/tmp/* /var/log/*.gz /var/log/*.1 2>/dev/null
journalctl --vacuum-size=50M >/dev/null 2>&1 || true

# 定时任务
crontab -r 2>/dev/null || true
rm -f /etc/cron.d/* 2>/dev/null
ls /etc/cron.daily >/dev/null 2>&1 && find /etc/cron.daily -type f ! -name 'apt-compat' ! -name 'dpkg' ! -name 'logrotate' ! -name 'man-db' ! -name 'passwd' -delete 2>/dev/null

# swapfile
if grep -q swapfile /etc/fstab 2>/dev/null; then
  swapoff /swapfile 2>/dev/null || true
  sed -i '/swapfile/d' /etc/fstab
  rm -f /swapfile
fi

# 还原 sysctl 追加的 BBR 等行
sed -i '/net.core.default_qdisc/d;/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf 2>/dev/null

systemctl daemon-reload
echo
echo "清理完成。建议重启一次: reboot"
echo "SSH 密钥和系统包已保留。"
