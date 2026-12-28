#!/usr/bin/env bash
# 一键设置管理员（root）密码并开启 SSH 密码登录
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/set-admin-password.sh -o /tmp/set-admin-password.sh && sudo bash /tmp/set-admin-password.sh
set -eu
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

pw="${ADMIN_PASSWORD:-}"
if [ -z "$pw" ]; then
  ui_title "设置管理员密码"
  ui_ask "输入管理员密码"
  printf ' %s（至少 8 位，输入时不显示）%s: ' "$C_DIM" "$C_RESET"
  read -r -s pw; echo
  ui_ask "再输一次确认"
  printf ' %s（不显示）%s: ' "$C_DIM" "$C_RESET"
  read -r -s pw2; echo
  [ "$pw" = "$pw2" ] || { printf '%s两次不一致%s\n' "$C_RED" "$C_RESET"; exit 1; }
fi
[ "${#pw}" -ge 8 ] || { echo "密码至少 8 位"; exit 1; }

echo "root:$pw" | chpasswd

# 开启 SSH 密码登录
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
grep -q '^PasswordAuthentication' /etc/ssh/sshd_config || echo 'PasswordAuthentication yes' >> /etc/ssh/sshd_config
grep -q '^PermitRootLogin' /etc/ssh/sshd_config || echo 'PermitRootLogin yes' >> /etc/ssh/sshd_config
# 云厂商 drop-in 可能覆盖，一并改
for f in /etc/ssh/sshd_config.d/*.conf; do
  [ -f "$f" ] && sed -i 's/^PasswordAuthentication.*/PasswordAuthentication yes/;s/^PermitRootLogin.*/PermitRootLogin yes/' "$f"
done

systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart
echo "管理员密码已设置，SSH 密码登录已开启。"
