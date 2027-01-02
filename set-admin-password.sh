#!/usr/bin/env bash
# 一键设置管理员（root）密码并开启 SSH 密码登录
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/set-admin-password.sh -o /tmp/set-admin-password.sh && sudo bash /tmp/set-admin-password.sh
set -eu
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }
if [[ -t 1 ]]; then C_R=$'\033[0m' C_B=$'\033[1m' C_D=$'\033[2m' C_C=$'\033[1;36m' C_RED=$'\033[1;31m'
else C_R="" C_B="" C_D="" C_C="" C_RED=""; fi
ui_ask() { printf '  %s›%s %s%s%s' "$C_C" "$C_R" "$C_B" "$1" "$C_R"; }
pw="${ADMIN_PASSWORD:-}"
if [ -z "$pw" ]; then
  printf '\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n  %s设置管理员密码%s\n%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' \
    "$C_C" "$C_R" "$C_B" "$C_R" "$C_C" "$C_R"
  ui_ask "输入管理员密码"; printf ' %s（至少 8 位，输入时不显示）%s: ' "$C_D" "$C_R"
  IFS= read -r -s pw; echo
  ui_ask "再输一次确认"; printf ' %s（不显示）%s: ' "$C_D" "$C_R"
  IFS= read -r -s pw2; echo
  [ "$pw" = "$pw2" ] || { printf '%s两次不一致%s\n' "$C_RED" "$C_R"; exit 1; }
fi
# 换行会让 chpasswd 把后面的行当成别的用户一起改，必须拒绝
case "$pw" in *$'\n'*|*$'\r'*) echo "密码不能含换行"; exit 1 ;; esac
[ "${#pw}" -ge 8 ] || { echo "密码至少 8 位"; exit 1; }
printf 'root:%s\n' "$pw" | chpasswd
unset pw pw2 ADMIN_PASSWORD
# 开启 SSH 密码登录：标记块插到 sshd_config 最顶部（sshd 先读到的值生效，压过 Include/Match）；
# 改前备份，sshd -t/-T 验证不过就回滚，绝不带着坏配置重启 SSH。
CFG=/etc/ssh/sshd_config; BAK="$(mktemp /etc/ssh/.sshd_config.bak.XXXXXX)"; cp -a "$CFG" "$BAK"
rollback() { cp -a "$BAK" "$CFG"; rm -f "$BAK"; }
TMP="$(mktemp /etc/ssh/.sshd_config.new.XXXXXX)"
{
  printf '# 3x-ui-oneclick admin login\nPasswordAuthentication yes\nPermitRootLogin yes\n'
  awk '/^# 3x-ui-oneclick admin login$/{skip=3} skip>0{skip--;next} {print}' "$CFG"
} >"$TMP"
chmod --reference="$CFG" "$TMP" 2>/dev/null || chmod 600 "$TMP"
mv -T "$TMP" "$CFG"
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
"$SSHD" -t 2>/dev/null || { rollback; echo "sshd 配置验证失败，已回滚（密码已改，SSH 配置未动）" >&2; exit 1; }
eff="$("$SSHD" -T 2>/dev/null || true)"
{ grep -qx 'passwordauthentication yes' <<<"$eff" && grep -qx 'permitrootlogin yes' <<<"$eff"; } \
  || { rollback; echo "SSH 生效值不是密码登录（可能被 AuthenticationMethods 等限制），已回滚配置" >&2; exit 1; }
unit=""; restart_ok=0
for u in ssh sshd; do systemctl cat "$u" >/dev/null 2>&1 && { unit="$u"; break; }; done
if [ -n "$unit" ]; then systemctl restart "$unit" 2>/dev/null && systemctl is-active --quiet "$unit" && restart_ok=1
else service ssh restart >/dev/null 2>&1 && restart_ok=1; fi
if [ "$restart_ok" != 1 ]; then
  rollback
  [ -n "$unit" ] && systemctl restart "$unit" >/dev/null 2>&1 || true
  echo "SSH 重启失败，已回滚配置并尝试恢复原服务（密码已改）" >&2; exit 1
fi
rm -f "$BAK"
echo "管理员密码已设置，SSH 密码登录已开启。"
