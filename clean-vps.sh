#!/usr/bin/env bash
# 一键清理 VPS：卸载后装软件、自定义服务、残留文件，保留系统与 SSH
# 用法: sudo bash clean-vps.sh        先预览清单，确认后清理
set -uo pipefail
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }
if [[ -t 1 ]]; then C_R=$'\033[0m' C_B=$'\033[1m' C_D=$'\033[2m' C_C=$'\033[1;36m' C_Y=$'\033[1;33m'
else C_R="" C_B="" C_D="" C_C="" C_Y=""; fi
ui_title() { printf '\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n  %s%s%s\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' \
  "$C_C" "$C_R" "$C_B" "$1" "$C_R" "$C_C" "$C_R"; }
FAILS=()
fail() { FAILS+=("$1"); printf '%s[!]%s %s\n' "$C_Y" "$C_R" "$1" >&2; }
KEEP='^(ubuntu-|debian-|linux-|grub|initramfs|systemd|udev|dbus|apt|dpkg|bash|coreutils|util-linux|sudo|openssh|ssh|netplan|networkd|cloud-init|snapd|ca-certificates|openssl|gnupg|libc|gcc|perl|python3|tzdata|locales|keyboard|console|kmod|iproute|iputils|net-tools|dhcp|isc-dhcp|resolvconf|hostname|passwd|login|adduser|base-|dash|grep|sed|gawk|mawk|findutils|tar|gzip|xz|bzip2|procps|psmisc|mount|e2fsprogs|fdisk|parted|cron$|rsyslog|logrotate|ufw$|iptables|nftables|apparmor|unattended|pollinate|landscape|motd|update-notifier|fwupd|thermald|multipath|open-iscsi|mdadm|lvm2|btrfs|zfs|ntfs|dosfstools|efibootmgr|shim|mokutil|secureboot|vbetool|dmidecode|pciutils|usbutils|lshw|ethtool|wireless|wpasupplicant|avahi|bind9|dnsmasq|chrony|ntp|systemd-timesyncd)'
KEEP_SVC='^(ssh|sshd|cloud-|snap|systemd-|dbus|cron|rsyslog|ufw|apparmor|networkd|resolved|timesyncd|getty|serial-getty|multipath|iscsi|mdmonitor|fwupd|thermald|unattended|apt-|dpkg|e2scrub|fstrim|logrotate|man-db|motd|update-notifier|pollinate|landscape|plymouth|grub|kmod|udev|finalrd|open-vm|qemu|amazon|google|walinux|hv-|waagent)'
mapfile -t PKGS < <(apt-mark showmanual 2>/dev/null | grep -Ev "$KEEP" || true)
# 只删普通文件 unit：符号链接多为 masked/系统链接，删链接会解除屏蔽或动系统服务
SVCS=()
for f in /etc/systemd/system/*.service; do
  [[ -f "$f" && ! -L "$f" ]] || continue; s="${f##*/}"
  [[ "$s" =~ $KEEP_SVC ]] || SVCS+=("$s"); done
ui_title "将卸载的软件包"; printf '%s\n' "${PKGS[@]:-（无）}"
ui_title "将删除的自定义服务"; printf '%s\n' "${SVCS[@]:-（无）}"
ui_title "将删除的残留"
echo "/opt 下全部、/usr/local 各子目录内容（保留目录结构）、/root 下文件（保留 .ssh）、/home 各用户下文件（保留 .ssh）"
echo "Docker 数据 /var/lib/docker、root 定时任务与 cron.d、日志轮转、缓存、/swapfile、BBR 配置"
printf '\n  %s›%s %s确认清理？%s 输入 yes 继续，其它取消: ' "$C_C" "$C_R" "$C_B" "$C_R"
read -r ans || ans=""
[ "$ans" = "yes" ] || { echo "已取消"; exit 0; }
for s in "${SVCS[@]}"; do systemctl disable --now "$s" >/dev/null 2>&1 || fail "停用服务 $s"
  rm -f "/etc/systemd/system/$s" || fail "删除服务 $s"; done
((${#PKGS[@]})) && { DEBIAN_FRONTEND=noninteractive apt-get purge -y "${PKGS[@]}" 2>&1 | tail -5 \
  || fail "apt purge 软件包（见上输出）"; }
DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y 2>&1 | tail -3 \
  || fail "apt autoremove"
apt-get clean || fail "apt-get clean"
rm -rf /var/lib/docker /var/lib/containerd /etc/docker || fail "删除 Docker 数据"
# 残留文件（保留 .ssh 和系统骨架）；含点文件逐个删，find 批量删父子会误报
clean_dir() { local p; for p in "$1"/* "$1"/.[!.]*; do
  [[ -e "$p" || -L "$p" ]] && { rm -rf "$p" || fail "清理 $p"; }; done; }
clean_dir /opt
for d in bin sbin lib share etc src include games man; do
  [[ -d "/usr/local/$d" && ! -L "/usr/local/$d" ]] && clean_dir "/usr/local/$d"; done
find /root -mindepth 1 -maxdepth 1 ! -name '.ssh' -exec rm -rf {} + 2>/dev/null || fail "清理 /root"
[[ -d /home && ! -L /home ]] && { find /home -mindepth 2 -maxdepth 2 ! -name '.ssh' -exec rm -rf {} + 2>/dev/null || fail "清理 /home"; }
clean_dir /tmp; clean_dir /var/tmp
rm -f /var/log/*.gz /var/log/*.[0-9] 2>/dev/null || true
journalctl --vacuum-size=50M >/dev/null 2>&1 || true
crontab -l >/dev/null 2>&1 && { crontab -r 2>/dev/null || fail "删除 root 定时任务"; }
find /etc/cron.d -mindepth 1 -type f -delete 2>/dev/null || fail "清理 /etc/cron.d"
[[ -d /etc/cron.daily ]] && find /etc/cron.daily -type f \
  ! -name 'apt-compat' ! -name 'dpkg' ! -name 'logrotate' ! -name 'man-db' ! -name 'passwd' \
  -delete 2>/dev/null
# swapfile：只动 /swapfile 本身，停不掉就不删文件/改 fstab
if grep -qE '^/swapfile[[:space:]]' /etc/fstab 2>/dev/null || [[ -e /swapfile ]]; then
  if awk '$1=="/swapfile"{f=1} END{exit !f}' /proc/swaps 2>/dev/null; then
    swapoff /swapfile 2>/dev/null || fail "swapoff /swapfile（仍在用，未删除）"
  fi
  if ! awk '$1=="/swapfile"{f=1} END{exit !f}' /proc/swaps 2>/dev/null; then
    sed -i '\|^/swapfile[[:space:]]|d' /etc/fstab || fail "删除 fstab swapfile 行"
    rm -f /swapfile || fail "删除 /swapfile"
  fi
fi
sed -i '/net.core.default_qdisc/d;/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf 2>/dev/null
rm -f /etc/sysctl.d/99-bbr.conf || fail "删除 99-bbr.conf"
systemctl daemon-reload || fail "systemctl daemon-reload"
echo
((${#FAILS[@]})) && { printf '%s[!]%s 清理有 %d 项失败（见上），未全部完成。\n' "$C_Y" "$C_R" "${#FAILS[@]}" >&2; exit 1; }
echo "清理完成。建议重启一次: reboot（BBR/防火墙运行期规则重启后才完全还原）"
echo "SSH 密钥和系统包已保留。"
