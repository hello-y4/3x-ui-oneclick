#!/usr/bin/env bash
# 卸载脚本
# 用法: curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
set -u
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }
if [[ -t 1 ]]; then C_RESET=$'\033[0m' C_BOLD=$'\033[1m' C_DIM=$'\033[2m' C_CYAN=$'\033[1;36m' C_GREEN=$'\033[1;32m' C_YELLOW=$'\033[1;33m' C_RED=$'\033[1;31m'
else C_RESET="" C_BOLD="" C_DIM="" C_CYAN="" C_GREEN="" C_YELLOW="" C_RED=""; fi
ui_line()  { printf '%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$C_CYAN" "$C_RESET"; }
ui_title() { printf '\n'; ui_line; printf '  %s%s%s\n' "$C_BOLD" "$1" "$C_RESET"; ui_line; }
ui_opt() { # $1=编号 $2=标题 $3=说明 $4=徽标(可空) $5=编号颜色(默认黄)
  printf '  %s[%s]%s %s%s%s' "${5:-$C_YELLOW}" "$1" "$C_RESET" "$C_BOLD" "$2" "$C_RESET"
  [[ -n "${4:-}" ]] && printf ' %s（%s）%s' "$C_GREEN" "$4" "$C_RESET"; printf '\n'
  [[ -n "${3:-}" ]] && printf '      %s%s%s\n' "$C_DIM" "$3" "$C_RESET"; return 0; }
ui_ask() { printf '  %s›%s %s%s%s' "$C_CYAN" "$C_RESET" "$C_BOLD" "$1" "$C_RESET"; }
# $1=本项开始前的失败数 $2=名称：只按本项成败报，不被上一项失败带偏
done_msg() { (( ${#UNINSTALL_FAILS[@]} == $1 )) && printf '%s[+]%s %s 已卸载\n' "$C_GREEN" "$C_RESET" "$2" \
  || echo "$2 卸载有未完全恢复项（见上）" >&2; }
unit_present() { [[ -e "/etc/systemd/system/$1.service" || -L "/etc/systemd/system/$1.service" ]]; }
# 恢复失败收集：任一失败都保留对应备份，不无条件删恢复依据，最后非零退出
UNINSTALL_FAILS=()
ufail() { UNINSTALL_FAILS+=("$1"); printf '%s[!]%s 卸载恢复失败: %s\n' "$C_YELLOW" "$C_RESET" "$1" >&2; }
svc_state() { local _v; _v="$(systemctl "$1" "$2" 2>/dev/null || true)"; printf '%s' "${_v%%$'\n'*}"; }
svc_enabled_state() { svc_state is-enabled "$1"; }
svc_active_state() { svc_state is-active "$1"; }
stop_service_verified() { # $1=svc；停后验证非 active，失败记 ufail 返回1
  systemctl disable --now "$1" >/dev/null 2>&1 || true
  local _i
  for _i in 1 2 3 4 5; do [[ "$(svc_active_state "$1")" != active ]] && return 0; sleep 1; done
  ufail "服务 $1 停止后仍 active，未继续删除其文件（手动 systemctl stop $1 后重跑）"
  return 1
}
# 恢复安装前被接管的原 unit（$1=服务名）：文件 + 原 enabled/active 状态；失败保留备份返回 1。
restore_unit_orig() {
  local svc="$1" bak_dir=/etc/3x-ui-oneclick/unit-backup en="" ac="" frag="" ok=1
  local orig="$bak_dir/$svc.service.orig" state="$bak_dir/$svc.service.state" unit="/etc/systemd/system/$svc.service"
  [[ -f "$state" ]] && { IFS=$'\t' read -r en ac frag <"$state" || true; }
  verify_en() { [[ "$(svc_enabled_state "$svc")" == "$1" ]] || { ufail "恢复 $svc $1 实测不符（当前 $(svc_enabled_state "$svc")）"; ok=0; }; }
  # 无备份也无状态记录：旧版本安装的，unit 按脚本自有处理（调用方已删/将删）
  [[ -e "$orig" || -L "$orig" || -n "$en" ]] || return 0
  # 有原文件却没状态记录：不知道原 enabled/active，停服删备份都是猜，保留待手动
  if [[ ( -e "$orig" || -L "$orig" ) && -z "$en" ]]; then
    ufail "服务 $svc 有原 unit 备份但无状态记录，保留备份未恢复（$bak_dir）"
    return 1
  fi
  if [[ -e "$orig" || -L "$orig" ]]; then
    # 先复制到同目录临时名验证，再原子替换，避免复制失败把现 unit 也弄没
    if [[ -d "$unit" && ! -L "$unit" ]]; then
      ufail "恢复原 unit 目标 $unit 是目录，拒绝 mv 嵌套（备份保留）"; ok=0
    else
    rm -f "$unit.restore-tmp" # 预置链接先删，cp 不写穿目标
    if cp -a "$orig" "$unit.restore-tmp" 2>/dev/null && mv -T "$unit.restore-tmp" "$unit"; then
      echo "已恢复安装前的 $svc.service 文件"
    else
      rm -f "$unit.restore-tmp"
      ufail "恢复原 unit 文件 $unit（备份保留 $orig）"; ok=0
    fi
    fi
  else
    # 原本无 unit 文件（not-found/masked/linked 等）：删脚本 unit，按状态重建
    rm -f "$unit" || { ufail "删除脚本 unit $unit"; ok=0; }
  fi
  systemctl daemon-reload >/dev/null 2>&1 || { ufail "systemctl daemon-reload（$svc）"; ok=0; }
  # 恢复原 enabled 状态
  case "$en" in
    enabled) systemctl unmask "$svc" >/dev/null 2>&1 || true
      systemctl enable "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc enabled"; ok=0; }; verify_en enabled ;;
    enabled-runtime) systemctl enable --runtime "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc enabled-runtime"; ok=0; }; verify_en enabled-runtime ;;
    disabled) systemctl disable "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc disabled"; ok=0; }; verify_en disabled ;;
    masked) systemctl mask "$svc" >/dev/null 2>&1 || true
      verify_en masked ;;  # 实测为准：mask 可能被拒，不能假报成功
    masked-runtime) systemctl mask --runtime "$svc" >/dev/null 2>&1 || true; verify_en masked-runtime ;;
    linked|linked-runtime)
      local link_dir=/etc/systemd/system
      [[ "$en" == linked-runtime ]] && link_dir=/run/systemd/system
      if [[ -n "$frag" && -f "$frag" && "$frag" != "$link_dir/$svc.service" ]]; then
        if [[ -d "$link_dir/$svc.service" && ! -L "$link_dir/$svc.service" ]]; then
          ufail "恢复 $svc $en 链接目标是目录，拒绝 ln 嵌套"; ok=0
        else
          ln -sfn "$frag" "$link_dir/$svc.service" || { ufail "恢复 $svc $en 链接"; ok=0; }
        fi
        systemctl daemon-reload >/dev/null 2>&1 || true
      elif [[ -e "$orig" || -L "$orig" ]]; then
        : # 原链接文件已由 orig 恢复
      else
        ufail "恢复 $svc $en：FragmentPath 不可用（${frag:-空}）"; ok=0
      fi ;;
    not-found|"") systemctl disable "$svc" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/multi-user.target.wants/$svc.service" ;;
    static|indirect|generated|transient)
      [[ "$(svc_enabled_state "$svc")" == "$en" ]] || { ufail "服务 $svc 原状态 $en 当前 $(svc_enabled_state "$svc")（未强行改动）"; ok=0; } ;;
    *) ufail "服务 $svc 原状态 $en 未知，无法恢复"; ok=0 ;;
  esac
  # 恢复原 active 状态（failed 无法精确还原，按 stop + 清标记）
  case "$ac" in
    active|activating)
      if [[ "$en" == masked || "$en" == masked-runtime ]]; then
        systemctl stop "$svc" >/dev/null 2>&1 || true
        ufail "服务 $svc 原为 $en 且 $ac，mask 状态下无法恢复运行（需手动 unmask 后启动）"; ok=0
      else
        systemctl restart "$svc" >/dev/null 2>&1 || { ufail "恢复 $svc 运行状态（原 active）"; ok=0; }
      fi ;;
    inactive|failed|deactivating|"") systemctl stop "$svc" >/dev/null 2>&1 || true
      [[ "$ac" == failed ]] && systemctl reset-failed "$svc" >/dev/null 2>&1 || true ;;
    *) ufail "服务 $svc 原运行状态 $ac 无法精确恢复"; ok=0 ;;
  esac
  case "$ac" in
    active|activating)
      local _i
      for _i in 1 2 3 4 5; do [[ "$(svc_active_state "$svc")" == active ]] && break; sleep 1; done
      [[ "$(svc_active_state "$svc")" == active ]] || { ufail "恢复 $svc 运行实测不符（当前 $(svc_active_state "$svc")）"; ok=0; } ;;
    inactive|failed|deactivating|"") [[ "$(svc_active_state "$svc")" != active ]] || { ufail "停止 $svc 实测不符（仍 active）"; ok=0; } ;;
  esac
  if [[ "$ok" == 1 ]]; then  # 全部恢复成功才删备份
    rm -f "$orig" "$state"; rmdir "$bak_dir" 2>/dev/null || true
    echo "已恢复 $svc 原状态（${en:-not-found}/${ac:-inactive}）"; return 0; fi
  echo "保留 $svc 恢复备份：$bak_dir（修复后可手动恢复，勿删）" >&2
  return 1
}
# 安全删目录：路径本身是符号链接时只删链接、目标保留并告警（rm -rf 跟随风险）
safe_rm_dir() { # $1=路径 $2=说明
  if [[ -L "$1" ]]; then
    local _tgt; _tgt="$(readlink "$1" 2>/dev/null || echo 未知)"
    rm -f "$1" && ufail "$2 是符号链接，只删链接，目标 $_tgt 内容保留未删（手动核对）" || ufail "删除符号链接 $1"
  elif [[ -e "$1" ]]; then
    if command -v mountpoint >/dev/null && mountpoint -q "$1"; then ufail "$2 $1 是挂载点，保留未删（手动卸载挂载后处理）"
    else rm -rf "$1" || ufail "删除 $2 $1"; fi
  fi
}
# acme 清理：只移除 install 路径指向 /etc/ssl/node 的域名 conf（防续期重建），无剩余证书时卸 cronjob；须在删证书目录前调用
cleanup_acme_node_cert() {
  if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    [[ -d /root/.acme.sh ]] && ufail "acme.sh 不可执行，节点证书续期配置未清理（手动核对 /root/.acme.sh）"
    return 0
  fi
  local _conf _dir _dom _ecc _le_dom
  for _conf in /root/.acme.sh/*/*.conf; do
    [[ -f "$_conf" ]] || continue
    grep -Eq "^Le_(Real|Install)(Cert|Key|FullChain|CA)Path=['\"]?/etc/ssl/node(/|['\"])" "$_conf" 2>/dev/null || continue
    _dir="$(basename "$(dirname "$_conf")")"; _ecc=""; _dom="$_dir"
    _le_dom="$(grep -E "^Le_Domain=" "$_conf" | head -1 | cut -d= -f2- | tr -d "'\"")"
    [[ -n "$_le_dom" ]] && _dom="$_le_dom"
    grep -Eq "^Le_Keylength=['\"]?ec-" "$_conf" && _ecc="--ecc"
    if [[ "$_dir" == *_ecc ]]; then _ecc="--ecc"; [[ -z "${_le_dom:-}" ]] && _dom="${_dir%_ecc}"; fi
    # 域名来自 conf 内容，校验后再当参数用，防 - 开头被 acme.sh 当选项
    if [[ ! "$_dom" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
      ufail "acme conf 域名异常（$_dom），未自动移除（手动核对 $_conf）"
      continue
    fi
    # shellcheck disable=SC2086
    if /root/.acme.sh/acme.sh --remove -d "$_dom" $_ecc >/dev/null 2>&1; then
      echo "已移除 acme 证书配置 $_dom（续期不再重建节点证书）"
      # --remove 只改名 conf，域名目录含私钥须删（校验非链接且在 acme 目录内）
      local _cdir="/root/.acme.sh/$_dir"
      [[ -d "$_cdir" && ! -L "$_cdir" ]] && { rm -rf "$_cdir" || ufail "删除 acme 域名目录 $_cdir（含私钥）"; }
    else
      ufail "移除 acme 证书配置 $_dom（手动 acme.sh --remove -d $_dom $_ecc）"
    fi
  done
  # 无剩余域名证书目录时卸续期 cron（有其他证书则保留 acme 与 cron）
  if ! compgen -G '/root/.acme.sh/*/*.conf' >/dev/null; then
    /root/.acme.sh/acme.sh --uninstall-cronjob >/dev/null 2>&1 \
      && echo "acme 无剩余证书，已卸续期 cron" \
      || ufail "acme 续期 cron 未卸（手动 crontab -l 核对 acme 行）"
  fi
}
ui_title "请选择卸载项"
ui_opt 1 "卸载 3x-ui" "面板+节点+证书+汇总"; ui_opt 2 "卸载 cloudflared" "Tunnel"
ui_opt 3 "卸载 Web UI" ""; ui_opt 4 "全选" "全部卸载" "" "$C_RED"; ui_opt 0 "取消" "" "默认" "$C_GREEN"
ui_line; ui_ask "选择"; printf ' %s[0-4]%s: ' "$C_GREEN" "$C_RESET"
read -r choice
uninstall_xui() {
  local _start=${#UNINSTALL_FAILS[@]}
  # 所有权门：无脚本标记时可能是手动装的 3x-ui/共享证书，一律保留不删
  local _owned=0
  [[ -f /etc/3x-ui-oneclick/install-mode || -f /etc/3x-ui-oneclick/x-ui-bin.sha256 \
     || -f /etc/3x-ui-oneclick/ufw-rules.txt || -f /root/3x-ui-dual-summary.txt \
     || -e /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig \
     || -f /etc/3x-ui-oneclick/unit-backup/x-ui.service.state ]] && _owned=1
  [[ -f /etc/systemd/system/x-ui.service && ! -L /etc/systemd/system/x-ui.service ]] \
    && grep -q '3x-ui-oneclick managed' /etc/systemd/system/x-ui.service 2>/dev/null && _owned=1
  if [[ "$_owned" != 1 ]]; then
    if unit_present x-ui || [[ -e /usr/local/x-ui || -e /etc/x-ui ]]; then
      ufail "3x-ui 所有权不明（无脚本安装标记），保留服务/程序/证书不动；确认是脚本所装后手动删除"
      return 1
    fi
    echo "未检测到脚本安装的 3x-ui，跳过（共享证书 /etc/ssl/node 未动）"
    return 0
  fi
  # 顺序：停服务 -> ufw -> unit -> 程序/配置 -> bin 恢复 -> 原 unit 恢复 -> acme -> 证书 -> 汇总/标记
  stop_service_verified x-ui || return 1
  if [ -f /etc/3x-ui-oneclick/ufw-rules.txt ]; then
    if ! command -v ufw >/dev/null; then
      ufail "有 UFW 规则记录但 ufw 命令不存在，规则未删（记录保留）"
    else
      local _ufw_ok=1 _rule
      while read -r _rule; do
        [ -n "$_rule" ] || continue
        if [[ ! "$_rule" =~ ^[0-9]+(:[0-9]+)?/(tcp|udp)$ ]]; then
          ufail "UFW 规则记录异常（$_rule），未执行删除"; _ufw_ok=0; continue
        fi
        ufw delete allow "$_rule" >/dev/null 2>&1 || { ufail "ufw 删除规则 $_rule"; _ufw_ok=0; }
      done </etc/3x-ui-oneclick/ufw-rules.txt
      if [[ "$_ufw_ok" == 1 ]]; then
        rm -f /etc/3x-ui-oneclick/ufw-rules.txt
        echo "ufw 放行规则已清理（只删脚本新建记录）"
      else
        echo "保留 UFW 规则记录 /etc/3x-ui-oneclick/ufw-rules.txt（有规则未删成功）" >&2
      fi
    fi
  fi
  # unit 所有权：有接管备份或带脚本标记（普通文件才查标记，链接不跟随读目标）才删
  local _unit_ok=1
  if [[ -e /etc/systemd/system/x-ui.service || -L /etc/systemd/system/x-ui.service ]]; then
    if [[ -e /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig \
       || -L /etc/3x-ui-oneclick/unit-backup/x-ui.service.orig \
       || -f /etc/3x-ui-oneclick/unit-backup/x-ui.service.state ]] \
       || { [[ -f /etc/systemd/system/x-ui.service && ! -L /etc/systemd/system/x-ui.service ]] \
            && grep -q '3x-ui-oneclick managed' /etc/systemd/system/x-ui.service 2>/dev/null; }; then
      rm -f /etc/systemd/system/x-ui.service || { ufail "删除脚本 unit x-ui.service"; _unit_ok=0; }
    else
      ufail "x-ui.service 无法确认归属（无接管备份、无脚本标记），保留不动"
      _unit_ok=0
    fi
  fi
  safe_rm_dir /usr/local/x-ui "x-ui 程序目录"
  safe_rm_dir /etc/x-ui "x-ui 配置目录"
  # /usr/bin/x-ui：哈希校验当前命令仍是脚本装的才删/恢复；用户后来替换的保留
  local _bin_hash_rec="" _bin_hash_now=""
  [[ -f /etc/3x-ui-oneclick/x-ui-bin.sha256 ]] && \
    _bin_hash_rec="$(awk '{print $1}' /etc/3x-ui-oneclick/x-ui-bin.sha256 2>/dev/null)"
  # 符号链接也算哈希（跟随目标）：用户换成链接指向别的文件时哈希不符，保留
  if [[ -f /usr/bin/x-ui ]]; then
    _bin_hash_now="$(sha256sum /usr/bin/x-ui 2>/dev/null | awk '{print $1}')"
  fi
  if [[ -n "$_bin_hash_rec" && ( -e /usr/bin/x-ui || -L /usr/bin/x-ui ) \
        && "$_bin_hash_now" != "$_bin_hash_rec" ]]; then
    ufail "/usr/bin/x-ui 已被替换（哈希与脚本记录不符），保留当前命令与备份不动"
  elif [ -e /etc/3x-ui-oneclick/bin-backup/x-ui.orig ] || [ -L /etc/3x-ui-oneclick/bin-backup/x-ui.orig ]; then
    # 原子恢复：先复制到同目录临时名再 mv 替换链接本身，不写穿当前链接目标
    if [[ -d /usr/bin/x-ui && ! -L /usr/bin/x-ui ]]; then
      ufail "/usr/bin/x-ui 是目录，拒绝 mv 嵌套恢复（备份保留）"
    elif rm -f /usr/bin/x-ui.restore-tmp \
       && cp -a /etc/3x-ui-oneclick/bin-backup/x-ui.orig /usr/bin/x-ui.restore-tmp 2>/dev/null \
       && mv -T /usr/bin/x-ui.restore-tmp /usr/bin/x-ui; then
      echo "已恢复安装前的 /usr/bin/x-ui"
      rm -f /etc/3x-ui-oneclick/x-ui-bin.sha256 /etc/3x-ui-oneclick/bin-backup/x-ui.orig
      rmdir /etc/3x-ui-oneclick/bin-backup 2>/dev/null || true
    else
      rm -f /usr/bin/x-ui.restore-tmp
      ufail "恢复原 /usr/bin/x-ui（备份保留）"
    fi
  elif [[ -n "$_bin_hash_rec" || ! -e /usr/bin/x-ui ]]; then
    rm -f /usr/bin/x-ui || ufail "删除 /usr/bin/x-ui"
    rm -f /etc/3x-ui-oneclick/x-ui-bin.sha256
  else
    ufail "/usr/bin/x-ui 无脚本哈希记录，无法确认归属，保留不动"
  fi
  # 恢复安装前原 unit 文件与状态（失败保留备份，见 restore_unit_orig）
  [[ "$_unit_ok" == 1 ]] && restore_unit_orig x-ui || true
  # Web UI 的 HTTPS 证书也在 /etc/ssl/node，Web UI 还在时保留证书与 acme conf
  if unit_present 3x-ui-web; then
    echo "保留 /etc/ssl/node 与 acme 配置（Web UI HTTPS 证书）"
  else
    cleanup_acme_node_cert
    safe_rm_dir /etc/ssl/node "证书目录"
  fi
  rm -f /etc/3x-ui-oneclick/ufw-ports-pending.txt || ufail "删除 ufw-ports-pending.txt"
  # install-mode 是 cloudflared 所有权证明，cloudflared 还在时保留到卸它时再删
  if unit_present cloudflared || [[ -d /etc/cloudflared ]]; then
    [[ -f /etc/3x-ui-oneclick/install-mode ]] \
      && echo "保留 install-mode（cloudflared 所有权证明，卸 cloudflared 时一并删）"
  else
    rm -f /etc/3x-ui-oneclick/install-mode || ufail "删除 install-mode"
  fi
  rm -f /etc/3x-ui-oneclick/warp-reg-pending.json /etc/3x-ui-oneclick/warp-reg-pending.json.tmp \
    || ufail "删除 WARP pending（含私钥）"
  # cf-created.tsv 是云端资源清单，只卸 x-ui 时保留供手动清理 Tunnel/Access
  rm -f /root/3x-ui-dual-summary.txt || ufail "删除汇总文件（含全部凭据）/root/3x-ui-dual-summary.txt"
  rmdir /etc/3x-ui-oneclick 2>/dev/null || true
  done_msg "$_start" "3x-ui"
}
uninstall_cloudflared() {
  local _start=${#UNINSTALL_FAILS[@]}
  # 复用已有 Tunnel：服务与配置是用户原有的，保留不动，标记也保留防重跑误删
  if [ -f /etc/3x-ui-oneclick/reused-tunnel ]; then
    echo "检测到复用已有 Tunnel：保留 cloudflared 服务与 /etc/cloudflared 不动（标记保留防重跑误删，下次安装会更新）"
    printf '%s[+]%s cloudflared 已保留（复用已有 Tunnel）\n' "$C_GREEN" "$C_RESET"
    return 0
  fi
  # 所有权门：install-mode owner=owned / 脚本标记 unit / 接管备份 任一证明才删，防删用户原 Tunnel
  local _cf_owned=0 _im_owner=""
  [[ -f /etc/3x-ui-oneclick/install-mode ]] && _im_owner="$(awk -F'\t' '{print $6}' /etc/3x-ui-oneclick/install-mode)"
  [[ "$_im_owner" == owned ]] && _cf_owned=1
  [[ -e /etc/3x-ui-oneclick/unit-backup/cloudflared.service.orig ]] && _cf_owned=1
  [[ -f /etc/systemd/system/cloudflared.service && ! -L /etc/systemd/system/cloudflared.service ]] \
    && grep -q '3x-ui-oneclick managed' /etc/systemd/system/cloudflared.service 2>/dev/null && _cf_owned=1
  if [[ "$_cf_owned" != 1 ]]; then
    ufail "cloudflared 所有权不明（无 owned 记录/脚本标记/接管备份），保留服务与 /etc/cloudflared 不动；确认是脚本所装后手动删除"
    return 1
  fi
  # 顺序：先停服务 -> 删脚本 unit -> 配置 -> 原 unit 恢复 -> apt 源/keyring
  stop_service_verified cloudflared || return 1
  if [[ -f /etc/systemd/system/cloudflared.service && ! -L /etc/systemd/system/cloudflared.service ]] \
     && grep -q '3x-ui-oneclick managed' /etc/systemd/system/cloudflared.service 2>/dev/null; then
    rm -f /etc/systemd/system/cloudflared.service || ufail "删除脚本 cloudflared unit"
  elif unit_present cloudflared; then
    cloudflared service uninstall >/dev/null 2>&1 || true
    # 实测 unit 是否真没了，不拿命令退出码假报
    unit_present cloudflared && ufail "cloudflared service uninstall 后 unit 仍在，保留未删"
  fi
  rm -f /etc/cloudflared/tunnel.env /etc/cloudflared/tunnel.env.tmp \
    || ufail "删除 tunnel.env（含 Tunnel token）"
  if ! rmdir /etc/cloudflared 2>/dev/null && [[ -d /etc/cloudflared ]]; then
    ufail "/etc/cloudflared 仍有其他文件（可能其他 Tunnel 配置），保留未整删，手动核对"
  fi
  # /root/.cloudflared 可能含其他 Tunnel credentials，不整删
  [[ -d /root/.cloudflared ]] && echo "保留 /root/.cloudflared（可能含其他 Tunnel 凭据，手动核对）" >&2
  restore_unit_orig cloudflared || true
  rm -f /etc/apt/sources.list.d/cloudflared.list \
        /usr/share/keyrings/cloudflare-main.gpg \
        /etc/3x-ui-oneclick/reused-tunnel \
    || ufail "删除 cloudflared apt 源/keyring/复用标记"
  # x-ui 已不在时 install-mode 没用了（在时留作 x-ui 所有权证明）
  if ! unit_present x-ui && [[ ! -d /usr/local/x-ui ]]; then
    rm -f /etc/3x-ui-oneclick/install-mode || ufail "删除 install-mode"
    rmdir /etc/3x-ui-oneclick 2>/dev/null || true
  fi
  done_msg "$_start" "cloudflared"
}
uninstall_web() {
  local _start=${#UNINSTALL_FAILS[@]}
  local _web_owned=0
  [[ -f /etc/systemd/system/3x-ui-web.service && ! -L /etc/systemd/system/3x-ui-web.service ]] \
    && grep -qE '3x-ui-oneclick|3x-ui oneclick web' /etc/systemd/system/3x-ui-web.service 2>/dev/null && _web_owned=1
  # 只有仓库目录不算装了 Web UI（可能是克隆来看脚本的），要有 unit 才删整目录
  unit_present 3x-ui-web && [[ -f /root/3x-ui-oneclick/web/server.js ]] && _web_owned=1
  if [[ "$_web_owned" != 1 ]]; then
    if [[ -e /root/3x-ui-oneclick ]] || unit_present 3x-ui-web; then
      ufail "Web UI 所有权不明（unit 无脚本标记且无 web/server.js），保留不动"
      return 1
    fi
    # Web UI 根本没装：直接跳过，绝不顺手删共享证书 /etc/ssl/node
    echo "未检测到 Web UI，跳过（共享证书 /etc/ssl/node 未动）"
    return 0
  fi
  stop_service_verified 3x-ui-web || return 1
  safe_rm_dir /root/3x-ui-oneclick "Web UI 目录"
  rm -f /etc/systemd/system/3x-ui-web.service || ufail "删除 Web UI unit"
  systemctl daemon-reload >/dev/null 2>&1 || ufail "systemctl daemon-reload（Web UI）"
  # unit 真删掉且 x-ui 不在才删证书；unit 还在说明 Web UI 还要用它
  if ! unit_present 3x-ui-web && ! unit_present x-ui && [[ ! -d /usr/local/x-ui ]]; then
    cleanup_acme_node_cert
    safe_rm_dir /etc/ssl/node "证书目录"
  fi
  done_msg "$_start" "Web UI"
}
case "$choice" in
  1) uninstall_xui ;; 2) uninstall_cloudflared ;; 3) uninstall_web ;;
  4) uninstall_web; uninstall_xui; uninstall_cloudflared ;; *) echo "已取消"; exit 0 ;;
esac
systemctl daemon-reload >/dev/null 2>&1 || ufail "systemctl daemon-reload"
if (( ${#UNINSTALL_FAILS[@]} > 0 )); then
  printf '%s[!]%s 卸载有 %d 项未完全恢复，相关备份已保留（勿删）：\n' "$C_YELLOW" "$C_RESET" "${#UNINSTALL_FAILS[@]}" >&2
  printf '  - %s\n' "${UNINSTALL_FAILS[@]}" >&2
  echo "Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。" >&2
  exit 1
fi
echo "卸载完成。Cloudflare 上的 Tunnel/Access/DNS 记录需在后台手动删除。"
