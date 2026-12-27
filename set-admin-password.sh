#!/usr/bin/env bash
# 一键设置管理员（root）密码并开启 SSH 密码登录
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/set-admin-password.sh -o /tmp/set-admin-password.sh && sudo bash /tmp/set-admin-password.sh
set -eu
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }

pw="${ADMIN_PASSWORD:-}"
if [ -z "$pw" ]; then
  echo "输入管理员密码（至少 8 位，输入时不显示，输完回车）:"
  read -r -s pw; echo
  echo "再输一次确认（不显示）:"
  read -r -s pw2; echo
  [ "$pw" = "$pw2" ] || { echo "两次不一致"; exit 1; }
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
