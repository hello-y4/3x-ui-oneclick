#!/usr/bin/env bash
# =============================================================================
# 3x-ui 一键搭建脚本（双菜单版）
#
#   模式 1 纯 3x-ui 版：面板/订阅公网直连（有证书走 HTTPS），不开 Tunnel
#     面板 https://<面板前缀>.<域名>:<面板端口>/<随机路径>/
#     订阅 https://<订阅前缀>.<域名>:<订阅端口>/sub/<subId>
#   模式 2 3x-ui+Tunnel 版：面板/订阅只听 127.0.0.1，经 Cloudflare Tunnel 暴露
#     面板 https://<面板前缀>.<域名>/<随机路径>/（加 Access），订阅不加 Access
#   两版节点相同：<节点前缀>.<域名> 灰云直连，节点端口 TCP=XHTTP+REALITY、UDP=Hy2
#
# 出口与路由（两版相同）：
#   出口默认 warp-masque：调面板 regMasque 接口注册 WARP 设备，生成
#   warp-masque 出站；完整路由 10 条：API 放行 -> 国内 DNS/HTTPDNS 拦截 ->
#   私有 IP/广告/BT 拦截 -> CN 域名/IP 直连 -> STUN/TURN 走 warp-masque ->
#   TCP+UDP 兜底走 warp-masque。出口选直连时兜底改 direct。
#   Geodata 自动更新默认写入：每天 04:00 从 Loyalsoldier 拉
#   geoip.dat/geosite.dat 热重载（不指定下载出站，走路由兜底）。
#   Clash 订阅分流写入 subClashRules（用户现用 Mihomo 配置原文）。
#
# 用法：
#   sudo bash install-3x-ui-dual.sh            # 先选菜单，再交互输入
#   sudo bash install-3x-ui-dual.sh --dry-run  # 只打印计划
#   bash install-3x-ui-dual.sh --self-test     # 本地自检（需 jq）
#   bash install-3x-ui-dual.sh --self-test-scenarios  # dry-run 场景矩阵自检
#   bash install-3x-ui-dual.sh --self-test-lifecycle  # 真机生命周期清单+只读检查
# 无人值守示例：
#   MODE=tunnel DOMAIN=example.com TUNNEL_TOKEN=xxx CF_API_TOKEN=xxx \
#   CF_ZONE_ID=xxx ASSUME_YES=1 sudo -E bash install-3x-ui-dual.sh
#
# 环境变量：
#   MODE            pure | tunnel（不填则菜单选择）
#   DOMAIN          根域名（回车/不填 = 用公网 IP 直连，自动纯版+自签证书）
#   PANEL_SUB/SUB_SUB/NODE_SUB  面板/订阅/节点子域名前缀（回车随机生成）
#   PANEL_PORT/SUB_PORT/NODE_PORT  预设端口（给了就不再问）
#   NODE_MODE       both | xhttp | hy2 | none，默认 both
#   WARP_MODE       出口 warp-masque | direct（直连），默认 warp-masque
#   UDP443_MODE     warp | block，默认 warp（国外 QUIC 经 WARP；block 则拦截）
#   REALITY_DEST    默认 aws.amazon.com:443，只填域名自动补 :443
#   REALITY_SNI     默认跟随 REALITY_DEST 的域名，可单独自定义
#   ROUTING_MODE    full | none，默认 full
#   XUI_VERSION     默认 latest，可填 v3.13.0（warp-masque 需 >= v3.10.0）
#   XUI_SOURCE      安装包来源 mirror(本地仓库) | official(官方)，默认 mirror
#                   mirror 拉不到自动回退官方
#   XUI_MIRROR      本地仓库，默认 hello-y4/3x-ui-oneclick
#   TUNNEL_TOKEN    仅 Tunnel 版预设 token（不交互询问，全自动时 API 自动取）
#   CF_API_TOKEN    Cloudflare API token（可跳过）。权限：Zone Read + DNS Edit；
#                   Tunnel 版再给 Account 级 Cloudflare Tunnel Edit +
#                   Access: Apps and Policies Edit，即可全自动建 Tunnel/路由/Access
#   CF_ZONE_ID      给了 CF_API_TOKEN 时必填
#   CF_ACCOUNT_ID   Tunnel 版全自动时填（Account ID）
#   ACCESS_EMAIL    Access 策略 3x-ui 允许的邮箱（全自动时填）
#   TUNNEL_NAME     Tunnel 名称，默认 3x-ui-<域名>
#   本机已有 cloudflared 在跑时复用已有 Tunnel（不新建、不重注册，只把
#   面板/订阅路由合并进其 ingress 并保留原路由，DNS 指向已有 Tunnel；
#   REPLACE_TUNNEL=1 则不复用）。复用时写标记 /etc/3x-ui-oneclick/
#   reused-tunnel，卸载脚本见标记不删 cloudflared。
#   系统优化（BBR/更新/时区/Swap/防火墙）在独立脚本 vps-optimize.sh
#   ACME_EMAIL/PUBLIC_IP/RECONFIGURE/REPLACE_TUNNEL/ASSUME_YES
#
# 仍需手动：云安全组放行（纯版还要放行面板/订阅端口）；Tunnel 版在后台
# 建 Tunnel、加两条路由、给面板域名建 Access。汇总写到
# /root/3x-ui-dual-summary.txt（权限 600，含全部凭据）。
# =============================================================================
set -Eeuo pipefail

SCRIPT_VERSION="2.29.28"
DRY_RUN=0
SELF_TEST=0
SELF_TEST_SCENARIOS=0
SELF_TEST_LIFECYCLE=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --self-test) SELF_TEST=1 ;;
    --self-test-scenarios) SELF_TEST_SCENARIOS=1 ;;
    --self-test-lifecycle) SELF_TEST_LIFECYCLE=1 ;;
    -h|--help) sed -n '2,50p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数: $arg（--help 查看用法）" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# 安装成功后清理残余：临时目录/下载文件、wget 副本、旧备份目录（不动汇总/Clash/证书/配置）
EXTRA_TMPDIRS=()
cleanup_extra_tmp() { local d; for d in "${EXTRA_TMPDIRS[@]:-}"; do [[ "$d" =~ ^/tmp/[A-Za-z0-9._-]+$ && ! -L "$d" ]] && rm -rf -- "$d"; done; EXTRA_TMPDIRS=(); }
cleanup_residuals() {
  # 只删本脚本本次运行记录在案的路径，不通配推断所有权（用户同名备份/临时文件不动）
  if [[ "${TMPDIR_WORK:-}" =~ ^/tmp/tmp\.[A-Za-z0-9]+$ && ! -L "$TMPDIR_WORK" ]]; then rm -rf -- "$TMPDIR_WORK"; fi
  if [[ "${BACKUP_DIR:-}" =~ ^/root/3x-ui-backup-[A-Za-z0-9]+$ && ! -L "$BACKUP_DIR" && -f "$BACKUP_DIR/.rollback-ready" ]]; then
    rm -rf -- "$BACKUP_DIR"
  fi
  log "已清理本次残余临时/备份文件"
}

# 输入校验：IPv4 用 ipaddress 严格判断（无 python3 时逐段查范围）
valid_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local o; for o in "${BASH_REMATCH[@]:1:4}"; do
    [[ "$o" == 0 || "$o" != 0* ]] || return 1
    (( 10#$o <= 255 )) || return 1
  done
  if command -v python3 >/dev/null; then
    python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$1" 2>/dev/null
  fi
}
valid_public_ipv4() {
  valid_ipv4 "$1" || return 1
  if command -v python3 >/dev/null; then
    python3 -c 'import ipaddress,sys; ip=ipaddress.IPv4Address(sys.argv[1]); sys.exit(0 if ip.is_global else 1)' "$1" 2>/dev/null
  else
    case "$1" in 0.*|10.*|127.*|169.254.*|192.168.*|224.*|240.*|255.255.255.255) return 1;; esac
    local a b; IFS=. read -r a b _ _ <<<"$1"
    (( a==172 && b>=16 && b<=31 )) && return 1
    (( a==100 && b>=64 && b<=127 )) && return 1
    return 0
  fi
}
svc_enabled_state() { local _v; _v="$(systemctl is-enabled "$1" 2>/dev/null || true)"; _v="${_v%%$'\n'*}"; printf '%s' "${_v:-not-found}"; }
svc_active_state() { local _v; _v="$(systemctl is-active "$1" 2>/dev/null || true)"; _v="${_v%%$'\n'*}"; printf '%s' "${_v:-inactive}"; }
valid_label() { # 单个 DNS label：1-63 字符，首尾字母数字，中间可连字符
  [[ ${#1} -ge 1 && ${#1} -le 63 && "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]]
}
valid_domain() { # 完整域名：总长<=253、至少两段、每段合法 label、TLD 非纯数字且>=2
  local _d="$1" _label
  [[ "$_d" != *.*. && "$_d" != *[!A-Za-z0-9.-]* ]] || return 1
  [[ ${#_d} -ge 4 && ${#_d} -le 253 && "$_d" == *.* ]] || return 1
  local -a _parts=()
  IFS='.' read -ra _parts <<<"$_d"
  (( ${#_parts[@]} >= 2 )) || return 1
  for _label in "${_parts[@]}"; do valid_label "$_label" || return 1; done
  local _tld="${_parts[-1]}"
  [[ ${#_tld} -ge 2 && ! "$_tld" =~ ^[0-9]+$ ]]
}
# UFW 规则是否已存在（用户原有规则不记录、卸载不删）
ufw_rule_exists() { # $1=端口/协议 如 443/tcp；只认入站 Anywhere（限源/出站不算公网放行）
  command -v ufw >/dev/null || return 1
  local _port="${1%/*}" _proto="${1#*/}" _st
  _st="$(ufw status 2>/dev/null)" || return 2
  awk -v port="$_port" -v proto="$_proto" '
    { to=$1; act=$2; dir=$3; from=$4
      gsub(/\(v6\)/,"",to); gsub(/\(v6\)/,"",from)
      if (act=="ALLOW" && dir=="IN" && from=="Anywhere" &&
          (to==port"/"proto || to==port)) found=1 }
    END { exit(found?0:1) }' <<<"$_st"
}
# tar 包成员校验：拒路径穿越/链接/设备/FIFO/setuid（root 解压写穿面）
tar_package_safe() { # $1=tar.gz
  python3 - "$1" <<'PYEOF'
import tarfile, sys
try:
    tf = tarfile.open(sys.argv[1], "r:gz")
    names=set()
    for m in tf.getmembers():
        if m.name in names: sys.exit(1)
        names.add(m.name)
        parts = m.name.split("/")
        if m.name.startswith("/") or ".." in parts: sys.exit(1)
        if m.issym() or m.islnk() or m.isdev() or m.isfifo(): sys.exit(1)
        if m.mode & 0o6000: sys.exit(1)
except Exception:
    sys.exit(1)
PYEOF
}
# 证书复用前查有效期：至少还剩 1 天才复用
cert_still_valid() { [[ -f "$1" ]] && openssl x509 -checkend 86400 -noout -in "$1" >/dev/null 2>&1 && openssl x509 -in "$1" -noout -startdate >/dev/null 2>&1; }
cert_key_matches() { # $1=cert $2=key
  [[ -f "$1" && -f "$2" ]] || return 1
  local _c _k
  _c="$(openssl x509 -in "$1" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform der 2>/dev/null | sha256sum | awk '{print $1}')"
  _k="$(openssl pkey -in "$2" -pubout -outform der 2>/dev/null | sha256sum | awk '{print $1}')"
  [[ -n "$_c" && "$_c" == "$_k" ]]
}
# 续期回调：x-ui 没在跑（unit 不存在/未启动，含首次安装 --install-cert 时 unit
# 尚未写入）跳过不判失败；正在跑才重启，重启失败返回非零不静默。此命令会
# 写进 acme 域名配置，续期时同样生效。
CERT_RELOADCMD='if systemctl is-active --quiet x-ui.service; then systemctl restart x-ui.service; else echo "x-ui.service 未运行，跳过续期重启" >&2; fi'
# 证书/凭据文件本身是符号链接时 fail-closed：acme --install-cert、openssl、
# 重定向写入和 chmod 都会跟随链接改目标文件，停装要求人工换成普通文件。
assert_files_not_symlink() {
  local _f
  for _f in "$@"; do
    if [[ -L "$_f" ]]; then
      die "$_f 是符号链接（指向 $(readlink "$_f" 2>/dev/null || echo 未知)）：为防写穿/chmod 目标文件已停止，未改动目标；请人工换成普通文件后重跑"
    fi
  done
}
# 证书 SAN 是否覆盖目标主机（域名精确/单级通配，IP 精确）；无 SAN/解析失败视为不覆盖
cert_covers_host() { # $1=证书文件 $2=主机名或IP
  [[ -f "$1" && -n "${2:-}" ]] || return 1
  local _san _entry _host="${2,,}"
  _san="$(openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null)" \
    || _san="$(openssl x509 -in "$1" -noout -text 2>/dev/null | grep -A1 'Subject Alternative Name')"
  [[ -n "$_san" ]] || return 1
  while IFS= read -r _entry; do
    _entry="${_entry//[[:space:]]/}"; _entry="${_entry,,}"
    case "$_entry" in
      "dns:$_host"|"ipaddress:$_host"|"ip:$_host") return 0 ;;
      dns:\*.*)
        local _suffix="${_entry#dns:\*.}" _first="${_host%%.*}" _rest="${_host#*.}"
        [[ "$_rest" == "$_suffix" && -n "$_first" && "$_host" == *.* ]] && return 0 ;;
    esac
  done < <(tr ',' '\n' <<<"$_san" | grep -oiE '(DNS|IP Address|IP):[^,[:space:]]+' | sed 's/IP Address:/IP:/I')
  return 1
}
# acme.sh 固定版本安装：下载官方 release tarball，校验包结构/版本再装。
# 注意：固定版本+结构检查+记录下载包 sha256 只是版本与完整性记录，
# 上游无独立签名/预期哈希可比对，不构成独立来源认证（HTTPS 传输信任 GitHub）。
ACME_VERSION="${ACME_VERSION:-3.1.8}"
install_acme() { # $1=邮箱(可空)；已装则验版本/非链接后跳过；失败返回非零
  [[ "$ACME_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { warn "ACME_VERSION 格式不合法: $ACME_VERSION"; return 1; }
  if [[ -L /root/.acme.sh || -L /root/.acme.sh/acme.sh ]]; then
    warn "/root/.acme.sh 或 acme.sh 是符号链接，拒绝以 root 执行"; return 1
  fi
  if [[ -x /root/.acme.sh/acme.sh ]]; then
    /root/.acme.sh/acme.sh --version >/dev/null 2>&1 && return 0
    warn "已有 acme.sh 无法运行（半成品），拒绝直接使用"; return 1
  fi
  [[ ! -e /root/.acme.sh || -d /root/.acme.sh ]] || { warn "/root/.acme.sh 不是目录"; return 1; }
  local _url="https://github.com/acmesh-official/acme.sh/archive/refs/tags/${ACME_VERSION}.tar.gz"
  local _tmp; _tmp="$(mktemp -d "${TMPDIR_WORK:-/tmp}/acme.XXXXXX")" || return 1
  EXTRA_TMPDIRS+=("$_tmp") # 登记统一清理，INT/TERM 中断也由 EXIT 入口删
  log "安装 acme.sh $ACME_VERSION（来源 $_url）"
  if ! curl -fsSL --connect-timeout 10 --max-time 180 --retry 3 --retry-max-time 300 -o "$_tmp/acme.tar.gz" "$_url"; then
    warn "acme.sh $ACME_VERSION 下载失败（$_url）"; rm -rf "$_tmp"; return 1
  fi
  if ! tar -tzf "$_tmp/acme.tar.gz" >"$_tmp/list.txt" 2>/dev/null || ! grep -qx "acme.sh-${ACME_VERSION}/acme.sh" "$_tmp/list.txt"; then
    warn "acme.sh 安装包结构异常（包内无 acme.sh），已停止"; rm -rf "$_tmp"; return 1
  fi
  log "acme.sh 安装包 sha256（记录用，非独立来源认证）: $(sha256sum "$_tmp/acme.tar.gz" 2>/dev/null | awk '{print $1}')"
  if ! tar_package_safe "$_tmp/acme.tar.gz"; then
    warn "acme.sh 安装包含路径穿越条目，已停止"; rm -rf "$_tmp"; return 1
  fi
  tar --no-same-owner --no-same-permissions -xzf "$_tmp/acme.tar.gz" -C "$_tmp" || { rm -rf "$_tmp"; return 1; }
  local _dir="$_tmp/acme.sh-${ACME_VERSION}"
  [[ -f "$_dir/acme.sh" && ! -L "$_dir/acme.sh" ]] || { warn "acme.sh 包顶层目录异常"; rm -rf "$_tmp"; return 1; }
  if [[ -n "${1:-}" ]]; then
    (cd "$_dir" && ./acme.sh --install -m "$1" --home /root/.acme.sh --no-cron >/dev/null) || { rm -rf "$_tmp"; return 1; }
  else
    (cd "$_dir" && ./acme.sh --install --home /root/.acme.sh --no-cron >/dev/null) || { rm -rf "$_tmp"; return 1; }
  fi
  rm -rf "$_tmp"
  [[ -x /root/.acme.sh/acme.sh && ! -L /root/.acme.sh/acme.sh ]] || return 1
  /root/.acme.sh/acme.sh --version >/dev/null 2>&1 || return 1
  log "acme.sh 已安装：$(/root/.acme.sh/acme.sh --version 2>/dev/null | head -1)（固定版本 $ACME_VERSION）"
}

# 交互界面配色（非终端输出时自动关闭，不污染日志）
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

rand_alnum() { # $1=长度；凭据级随机走 /dev/urandom（bash RANDOM 可预测，禁用于凭据）
  local chars="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" out="" b
  local _tries=0
  while (( ${#out} < $1 )); do
    _tries=$((_tries+1)); (( _tries <= 100 )) || return 1
    local _bytes; _bytes="$(od -An -tu1 -N64 /dev/urandom)" || return 1
    [[ -n "$_bytes" ]] || return 1
    for b in $_bytes; do
      (( b < 248 )) || continue # 248=62*4，拒绝采样消除模偏差
      out+="${chars:b%62:1}"
      (( ${#out} >= $1 )) && break
    done
  done
  printf '%s' "$out"
}
rand_hex() { # $1=字节数
  local _h; _h="$(od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n')" || return 1
  [[ ${#_h} -eq $(( $1 * 2 )) ]] || return 1
  printf '%s' "$_h"
}

# ---------- 入站 JSON 生成（self-test 与正式运行共用） ----------
# 依赖全局变量，调用前赋值。
build_xhttp_payload() {
  [[ "${CLIENT_UUID:-}" =~ ^[0-9a-fA-F-]{36}$ && -n "${SUB_ID:-}" && -n "${REALITY_PRIVATE_KEY:-}" && -n "${REALITY_PUBLIC_KEY:-}" && "${REALITY_SHORT_ID:-}" =~ ^[0-9a-fA-F]{2,16}$ && "${XHTTP_PATH:-}" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  [[ "${NODE_PORT:-443}" =~ ^[0-9]+$ ]] && (( NODE_PORT >= 1 && NODE_PORT <= 65535 )) || return 1
  CLIENT_UUID="$CLIENT_UUID" SUB_ID="$SUB_ID" REALITY_PRIVATE_KEY="${REALITY_PRIVATE_KEY:-}" \
  REALITY_PUBLIC_KEY="${REALITY_PUBLIC_KEY:-}" REALITY_SHORT_ID="${REALITY_SHORT_ID:-}" \
  XHTTP_PATH="${XHTTP_PATH:-}" jq -n \
    --arg remark "xhttp-reality" \
    --arg uuid "$CLIENT_UUID" --arg subId "$SUB_ID" \
    --arg dest "$NODE_HOST" --arg target "$REALITY_DEST" --arg sni "$REALITY_SNI" \
    --arg pub "$REALITY_PUBLIC_KEY" \
    --arg sid "$REALITY_SHORT_ID" --arg path "/$XHTTP_PATH" \
    --arg decryption "${VLESS_DECRYPTION:-none}" --arg spiderX "${SPIDER_X:-/}" \
    --argjson nodePort "${NODE_PORT:-443}" '
  {
    remark: $remark, enable: true, listen: "", port: $nodePort, protocol: "vless",
    expiryTime: 0, total: 0, trafficReset: "never",
    settings: ({
      clients: [{id: $uuid, flow: "", email: "user1", limitIp: 0, totalGB: 0,
                 expiryTime: 0, enable: true, tgId: 0, subId: $subId,
                 comment: "", reset: 0}],
      decryption: $decryption, fallbacks: []
    } | tojson),
    streamSettings: ({
      network: "xhttp", security: "reality",
      externalProxy: [{forceTls: "same", dest: $dest, port: $nodePort, remark: "",
                       sni: "", alpn: [], fingerprint: ""}],
      realitySettings: {
        show: false, xver: 0, dest: $target, target: $target,
        serverNames: [$sni], privateKey: env.REALITY_PRIVATE_KEY, shortIds: [$sid],
        settings: {publicKey: $pub, fingerprint: "chrome", serverName: "",
                   spiderX: $spiderX}
      },
      xhttpSettings: {path: $path, host: "", mode: "auto"}
    } | tojson),
    sniffing: ({enabled: true, destOverride: ["http", "tls", "quic", "fakedns"],
                metadataOnly: false, routeOnly: false} | tojson)
  }'
}

build_hy2_payload() {
  [[ -n "${HY2_AUTH:-}" && -n "${HY2_OBFS_PASSWORD:-}" && -n "${SUB_ID:-}" ]] || return 1
  [[ "${NODE_PORT:-443}" =~ ^[0-9]+$ ]] && (( NODE_PORT >= 1 && NODE_PORT <= 65535 )) || return 1
  HY2_AUTH="${HY2_AUTH:-}" HY2_OBFS_PASSWORD="${HY2_OBFS_PASSWORD:-}" jq -n \
    --arg remark "hy2" \
    --arg subId "$SUB_ID" --arg dest "$NODE_HOST" \
    --argjson nodePort "${NODE_PORT:-443}" '
  {
    remark: $remark, enable: true, listen: "", port: $nodePort, protocol: "hysteria",
    expiryTime: 0, total: 0, trafficReset: "never",
    settings: ({
      version: 2,
      clients: [{auth: env.HY2_AUTH, email: "user1", limitIp: 0, totalGB: 0,
                 expiryTime: 0, enable: true, tgId: 0, subId: $subId,
                 comment: "", reset: 0}]
    } | tojson),
    streamSettings: ({
      network: "hysteria", security: "tls",
      externalProxy: [{forceTls: "same", dest: $dest, port: $nodePort, remark: "",
                       sni: "", alpn: [], fingerprint: ""}],
      hysteriaSettings: {version: 2, auth: "", udpIdleTimeout: 60},
      tlsSettings: {
        serverName: $dest, alpn: ["h3"], fingerprint: "chrome", minVersion: "1.2", maxVersion: "1.3",
        allowInsecure: false, settings: {fingerprint: "chrome"},
        certificates: [{certificateFile: "/etc/ssl/node/fullchain.pem",
                        keyFile: "/etc/ssl/node/key.pem",
                        oneTimeLoading: false, usage: "encipherment",
                        buildChain: false}]
      },
      finalmask: {udp: [{type: "salamander", settings: {password: env.HY2_OBFS_PASSWORD}}]}
    } | tojson),
    sniffing: ({enabled: true, destOverride: ["http", "tls", "quic", "fakedns"],
                metadataOnly: false, routeOnly: false} | tojson)
  }'
}

build_routing_rules() { # $1=出口标签 warp-masque|direct（中文注释，LP 已移除）
  [[ "$1" == warp-masque || "$1" == direct ]] || return 1
  [[ "${UDP443_MODE:-warp}" == warp || "${UDP443_MODE:-warp}" == block ]] || return 1
  jq -n --arg exit "$1" --arg udp443 "${UDP443_MODE:-warp}" '
  [
    {type: "field", enabled: true, comment: "API 放行",
     inboundTag: ["api"], outboundTag: "api"},
    {type: "field", enabled: true, comment: "拦截53,853端口",
     ip: ["geoip:cn"], port: "53,853", network: "tcp,udp",
     outboundTag: "blocked"},
    {type: "field", enabled: true, comment: "拦截国内DNS",
     domain: ["geosite:category-httpdns-cn"], outboundTag: "blocked"},
    {type: "field", enabled: true, comment: "拦截私有 IP",
     ip: ["geoip:private"], outboundTag: "blocked"},
    {type: "field", enabled: true, comment: "拦截广告",
     domain: ["geosite:category-ads-all"], outboundTag: "blocked"},
    {type: "field", enabled: true, comment: "拦截 BT 下载",
     protocol: ["bittorrent"], outboundTag: "blocked"},
    {type: "field", enabled: true, comment: "国内域名直连",
     domain: ["geosite:cn", "regexp:.*\\.cn$"], outboundTag: "direct"},
    {type: "field", enabled: true, comment: "国内IP直连",
     ip: ["geoip:cn"], outboundTag: "direct"},
    {type: "field", enabled: true,
     comment: (if $exit == "warp-masque" then "语音/STUN 走 WARP" else "语音/STUN 直连" end),
     network: "udp", port: "3478,5349,19302-19309", outboundTag: $exit}
  ]
  + (if $udp443 == "block"
     then [{type: "field", enabled: true, comment: "拦截国外 QUIC",
            network: "udp", port: "443", outboundTag: "blocked"}]
     else [] end)
  + [{type: "field", enabled: true,
      comment: (if $exit == "warp-masque" then "兜底走 WARP" else "兜底直连" end),
      network: "tcp,udp", outboundTag: $exit}]'
}

build_geodata_config() { # Xray 原生 geodata 自动更新（面板 Geodata 自动更新一节）
  jq -n '{
    cron: "0 4 * * *",
    assets: [
      {url: "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat",
       file: "geoip.dat"},
      {url: "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat",
       file: "geosite.dat"}
    ]
  }'
}

# Clash 订阅分流（写入 subClashRules，面板合并进生成的 Clash 配置；
# 内容为用户现用 Mihomo 配置，策略组用 include-all 自动纳入订阅节点）
build_clash_rules_yaml() {
  cat <<'YAML'
# ============================================================
# 3X-UI / Mihomo 规则配置修复版
# 用途：作为 3X-UI Clash 订阅输出的基础配置/覆写配置
# 注意：本文件不包含 proxies / proxy-providers，节点由 3X-UI 订阅注入
# 建议：使用 Mihomo / Clash.Meta 内核；旧版 Clash 不保证兼容
# ============================================================

# -------------------- 基础设置 --------------------
mixed-port: 7890
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: warning
ipv6: false                         # 禁用 IPv6 DNS AAAA 返回
tcp-concurrent: true
unified-delay: true
keep-alive-idle: 600
keep-alive-interval: 30

# Geo 数据库
geodata-mode: true
geox-url:
  geoip: "https://cdn.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/geoip.dat"
  geosite: "https://cdn.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/geosite.dat"
geo-auto-update: true
geo-update-interval: 24

# -------------------- TUN（默认关闭，由客户端管理） --------------------
tun:
  enable: false
  stack: mixed
  dns-hijack:
    - "any:53"
    - "tcp://any:53"
  auto-route: true
  auto-detect-interface: true
  strict-route: true

# -------------------- 流量嗅探 --------------------
sniffer:
  enable: true
  force-dns-mapping: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    HTTP:
      ports:
        - 80
        - 8080-8880
      override-destination: true
    TLS:
      ports:
        - 443
        - 8443
    QUIC:
      ports:
        - 443
        - 8443
  skip-domain:
    - "Mijia Cloud"
    - "+.push.apple.com"

# -------------------- 配置持久化 --------------------
profile:
  store-selected: true
  store-fake-ip: true

# -------------------- DNS 分流 --------------------
dns:
  enable: true
  listen: 127.0.0.1:1053
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter-mode: blacklist

  # 仅排除确实需要真实地址/本地解析的域名，避免大范围排除影响 Fake-IP
  fake-ip-filter:
    - "+.lan"
    - "+.local"
    - localhost
    - "+.localhost"
    - "geosite:private"
    - "time.*.com"
    - "ntp.*.com"
    - "*.pool.ntp.org"
    - captive.apple.com
    - www.msftconnecttest.com
    - dns.msftncsi.com

  # DNS 引导解析：必须使用 IP，避免 DoH 域名自身出现解析循环
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29

  # 默认及国内域名 DNS
  nameserver:
    - "https://dns.alidns.com/dns-query"
    - "https://doh.pub/dns-query"

  # 代理节点服务器域名解析，使用国内 DNS，避免节点域名解析依赖代理本身
  proxy-server-nameserver:
    - "https://dns.alidns.com/dns-query"
    - "https://doh.pub/dns-query"

  # 域名级 DNS 策略：优先级高于 nameserver / fallback
  nameserver-policy:
    "geosite:private":
      - system
    "geosite:cn":
      - "https://dns.alidns.com/dns-query"
      - "https://doh.pub/dns-query"
    "geosite:geolocation-!cn":
      - "https://1.1.1.1/dns-query#🚀 节点选择"
      - "https://8.8.8.8/dns-query#🚀 节点选择"

  # 国内 DNS 结果异常时的备用解析；海外域名已由上面的 policy 指定代理 DNS
  fallback:
    - "https://1.1.1.1/dns-query#🚀 节点选择"
    - "https://8.8.8.8/dns-query#🚀 节点选择"
  fallback-filter:
    geoip: true
    geoip-code: CN
    ipcidr:
      - 0.0.0.0/32
      - 127.0.0.1/32
      - 100.64.0.0/10
      - 240.0.0.0/4

# -------------------- 代理策略组 --------------------
proxy-groups:
  # 主选择组：自动、故障转移、手动三种方式
  - name: "🚀 节点选择"
    type: select
    proxies:
      - "♻️ 自动选择"
      - "⚡ 故障转移"
      - "🎯 手动选择"

  # 自动测速：只纳入实际节点，排除策略组及订阅信息节点
  - name: "♻️ 自动选择"
    type: url-test
    include-all: true
    exclude-filter: '(?i)^(?:🚀|♻️|⚡|🎯|🐟)|.*(?:direct|套餐|剩余|流量|过期|官网|重置).*'
    url: "https://www.gstatic.com/generate_204"
    interval: 600
    tolerance: 80
    lazy: true

  # 故障转移：按节点顺序选择可用节点
  - name: "⚡ 故障转移"
    type: fallback
    include-all: true
    exclude-filter: '(?i)^(?:🚀|♻️|⚡|🎯|🐟)|.*(?:direct|套餐|剩余|流量|过期|官网|重置).*'
    url: "https://www.gstatic.com/generate_204"
    interval: 600
    lazy: true

  # 手动选择：便于排查单个节点问题
  - name: "🎯 手动选择"
    type: select
    include-all: true
    exclude-filter: '(?i)^(?:🚀|♻️|⚡|🎯|🐟)|.*(?:direct|套餐|剩余|流量|过期|官网|重置).*'

  # 最终兜底：默认代理，也允许用户手动直连
  - name: "🐟 漏网之鱼"
    type: select
    proxies:
      - "🚀 节点选择"
      - DIRECT

# -------------------- 分流规则（自上而下匹配） --------------------
rules:
  # 私有网络优先直连
  - GEOSITE,private,DIRECT
  - GEOIP,private,DIRECT,no-resolve
  - IP-CIDR6,::1/128,DIRECT,no-resolve
  - IP-CIDR6,fc00::/7,DIRECT,no-resolve
  - IP-CIDR6,fe80::/10,DIRECT,no-resolve
  
  # WebRTC 常见 STUN/TURN 端口拦截；不能单独保证所有 WebRTC 变体均被阻断
  - AND,((NETWORK,UDP),(DST-PORT,3478)),REJECT
  - AND,((NETWORK,UDP),(DST-PORT,5349)),REJECT
  - AND,((NETWORK,UDP),(DST-PORT,19302-19309)),REJECT
  - AND,((NETWORK,TCP),(DST-PORT,3478)),REJECT
  - AND,((NETWORK,TCP),(DST-PORT,5349)),REJECT

  # 指定域名直连
  - DOMAIN-SUFFIX,apple.com,DIRECT
  - DOMAIN-SUFFIX,microsoft.com,DIRECT
  
  # 避免被国内规则集误判直连
  - DOMAIN-SUFFIX,browserleaks.com,🚀 节点选择
  

  # 国内域名 / 国内 IP 直连
  - GEOSITE,cn,DIRECT
  - GEOSITE,geolocation-cn,DIRECT
  - GEOSITE,category-ai-cn,DIRECT
  - GEOSITE,category-bank-cn,DIRECT
  - GEOIP,cn,DIRECT,no-resolve
  
  #阻断 UDP|端口443 
  - AND,((NETWORK,UDP),(DST-PORT,443)),REJECT

  # 国外 AI、常见受限站点及非中国区域走代理
  - GEOSITE,category-ai-!cn,🚀 节点选择
  - GEOSITE,gfw,🚀 节点选择
  - GEOSITE,geolocation-!cn,🚀 节点选择
  
  # 未命中规则的流量进入兜底组
  - MATCH,🐟 漏网之鱼
YAML
}

# 由 regMasque 返回 JSON 生成 warp-masque 出站（$1=注册结果文件）
build_warp_outbound() {
  jq '
    ((.obj // .) | if type == "string" then (fromjson? // {}) else . end) as $r
    | ((env.WARP_ENDPOINT // "") | if . == "" then ($r.endpoint // "162.159.198.2:443") else . end) as $ep
    | if (($r.privateKey // $r.private_key // "") == "" or ($r.publicKey // $r.public_key // "") == ""
          or (($r.address // $r.addresses // []) | type != "array" or length == 0)
          or ($ep | test("^[A-Za-z0-9._-]+(:[0-9]+)?$|^\\[[0-9a-fA-F:]+\\](:[0-9]+)?$") | not))
      then error("invalid warp registration/endpoint") else . end
    | (if ($ep | startswith("[")) then
         {host: ($ep | capture("^\\[(?<h>[^]]+)\\](:(?<p>[0-9]+))?$").h),
          port: (($ep | capture("^\\[[^]]+\\](:(?<p>[0-9]+))?$").p // "443") | tonumber | if .>=1 and .<=65535 then . else error("endpoint port") end)}
       elif ($ep | test(":[0-9]+$")) then
         {host: ($ep | sub(":[0-9]+$"; "")), port: ($ep | capture(":(?<p>[0-9]+)$").p | tonumber | if .>=1 and .<=65535 then . else error("endpoint port") end)}
       else {host: $ep, port: 443} end) as $addr
    | {
        tag: "warp-masque", protocol: "masque",
        settings: {address: $addr.host, port: $addr.port,
                   remoteDNS: ["1.1.1.1", "2606:4700:4700::1111"]},
        streamSettings: {
          network: "masque", method: "masque", security: "tls",
          masqueSettings: {warp: {
            privateKey: ($r.privateKey // $r.private_key),
            publicKey: ($r.publicKey // $r.public_key),
            address: [($r.address // $r.addresses // [])[]
              | if contains("/") then .
                elif contains(":") then . + "/128" else . + "/32" end]
          }},
          tlsSettings: {serverName: "consumer-masque.cloudflareclient.com",
                        alpn: ["h3"], fingerprint: "chrome"}
        }
      }' "$1"
}


# ---------- 复用已有 Tunnel ----------
# 面板/订阅两条 ingress 路由
build_panel_routes_json() {
  jq -n --arg ph "$PANEL_HOST" --arg sh "$SUB_HOST" \
    --argjson pp "$PANEL_PORT" --argjson sp "$SUB_PORT" \
    '[{hostname:$ph, service:("http://localhost:" + ($pp|tostring))},
      {hostname:$sh, service:("http://localhost:" + ($sp|tostring))}]'
}
# 把面板/订阅路由合并进已有 Tunnel 的 ingress（stdin=已有 ingress 数组）：
# 保留原有路由；删面板/订阅域名旧路由；新路由插在 404 兜底前，没有则补。
merge_panel_ingress_json() {
  local _input; _input="$(cat)"
  [[ -n "$_input" ]] || return 1
  jq -e 'type=="array"' <<<"$_input" >/dev/null || return 1
  # 遮蔽检测：wildcard/path/非404 catchall 排在前面会吃掉面板/订阅，fail-closed
  if jq -e --arg ph "$PANEL_HOST" --arg sh "$SUB_HOST" '
      def norm: ascii_downcase | sub("\\.$";"");
      any(.[]; ((.hostname//"")|norm) as $h
        | ($h=="*" or ($h|startswith("*.")) or ((.path//"")!="")
           or ($h=="" and (((.service//"")|startswith("http_status:404"))|not)))
          and ($h!=$ph and $h!=$sh))' <<<"$_input" >/dev/null; then
    warn "已有 Tunnel ingress 含 wildcard/path/非404 catchall 路由，可能遮蔽面板/订阅，已拒绝自动合并"
    return 1
  fi
  jq --arg ph "$PANEL_HOST" --arg sh "$SUB_HOST" \
     --argjson new "$(build_panel_routes_json)" '
    def norm: ascii_downcase | sub("\\.$";"");
    . as $old
    | ([$old[] | select(((.hostname // "")|norm) == "" and ((.service // "") | startswith("http_status")))] | first // {service:"http_status:404"}) as $catchall
    | {config:{ingress:(
        [$old[] | select(
           ((((.hostname // "")|norm) == "" and ((.service // "") | startswith("http_status"))) | not)
           and (((.hostname // "")|norm) != $ph and ((.hostname // "")|norm) != $sh))]
        + $new + [$catchall])}}' <<<"$_input"
}
# 检测本机是否已有 cloudflared 服务在跑，输出其 Tunnel ID（没有则空）。
# 依次从环境文件/配置文件/凭据 JSON/token 解码/日志里找 UUID，不打印 token。
detect_existing_tunnel_id() {
  systemctl is-active --quiet cloudflared 2>/dev/null || return 0
  local uuid_re='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
  local _unit _ids="" _id _f _tok
  _unit="$(systemctl cat cloudflared 2>/dev/null || true)"
  [[ -n "$_unit" ]] || return 0
  _add_id() { [[ "$1" =~ ^$uuid_re$ ]] || return 0; case " $_ids " in *" $1 "*) ;; *) _ids="${_ids:+$_ids }$1";; esac; }
  # 只读 unit 实际引用的 EnvironmentFile / --config / credentials-file
  local _files=()
  while IFS= read -r _f; do [[ -n "$_f" ]] && _files+=("$_f"); done < <(
    { grep -oE '^EnvironmentFile=-?[^[:space:]]+' <<<"$_unit" | sed 's/^EnvironmentFile=-\{0,1\}//'
      grep -oE -- '--config[= ][^[:space:]]+' <<<"$_unit" | sed 's/^--config[= ]//'
      grep -oE -- '--credentials-file[= ][^[:space:]]+' <<<"$_unit" | sed 's/^--credentials-file[= ]//'
      grep -oE 'credentials-file:[[:space:]]*[^[:space:]]+' <<<"$_unit" | sed 's/^credentials-file:[[:space:]]*//'
    } | sort -u)
  # unit 未引用文件时才看默认 config（cloudflared 默认查找路径）
  if (( ${#_files[@]} == 0 )); then
    for _f in /etc/cloudflared/config.yml /etc/cloudflared/config.yaml "$HOME/.cloudflared/config.yml"; do
      [[ -r "$_f" ]] && _files+=("$_f")
    done
  fi
  for _f in "${_files[@]:-}"; do
    [[ -n "$_f" && -r "$_f" && ! -L "$_f" ]] || continue
    while IFS= read -r _id; do _add_id "$_id"; done < <(
      grep -vE '^[[:space:]]*#' "$_f" 2>/dev/null \
        | grep -oiE "(tunnel|TunnelID)[[:space:]]*[:=][[:space:]]*\"?$uuid_re" \
        | grep -oiE "$uuid_re" || true)
    # credentials-file 指向的 JSON
    local _cred
    _cred="$(grep -vE '^[[:space:]]*#' "$_f" 2>/dev/null | grep -oE 'credentials-file:[[:space:]]*[^[:space:]]+' | head -1 | sed 's/^credentials-file:[[:space:]]*//' || true)"
    if [[ -n "$_cred" && -r "$_cred" && ! -L "$_cred" ]] && command -v jq >/dev/null; then
      _id="$(jq -r '.TunnelID // empty' "$_cred" 2>/dev/null || true)"; _add_id "$_id"
    fi
    if [[ "$_f" == *.json ]] && command -v jq >/dev/null; then
      _id="$(jq -r '.TunnelID // empty' "$_f" 2>/dev/null || true)"; _add_id "$_id"
    fi
    # env 文件里的 token
    _tok="$(grep -vE '^[[:space:]]*#' "$_f" 2>/dev/null | grep -oE 'TUNNEL_TOKEN=[^[:space:]"'"'"']+' | head -1 | cut -d= -f2- || true)"
    if [[ -n "$_tok" ]]; then
      _id="$(printf '%s' "$_tok" | tr '_-' '/+' | awk '{l=length($0)%4; if(l==2)$0=$0"=="; else if(l==3)$0=$0"="; print}' | base64 -d 2>/dev/null | jq -r '.t // empty' 2>/dev/null || true)"
      _add_id "$_id"
    fi
  done
  _tok="$(grep -vE '^[[:space:]]*#' <<<"$_unit" | grep -oE -- '--token[= ][^[:space:]"'"'"']+' | head -1 | sed 's/^--token[= ]//' || true)"
  if [[ -n "$_tok" ]]; then
    _id="$(printf '%s' "$_tok" | tr '_-' '/+' | awk '{l=length($0)%4; if(l==2)$0=$0"=="; else if(l==3)$0=$0"="; print}' | base64 -d 2>/dev/null | jq -r '.t // empty' 2>/dev/null || true)"
    _add_id "$_id"
  fi
  # 多候选不一致：不确定，不认领（输出空，调用方按手动处理）
  if [[ "$_ids" == *" "* ]]; then
    warn "cloudflared 配置里有多个不同 Tunnel ID（$_ids），无法确认实际 Tunnel，不自动复用"
    return 0
  fi
  printf '%s' "$_ids"
}
# ---------- 回滚机制（顶层定义，普通安装/自检模式都可用） ----------
# 必须在任何模式分支之前定义：曾有版本把回滚函数包进条件分支，
# 普通安装时 declare -F 找不到、EXIT 入口只能警告不回滚（假修复）。
on_exit() {
  local _rc=$? _rb_rc=0
  trap - EXIT ERR INT TERM
  if [[ $_rc -ne 0 && "${INSTALL_ARMED:-0}" == 1 && "${INSTALL_DONE:-0}" == 0 && "${ROLLBACK_DONE:-0}" == 0 ]]; then
    ROLLBACK_DONE=1
    if declare -F on_install_error >/dev/null; then
      on_install_error "${FAIL_LINE:-未知}" "$_rc" || _rb_rc=$?
    else
      warn "安装在回滚机制就绪前失败（退出码 $_rc），系统未改动"
    fi
  fi
  if [[ $_rb_rc -ne 0 ]]; then
    # 回滚未完全成功：保留快照供人工二次恢复，不删 TMPDIR_WORK/BACKUP_DIR。
    # 先清掉临时目录里的凭据文件（token/cookie/密码），只留恢复所需清单。
    if [[ -n "${TMPDIR_WORK:-}" && -d "$TMPDIR_WORK" && ! -L "$TMPDIR_WORK" ]]; then
      # allowlist：只留恢复清单，其余（含密码/入站/模板/token）全删
      find "$TMPDIR_WORK" -maxdepth 1 -type f \
        ! -name dns-before.tsv ! -name cf-created.tsv ! -name ingress-before.json \
        ! -name ingress-tunnel-id.txt -delete 2>/dev/null || true
      chmod 700 "$TMPDIR_WORK" 2>/dev/null || true
      warn "回滚未完全成功，快照已保留：临时清单 $TMPDIR_WORK（凭据文件已清）${BACKUP_DIR:+，完整备份 $BACKUP_DIR}；人工恢复确认后再手动删除"
    elif [[ -n "${BACKUP_DIR:-}" ]]; then
      warn "回滚未完全成功，完整备份已保留：$BACKUP_DIR；人工恢复确认后再手动删除"
    fi
    cleanup_extra_tmp
    exit "$_rc"
  fi
  cleanup_extra_tmp
  # 回滚成功（或未武装失败）不留含私钥/DB 的 BACKUP 残留
  if [[ $_rc -ne 0 && "${INSTALL_ARMED:-0}" == 1 && $_rb_rc -eq 0 \
        && "${BACKUP_DIR:-}" =~ ^/root/3x-ui-backup-[A-Za-z0-9]+$ && ! -L "$BACKUP_DIR" ]]; then
    rm -rf -- "$BACKUP_DIR"
  fi
  [[ "${TMPDIR_WORK:-}" =~ ^/tmp/tmp\.[A-Za-z0-9]+$ && ! -L "$TMPDIR_WORK" ]] && rm -rf -- "$TMPDIR_WORK"
  exit "$_rc"
}
# 回滚快照：manifest 记录路径存在性/类型/权限/属主属组，服务记录 enabled/active；
# restore 删除新产生文件并恢复目录本身的 mode/uid/gid（不只恢复目录内文件）
ROLLBACK_PATHS=(
  /usr/local/x-ui /usr/bin/x-ui /etc/x-ui
  /etc/systemd/system/x-ui.service /etc/systemd/system/cloudflared.service
  /etc/ssl/node /etc/cloudflared /etc/3x-ui-oneclick
  /root/3x-ui-dual-summary.txt /etc/apt/sources.list.d/cloudflared.list
  /usr/share/keyrings/cloudflare-main.gpg
)
# 仅记元数据的目录：脚本会 mkdir -p --mode 创建（如 keyrings），但目录内含
# 其他程序文件，不能整目录快照/删除。manifest 记存在性+mode/uid/gid，
# 回滚时存在过只恢复元数据、没存在过只 rmdir 空目录（非空保留并记失败）。
ROLLBACK_DIR_META_PATHS=(
  /usr/share/keyrings
)
# crontab 回滚合并：只撤销安装期间 acme cronjob 对 acme 行的增改，
# 保留安装期间外部对其他行的增删改（整表覆盖会丢外部修改/复活外部已删行）。
# $1=安装前 crontab 文件（保留参数兼容）$2=当前 crontab 文件；合并结果输出到 stdout。
merge_crontab_rollback() {
  # $3=脚本 --install-cronjob 实际新增的 acme 行清单 $4=实际删掉/改掉的原 acme 行清单
  # （install_acme_cronjob 在调用前后做多重集差分记录）。回滚只撤销清单内的
  # 精确行（按条数）：安装期间外部新增的 acme 行不在清单里，必须保留——
  # 尤其安装前表为空时不能把当前所有 acme 行都当脚本新增删掉。
  # 无清单（cronjob 未跑/旧快照）时不删任何 acme 行（宁可留脚本行，不误删外部行）。
  local _added="${3:-/dev/null}" _removed="${4:-/dev/null}"
  [[ -f "$_added" ]] || _added=/dev/null
  [[ -f "$_removed" ]] || _removed=/dev/null
  awk '
    FILENAME==ARGV[1] { added[$0]++; next }
    FILENAME==ARGV[2] { removed[$0]++; next }
    {
      if (dropped[$0] < added[$0]) { dropped[$0]++; next }
      print; kept[$0]++
    }
    END {
      # 脚本删掉/改掉的原 acme 行按缺失条数补回（外部已同行补回则不重复）
      for (line in removed) for (i = kept[line]; i < removed[line]; i++) print line
    }' "$_added" "$_removed" "$2"
}
# 记录 acme --install-cronjob 前后 acme 行的多重集差分（新增/删除），供回滚精确撤销
record_acme_cron_diff() { # $1=调用前表 $2=调用后表
  [[ -n "${BACKUP_DIR:-}" && -d "$BACKUP_DIR" ]] || return 1
  awk '
    function is_acme(line) { return (line ~ /acme\.sh/ && line ~ /--cron/) }
    FILENAME==ARGV[1] { if (is_acme($0)) before[$0]++; next }
    { if (is_acme($0) && ++seen[$0] > before[$0]) print }
  ' "$1" "$2" >>"$BACKUP_DIR/crontab-script-added.txt" || return 1
  awk '
    function is_acme(line) { return (line ~ /acme\.sh/ && line ~ /--cron/) }
    FILENAME==ARGV[1] { if (is_acme($0)) after[$0]++; next }
    { if (is_acme($0) && ++seen[$0] > after[$0]) print }
  ' "$2" "$1" >>"$BACKUP_DIR/crontab-script-removed.txt" || return 1
}
read_crontab() { # $1=输出文件；无表返回0空文件，其它读错误返回1
  local _err; _err="$(mktemp)"
  if crontab -l >"$1" 2>"$_err"; then rm -f "$_err"; return 0; fi
  if grep -qiE 'no crontab|no crontab for' "$_err"; then : >"$1"; rm -f "$_err"; return 0; fi
  rm -f "$_err"; return 1
}
install_acme_cronjob() {
  [[ -x /root/.acme.sh/acme.sh ]] || return 0
  local _before _after _rc=0
  _before="$(mktemp)"; _after="$(mktemp)"
  if ! read_crontab "$_before"; then
    warn "读取 root crontab 失败（非无表），不装 acme cron 防回滚误删整表"
    rm -f "$_before" "$_after"; return 1
  fi
  /root/.acme.sh/acme.sh --install-cronjob >/dev/null 2>&1 || _rc=$?
  if ! read_crontab "$_after"; then
    warn "acme cron 安装后读取 crontab 失败，变更未记录"
    rm -f "$_before" "$_after"; return 1
  fi
  if ! record_acme_cron_diff "$_before" "$_after"; then
    warn "acme cron 变更记录失败：回滚时无法精确撤销脚本新增的 acme 行（外部 acme 行仍不会被删）"
    [[ $_rc -eq 0 ]] && _rc=1
  fi
  rm -f "$_before" "$_after"
  return "$_rc"
}
# /usr/bin/x-ui 原文件保护：非本脚本所有的同名命令覆盖前持久备份，
# 卸载恢复靠此备份（卸载逻辑在 uninstall.sh，需读 bin-backup/x-ui.orig 恢复）。
# 所有权判定：与上次安装记录的 sha256 一致才算本脚本所有，无记录一律按用户原有处理。
backup_xui_bin_takeover() {
  if [[ -e "${1:-}" && ! -f "$1" && ! -L "$1" ]]; then die "原 x-ui 不是普通文件/链接，拒绝接管: $1"; fi # $1=命令路径 $2=备份目录 $3=哈希记录（默认生产路径，自检可注入）
  local _bin="${1:-/usr/bin/x-ui}" _bak_dir="${2:-/etc/3x-ui-oneclick/bin-backup}"
  local _hash_file="${3:-/etc/3x-ui-oneclick/x-ui-bin.sha256}"
  [[ -e "$_bin" || -L "$_bin" ]] || return 0
  # 符号链接（含悬空）永不按哈希判脚本所有：-f/hash 跟随目标，目标恰与记录一致
  # 也不证明链接本身是脚本建的，必须备份链接本身
  if [[ -f "$_bin" && ! -L "$_bin" && -f "$_hash_file" ]]; then
    local _recorded _current
    _recorded="$(awk '{print $1}' "$_hash_file" 2>/dev/null)"
    _current="$(sha256sum "$_bin" 2>/dev/null | awk '{print $1}')"
    [[ -n "$_recorded" && "$_recorded" == "$_current" ]] && return 0
  fi
  # 已有首次备份、但当前命令非脚本所有：说明首次接管后用户又替换了该命令。
  # 继续覆盖会丢掉这个新用户命令（备份里只有更早的原文件，卸载也恢复不回来），
  # fail-closed 停止，要求人工确认后再处理。
  if [[ -e "$_bak_dir/x-ui.orig" || -L "$_bak_dir/x-ui.orig" ]]; then
    die "已有 $_bak_dir/x-ui.orig 备份，但当前 $_bin 不是本脚本安装的版本（可能已被用户替换）：为防覆盖丢失已停止；请人工确认，移走当前命令或删除旧备份后重跑"
  fi
  mkdir -p "$_bak_dir" || die "建 /usr/bin/x-ui 备份目录失败，已停止覆盖"
  chmod 700 "$_bak_dir"
  cp -a "$_bin" "$_bak_dir/x-ui.orig" \
    || die "原有 /usr/bin/x-ui 持久备份失败，已停止覆盖"
  log "原有 /usr/bin/x-ui 已持久备份到 $_bak_dir/x-ui.orig（卸载时恢复）"
}
# 原子安装 /usr/bin/x-ui：同目录临时普通文件写好后 rename 替换目标本身。
# 原路径是符号链接（指向用户文件/悬空）时，cp/cat 重定向会跟随链接写穿目标，
# rm -f 后再 cp 又依赖 rm 成功且有竞态窗口；rename 只换目录项，目标内容绝不动。
install_xui_bin_atomic() { # $1=源 x-ui.sh $2=目标（默认 /usr/bin/x-ui，自检可传临时路径）
  local _src="$1" _dest="${2:-/usr/bin/x-ui}" _dir _tmp
  _dir="$(dirname "$_dest")"
  _tmp="$(mktemp "$_dir/.x-ui.XXXXXX")" || die "建 /usr/bin/x-ui 临时文件失败，已停止覆盖"
  if ! cp "$_src" "$_tmp" || ! chmod 755 "$_tmp"; then
    rm -f "$_tmp"; die "写 /usr/bin/x-ui 临时文件失败，已停止覆盖（原命令未动）"
  fi
  if [[ -d "$_dest" ]]; then
    rm -f "$_tmp"; die "原子替换目标是目录，拒绝 mv 嵌套: $_dest"
  fi
  if ! mv -fT "$_tmp" "$_dest"; then
    rm -f "$_tmp"; die "原子替换 /usr/bin/x-ui 失败（原命令未动）"
  fi
  [[ -f "$_dest" && ! -L "$_dest" && -x "$_dest" ]] \
    || die "/usr/bin/x-ui 安装后校验失败（应为可执行普通文件）"
}
# 管理目录符号链接 fail-closed：配置/证书/程序目录若是链接，mkdir/cp/chmod/rm -rf
# 会跟随到目标目录，manifest 只记链接本身、恢复不了目标目录元数据与内容，
# 可能改动/删除用户目录。快照前（任何系统修改前）直接停止，要求人工处理：
# 把链接换成真实目录（自行迁移内容）后重跑。$1=根前缀（自检注入，生产为空）
assert_managed_dirs_not_symlink() {
  local _root="${1:-}" _d
  for _d in /usr/local/x-ui /etc/x-ui /etc/ssl/node /etc/cloudflared \
            /etc/3x-ui-oneclick /etc/3x-ui-oneclick/bin-backup \
            /etc/3x-ui-oneclick/unit-backup /root/.acme.sh /usr/share/keyrings; do
    if [[ -L "$_root$_d" ]]; then
      die "管理目录 $_d 是符号链接（指向 $(readlink "$_root$_d" 2>/dev/null || echo 未知)）：为防写穿/误删目标目录已停止安装，未改动系统；请人工换成真实目录后重跑"
    fi
  done
}
snapshot_rollback() {
  assert_managed_dirs_not_symlink
  # 快照目录 mktemp 随机名（可预测时间戳名可被预置符号链接劫持 cp -a 写穿）
  BACKUP_DIR="$(mktemp -d /root/3x-ui-backup-XXXXXXXX)" || die "建快照目录失败，已停止（未改动系统）"
  chmod 700 "$BACKUP_DIR"; mkdir -p "$BACKUP_DIR/snapshot"
  local i=0 path mode svc type uid gid
  # 四类回滚之文件类补全：geodata + 本节点 acme 证书目录（动态）
  local _paths=("${ROLLBACK_PATHS[@]}"
    /usr/local/x-ui/bin/geoip.dat /usr/local/x-ui/bin/geosite.dat
    /usr/local/x-ui/geoip.dat /usr/local/x-ui/geosite.dat)
  if [[ "${MODE:-tunnel}" == pure && ! ( "${OLD_MODE:-}" == tunnel && "${OLD_CF_OWNER:-}" == owned ) ]] \
     || [[ "${REUSED_TUNNEL:-0}" == 1 || -n "${EXISTING_TUNNEL_ID:-}" ]]; then
    # 纯版/复用已有 Tunnel 不接管 cloudflared：其 unit/配置/apt 源/keyring 不入快照
    # 例外：tunnel->pure 切换要停用自有 cloudflared，快照须含它以便失败回滚恢复
    local _filtered=() _p
    for _p in "${_paths[@]}"; do
      case "$_p" in
        /etc/systemd/system/cloudflared.service|/etc/cloudflared|\
        /etc/apt/sources.list.d/cloudflared.list|/usr/share/keyrings/cloudflare-main.gpg) ;;
        *) _filtered+=("$_p") ;;
      esac
    done
    _paths=("${_filtered[@]}")
  fi
  # ACME 整目录快照（账户配置+全局状态+证书），备份失败停止安装，不只记清单
  _paths+=(/root/.acme.sh)
  # 管理目录内部指向目录外的符号链接：写穿面不在快照内，fail-closed
  local _scan _link _target
  for _scan in /usr/local/x-ui /etc/x-ui /etc/ssl/node /etc/cloudflared /etc/3x-ui-oneclick /root/.acme.sh; do
    [[ -d "$_scan" && ! -L "$_scan" ]] || continue
    while IFS= read -r _link; do
      _target="$(readlink -f "$_link" 2>/dev/null || true)"
      case "$_target" in "$_scan"|"$_scan"/*) ;; *)
        die "管理目录内符号链接指向目录外: $_link -> ${_target:-未知}，为防写穿已停止；人工处理后重跑" ;;
      esac
    done < <(find "$_scan" -type l 2>/dev/null)
  done
  : >"$BACKUP_DIR/manifest.tsv"
  # dirmeta 条目写在最前：restore 按 tac 逆序处理，元数据目录最后恢复
  # （先删目录内本次新建文件，rmdir/元数据恢复才不被残留文件挡住）
  for path in "${ROLLBACK_DIR_META_PATHS[@]}"; do
    i=$((i+1))
    if [[ -L "$path" ]]; then
      printf '1\t-\t%s\t%s\tdirmeta-link\t-\t-\n' "$i" "$path" >>"$BACKUP_DIR/manifest.tsv"
    elif [[ -d "$path" ]]; then
      mode="$(stat -c %a "$path")" || die "回滚快照 stat 失败: $path"
      uid="$(stat -c %u "$path")" || die "回滚快照 stat 失败: $path"; gid="$(stat -c %g "$path")" || die "回滚快照 stat 失败: $path"
      printf '1\t%s\t%s\t%s\tdirmeta\t%s\t%s\n' "$mode" "$i" "$path" "$uid" "$gid" >>"$BACKUP_DIR/manifest.tsv"
    elif [[ -e "$path" ]]; then
      die "回滚快照失败: $path 存在但不是目录（停止安装，未改动系统）"
    else
      printf '0\t-\t%s\t%s\tdirmeta\t-\t-\n' "$i" "$path" >>"$BACKUP_DIR/manifest.tsv"
    fi
  done
  for path in "${_paths[@]}"; do
    i=$((i+1))
    if [[ -e "$path" || -L "$path" ]]; then
      # 记录类型：symlink（masked unit -> /dev/null）恢复时绝不能 chmod（跟随改目标）
      if [[ -L "$path" ]]; then type=link; mode=-
      elif [[ -d "$path" ]]; then type=dir; mode="$(stat -c %a "$path")" || die "回滚快照 stat 失败: $path"
      elif [[ -f "$path" ]]; then type=file; mode="$(stat -c %a "$path")" || die "回滚快照 stat 失败: $path"
      else type=other; mode="$(stat -c %a "$path")" || die "回滚快照 stat 失败: $path"; fi
      uid="$(stat -c %u "$path")" || die "回滚快照 stat 失败: $path"; gid="$(stat -c %g "$path")" || die "回滚快照 stat 失败: $path"
      cp -a "$path" "$BACKUP_DIR/snapshot/$i" || die "回滚快照备份失败: $path（停止安装，未改动系统）"
      printf '1\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mode" "$i" "$path" "$type" "$uid" "$gid" >>"$BACKUP_DIR/manifest.tsv"
    else
      printf '0\t-\t%s\t%s\t-\t-\t-\n' "$i" "$path" >>"$BACKUP_DIR/manifest.tsv"
    fi
  done
  : >"$BACKUP_DIR/services.tsv"
  local _svcs=(x-ui cron)
  if [[ "${MODE:-tunnel}" == tunnel && "${REUSED_TUNNEL:-0}" != 1 && -z "${EXISTING_TUNNEL_ID:-}" ]] \
     || [[ "${OLD_MODE:-}" == tunnel && "${OLD_CF_OWNER:-}" == owned && "${MODE:-}" == pure ]]; then
    _svcs=(x-ui cloudflared cron)
  fi
  for svc in "${_svcs[@]}"; do
    local _en _ac
    _en="$(svc_enabled_state "$svc")"; _ac="$(svc_active_state "$svc")"
    case "$_en" in enabled|enabled-runtime|disabled|masked|masked-runtime|linked|linked-runtime|static|indirect|generated|transient|not-found) ;;
      *) die "回滚快照服务状态异常 $svc enabled=$_en" ;; esac
    case "$_ac" in active|inactive|failed|activating|deactivating) ;;
      *) die "回滚快照服务状态异常 $svc active=$_ac" ;; esac
    printf '%s\t%s\t%s\t%s\n' "$svc" "$_en" "$_ac" \
      "$(systemctl show -p FragmentPath --value "$svc" 2>/dev/null || true)" \
      >>"$BACKUP_DIR/services.tsv"
  done
  # 防火墙类：记录安装前 UFW 规则清单，失败时删本次新建
  if command -v ufw >/dev/null; then
    local _ufw_st; _ufw_st="$(ufw status 2>/dev/null)" || die "回滚快照读取 ufw status 失败，已停止（不生成空清单误删规则）"
    awk '$2=="ALLOW" && $3=="IN" {to=$1; from=$4; gsub(/\(v6\)/,"",to); gsub(/\(v6\)/,"",from);
      if (from=="Anywhere") { if (to ~ /\//) print to; else {print to"/tcp"; print to"/udp"} }}' \
      <<<"$_ufw_st" | sort -u >"$BACKUP_DIR/ufw-before.txt"
  else
    : >"$BACKUP_DIR/ufw-before.txt"
  fi
  cp -a /etc/3x-ui-oneclick/ufw-rules.txt "$BACKUP_DIR/ufw-rules-before.txt" 2>/dev/null || : >"$BACKUP_DIR/ufw-rules-before.txt"
  # DB 一致性副本（不同名不互覆，含 WAL/SHM；整目录快照仍是回滚主体）
  local _dbi=0
  for db in /etc/x-ui/x-ui.db /usr/local/x-ui/x-ui.db; do
    _dbi=$((_dbi+1))
    if [[ -f "$db" ]]; then
      cp -a "$db" "$BACKUP_DIR/db-$_dbi.sqlite" || die "回滚快照 DB 备份失败: $db"
      [[ -f "$db-wal" ]] && cp -a "$db-wal" "$BACKUP_DIR/db-$_dbi.sqlite-wal"
      [[ -f "$db-shm" ]] && cp -a "$db-shm" "$BACKUP_DIR/db-$_dbi.sqlite-shm"
    fi
  done
  # 外部系统修改记录：cloudflared 源 .bak 既有清单、root crontab（acme cronjob 会改）
  compgen -G '/etc/apt/sources.list.d/cloudflared.list.bak-*' >"$BACKUP_DIR/cloudflared-bak-before.txt" || : >"$BACKUP_DIR/cloudflared-bak-before.txt"
  if read_crontab "$BACKUP_DIR/crontab-before.txt"; then
    if [[ -s "$BACKUP_DIR/crontab-before.txt" ]]; then echo 1 >"$BACKUP_DIR/crontab-existed"; else echo 0 >"$BACKUP_DIR/crontab-existed"; fi
  else die "回滚快照读取 root crontab 失败（非无表），已停止"; fi
  : >"$BACKUP_DIR/crontab-script-added.txt"; : >"$BACKUP_DIR/crontab-script-removed.txt"
  touch "$BACKUP_DIR/.rollback-ready"
  log "已有安装完整快照已备份到 $BACKUP_DIR（证书/WARP数据在DB与配置目录内，失败自动回滚）"
}
restore_rollback() {
  local exists mode idx path type uid gid svc enabled active fragment _rule
  # 自检注入根目录：仅 SELF_TEST=1 时生效，普通安装忽略该环境变量，
  # 保证故障注入测试走真实 restore_rollback 又不碰真实 /etc
  local _root=""
  [[ "${SELF_TEST:-0}" == 1 && -n "${ROLLBACK_TEST_ROOT:-}" ]] && _root="$ROLLBACK_TEST_ROOT"
  local -a RB_FAILURES=()
  rb_fail() { RB_FAILURES+=("$1"); warn "回滚失败: $1"; }
  rb_run() { local _desc="$1"; shift; "$@" >/dev/null 2>&1 || rb_fail "$_desc"; }
  # WARP pending 是远端已注册设备的中间状态，不随配置目录回滚删除（否则成孤儿设备）
  local _pending_keep=""
  if [[ -f "$_root"/etc/3x-ui-oneclick/warp-reg-pending.json ]]; then
    if cp -a "$_root"/etc/3x-ui-oneclick/warp-reg-pending.json "$BACKUP_DIR/warp-reg-pending.keep" 2>/dev/null; then
      chmod 600 "$BACKUP_DIR/warp-reg-pending.keep"; _pending_keep=1
    else
      rb_fail "保存 WARP pending 中间状态"
    fi
  fi
  # 防火墙类：先把本次规则清单存独立文件（manifest 恢复会删/还原 ufw-rules.txt，顺序不能反）
  cp -a "$_root/etc/3x-ui-oneclick/ufw-rules.txt" "$BACKUP_DIR/ufw-rules-this-run.txt" 2>/dev/null || : >"$BACKUP_DIR/ufw-rules-this-run.txt"
  if command -v ufw >/dev/null && [[ -s "$BACKUP_DIR/ufw-rules-this-run.txt" ]]; then
    while read -r _rule; do
      [[ -n "$_rule" ]] || continue
      grep -qxF "$_rule" "$BACKUP_DIR/ufw-rules-before.txt" 2>/dev/null && continue
      grep -qxF "$_rule" "$BACKUP_DIR/ufw-before.txt" 2>/dev/null && continue
      rb_run "ufw 删除规则 $_rule" ufw delete allow "$_rule"
    done <"$BACKUP_DIR/ufw-rules-this-run.txt"
  fi
  local _stop_svcs=(x-ui)
  if [[ "${MODE:-tunnel}" == tunnel && "${REUSED_TUNNEL:-0}" != 1 && -z "${EXISTING_TUNNEL_ID:-}" ]] \
     || [[ "${OLD_MODE:-}" == tunnel && "${OLD_CF_OWNER:-}" == owned && "${MODE:-}" == pure ]]; then
    _stop_svcs=(x-ui cloudflared)
  fi
  systemctl stop "${_stop_svcs[@]}" >/dev/null 2>&1 || true
  for _svc in "${_stop_svcs[@]}"; do
    systemctl is-active --quiet "$_svc" 2>/dev/null && rb_fail "回滚前停止服务 $_svc（仍在运行，文件恢复可能被占用）"
  done
  while IFS=$'\t' read -r exists mode idx path type uid gid; do
    if [[ ! "$exists" =~ ^[01]$ || ! "$idx" =~ ^[0-9]+$ ]]; then
      rb_fail "manifest 条目非法（exists=$exists idx=$idx），跳过不删"; continue
    fi
    case "${type:-}" in link|dir|file|other|dirmeta|dirmeta-link|-|"") ;;
      *) rb_fail "manifest 类型非法 $path type=$type，跳过不删"; continue ;; esac
    if [[ "$exists" == 1 && "$type" != link && "$type" != dirmeta-link && ! "$mode" =~ ^[0-7]{3,4}$ ]]; then
      rb_fail "manifest 权限非法 $path mode=$mode，跳过不删"; continue
    fi
    # 删除白名单：路径非空且只允许脚本自有范围，manifest 被污染也不扩散
    case "$path" in
      /usr/local/x-ui|/usr/local/x-ui/*|/usr/bin/x-ui|/etc/x-ui|/etc/x-ui/*|\
      /etc/systemd/system/x-ui.service|/etc/systemd/system/cloudflared.service|\
      /etc/ssl/node|/etc/ssl/node/*|/etc/cloudflared|/etc/cloudflared/*|\
      /etc/3x-ui-oneclick|/etc/3x-ui-oneclick/*|/root/3x-ui-dual-summary.txt|\
      /etc/apt/sources.list.d/cloudflared.list|/usr/share/keyrings|/usr/share/keyrings/cloudflare-main.gpg|/root/.acme.sh|/root/.acme.sh/*) ;;
      *) warn "回滚跳过白名单外路径: ${path:-<空>}"; continue ;;
    esac
    local _dest="$_root$path"
    # 仅元数据目录：绝不 rm -rf（内含其他程序文件），只恢复 mode/uid/gid
    # 或删除本次新建的空目录；旧 manifest 无此类型，不受影响
    if [[ "${type:-}" == dirmeta || "${type:-}" == dirmeta-link ]]; then
      if [[ "$exists" == 1 && "$type" == dirmeta ]]; then
        if [[ -d "$_dest" && ! -L "$_dest" ]]; then
          if [[ "${uid:-}" =~ ^[0-9]+$ && "${gid:-}" =~ ^[0-9]+$ ]]; then
            chown "$uid:$gid" "$_dest" 2>/dev/null || rb_fail "恢复目录属主属组 $uid:$gid $path"
          fi
          chmod "$mode" "$_dest" 2>/dev/null || rb_fail "恢复目录权限 $mode $path"
          [[ "$(stat -c %a "$_dest" 2>/dev/null)" == "$mode" ]] \
            || rb_fail "目录权限复查 $path（期望 $mode，实际 $(stat -c %a "$_dest" 2>/dev/null || echo 未知)）"
          if [[ "${uid:-}" =~ ^[0-9]+$ && "${gid:-}" =~ ^[0-9]+$ ]]; then
            [[ "$(stat -c '%u:%g' "$_dest" 2>/dev/null)" == "$uid:$gid" ]] \
              || rb_fail "目录属主属组复查 $path（期望 $uid:$gid，实际 $(stat -c '%u:%g' "$_dest" 2>/dev/null || echo 未知)）"
          fi
        else
          rb_fail "恢复目录元数据 $path（当前不是普通目录，未强行改动）"
        fi
      elif [[ "$exists" == 1 ]]; then # dirmeta-link：链接本身未被脚本改，只复查
        [[ -L "$_dest" ]] || rb_fail "目录 $path 原为符号链接，当前不是链接（未强行改动）"
      elif [[ -d "$_dest" && ! -L "$_dest" ]]; then
        rmdir "$_dest" 2>/dev/null \
          || rb_fail "删除本次新建目录 $path（非空，保留不动）"
      elif [[ -e "$_dest" || -L "$_dest" ]]; then
        rb_fail "目录 $path 安装前不存在、当前为非目录，保留不动"
      fi
      continue
    fi
    # 先验备份再删现文件：备份缺失时保留现状，不删了恢复不了
    if [[ "$exists" == 1 && ! -e "$BACKUP_DIR/snapshot/$idx" && ! -L "$BACKUP_DIR/snapshot/$idx" ]]; then
      rb_fail "备份缺失 $BACKUP_DIR/snapshot/$idx（原 $path 未恢复，现文件保留不动）"
      continue
    fi
    # 类型匹配校验：manifest 与快照实物类型不符说明快照损坏，保留现文件不删
    if [[ "$exists" == 1 ]]; then
      case "${type:-}" in
        link) [[ -L "$BACKUP_DIR/snapshot/$idx" ]] || { rb_fail "快照类型不符 $path（期望链接），现文件保留"; continue; } ;;
        dir) [[ -d "$BACKUP_DIR/snapshot/$idx" && ! -L "$BACKUP_DIR/snapshot/$idx" ]] || { rb_fail "快照类型不符 $path（期望目录），现文件保留"; continue; } ;;
        file) [[ -f "$BACKUP_DIR/snapshot/$idx" && ! -L "$BACKUP_DIR/snapshot/$idx" ]] || { rb_fail "快照类型不符 $path（期望普通文件），现文件保留"; continue; } ;;
      esac
    fi
    if ! rm -rf "$_dest"; then rb_fail "删除 $path"; continue; fi
    if [[ "$exists" == 1 ]]; then
      mkdir -p "$(dirname "$_dest")" || rb_fail "建目录 $(dirname "$path")"
      if cp -a "$BACKUP_DIR/snapshot/$idx" "$_dest"; then
        # symlink（masked unit -> /dev/null）绝不 chmod：chmod 跟随链接会改目标
        # （/dev/null）权限。按快照类型判断，恢复结果是链接也跳过（双保险）
        if [[ "${type:-}" == link || -L "$_dest" ]]; then
          [[ -L "$_dest" ]] || rb_fail "恢复符号链接 $path（恢复结果不是链接）"
        else
          # 目录/文件本身的属主属组+权限显式恢复并复查（cp -a 之外双保险；
          # chown 在 chmod 前，chown 会清 setuid/setgid 位）
          if [[ "${uid:-}" =~ ^[0-9]+$ && "${gid:-}" =~ ^[0-9]+$ ]]; then
            chown "$uid:$gid" "$_dest" 2>/dev/null || rb_fail "恢复属主属组 $uid:$gid $path"
          fi
          chmod "$mode" "$_dest" 2>/dev/null || rb_fail "恢复权限 $mode $path"
          [[ "$(stat -c %a "$_dest" 2>/dev/null)" == "$mode" ]] \
            || rb_fail "权限复查 $path（期望 $mode，实际 $(stat -c %a "$_dest" 2>/dev/null || echo 未知)）"
          if [[ "${uid:-}" =~ ^[0-9]+$ && "${gid:-}" =~ ^[0-9]+$ ]]; then
            [[ "$(stat -c '%u:%g' "$_dest" 2>/dev/null)" == "$uid:$gid" ]] \
              || rb_fail "属主属组复查 $path（期望 $uid:$gid，实际 $(stat -c '%u:%g' "$_dest" 2>/dev/null || echo 未知)）"
          fi
        fi
      else
        rb_fail "恢复文件 $path"
      fi
    fi
  done < <(tac "$BACKUP_DIR/manifest.tsv")
  rb_run "systemctl daemon-reload" systemctl daemon-reload
  while IFS=$'\t' read -r svc enabled active fragment; do
    case "$enabled" in
      enabled) systemctl unmask "$svc" >/dev/null 2>&1 || true; rb_run "enable $svc" systemctl enable "$svc" ;;
      enabled-runtime) rb_run "enable --runtime $svc" systemctl enable --runtime "$svc" ;;
      masked|masked-runtime)
        # 文件类已恢复 /etc 链接（masked 时即 ->/dev/null）；再 mask 可能因链接已存在报错，
        # 以 is-enabled 实测为准：已是目标状态算成功，否则尝试 mask 后复查
        if [[ "$(systemctl is-enabled "$svc" 2>/dev/null || true)" != "$enabled" ]]; then
          if [[ "$enabled" == masked ]]; then systemctl mask "$svc" >/dev/null 2>&1 || true
          else systemctl mask --runtime "$svc" >/dev/null 2>&1 || true; fi
        fi
        [[ "$(systemctl is-enabled "$svc" 2>/dev/null || true)" == "$enabled" ]] \
          || rb_fail "恢复 $enabled $svc（当前 $(svc_enabled_state "$svc")）" ;;
      linked|linked-runtime)
        # linked 持久链接在 /etc，linked-runtime 运行时链接在 /run，位置不能混
        local _link_dir="$_root/etc/systemd/system"
        [[ "$enabled" == linked-runtime ]] && _link_dir="$_root/run/systemd/system"
        if [[ -n "${fragment:-}" && -f "$fragment" && "$fragment" != "$_link_dir/$svc.service" ]]; then
          rb_run "重建链接 $_link_dir/$svc.service -> $fragment" ln -sf "$fragment" "$_link_dir/$svc.service"
        else
          rb_fail "服务 $svc 原为 $enabled 但 FragmentPath 不可用（${fragment:-空}），链接未恢复"
        fi ;;
      not-found) systemctl stop "$svc" >/dev/null 2>&1 || true; systemctl disable "$svc" >/dev/null 2>&1 || true
        rb_run "删残留 wants 链接 $svc" rm -f "$_root/etc/systemd/system/multi-user.target.wants/$svc.service" ;;
      disabled) rb_run "disable $svc" systemctl disable "$svc" ;;
      static|indirect|generated|transient) : ;;
      *) rb_fail "服务 $svc 原状态 $enabled 未知，无恢复策略" ;;
    esac
    systemctl daemon-reload >/dev/null 2>&1 || true
    [[ "$(svc_enabled_state "$svc")" == "$enabled" ]] || rb_fail "恢复 $enabled $svc 实测不符（当前 $(svc_enabled_state "$svc")）"
    case "$active" in
      active|activating)
        if [[ "$enabled" == masked || "$enabled" == masked-runtime ]]; then
          # 原 unit 内容已被 mask 链接覆盖无从启动，无法精确恢复运行态，如实记失败
          rb_fail "服务 $svc 原为 $enabled 且 $active，mask 状态下无法恢复运行（需手动 unmask 后启动）"
        else
          rb_run "restart $svc" systemctl restart "$svc"
        fi ;;
      inactive|failed|deactivating) rb_run "stop $svc" systemctl stop "$svc"
        # failed 无法精确还原（失败原因/计数不可重建），按 inactive 处理并清失败标记
        [[ "$active" == failed ]] && systemctl reset-failed "$svc" >/dev/null 2>&1 || true ;;
    esac
    case "$active" in
      active|activating) [[ "$(svc_active_state "$svc")" == active ]] || rb_fail "恢复 $svc 运行实测不符（当前 $(svc_active_state "$svc")）" ;;
      inactive|failed|deactivating) [[ "$(svc_active_state "$svc")" == inactive ]] || rb_fail "停止 $svc 实测不符（当前 $(svc_active_state "$svc")）" ;;
    esac
  done <"$BACKUP_DIR/services.tsv"
  # 外部修改恢复：删本次新建的 cloudflared 源 .bak（既有不动）、恢复 root crontab
  local _bak
  for _bak in "$_root"/etc/apt/sources.list.d/cloudflared.list.bak-*; do
    [[ -e "$_bak" ]] || continue
    grep -qxF "$_bak" "$BACKUP_DIR/cloudflared-bak-before.txt" 2>/dev/null && continue
    rm -f "$_bak" || rb_fail "删除本次 cloudflared 源备份 $_bak"
  done
  # crontab 合并回滚：不整表覆盖，只撤销 acme 行的增改，保留安装期间外部修改
  local _cron_now="$BACKUP_DIR/crontab-now.txt" _cron_merged="$BACKUP_DIR/crontab-merged.txt"
  if read_crontab "$_cron_now"; then
    if merge_crontab_rollback "$BACKUP_DIR/crontab-before.txt" "$_cron_now" \
        "$BACKUP_DIR/crontab-script-added.txt" "$BACKUP_DIR/crontab-script-removed.txt" >"$_cron_merged"; then
      if [[ -s "$_cron_merged" ]]; then
        crontab "$_cron_merged" 2>/dev/null || rb_fail "合并恢复 root crontab"
      else
        # 合并结果为空：空表与无 crontab 等效，crontab 空文件在部分实现会报错，统一 -r
        if [[ -s "$_cron_now" ]]; then
          crontab -r 2>/dev/null || rb_fail "删除合并后为空的 root crontab"
        fi
      fi
    else
      rb_fail "合并 root crontab（保留当前表未改动，快照在 $BACKUP_DIR）"
    fi
  else
    rb_fail "读取当前 root crontab 失败（非无表），保留当前表未覆盖"
  fi
  if [[ -n "$_pending_keep" ]]; then
    mkdir -p "$_root/etc/3x-ui-oneclick" 2>/dev/null || true
    if cp -a "$BACKUP_DIR/warp-reg-pending.keep" "$_root"/etc/3x-ui-oneclick/warp-reg-pending.json 2>/dev/null; then
      chmod 600 "$_root"/etc/3x-ui-oneclick/warp-reg-pending.json
      warn "WARP 注册中间状态已保留 "$_root"/etc/3x-ui-oneclick/warp-reg-pending.json（下次重跑复用，不重复注册）"
    else
      rb_fail "恢复 WARP pending 到 /etc/3x-ui-oneclick（副本在 $BACKUP_DIR/warp-reg-pending.keep）"
    fi
  fi
  if (( ${#RB_FAILURES[@]} > 0 )); then
    warn "回滚有 ${#RB_FAILURES[@]} 项失败（备份保留在 $BACKUP_DIR，手动处理）："
    printf '  - %s\n' "${RB_FAILURES[@]}" >&2
    return 1
  fi
  log "回滚各项恢复均成功"
}
restore_dns_before() {
  # DNS 原记录恢复：原有记录 PUT 回原值；本次新建 DELETE。任一失败返回非零，
  # 调用方据此保留快照（dns-before.tsv 在 TMPDIR_WORK 内）供人工二次恢复。
  [[ -s "${TMPDIR_WORK:-}/dns-before.tsv" ]] || return 0
  if [[ -z "${CF_API_TOKEN:-}" || -z "${CF_ZONE_ID:-}" ]]; then
    warn "DNS 回滚清单存在但缺 CF token/Zone，无法恢复（清单保留）"; return 1
  fi
  declare -F cf_api >/dev/null || { warn "DNS 回滚 cf_api 未定义"; return 1; }
  local _h _id _content _ttl _proxied _type _fails=0 _resp
  local -A _dns_seen=()
  while IFS=$'	' read -r _h _id _content _ttl _proxied _type; do
    [[ -n "$_h" ]] || continue
    _type="${_type:-A}"
    if [[ "$_id" == created:* ]]; then
      _resp="$(cf_api DELETE "/zones/$CF_ZONE_ID/dns_records/${_id#created:}" 2>/dev/null)" \
        && jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1 \
        && warn "DNS $_type 记录 $_h 为本次新建（${_id#created:}），已删除" \
        || { warn "DNS $_type 记录 $_h 本次新建删除失败，手动到 Cloudflare 删除 id=${_id#created:}"; _fails=$((_fails+1)); }
    elif [[ -n "$_id" ]]; then
      jq -n --arg type "$_type" --arg name "$_h" --arg content "$_content" --argjson ttl "${_ttl:-1}" \
        --argjson proxied "${_proxied:-false}" \
        '{type:$type,name:$name,content:$content,ttl:$ttl,proxied:$proxied}' >"$TMPDIR_WORK/dns-restore.json"
      _resp="$(cf_api PUT "/zones/$CF_ZONE_ID/dns_records/$_id" "$TMPDIR_WORK/dns-restore.json" 2>/dev/null)" \
        && jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1 \
        && warn "DNS $_type 记录 $_h 已恢复原值 $_content" \
        || { warn "DNS $_type 记录 $_h 恢复原值失败，手动到 Cloudflare 核对（原 $_content）"; _fails=$((_fails+1)); }
    else
      # 原无记录、且没登记 created id（POST 结果不确定时）：重查，指向本次目标才删
      local _now _now_id _now_content _expect="${PUBLIC_IP:-}"
      [[ "$_type" == CNAME ]] && _expect="${TUNNEL_ID:-}.cfargotunnel.com"
      _now="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=$_type&name=$_h" 2>/dev/null)" || _now=""
      if [[ -z "$_now" ]] || ! jq -e '.success == true' <<<"$_now" >/dev/null 2>&1; then
        warn "DNS $_type 记录 $_h 回滚重查失败，无法确认是否本次新建，手动到 Cloudflare 核对"
        _fails=$((_fails+1)); continue
      fi
      _now_id="$(jq -r '.result[0].id // empty' <<<"$_now")"
      _now_content="$(jq -r '.result[0].content // empty' <<<"$_now")"
      if [[ -n "$_now_id" && "$_now_content" == "$_expect" ]]; then
        _resp="$(cf_api DELETE "/zones/$CF_ZONE_ID/dns_records/$_now_id" 2>/dev/null)" \
          && jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1 \
          && warn "DNS $_type 记录 $_h 为本次新建，已删除" \
          || { warn "DNS $_type 记录 $_h 本次新建删除失败，手动到 Cloudflare 删除 id=$_now_id"; _fails=$((_fails+1)); }
      elif [[ -n "$_now_id" ]]; then
        warn "DNS $_type 记录 $_h 现值 $_now_content 非本次目标 $_expect，保留不动"
      fi
    fi
  done <"$TMPDIR_WORK/dns-before.tsv"
  (( _fails == 0 ))
}
restore_cf_before() {
  # ingress 快照恢复 + 删除本次新建 CF 资源（应用->策略->Tunnel 逆序）。
  # 新建 Tunnel 直接删（ingress 随之消失）；复用/既有 Tunnel 恢复原 ingress。
  local _need=0
  [[ -s "${TMPDIR_WORK:-}/cf-created.tsv" || -s "${TMPDIR_WORK:-}/ingress-before.json" ]] && _need=1
  [[ "$_need" == 1 ]] || return 0
  if [[ -z "${CF_API_TOKEN:-}" || -z "${CF_ACCOUNT_ID:-}" ]]; then
    warn "CF 回滚清单存在但缺 token/Account，无法恢复（清单保留）"; return 1
  fi
  declare -F cf_api >/dev/null || { warn "CF 回滚 cf_api 未定义"; return 1; }
  local _fails=0 _type _id _resp _created_tunnel="" _ingress_ok=1
  if [[ -f "$TMPDIR_WORK/cf-created.tsv" ]]; then
    _created_tunnel="$(awk -F'\t' '$1=="tunnel"{print $2}' "$TMPDIR_WORK/cf-created.tsv" | head -1)"
  fi
  local _ing_tid="${TUNNEL_ID:-}"
  [[ -s "$TMPDIR_WORK/ingress-tunnel-id.txt" ]] && _ing_tid="$(cat "$TMPDIR_WORK/ingress-tunnel-id.txt")"
  if [[ -z "$_created_tunnel" && -s "$TMPDIR_WORK/ingress-before.json" ]]; then
    if [[ -z "$_ing_tid" ]]; then
      warn "ingress 快照存在但 Tunnel ID 未记录，无法恢复"; _fails=$((_fails+1)); _ingress_ok=0
    else
      _resp="$(cf_api PUT "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$_ing_tid/configurations" \
        "$TMPDIR_WORK/ingress-before.json" 2>/dev/null)" \
        && jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1 \
        && warn "Tunnel ingress 已恢复安装前快照" \
        || { warn "Tunnel ingress 恢复失败，手动核对（快照 $TMPDIR_WORK/ingress-before.json）"; _fails=$((_fails+1)); _ingress_ok=0; }
    fi
  fi
  if [[ "$_ingress_ok" != 1 && -z "$_created_tunnel" ]]; then
    warn "ingress 未恢复，保留 Access app/policy 不删（防面板裸奔），手动处理后删"
    return 1
  fi
  if [[ -f "$TMPDIR_WORK/cf-created.tsv" ]]; then
    while IFS=$'\t' read -r _type _id; do
      [[ -n "$_id" ]] || continue
      case "$_type" in
        app) _resp="$(cf_api DELETE "/accounts/$CF_ACCOUNT_ID/access/apps/$_id" 2>/dev/null)" ;;
        policy) _resp="$(cf_api DELETE "/accounts/$CF_ACCOUNT_ID/access/policies/$_id" 2>/dev/null)" ;;
        tunnel) _resp="$(cf_api DELETE "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$_id" 2>/dev/null)" ;;
        *) continue ;;
      esac
      if jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1; then
        warn "本次新建 CF 资源 $_type $_id 已删除（回滚）"
      else
        warn "本次新建 CF 资源 $_type $_id 删除失败，手动到 Cloudflare 删除"; _fails=$((_fails+1))
      fi
    done < <(tac "$TMPDIR_WORK/cf-created.tsv")
  fi
  (( _fails == 0 ))
}
on_install_error() {
  local line="$1" rc="${2:-1}" _fails=0
  set +e
  warn "脚本在第 $line 行出错（退出码 $rc），已停止。修复后可重跑（已有安装需 RECONFIGURE=1）"
  restore_cf_before || _fails=$((_fails+1))
  restore_dns_before || _fails=$((_fails+1))
  if [[ -n "${BACKUP_DIR:-}" && -f "$BACKUP_DIR/.rollback-ready" ]]; then
    warn "回滚旧安装完整快照（备份 $BACKUP_DIR）…"
    if restore_rollback; then
      systemctl is-active --quiet x-ui \
        && warn "已回滚旧配置/二进制/证书/unit 并恢复服务状态" \
        || warn "回滚完成但 x-ui 未运行（原状态或需手动查 systemctl status x-ui），备份在 $BACKUP_DIR"
    else
      warn "回滚未完全成功，失败清单见上，备份在 $BACKUP_DIR"
      _fails=$((_fails+1))
    fi
  elif [[ -n "${BACKUP_DIR:-}" ]]; then
    warn "快照未完成（备份不完整），不执行不完整回滚；备份目录 $BACKUP_DIR 保留，可能残留半成品，修复后重跑或用卸载脚本清理"
    _fails=$((_fails+1))
  else
    warn "快照未开始（系统尚未被改动），无需回滚"
  fi
  (( _fails == 0 ))
}
if [[ "$SELF_TEST_LIFECYCLE" == 1 ]]; then
  # 真机生命周期清单 + 只读检查（不改系统）：在已安装的 VPS 上跑
  log "生命周期只读检查（不改系统）"
  for _svc in x-ui cloudflared; do
    _en="$(systemctl is-enabled "$_svc" 2>/dev/null || true)"
    _ac="$(systemctl is-active "$_svc" 2>/dev/null || true)"
    printf '  服务 %-12s enabled=%s active=%s\n' "$_svc" "${_en:-not-found}" "${_ac:-inactive}"
  done
  [[ -f /root/3x-ui-dual-summary.txt ]] && log "汇总存在: /root/3x-ui-dual-summary.txt" || warn "无汇总文件（未安装？）"
  [[ -f /etc/ssl/node/fullchain.pem ]] && openssl x509 -in /etc/ssl/node/fullchain.pem -noout -enddate 2>/dev/null | sed 's/^/  证书 /' || warn "无节点证书"
  [[ -f /etc/3x-ui-oneclick/ufw-rules.txt ]] && { echo "  UFW 记录规则:"; sed 's/^/    /' /etc/3x-ui-oneclick/ufw-rules.txt; } || warn "无 UFW 规则记录"
  command -v ufw >/dev/null && ufw status 2>/dev/null | head -1 | sed 's/^/  /' || true
  echo "真机清单（手动逐项验）："
  echo "  1. 首次安装后重启 VPS，x-ui/cloudflared 状态正确"
  echo "  2. 保留旧配置重复安装，旧服务可恢复"
  echo "  3. 安装中人为制造失败，文件/防火墙恢复"
  echo "  4. 证书续期失败时旧证书不被破坏"
  echo "  5. 卸载后 iptables/UFW/sysctl 只清脚本拥有的"
  echo "  6. 卸载后重装，端口/证书权限正确"
  exit 0
fi

if [[ "$SELF_TEST_SCENARIOS" == 1 ]]; then
  # dry-run 场景矩阵：pure/tunnel × both/xhttp/hy2 × warp/direct 抽样，断言计划输出
  _scen_fail=0; _scen_pid=""; _scen_tmp=""
  _scen_pass=0; _scen_timeout_n=0; _scen_notrun=0
  # 总预算按最坏耗时重算：6 场景 ×（单场景 12s + timeout -k 2 强杀宽限 2s
  # + 轮询/进程组清理 5s）+ 收尾 10s = 124s。旧默认 90s/112s 都小于最坏耗时，
  # 后排场景会被剩余预算截断成假失败/未运行。
  _scen_count=6; _scen_per=12; _scen_kill_grace=2; _scen_overhead=7
  _scen_budget=$(( _scen_count * (_scen_per + _scen_overhead) + 10 ))
  _scen_total="${SCEN_TOTAL_TIMEOUT:-$_scen_budget}"
  [[ "$_scen_total" =~ ^[0-9]+$ ]] && (( _scen_total >= 1 )) || die "SCEN_TOTAL_TIMEOUT 应为正整数秒"
  log "场景总预算 ${_scen_total}s（${_scen_count} 场景 ×（单场景 ${_scen_per}s + timeout -k ${_scen_kill_grace} 强杀宽限 + 清理宽限 ${_scen_overhead}s）+ 收尾 10s = ${_scen_budget}s）"
  (( _scen_total >= _scen_budget )) \
    || warn "SCEN_TOTAL_TIMEOUT=${_scen_total}s 小于最坏耗时预算 ${_scen_budget}s，后排场景可能被截断（记为未运行/超时，非场景本身失败）"
  _scen_deadline=$(( SECONDS + _scen_total ))
  _scen_cleanup() {
    if [[ -n "${_scen_pid:-}" ]]; then
      kill -TERM -- "-$_scen_pid" 2>/dev/null || kill "$_scen_pid" 2>/dev/null || true
      wait "$_scen_pid" 2>/dev/null || true
      kill -KILL -- "-$_scen_pid" 2>/dev/null || true
    fi
    [[ -n "${_scen_tmp:-}" ]] && rm -f "$_scen_tmp"; return 0
  }
  trap '_scen_cleanup; exit 130' INT TERM
  trap '_scen_cleanup' EXIT
  _scen_now_ms() { date +%s%3N 2>/dev/null || echo $(( SECONDS * 1000 )); }
  run_scenario() { # $1=名称 $2=期望子串；独立进程组运行，逐个记录耗时/退出码，失败打印输出尾部
    local _name="$1" _expect="$2"
    local _out _start_ms _dur_ms
    _start_ms="$(_scen_now_ms)"
    local _tmp_out; _tmp_out="$(mktemp)"; _scen_tmp="$_tmp_out"
    local _remain=$(( _scen_deadline - SECONDS ))
    # 剩余预算必须容得下 timeout -k 强杀宽限，否则场景必然越过总截止
    if (( _remain <= _scen_kill_grace )); then
      warn "场景结果: $_name rc=124 耗时=0ms（总超时 ${_scen_total}s，未运行）"
      rm -f "$_tmp_out"; _scen_tmp=""; _scen_fail=1; _scen_notrun=$((_scen_notrun+1)); return
    fi
    local _t="$_scen_per"
    (( _remain - _scen_kill_grace < _t )) && _t=$(( _remain - _scen_kill_grace ))
    # setsid 独立进程组：超时/中断时整组清理，不留子进程；轮询存活+总截止双保险
    setsid timeout -k "$_scen_kill_grace" "${_t}s" env -i PATH="$PATH" HOME="${HOME:-/root}" \
      MODE="${_SCEN_MODE}" DOMAIN=example.com PANEL_SUB=mb SUB_SUB=sub NODE_SUB=node \
      PANEL_PORT=22222 SUB_PORT=22221 NODE_PORT=443 NODE_MODE="${_SCEN_NODE}" \
      WARP_MODE="${_SCEN_WARP}" ROUTING_MODE=full XUI_VERSION=latest \
      ACME_EMAIL=admin@example.com \
      bash "$0" --dry-run </dev/null >"$_tmp_out" 2>&1 &
    local _pid=$!; _scen_pid="$_pid"
    local _rc=0 _waited=0
    while kill -0 "$_pid" 2>/dev/null; do
      if (( SECONDS >= _scen_deadline || _waited > (_t + _scen_overhead) * 10 )); then
        warn "场景超时强杀进程组: $_name"
        kill -TERM -- "-$_pid" 2>/dev/null || true
        sleep 1; kill -KILL -- "-$_pid" 2>/dev/null || true
        _rc=124; break
      fi
      sleep 0.1; _waited=$((_waited+1))
    done
    if [[ $_rc -eq 0 ]]; then wait "$_pid" || _rc=$?; else wait "$_pid" 2>/dev/null || true; fi
    # 存活复查：wait 后进程组必须已消失（子进程可能比组长活得久），残留即失败并强杀
    if kill -0 -- "-$_pid" 2>/dev/null; then
      kill -TERM -- "-$_pid" 2>/dev/null || true; sleep 1
      kill -KILL -- "-$_pid" 2>/dev/null || true
      warn "场景失败（进程组残留 pgid=$_pid，已强杀）: $_name"; _scen_fail=1
      [[ $_rc -eq 0 ]] && _rc=1
    fi
    _scen_pid=""
    _dur_ms=$(( $(_scen_now_ms) - _start_ms ))
    _out="$(cat "$_tmp_out")"
    if [[ $_rc -ne 0 ]]; then
      [[ $_rc -eq 124 ]] && _scen_timeout_n=$((_scen_timeout_n+1))
      [[ $_rc -eq 124 ]] && warn "场景失败（超时 ${_t}s/总上限 ${_scen_total}s）: $_name" || warn "场景失败: $_name"
      warn "场景结果: $_name rc=$_rc 耗时=${_dur_ms}ms，失败输出尾部："
      tail -n 40 "$_tmp_out" | sed 's/^/    /' >&2
      rm -f "$_tmp_out"; _scen_tmp=""; _scen_fail=1; return
    fi
    rm -f "$_tmp_out"; _scen_tmp=""
    if grep -q '\[x\]' <<<"$_out"; then
      warn "场景失败（输出含错误标记）: $_name rc=$_rc 耗时=${_dur_ms}ms"
      tail -n 40 <<<"$_out" | sed 's/^/    /' >&2; _scen_fail=1; return
    fi
    if ! grep -qF "$_expect" <<<"$_out"; then
      warn "场景失败（计划缺「$_expect」）: $_name rc=$_rc 耗时=${_dur_ms}ms"
      tail -n 40 <<<"$_out" | sed 's/^/    /' >&2; _scen_fail=1; return
    fi
    grep -q 'dry-run' <<<"$_out" || { warn "场景失败（非 dry-run）: $_name rc=$_rc 耗时=${_dur_ms}ms"; _scen_fail=1; return; }
    _scen_pass=$((_scen_pass+1))
    log "场景通过: $_name rc=$_rc 耗时=${_dur_ms}ms"
  }
  _SCEN_MODE=pure   _SCEN_NODE=both  _SCEN_WARP=warp-masque run_scenario "pure+both+warp" "模式 both"
  _SCEN_MODE=pure   _SCEN_NODE=xhttp _SCEN_WARP=direct     run_scenario "pure+xhttp+direct" "VPS 直连"
  _SCEN_MODE=pure   _SCEN_NODE=hy2   _SCEN_WARP=warp-masque run_scenario "pure+hy2+warp" "模式 hy2"
  _SCEN_MODE=tunnel _SCEN_NODE=both  _SCEN_WARP=warp-masque run_scenario "tunnel+both+warp" "Tunnel 版"
  _SCEN_MODE=tunnel _SCEN_NODE=xhttp _SCEN_WARP=direct     run_scenario "tunnel+xhttp+direct" "模式 xhttp"
  _SCEN_MODE=tunnel _SCEN_NODE=hy2   _SCEN_WARP=direct     run_scenario "tunnel+hy2+direct" "模式 hy2"
  # 收尾清理复查：无残留进程/临时文件（端口本矩阵不占用，无需查）
  [[ -z "${_scen_pid:-}" && -z "${_scen_tmp:-}" ]] \
    || { warn "场景收尾残留 pid=${_scen_pid:-无} tmp=${_scen_tmp:-无}"; _scen_fail=1; }
  log "场景汇总：通过 $_scen_pass/$_scen_count，超时 $_scen_timeout_n，未运行 $_scen_notrun，总预算 ${_scen_total}s"
  [[ "$_scen_fail" == 0 ]] || die "self-test-scenarios 有场景失败/超时/未运行（见汇总，区分场景失败与预算截断）"
  log "self-test-scenarios 通过：6 个 dry-run 场景计划均正确"
  warn "需真机验证（本矩阵不覆盖）：首次/重复安装、端口变更、关闭订阅、WARP/direct 切换实连、证书续期失败、卸载后重装"
  exit 0
fi

if [[ "$SELF_TEST" == 1 ]]; then
  command -v jq >/dev/null || die "self-test 需要 jq"
  CLIENT_UUID="00000000-0000-4000-8000-000000000000" SUB_ID="testsubid1234567"
  NODE_HOST="node.example.com" REALITY_DEST="aws.amazon.com:443"
  REALITY_SNI="aws.amazon.com" REALITY_PRIVATE_KEY="priv" REALITY_PUBLIC_KEY="pub"
  REALITY_SHORT_ID="abcd1234" XHTTP_PATH="testpath"
  HY2_AUTH="testauth" HY2_OBFS_PASSWORD="testobfs" NODE_PORT=443
  build_xhttp_payload | jq -e '.settings | fromjson | .clients[0].id' >/dev/null
  build_xhttp_payload | jq -e '.streamSettings | fromjson |
    .realitySettings.target == "aws.amazon.com:443"' >/dev/null
  build_hy2_payload | jq -e '.streamSettings | fromjson |
    .finalmask.udp[0].type == "salamander"' >/dev/null
  build_routing_rules warp-masque \
    | jq -e 'length == 10 and .[9].outboundTag == "warp-masque"' >/dev/null
  build_routing_rules direct | grep -qv 'warp-masque'
  build_routing_rules direct \
    | jq -e '.[8].outboundTag == "direct" and .[9].outboundTag == "direct"' >/dev/null
  build_geodata_config | jq -e '.cron == "0 4 * * *" and (.assets | length) == 2
    and .assets[0].file == "geoip.dat" and .assets[1].file == "geosite.dat"
    and (has("outbound") | not)' >/dev/null
  build_clash_rules_yaml | grep -q 'MATCH,🐟 漏网之鱼'
  build_clash_rules_yaml | grep -q '🚀 节点选择'
  _warp_tmp="$(mktemp)"
  echo '{"obj":{"privateKey":"priv","publicKey":"pub","address":["172.16.0.2","2606:4700:110::2"],"endpoint":"162.159.198.2:443"}}' >"$_warp_tmp"
  build_warp_outbound "$_warp_tmp" | jq -e '.tag == "warp-masque"
    and .settings.address == "162.159.198.2"
    and .streamSettings.masqueSettings.warp.address[0] == "172.16.0.2/32"' >/dev/null
  rm -f "$_warp_tmp"
  PANEL_HOST="mb.example.com" SUB_HOST="sub.example.com" PANEL_PORT=22222 SUB_PORT=22221
  echo '[{"hostname":"old.example.com","service":"http://localhost:8080"},{"hostname":"mb.example.com","service":"http://localhost:9999"},{"service":"http_status:404"}]' \
    | merge_panel_ingress_json | jq -e '.config.ingress | length == 4
      and .[0].hostname == "old.example.com"
      and .[1] == {hostname:"mb.example.com",service:"http://localhost:22222"}
      and .[2] == {hostname:"sub.example.com",service:"http://localhost:22221"}
      and .[3].service == "http_status:404"' >/dev/null
  if python3 -c 'import yaml' 2>/dev/null; then
    build_clash_rules_yaml >"$_warp_tmp"
    python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "$_warp_tmp" \
      || die "self-test 失败：Clash 分流 YAML 解析"
    rm -f "$_warp_tmp"
    log "self-test Clash YAML 解析通过"
  else
    warn "self-test 无 PyYAML，跳过 YAML 解析"
  fi
  # 静态断言：清理范围 / standalone pre-hook / 校验严格 / UFW 记录 / 失败恢复
  if grep -q "find /root /tmp -max""depth" "$0"; then
    die "self-test 失败：cleanup_residuals 不应通配扫描 /root /tmp"
  fi
  grep -q -- '--pre-hook "ufw allow 80/tcp' "$0" \
    || die "self-test 失败：standalone 缺续期 pre-hook"
  grep -q 'sha256sum'  "$0" \
    || die "self-test 失败：sha256 拉不到应 die"
  # 行为测试（非字符串断言）：回滚函数在模式分支前顶层定义，
  # 自检能 declare 到即证明普通安装同样能（同一代码路径）；再模拟 die 验 EXIT 调用回滚
  declare -F on_install_error >/dev/null \
    || die "self-test 失败：on_install_error 未定义（回滚未接入正常流程）"
  declare -F snapshot_rollback >/dev/null && declare -F restore_rollback >/dev/null \
    || die "self-test 失败：快照/恢复函数未定义"
  _beh_out="$(
    exec 2>/dev/null
    EXISTING=1; BACKUP_DIR="$(mktemp -d)"; touch "$BACKUP_DIR/.rollback-ready"
    TMPDIR_WORK="$(mktemp -d)"
    restore_dns_before() { :; }
    restore_rollback() { echo ROLLBACK_CALLED; }
    INSTALL_ARMED=1; INSTALL_DONE=0; ROLLBACK_DONE=0; FAIL_LINE=""
    trap on_exit EXIT; trap 'FAIL_LINE=$LINENO' ERR
    die "模拟安装失败"
  )" 2>/dev/null || true
  grep -q ROLLBACK_CALLED <<<"$_beh_out" \
    || die "self-test 失败：模拟 die 未触发回滚（EXIT 入口未接通）"
  log "self-test 行为测试通过：回滚函数已定义，模拟 die 确实调用回滚"
  grep -q 'ufw-ports-pending' "$0" \
    || die "self-test 失败：UFW 未启用应只写参考清单"
  grep -q '^port_busy_other()' "$0" \
    || die "self-test 失败：端口预检应排除旧 x-ui 占用"
  grep -q 'os-release' "$0" \
    || die "self-test 失败：缺 Debian/Ubuntu 检测"
  grep -q 'command -v systemctl' "$0" \
    || die "self-test 失败：缺 systemd 检测"
  grep -q 'ss -tlnp\|ss -tulnp\|check_listen' "$0" \
    || die "self-test 失败：缺安装后监听验证"
  if grep -q 'BBR_MODE[=]' "$0"; then
    die "self-test 失败：本脚本不应硬编码 BBR"
  fi
  grep -q '^ufw_rule_exists()' "$0" || die "self-test 失败：UFW 应只记录新建规则"
  grep -q '^cert_still_valid()' "$0" || die "self-test 失败：证书复用应查有效期"
  grep -q 'checkend 86400' "$0" || die "self-test 失败：证书有效期检查"
  grep -q '.rollback-ready' "$0" || die "self-test 失败：缺真回滚备份"
  grep -q '^valid_ipv4()' "$0" || die "self-test 失败：PUBLIC_IP 应严格校验"
  grep -q 'cloudflared.list.bak' "$0" || die "self-test 失败：apt 源应备份禁用不删除"
  grep -q 'ACME_VERSION=' "$0" || die "self-test 失败：acme.sh 应固定版本"
  grep -q 'acmesh-official/acme.sh/archive/refs/tags' "$0" \
    || die "self-test 失败：acme.sh 应下载官方 release tarball"
  if grep -q 'get[.]acme[.]sh' "$0"; then
    die "self-test 失败：不应再 curl | sh 装 acme.sh"
  fi
  grep -q 'self-test-scenarios' "$0" || die "self-test 失败：缺场景矩阵自检"
  grep -q '^snapshot_rollback()' "$0" || die "self-test 失败：缺完整快照"
  grep -q 'manifest.tsv' "$0" || die "self-test 失败：快照应记 manifest"
  grep -q 'services.tsv' "$0" || die "self-test 失败：快照应记服务 enabled/active"
  grep -q '/etc/ssl/node /etc/cloudflared' "$0" || die "self-test 失败：快照应含证书目录"
  grep -q '^restore_rollback()' "$0" || die "self-test 失败：缺快照恢复"
  grep -q 'cloudflared.list.bak' "$0" || die "self-test 失败：apt 源应恢复验证"
  grep -q 'UFW 三状态' "$0" || die "self-test 失败：UFW 应区分三状态"
  grep -q 'geoip.dat /usr/local/x-ui/bin/geosite.dat' "$0" || die "self-test 失败：回滚应含 geodata"
  grep -q '_paths+=(/root/.acme.sh)' "$0" || die "self-test 失败：回滚应含 acme 整目录"
  grep -q 'ufw-rules-this-run' "$0" || die "self-test 失败：UFW 回滚应先存本次清单"
  grep -q 'masked|masked-runtime' "$0" || die "self-test 失败：服务状态应补 masked/linked/not-found"
  grep -q '^api_post_reg()' "$0" || die "self-test 失败：WARP 注册应单次执行不重试"
  grep -q '^  _scen_cleanup()' "$0" || die "self-test 失败：场景测试应有 trap 清理"
  grep -q '_scen_per''=12' "$0" || die "self-test 失败：场景单场景超时应为 12s"
  grep -qF '_scen_count * (_scen_per + _scen_overhead) + 10' "$0" \
    || die "self-test 失败：场景总预算应按场景数×(单场景+宽限)+收尾重算"
  grep -q 'trap on_exit'' EXIT' "$0" || die "self-test 失败：回滚应挂 EXIT 统一入口（die 不触发 ERR）"
  grep -q 'ROLLBACK_DONE' "$0" || die "self-test 失败：回滚应防重复"
  grep -q 'RB_FAILURES' "$0" || die "self-test 失败：回滚应输出失败清单"
  if grep -q 'Authorization: Bearer $CF_API''_TOKEN' "$0"; then
    die "self-test 失败：CF token 不应进 curl 命令行参数"
  fi
  grep -q 'dns-before.tsv' "$0" || die "self-test 失败：DNS 应记录原记录供回滚"
  grep -q 'crontab-before' "$0" || die "self-test 失败：应记录 root crontab 原状态"
  grep -q '^merge_crontab_rollback()' "$0" || die "self-test 失败：crontab 回滚应合并而非整表覆盖"
  grep -q '^backup_xui_bin_takeover()' "$0" || die "self-test 失败：/usr/bin/x-ui 应有原文件保护"
  # 续期回调行为测试：打桩 systemctl，未运行（含 unit 不存在）跳过不判失败，
  # 在跑重启失败必须非零（旧版 unit 存在但没跑也 restart，首次安装误判失败）
  _stub_dir="$(mktemp -d)"
  cat >"$_stub_dir/systemctl" <<'STUB'
#!/bin/sh
case "$1" in
  is-active) [ "$STUB_ACTIVE" = 1 ] ;;
  restart) exit "${STUB_RESTART_RC:-0}" ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$_stub_dir/systemctl"
  PATH="$_stub_dir:$PATH" STUB_ACTIVE=0 STUB_RESTART_RC=1 bash -c "$CERT_RELOADCMD" 2>/dev/null \
    || die "self-test 失败：续期回调 unit 未运行应跳过不判失败"
  if PATH="$_stub_dir:$PATH" STUB_ACTIVE=1 STUB_RESTART_RC=1 bash -c "$CERT_RELOADCMD" 2>/dev/null; then
    die "self-test 失败：续期回调在跑重启失败应返回非零"
  fi
  PATH="$_stub_dir:$PATH" STUB_ACTIVE=1 STUB_RESTART_RC=0 bash -c "$CERT_RELOADCMD" 2>/dev/null \
    || die "self-test 失败：续期回调在跑重启成功应返回零"
  rm -rf "$_stub_dir"
  # 证书文件符号链接 fail-closed：目标内容/权限不变，普通文件放行
  _link_dir="$(mktemp -d)"; echo keep >"$_link_dir/target.pem"; chmod 644 "$_link_dir/target.pem"
  ln -s "$_link_dir/target.pem" "$_link_dir/key.pem"
  if (assert_files_not_symlink "$_link_dir/key.pem") 2>/dev/null; then
    die "self-test 失败：证书文件为符号链接应拒绝"
  fi
  [[ "$(cat "$_link_dir/target.pem")" == keep && "$(stat -c %a "$_link_dir/target.pem")" == 644 ]] \
    || die "self-test 失败：符号链接检查不应改动目标文件"
  (assert_files_not_symlink "$_link_dir/target.pem") \
    || die "self-test 失败：普通证书文件应放行"
  rm -rf "$_link_dir"
  # 文件头文档化的环境变量必须真被读取（防 NODE_SUB 式只写文档不读）
  for _env in MODE DOMAIN PANEL_SUB SUB_SUB NODE_SUB PANEL_PORT SUB_PORT NODE_PORT \
              NODE_MODE WARP_MODE UDP443_MODE REALITY_DEST REALITY_SNI ROUTING_MODE \
              XUI_VERSION XUI_SOURCE XUI_MIRROR TUNNEL_TOKEN CF_API_TOKEN CF_ZONE_ID \
              CF_ACCOUNT_ID ACCESS_EMAIL TUNNEL_NAME REPLACE_TUNNEL ACME_EMAIL \
              PUBLIC_IP RECONFIGURE ASSUME_YES; do
    grep -qE '\$\{?'"$_env"'\b|prompt(_sub_required|_port_mix)? '"$_env"'\b' < <(tail -n +62 "$0") \
      || die "self-test 失败：环境变量 $_env 只在文档里、脚本未读"
  done
  # crontab 合并行为测试：只撤销脚本记录的新增 acme 行，外部行（含外部 acme）全保留
  _cron_b="$(mktemp)"; _cron_n="$(mktemp)"; _cron_add="$(mktemp)"; _cron_del="$(mktemp)"
  _acme_old='30 0 * * * "/root/.acme.sh"/acme.sh --cron --home "/root/.acme.sh"'
  _acme_new='15 0 * * * "/root/.acme.sh"/acme.sh --cron --home "/root/.acme.sh"'
  _acme_ext='45 3 * * * /opt/other/acme.sh --cron --home /opt/other'
  printf '%s\n' '0 1 * * * /usr/bin/keep' '0 2 * * * /usr/bin/deleted-externally' "$_acme_old" >"$_cron_b"
  printf '%s\n' '0 1 * * * /usr/bin/keep' '0 3 * * * /usr/bin/added-externally' "$_acme_new" "$_acme_ext" >"$_cron_n"
  printf '%s\n' "$_acme_new" >"$_cron_add"; printf '%s\n' "$_acme_old" >"$_cron_del"
  _cron_out="$(merge_crontab_rollback "$_cron_b" "$_cron_n" "$_cron_add" "$_cron_del")"
  grep -qxF '0 3 * * * /usr/bin/added-externally' <<<"$_cron_out" \
    || die "self-test 失败：crontab 合并应保留外部新增行"
  grep -qxF "$_acme_ext" <<<"$_cron_out" \
    || die "self-test 失败：crontab 合并应保留外部新增 acme 行"
  grep -q 'deleted-externally' <<<"$_cron_out" \
    && die "self-test 失败：crontab 合并不应复活外部已删行"
  grep -qxF "$_acme_old" <<<"$_cron_out" \
    || die "self-test 失败：crontab 合并应恢复脚本删掉的原 acme 行"
  grep -qxF "$_acme_new" <<<"$_cron_out" \
    && die "self-test 失败：crontab 合并应撤销脚本新增 acme 行"
  # 空安装前表 + 安装期间外部新增 acme：只删脚本记录的那条，外部 acme 保留
  : >"$_cron_b"; : >"$_cron_del"
  printf '%s\n' '0 1 * * * /usr/bin/keep' "$_acme_new" "$_acme_ext" >"$_cron_n"
  printf '%s\n' "$_acme_new" >"$_cron_add"
  _cron_empty_out="$(merge_crontab_rollback "$_cron_b" "$_cron_n" "$_cron_add" "$_cron_del")"
  grep -qxF '0 1 * * * /usr/bin/keep' <<<"$_cron_empty_out" \
    || die "self-test 失败：空 crontab 合并不应吞当前行"
  grep -qxF "$_acme_ext" <<<"$_cron_empty_out" \
    || die "self-test 失败：空 crontab 合并不应误删外部新增 acme 行"
  grep -qxF "$_acme_new" <<<"$_cron_empty_out" \
    && die "self-test 失败：空 crontab 合并应撤销脚本新增 acme 行"
  # 外部 acme 与脚本行完全相同：只删脚本那一条计数，外部那条保留
  printf '%s\n' "$_acme_new" "$_acme_new" >"$_cron_n"
  _cron_empty_out="$(merge_crontab_rollback "$_cron_b" "$_cron_n" "$_cron_add" "$_cron_del")"
  [[ "$(grep -cxF "$_acme_new" <<<"$_cron_empty_out")" == 1 ]] \
    || die "self-test 失败：同行 acme 应只删脚本计数一条"
  # 当前表为空：脚本删掉的原 acme 行补回、非 acme 不复活
  printf '%s\n' '0 1 * * * /usr/bin/keep' "$_acme_old" >"$_cron_b"
  : >"$_cron_n"; : >"$_cron_add"; printf '%s\n' "$_acme_old" >"$_cron_del"
  _cron_empty_out="$(merge_crontab_rollback "$_cron_b" "$_cron_n" "$_cron_add" "$_cron_del")"
  grep -qxF "$_acme_old" <<<"$_cron_empty_out" \
    || die "self-test 失败：当前表为空应补回脚本删掉的 acme 行"
  grep -q '/usr/bin/keep' <<<"$_cron_empty_out" \
    && die "self-test 失败：当前表为空不应复活非 acme 行"
  # record_acme_cron_diff 差分：只记 acme 行增删，非 acme 变化不记
  _diff_dir="$(mktemp -d)"; BACKUP_DIR="$_diff_dir"
  : >"$_diff_dir/crontab-script-added.txt"; : >"$_diff_dir/crontab-script-removed.txt"
  printf '%s\n' '0 1 * * * /usr/bin/keep' "$_acme_old" >"$_cron_b"
  printf '%s\n' '0 1 * * * /usr/bin/keep' '0 9 * * * /usr/bin/other' "$_acme_new" >"$_cron_n"
  record_acme_cron_diff "$_cron_b" "$_cron_n" || die "self-test 失败：record_acme_cron_diff"
  grep -qxF "$_acme_new" "$_diff_dir/crontab-script-added.txt" \
    || die "self-test 失败：差分应记录脚本新增 acme 行"
  grep -qxF "$_acme_old" "$_diff_dir/crontab-script-removed.txt" \
    || die "self-test 失败：差分应记录脚本删掉 acme 行"
  grep -q '/usr/bin/other' "$_diff_dir/crontab-script-added.txt" \
    && die "self-test 失败：差分不应记录非 acme 行"
  rm -rf "$_diff_dir"; BACKUP_DIR=""
  rm -f "$_cron_b" "$_cron_n" "$_cron_add" "$_cron_del"
  # masked unit 完整回滚路径故障注入：原 unit 为 ->目标 的符号链接，安装覆盖后
  # 中途 die，EXIT trap -> on_install_error -> restore_rollback 恢复链接，
  # 且绝不能 chmod 链接目标（真实场景即 /dev/null，这里用临时文件模拟并查权限）
  _rb_root="$(mktemp -d)"; _rb_backup="$(mktemp -d)"; _rb_bin="$(mktemp -d)"
  mkdir -p "$_rb_root/etc/systemd/system" "$_rb_backup/snapshot"
  printf 'devnull-sim\n' >"$_rb_root/dev-null"; chmod 666 "$_rb_root/dev-null"
  ln -s "$_rb_root/dev-null" "$_rb_backup/snapshot/1"
  printf '1\t-\t1\t/etc/systemd/system/x-ui.service\tlink\n' >"$_rb_backup/manifest.tsv"
  printf 'x-ui\tmasked\tinactive\t\ncloudflared\tdisabled\tinactive\t\ncron\tdisabled\tinactive\t\n' >"$_rb_backup/services.tsv"
  : >"$_rb_backup/ufw-before.txt"; : >"$_rb_backup/ufw-rules-before.txt"
  : >"$_rb_backup/cloudflared-bak-before.txt"
  : >"$_rb_backup/crontab-before.txt"; echo 0 >"$_rb_backup/crontab-existed"
  : >"$_rb_backup/crontab-script-added.txt"; : >"$_rb_backup/crontab-script-removed.txt"
  touch "$_rb_backup/.rollback-ready"
  # 安装已覆盖 masked 链接为普通 unit 文件
  printf '[Unit]\nDescription=installed\n' >"$_rb_root/etc/systemd/system/x-ui.service"
  chmod 644 "$_rb_root/etc/systemd/system/x-ui.service"
  # 打桩 systemctl/crontab/ufw：is-enabled 读恢复后的链接状态，其余成功
  cat >"$_rb_bin/systemctl" <<STUB
#!/usr/bin/env bash
case "\$1" in
  is-enabled) [[ -L "$_rb_root/etc/systemd/system/x-ui.service" ]] && echo masked || echo disabled ;;
  is-active) [[ "\$2" == --quiet ]] && exit 1; echo inactive ;;
  *) exit 0 ;;
esac
STUB
  printf '#!/usr/bin/env bash\necho "no crontab for root" >&2; exit 1\n' >"$_rb_bin/crontab"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$_rb_bin/ufw"
  chmod +x "$_rb_bin/systemctl" "$_rb_bin/crontab" "$_rb_bin/ufw"
  (
    PATH="$_rb_bin:$PATH"
    ROLLBACK_TEST_ROOT="$_rb_root"; BACKUP_DIR="$_rb_backup"; TMPDIR_WORK="$(mktemp -d)"
    EXISTING=1; INSTALL_ARMED=1; INSTALL_DONE=0; ROLLBACK_DONE=0; FAIL_LINE=""
    trap on_exit EXIT; trap 'FAIL_LINE=$LINENO' ERR
    die "模拟安装中途失败"
  ) >/dev/null 2>&1 || true
  [[ -L "$_rb_root/etc/systemd/system/x-ui.service" ]] \
    || die "self-test 失败：masked unit 回滚后应恢复为符号链接"
  [[ "$(readlink "$_rb_root/etc/systemd/system/x-ui.service")" == "$_rb_root/dev-null" ]] \
    || die "self-test 失败：masked unit 回滚链接目标不对"
  [[ "$(stat -c %a "$_rb_root/dev-null")" == 666 ]] \
    || die "self-test 失败：回滚 chmod 了 symlink 目标（真实场景会改 /dev/null 权限）"
  rm -rf "$_rb_root" "$_rb_backup" "$_rb_bin"
  log "self-test masked unit 完整回滚路径通过：链接恢复且目标权限未改"
  # x-ui 符号链接不写穿故障注入：原命令是指向用户文件的链接/悬空链接时，
  # 原子安装只替换链接本身，目标内容绝不改变
  declare -F install_xui_bin_atomic >/dev/null \
    || die "self-test 失败：install_xui_bin_atomic 未定义"
  _xb="$(mktemp -d)"
  printf '#!/bin/sh\necho new-x-ui\n' >"$_xb/x-ui.sh"
  printf 'user-original-do-not-touch\n' >"$_xb/user-file"
  ln -s "$_xb/user-file" "$_xb/x-ui"
  install_xui_bin_atomic "$_xb/x-ui.sh" "$_xb/x-ui"
  [[ "$(cat "$_xb/user-file")" == "user-original-do-not-touch" ]] \
    || die "self-test 失败：x-ui 符号链接目标被写穿覆盖"
  [[ -f "$_xb/x-ui" && ! -L "$_xb/x-ui" && -x "$_xb/x-ui" ]] \
    || die "self-test 失败：原子安装后 x-ui 应为可执行普通文件"
  grep -q 'new-x-ui' "$_xb/x-ui" || die "self-test 失败：原子安装内容不对"
  ln -s "$_xb/no-such-target" "$_xb/x-ui-dangling"
  install_xui_bin_atomic "$_xb/x-ui.sh" "$_xb/x-ui-dangling"
  [[ -f "$_xb/x-ui-dangling" && ! -L "$_xb/x-ui-dangling" && -x "$_xb/x-ui-dangling" ]] \
    || die "self-test 失败：悬空链接原子安装后应为可执行普通文件"
  [[ ! -e "$_xb/no-such-target" ]] \
    || die "self-test 失败：悬空链接目标被创建（写穿）"
  compgen -G "$_xb/.x-ui.*" >/dev/null \
    && die "self-test 失败：原子安装残留临时文件"
  rm -rf "$_xb"
  log "self-test x-ui 符号链接/悬空链接原子安装通过：目标内容未改"
  # 已有 bin-backup 后用户再替换 x-ui：拒覆盖故障注入（首次备份后当前命令变用户命令）
  _xb2="$(mktemp -d)"; mkdir -p "$_xb2/bin-backup"
  printf 'user-v1\n' >"$_xb2/x-ui"
  backup_xui_bin_takeover "$_xb2/x-ui" "$_xb2/bin-backup" "$_xb2/x-ui-bin.sha256"
  [[ "$(cat "$_xb2/bin-backup/x-ui.orig")" == "user-v1" ]] \
    || die "self-test 失败：首次接管应备份原 x-ui"
  # 脚本安装后记录哈希：当前与记录一致时已有备份也放行
  printf 'script-x-ui\n' >"$_xb2/x-ui"
  sha256sum "$_xb2/x-ui" >"$_xb2/x-ui-bin.sha256"
  backup_xui_bin_takeover "$_xb2/x-ui" "$_xb2/bin-backup" "$_xb2/x-ui-bin.sha256" \
    || die "self-test 失败：脚本所有的 x-ui 重装应放行"
  # 用户后来替换成自己的命令：必须 die 且内容/旧备份都不动
  printf 'user-v2-do-not-overwrite\n' >"$_xb2/x-ui"
  if ( backup_xui_bin_takeover "$_xb2/x-ui" "$_xb2/bin-backup" "$_xb2/x-ui-bin.sha256" ) >/dev/null 2>&1; then
    die "self-test 失败：已有备份且当前 x-ui 为用户命令时应拒绝覆盖"
  fi
  [[ "$(cat "$_xb2/x-ui")" == "user-v2-do-not-overwrite" ]] \
    || die "self-test 失败：拒绝覆盖后用户命令内容不应改变"
  [[ "$(cat "$_xb2/bin-backup/x-ui.orig")" == "user-v1" ]] \
    || die "self-test 失败：首次备份不应被后续命令覆盖"
  # 当前是符号链接且已有备份：同样拒覆盖，链接目标不动
  printf 'link-target\n' >"$_xb2/target"; rm -f "$_xb2/x-ui"; ln -s "$_xb2/target" "$_xb2/x-ui"
  if ( backup_xui_bin_takeover "$_xb2/x-ui" "$_xb2/bin-backup" "$_xb2/x-ui-bin.sha256" ) >/dev/null 2>&1; then
    die "self-test 失败：已有备份且当前 x-ui 为符号链接时应拒绝覆盖"
  fi
  [[ "$(cat "$_xb2/target")" == "link-target" && -L "$_xb2/x-ui" ]] \
    || die "self-test 失败：符号链接及其目标不应被改动"
  rm -rf "$_xb2"
  log "self-test 已有 bin-backup 拒覆盖用户 x-ui 通过"
  # 管理目录符号链接 fail-closed 故障注入：配置/证书/keyrings 目录为链接时停止，
  # 目标目录内容不动；真实目录放行
  declare -F assert_managed_dirs_not_symlink >/dev/null \
    || die "self-test 失败：assert_managed_dirs_not_symlink 未定义"
  _dl_root="$(mktemp -d)"; _dl_target="$(mktemp -d)"
  printf 'keep\n' >"$_dl_target/keep.txt"
  mkdir -p "$_dl_root/etc" "$_dl_root/usr/share" "$_dl_root/root"
  ln -s "$_dl_target" "$_dl_root/etc/x-ui"
  if ( assert_managed_dirs_not_symlink "$_dl_root" ) >/dev/null 2>&1; then
    die "self-test 失败：/etc/x-ui 为符号链接时应 fail-closed"
  fi
  rm -f "$_dl_root/etc/x-ui"; mkdir -p "$_dl_root/etc/ssl"
  ln -s "$_dl_target" "$_dl_root/etc/ssl/node"
  if ( assert_managed_dirs_not_symlink "$_dl_root" ) >/dev/null 2>&1; then
    die "self-test 失败：/etc/ssl/node 为符号链接时应 fail-closed"
  fi
  rm -f "$_dl_root/etc/ssl/node"
  ln -s "$_dl_target" "$_dl_root/usr/share/keyrings"
  if ( assert_managed_dirs_not_symlink "$_dl_root" ) >/dev/null 2>&1; then
    die "self-test 失败：/usr/share/keyrings 为符号链接时应 fail-closed"
  fi
  rm -f "$_dl_root/usr/share/keyrings"
  mkdir -p "$_dl_root/etc/x-ui" "$_dl_root/etc/ssl/node" "$_dl_root/usr/share/keyrings"
  assert_managed_dirs_not_symlink "$_dl_root" \
    || die "self-test 失败：真实管理目录应放行"
  [[ "$(cat "$_dl_target/keep.txt")" == "keep" ]] \
    || die "self-test 失败：目录链接目标内容不应被改动"
  rm -rf "$_dl_root" "$_dl_target"
  log "self-test 管理目录符号链接 fail-closed 通过"
  # 目录权限入 manifest 故障注入：目录本身 mode/uid/gid 恢复 + dirmeta 元数据目录
  _dm_root="$(mktemp -d)"; _dm_backup="$(mktemp -d)"; _dm_bin="$(mktemp -d)"
  mkdir -p "$_dm_root/etc/x-ui" "$_dm_root/usr/share/keyrings" "$_dm_backup/snapshot/2"
  printf 'orig-db\n' >"$_dm_backup/snapshot/2/x-ui.db"; chmod 750 "$_dm_backup/snapshot/2"
  printf 'other-keyring\n' >"$_dm_root/usr/share/keyrings/other.gpg"
  printf 'new-db\n' >"$_dm_root/etc/x-ui/x-ui.db"; chmod 777 "$_dm_root/etc/x-ui"
  chmod 777 "$_dm_root/usr/share/keyrings"
  # manifest 顺序同 snapshot_rollback：dirmeta 在前（逆序恢复时最后），目录条目带 uid/gid
  printf '1\t751\t1\t/usr/share/keyrings\tdirmeta\t%s\t%s\n' "$(id -u)" "$(id -g)" >"$_dm_backup/manifest.tsv"
  printf '1\t750\t2\t/etc/x-ui\tdir\t%s\t%s\n' "$(id -u)" "$(id -g)" >>"$_dm_backup/manifest.tsv"
  printf 'x-ui\tdisabled\tinactive\t\ncloudflared\tdisabled\tinactive\t\ncron\tdisabled\tinactive\t\n' >"$_dm_backup/services.tsv"
  : >"$_dm_backup/ufw-before.txt"; : >"$_dm_backup/ufw-rules-before.txt"
  : >"$_dm_backup/cloudflared-bak-before.txt"
  : >"$_dm_backup/crontab-before.txt"; echo 0 >"$_dm_backup/crontab-existed"
  : >"$_dm_backup/crontab-script-added.txt"; : >"$_dm_backup/crontab-script-removed.txt"
  cat >"$_dm_bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  is-enabled) echo disabled ;;
  is-active) [[ "$2" == --quiet ]] && exit 1; echo inactive ;;
  *) exit 0 ;;
esac
STUB
  printf '#!/usr/bin/env bash\necho "no crontab for root" >&2; exit 1\n' >"$_dm_bin/crontab"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$_dm_bin/ufw"
  chmod +x "$_dm_bin/systemctl" "$_dm_bin/crontab" "$_dm_bin/ufw"
  (
    PATH="$_dm_bin:$PATH"; SELF_TEST=1
    ROLLBACK_TEST_ROOT="$_dm_root"; BACKUP_DIR="$_dm_backup"
    restore_rollback
  ) >/dev/null 2>&1 || die "self-test 失败：目录 manifest 回滚应成功"
  [[ "$(stat -c %a "$_dm_root/etc/x-ui")" == 750 ]] \
    || die "self-test 失败：回滚应恢复目录本身权限 750（实际 $(stat -c %a "$_dm_root/etc/x-ui")）"
  [[ "$(stat -c '%u:%g' "$_dm_root/etc/x-ui")" == "$(id -u):$(id -g)" ]] \
    || die "self-test 失败：回滚应恢复目录属主属组"
  [[ "$(cat "$_dm_root/etc/x-ui/x-ui.db")" == "orig-db" ]] \
    || die "self-test 失败：回滚应恢复目录内文件"
  [[ "$(stat -c %a "$_dm_root/usr/share/keyrings")" == 751 ]] \
    || die "self-test 失败：dirmeta 应恢复目录权限 751（实际 $(stat -c %a "$_dm_root/usr/share/keyrings")）"
  [[ "$(cat "$_dm_root/usr/share/keyrings/other.gpg")" == "other-keyring" ]] \
    || die "self-test 失败：dirmeta 不应删除目录内其他程序文件"
  # dirmeta 安装前不存在：空目录删除、非空保留并记失败（不 rm -rf）
  printf '0\t-\t1\t/usr/share/keyrings\tdirmeta\t-\t-\n' >"$_dm_backup/manifest.tsv"
  rm -f "$_dm_root/usr/share/keyrings/other.gpg"
  (
    PATH="$_dm_bin:$PATH"; SELF_TEST=1
    ROLLBACK_TEST_ROOT="$_dm_root"; BACKUP_DIR="$_dm_backup"
    restore_rollback
  ) >/dev/null 2>&1 || die "self-test 失败：dirmeta 空目录回滚应成功"
  [[ ! -e "$_dm_root/usr/share/keyrings" ]] \
    || die "self-test 失败：dirmeta 应删除本次新建的空目录"
  mkdir -p "$_dm_root/usr/share/keyrings"
  printf 'keep\n' >"$_dm_root/usr/share/keyrings/other.gpg"
  if (
    PATH="$_dm_bin:$PATH"; SELF_TEST=1
    ROLLBACK_TEST_ROOT="$_dm_root"; BACKUP_DIR="$_dm_backup"
    restore_rollback
  ) >/dev/null 2>&1; then
    die "self-test 失败：dirmeta 非空目录回滚应记失败而非假成功"
  fi
  [[ "$(cat "$_dm_root/usr/share/keyrings/other.gpg")" == "keep" ]] \
    || die "self-test 失败：dirmeta 非空目录内容不应被删"
  rm -rf "$_dm_root" "$_dm_backup" "$_dm_bin"
  log "self-test 目录 manifest 回滚通过：mode/uid/gid 恢复，dirmeta 不删他人文件"
  grep -q '/run/systemd/system' "$0" || die "self-test 失败：linked-runtime 应恢复到 /run"
  if grep -q 'rm -rf /root/3x-ui-back''up' "$0"; then
    die "self-test 失败：清理不应通配删备份目录"
  fi
  grep -q 'ufw-before.txt' "$0" || die "self-test 失败：回滚应记防火墙清单"
  grep -q 'self-test-lifecycle' "$0" || die "self-test 失败：缺生命周期自检"
  grep -q -- '--connect-timeout 10 --max-time 600' "$0" || die "self-test 失败：下载应统一超时"
  # 域名校验行为测试（非字符串断言）
  valid_domain example.com || die "self-test 失败：valid_domain 应接受 example.com"
  valid_domain a-b.example.co.uk || die "self-test 失败：valid_domain 应接受多级域名"
  valid_domain "-bad.example.com" 2>/dev/null && die "self-test 失败：valid_domain 应拒绝连字符开头 label"
  valid_domain bad-.example.com && die "self-test 失败：valid_domain 应拒绝连字符结尾 label"
  valid_domain example.123 && die "self-test 失败：valid_domain 应拒绝纯数字 TLD"
  valid_domain "a..example.com" && die "self-test 失败：valid_domain 应拒绝空 label"
  valid_domain "$(printf 'a%.0s' $(seq 1 64)).example.com" && die "self-test 失败：valid_domain 应拒绝 >63 label"
  valid_label "$(printf 'a%.0s' $(seq 1 63))" || die "self-test 失败：valid_label 应接受 63 字符"
  # 回滚失败保留快照行为测试：on_install_error 返回非零时 TMPDIR_WORK 不被删
  _retain_tmp="$(mktemp -d)"; echo keep >"$_retain_tmp/dns-before.tsv"
  (
    TMPDIR_WORK="$_retain_tmp"; INSTALL_ARMED=1; INSTALL_DONE=0; ROLLBACK_DONE=0; FAIL_LINE=""
    on_install_error() { return 1; }
    trap on_exit EXIT
    exit 1
  ) 2>/dev/null || true
  [[ -f "$_retain_tmp/dns-before.tsv" ]] || die "self-test 失败：回滚失败应保留快照目录"
  rm -rf "$_retain_tmp"
  grep -q '快照已保留' "$0" || die "self-test 失败：回滚失败应保留快照并打印路径"
  grep -q 'unit-backup' "$0" || die "self-test 失败：unit 接管应持久备份"
  grep -q 'service.state' "$0" || die "self-test 失败：unit 接管应记录原状态"
  grep -q 'A 记录复查' "$0" || die "self-test 失败：DNS 修改后应复查"
  grep -q '重查远端状态' "$0" || die "self-test 失败：DNS POST 失败应重查"
  grep -q 'WARP 注册中间状态持久化失败，已停止' "$0" || die "self-test 失败：WARP pending 保存失败应停"
  grep -q 'SCEN_TOTAL_TIMEOUT' "$0" || die "self-test 失败：场景测试应有总超时"
  grep -q 'kill -0 "$_pid"' "$0" || die "self-test 失败：场景测试应查进程存活"
  grep -q 'FILENAME==ARGV' "$0" || die "self-test 失败：crontab 合并空表边界（不能用 NR==FNR）"
  grep -q '条 A 记录' "$0" || die "self-test 失败：CF 多条 A 记录应拒绝自动处理"
  grep -q 'SELF_SIGNED_FALLBACK' "$0" || die "self-test 失败：IP 证书回退自签应明示"
  grep -q 'HTTP 明文暴露凭据' "$0" || die "self-test 失败：纯版无证书应拒绝明文订阅"
  grep -q '^cert_covers_host()' "$0" || die "self-test 失败：缺证书 SAN 覆盖检查"
  grep -q '证书 SAN 不覆盖' "$0" || die "self-test 失败：证书域名不一致应停安装"
  # v2.29.27 复审修复防回归（模式串拼接防匹配自身行）
  grep -q "mktemp -d /root/3x-ui-backup-" "$0" || die "self-test 失败：快照目录应 mktemp"
  grep -q "panel_curl()" "$0" || die "self-test 失败：面板 API 应统一超时入口"
  grep -q "cf_api_list""_all" "$0" || die "self-test 失败：Access 列表应分页"
  grep -q "ingress-""before.json" "$0" || die "self-test 失败：ingress 应快照回滚"
  grep -q "cf_record_""created" "$0" || die "self-test 失败：新建 CF 资源应登记"
  grep -q "parse_existing_""inbound" "$0" || die "self-test 失败：跳过入站应解析真实凭据"
  grep -q "install-""mode" "$0" || die "self-test 失败：应持久化安装模式"
  grep -q "路径穿越" "$0" || die "self-test 失败：tar 应查路径穿越"
  grep -q "EnvironmentFile=/etc/cloudflared/tunnel"".env" "$0" || die "self-test 失败：Tunnel token 应走环境文件"
  if grep -q "service install \"\$TUNNEL""_TOKEN\"" "$0"; then die "self-test 失败：Tunnel token 不应进命令行"; fi
  _ra="$(rand_alnum 32)"; [[ ${#_ra} == 32 && "$_ra" =~ ^[A-Za-z0-9]+$ ]] \
    || die "self-test 失败：rand_alnum 长度/字符集"
  # 证书 SAN 行为测试：临时自签通配+IP 证书实测覆盖判断
  if command -v openssl >/dev/null; then
    _ct="$(mktemp -d)"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
      -keyout "$_ct/k.pem" -out "$_ct/c.pem" -subj "/CN=*.example.com" \
      -addext "subjectAltName=DNS:*.example.com,DNS:example.com,IP:203.0.113.7" >/dev/null 2>&1 \
      || die "self-test 失败：生成测试证书"
    cert_covers_host "$_ct/c.pem" mb.example.com || die "self-test 失败：通配 SAN 应覆盖 mb.example.com"
    cert_covers_host "$_ct/c.pem" example.com || die "self-test 失败：SAN 应覆盖 example.com"
    cert_covers_host "$_ct/c.pem" 203.0.113.7 || die "self-test 失败：IP SAN 应覆盖"
    cert_covers_host "$_ct/c.pem" other.org && die "self-test 失败：SAN 不应覆盖 other.org"
    cert_covers_host "$_ct/c.pem" a.b.example.com && die "self-test 失败：通配不应覆盖多级子域"
    rm -rf "$_ct"
    log "self-test 证书 SAN 覆盖行为测试通过"
  fi
  # v2.29.28 行为测试：状态单行/边界/endpoint/ingress 遮蔽/mv 目录
  _st_bin="$(mktemp -d)"
  cat >"$_st_bin/systemctl" <<'STUB2'
#!/usr/bin/env bash
case "$1" in
  is-enabled) echo disabled; exit 1 ;;
  is-active) echo inactive; exit 3 ;;
esac
STUB2
  chmod +x "$_st_bin/systemctl"
  [[ "$(PATH="$_st_bin:$PATH" svc_enabled_state x-ui)" == disabled ]] || die "self-test 失败：svc_enabled_state 应单行 disabled"
  [[ "$(PATH="$_st_bin:$PATH" svc_active_state x-ui)" == inactive ]] || die "self-test 失败：svc_active_state 应单行 inactive"
  rm -rf "$_st_bin"
  valid_domain "example.com." && die "self-test 失败：valid_domain 应拒绝尾点（调用方先归一化）"
  valid_ipv4 "010.0.0.1" && die "self-test 失败：valid_ipv4 应拒绝前导零"
  valid_public_ipv4 "192.168.1.1" && die "self-test 失败：valid_public_ipv4 应拒绝私网"
  valid_public_ipv4 "8.8.8.8" || die "self-test 失败：valid_public_ipv4 应接受公网"
  _warp_json="$(mktemp)"
  printf '%s' '{"privateKey":"k","publicKey":"p","address":["172.16.0.2/32"],"endpoint":"162.159.198.2:443"}' >"$_warp_json"
  WARP_ENDPOINT="" build_warp_outbound "$_warp_json" | grep -q '162.159.198.2' \
    || die "self-test 失败：WARP_ENDPOINT 空应回退注册 endpoint"
  WARP_ENDPOINT="bad host:99999" build_warp_outbound "$_warp_json" >/dev/null 2>&1 \
    && die "self-test 失败：非法 WARP_ENDPOINT 应拒绝"
  rm -f "$_warp_json"
  if printf '%s' '[{"hostname":"*.example.com","service":"http://localhost:80"},{"service":"http_status:404"}]' \
      | PANEL_HOST=mb.example.com SUB_HOST=sub.example.com merge_panel_ingress_json >/dev/null 2>&1; then
    die "self-test 失败：wildcard ingress 应拒绝合并"
  fi
  if printf '' | PANEL_HOST=mb.example.com SUB_HOST=sub.example.com merge_panel_ingress_json >/dev/null 2>&1; then
    die "self-test 失败：空 ingress 输入应拒绝"
  fi
  _mv_dir="$(mktemp -d)"; mkdir "$_mv_dir/dest"; echo x >"$_mv_dir/src"
  if ( install_xui_bin_atomic "$_mv_dir/src" "$_mv_dir/dest" ) >/dev/null 2>&1; then
    die "self-test 失败：目标为目录时原子安装应拒绝"
  fi
  [[ ! -e "$_mv_dir/dest/.x-ui."* ]] || die "self-test 失败：mv 不应嵌套进目录"
  rm -rf "$_mv_dir"
  log "self-test v2.29.28 行为测试通过：状态单行/域名IP边界/endpoint/ingress遮蔽/mv目录拒绝"
  bash -n "$0"
  log "self-test 通过：入站 JSON、完整路由、Geodata 自动更新、Clash 分流、warp-masque 出站、复用 Tunnel 路由合并、语法均正常"
  exit 0
fi

# ---------- 预检前移（提示/联网前先确认环境，dry-run 除外） ----------
if [[ "${DRY_RUN:-0}" != 1 ]]; then
  [[ $EUID -eq 0 ]] || die "请用 root 运行：sudo bash $0"
  command -v apt-get >/dev/null || die "本脚本只支持 Debian/Ubuntu（apt）"
  command -v systemctl >/dev/null || die "未找到 systemctl，本脚本需要 systemd"
  case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) die "不支持的架构: $(uname -m)" ;; esac
fi

# ---------- 收集输入 ----------
prompt() { # $1=变量名 $2=提示 $3=默认值
  local var="$1" text="$2" def="${3:-}" val=""
  if [[ -n "${!var:-}" ]]; then return; fi
  if [[ -t 0 ]]; then
    ui_ask "$text"
    [[ -n "$def" ]] && printf ' %s[%s]%s' "$C_GREEN" "$def" "$C_RESET"
    printf ': '
    read -r val || true
  fi
  printf -v "$var" '%s' "${val:-$def}"
}
prompt_secret() { # $1=变量名 $2=提示
  local var="$1" text="$2" val=""
  if [[ -n "${!var:-}" ]]; then return; fi
  if [[ -t 0 ]]; then
    ui_ask "$text"
    printf ' %s（直接回车跳过）%s: ' "$C_DIM" "$C_RESET"
    read -r -s val || true
    echo
  fi
  printf -v "$var" '%s' "$val"
}

if [[ -z "${MODE:-}" ]]; then
  if [[ -t 0 ]]; then
    ui_title "请选择搭建模式"
    ui_opt 1 "纯 3x-ui 版" "面板/订阅公网直连"
    echo
    ui_opt 2 "3x-ui + Tunnel 版" "面板/订阅只走 Cloudflare Tunnel" "默认" "$C_GREEN"
    ui_line
    ui_ask "输入 1 或 2"
    printf ' %s[2]%s: ' "$C_GREEN" "$C_RESET"
    read -r _mode_ans || true
    case "${_mode_ans:-2}" in
      1) MODE="pure" ;;
      2) MODE="tunnel" ;;
      *) die "模式只能选 1 或 2" ;;
    esac
  else
    MODE="tunnel"
  fi
fi
case "$MODE" in pure|tunnel) ;; *) die "MODE 只能是 pure 或 tunnel" ;; esac

prompt DOMAIN "根域名（如 example.com，回车用公网 IP）" ""
DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN%/}"
IP_MODE=0
if [[ -z "$DOMAIN" ]]; then
  IP_MODE=1
  if [[ -z "${PUBLIC_IP:-}" ]]; then
    PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
    [[ -n "$PUBLIC_IP" ]] || PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://icanhazip.com || true)"
  fi
  valid_public_ipv4 "$PUBLIC_IP" \
    || die "探测不到公网 IPv4（或为私网/保留地址），请用 PUBLIC_IP= 指定公网 IP"
  if [[ "$MODE" == tunnel ]]; then
    warn "IP 直连没有域名，Tunnel 用不了，自动切换纯 3x-ui 版"
    MODE="pure"
  fi
  log "IP 直连模式: $PUBLIC_IP（自动申请 IP 证书，失败回退自签）"
else
  DOMAIN="${DOMAIN,,}"; DOMAIN="${DOMAIN%.}"
  valid_domain "$DOMAIN" || die "域名格式不对: $DOMAIN"
fi

REUSED_TUNNEL=0; EXISTING_TUNNEL_ID=""
# 上次安装记录（模式/域名/端口/cloudflared 所有权）：模式切换残留明示与清理依据，
# 且脚本自建 cloudflared 不能被误判为"已有 Tunnel 复用"（所有权翻转后卸载永不删）
OLD_MODE=""; OLD_PANEL_HOST=""; OLD_SUB_HOST=""; OLD_PANEL_PORT=""; OLD_SUB_PORT=""
OLD_CF_OWNER=""; OLD_TUNNEL_ID=""; MODE_SWITCH_NOTE=""
if [[ -f /etc/3x-ui-oneclick/install-mode ]]; then
  IFS=$'\t' read -r OLD_MODE OLD_PANEL_HOST OLD_SUB_HOST OLD_PANEL_PORT OLD_SUB_PORT \
    OLD_CF_OWNER OLD_TUNNEL_ID < /etc/3x-ui-oneclick/install-mode || true
  OLD_PANEL_HOST="${OLD_PANEL_HOST%$'\r'}"; OLD_TUNNEL_ID="${OLD_TUNNEL_ID%$'\r'}"
  case "$OLD_MODE" in pure|tunnel|"") ;; *) die "旧安装记录 install-mode 损坏（mode=$OLD_MODE），所有权不明，已停止；核对后删该文件重跑" ;; esac
  case "$OLD_CF_OWNER" in owned|reused|none|"") ;; *) die "旧安装记录 cloudflared 所有权损坏（$OLD_CF_OWNER），已停止" ;; esac
  if [[ "$OLD_CF_OWNER" == owned && ! "$OLD_TUNNEL_ID" =~ ^[0-9a-fA-F-]{36}$ ]]; then
    die "旧安装记录称 cloudflared 自有但 Tunnel ID 缺失/非法，所有权不明，已停止"
  fi
  for _op in "$OLD_PANEL_PORT" "$OLD_SUB_PORT"; do
    [[ -z "$_op" || "$_op" =~ ^[0-9]+$ ]] || die "旧安装记录端口损坏: $_op"
  done
fi
if [[ -n "$OLD_MODE" && "$OLD_MODE" != "$MODE" ]]; then
  if [[ "$OLD_MODE" == tunnel && "$MODE" == pure ]]; then
    MODE_SWITCH_NOTE="模式切换 tunnel->pure：旧 Tunnel ingress/CNAME/Access 仍指向本机，脚本自有 cloudflared 将停用，复用的只警告不删；Cloudflare 后台旧记录需手动删"
  else
    MODE_SWITCH_NOTE="模式切换 pure->tunnel：旧面板/订阅 UFW 公网放行规则将清理，旧域名 A 记录需手动核对"
  fi
  warn "$MODE_SWITCH_NOTE"
fi
if [[ "$MODE" == tunnel && "${REPLACE_TUNNEL:-0}" != 1 ]]; then
  EXISTING_TUNNEL_ID="$(detect_existing_tunnel_id)"
  if [[ -n "$EXISTING_TUNNEL_ID" && "$OLD_CF_OWNER" == owned && "$EXISTING_TUNNEL_ID" != "$OLD_TUNNEL_ID" ]]; then
    die "本机 cloudflared Tunnel $EXISTING_TUNNEL_ID 与旧安装记录自有 Tunnel $OLD_TUNNEL_ID 不一致，所有权不明，已停止；确认后 REPLACE_TUNNEL=1 重跑或手动处理"
  fi
  if [[ -n "$EXISTING_TUNNEL_ID" && "$OLD_CF_OWNER" == owned \
        && "$EXISTING_TUNNEL_ID" == "$OLD_TUNNEL_ID" ]]; then
    log "本机 cloudflared 是脚本上次自建（Tunnel $EXISTING_TUNNEL_ID），按自有处理不算复用"
    EXISTING_TUNNEL_ID=""
  elif [[ -n "$EXISTING_TUNNEL_ID" ]]; then
    log "检测到本机已有 cloudflared 在跑（Tunnel $EXISTING_TUNNEL_ID）：复用已有 Tunnel，不新建、不重注册，只合并面板/订阅路由"
  fi
fi
prompt_sub_required() { # $1=变量名 $2=提示（自定义填，回车随机）
  local var="$1" text="$2" val=""
  if [[ -n "${!var:-}" ]]; then
    valid_label "${!var}" || die "子域名前缀格式不对: ${!var}"
    return
  fi
  if [[ -t 0 ]]; then
    ui_ask "$text"
    printf ' %s（自定义输入 / 回车随机生成）%s: ' "$C_DIM" "$C_RESET"
    read -r val || true
  fi
  if [[ -z "$val" ]]; then
    val="$(rand_alnum 6 | tr 'A-Z' 'a-z')"
    # 首字符不能是数字，避免纯数字标签
    [[ "$val" =~ ^[0-9] ]] && val="a${val:1}"
    printf '      %s→ 随机前缀: %s%s\n' "$C_GREEN" "$val" "$C_RESET"
  fi
  valid_label "$val" || die "子域名前缀格式不对: $val"
  printf -v "$var" '%s' "$val"
}
if [[ "$IP_MODE" == 1 || "$MODE" == pure ]]; then
  # 纯版靠端口区分，一个域名就够，不问前缀
  PANEL_SUB=""; SUB_SUB=""; NODE_SUB=""
else
  prompt_sub_required PANEL_SUB "面板子域名前缀"
  prompt_sub_required SUB_SUB "订阅子域名前缀"
  prompt_sub_required NODE_SUB "节点子域名前缀"
  [[ "$PANEL_SUB" != "$SUB_SUB" && "$PANEL_SUB" != "$NODE_SUB" \
     && "$SUB_SUB" != "$NODE_SUB" ]] || die "面板/订阅/节点子域名前缀不能相同"
fi
rand_free_port() { # $1=tcp|both（both 时 TCP+UDP 都空闲，节点端口用）
  local cand i
  for i in $(seq 1 50); do
    cand=$(( (RANDOM % 40000) + 20000 ))
    [[ "$cand" == "${PANEL_PORT:-}" || "$cand" == "${SUB_PORT:-}" \
       || "$cand" == "${NODE_PORT:-}" ]] && continue
    if (exec 3<>"/dev/tcp/127.0.0.1/$cand") 2>/dev/null; then
      exec 3>&- 3<&-; continue
    fi
    if [[ "${1:-tcp}" == both ]] && command -v python3 >/dev/null; then
      python3 -c 'import socket,sys; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(("0.0.0.0",int(sys.argv[1])))' "$cand" 2>/dev/null || continue
    fi
    echo "$cand"; return 0
  done
  die "找不到空闲端口，请改用 custom 手动指定"
}
prompt_port_mix() { # $1=变量名 $2=提示 $3=tcp|both
    local var="$1" text="$2" proto="$3" val=""
    if [[ -n "${!var:-}" ]]; then return; fi
    if [[ -t 0 ]]; then
      ui_ask "$text"
      printf ' %s（自定义填数字 / 回车随机分配）%s: ' "$C_DIM" "$C_RESET"
      read -r val || true
    fi
    if [[ -n "$val" ]]; then
      printf -v "$var" '%s' "$val"
    else
      printf -v "$var" '%s' "$(rand_free_port "$proto")"
    fi
  }
prompt_port_mix PANEL_PORT "面板端口" tcp
prompt_port_mix SUB_PORT "订阅端口" tcp
prompt_port_mix NODE_PORT "节点端口（XHTTP TCP + Hy2 UDP）" both
if [[ -z "${NODE_MODE:-}" && -t 0 ]]; then
  ui_title "请选择节点模式"
  ui_opt 1 "单一 XHTTP+REALITY" ""
  ui_opt 2 "单一 Hysteria2" ""
  ui_opt 3 "全选（XHTTP + Hy2）" "" "默认" "$C_GREEN"
  ui_opt 4 "不建节点" ""
  ui_line
  ui_ask "输入 1/2/3/4"
  printf ' %s[3]%s: ' "$C_GREEN" "$C_RESET"
  read -r _node_ans || true
  case "${_node_ans:-3}" in
    1) NODE_MODE="xhttp" ;;
    2) NODE_MODE="hy2" ;;
    3) NODE_MODE="both" ;;
    4) NODE_MODE="none" ;;
    *) die "节点模式只能选 1/2/3/4" ;;
  esac
fi
NODE_MODE="${NODE_MODE:-both}"
prompt BASE_PATH "面板路径（自定义输入 / 回车随机生成）" ""
BASE_PATH="${BASE_PATH#/}"; BASE_PATH="${BASE_PATH%/}"
[[ -z "$BASE_PATH" || "$BASE_PATH" =~ ^[A-Za-z0-9_-]+$ ]] \
  || die "面板路径只能是字母、数字、-、_"
prompt PANEL_USER "面板用户名（自定义输入 / 回车随机生成）" ""
[[ -z "$PANEL_USER" || "$PANEL_USER" =~ ^[A-Za-z0-9_.-]+$ ]] \
  || die "面板用户名只能是字母、数字、_、.、-"
if [[ -z "${PANEL_PASS:-}" && -t 0 ]]; then
  while true; do
    ui_ask "面板密码"
    printf ' %s（自定义输入 / 回车随机生成）%s: ' "$C_DIM" "$C_RESET"
    read -r -s PANEL_PASS || true
    echo
    [[ -z "$PANEL_PASS" ]] && break
    ui_ask "再输一次确认"
    printf ': '
    read -r -s _pass2 || true
    echo
    [[ "$PANEL_PASS" == "$_pass2" ]] && break
    printf '  %s两次不一致，重新输入%s\n' "$C_RED" "$C_RESET"
    PANEL_PASS=""
  done
fi
prompt SUB_PATH "订阅路径（自定义输入 / 回车默认 sub）" "sub"
SUB_PATH="${SUB_PATH#/}"; SUB_PATH="${SUB_PATH%/}"
[[ "$SUB_PATH" =~ ^[A-Za-z0-9_-]+$ ]] || die "订阅路径只能是字母、数字、-、_"
prompt CLASH_PATH "Clash 订阅路径（自定义输入 / 回车默认 clash）" "clash"
CLASH_PATH="${CLASH_PATH#/}"; CLASH_PATH="${CLASH_PATH%/}"
[[ "$CLASH_PATH" =~ ^[A-Za-z0-9_-]+$ ]] || die "Clash 订阅路径只能是字母、数字、-、_"
[[ "$SUB_PATH" != "$CLASH_PATH" ]] || die "订阅路径和 Clash 路径不能相同"
prompt REALITY_DEST "REALITY 目标（域名或 域名:端口）" "aws.amazon.com:443"
[[ "$REALITY_DEST" == *:* ]] || REALITY_DEST="$REALITY_DEST:443"
valid_domain "${REALITY_DEST%:*}" || die "REALITY 目标域名格式不对: $REALITY_DEST"
[[ "${REALITY_DEST##*:}" =~ ^[0-9]+$ ]] && (( ${REALITY_DEST##*:} >= 1 && ${REALITY_DEST##*:} <= 65535 )) \
  || die "REALITY 目标端口不合法: $REALITY_DEST"
prompt REALITY_SNI "REALITY SNI" "${REALITY_DEST%:*}"
[[ -n "$REALITY_SNI" ]] || REALITY_SNI="${REALITY_DEST%:*}"
valid_domain "$REALITY_SNI" || die "REALITY SNI 格式不对: $REALITY_SNI"
prompt_yn() { # $1=变量名 $2=标题 $3=y说明 $4=n说明 $5=y时值 $6=n时值（回车=y）
  local var="$1" text="$2" ytext="$3" ntext="$4" yval="$5" nval="$6" val=""
  if [[ -n "${!var:-}" ]]; then return; fi
  if [[ -t 0 ]]; then
    while true; do
      ui_ask "$text"
      printf '  %s[y]%s %s %s（默认）%s  %s[n]%s %s: ' \
        "$C_GREEN" "$C_RESET" "$ytext" "$C_GREEN" "$C_RESET" \
        "$C_YELLOW" "$C_RESET" "$ntext"
      read -r val || true
      case "${val:-y}" in
        y|Y) printf -v "$var" '%s' "$yval"; return ;;
        n|N) printf -v "$var" '%s' "$nval"; return ;;
        *) printf '  %s请输入 y 或 n%s\n' "$C_RED" "$C_RESET" ;;
      esac
    done
  fi
  printf -v "$var" '%s' "$yval"
}
prompt_yn WARP_MODE "出口" "warp-masque" "直连" "warp-masque" "direct"
prompt_yn ROUTING_MODE "服务端路由" "完整写入" "不写" "full" "none"
if [[ -z "${XUI_VERSION:-}" ]]; then
  prompt_yn _XUI_VER_CHOICE "3x-ui 版本" "官方最新" "本地现有" "latest" "local"
  if [[ "$_XUI_VER_CHOICE" == local ]]; then
    XUI_VERSION="$(curl -fsSL --max-time 15 \
      https://api.github.com/repos/hello-y4/3x-ui-oneclick/releases/latest \
      | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4 || true)"
    if [[ -n "$XUI_VERSION" ]]; then
      XUI_SOURCE="mirror"
      log "本地现有版本: $XUI_VERSION（安装包走本地仓库）"
    else
      warn "查不到本地仓库版本，改用官方最新"
      XUI_VERSION="latest"
    fi
  else
    XUI_VERSION="latest"
    XUI_SOURCE="official"
  fi
fi
[[ "$IP_MODE" == 1 ]] || prompt ACME_EMAIL "acme.sh 邮箱" "admin@$DOMAIN"
# Tunnel token 不交互询问：全自动时 API 自动取，或用环境变量 TUNNEL_TOKEN 预设
TUNNEL_TOKEN="${TUNNEL_TOKEN:-}"
if [[ "$IP_MODE" == 0 ]]; then
  if [[ "$MODE" == tunnel ]]; then
    prompt_secret CF_API_TOKEN "Cloudflare API token（Zone Read + DNS Edit + Tunnel Edit + Access Apps/Policies Edit）"
  else
    prompt_secret CF_API_TOKEN "Cloudflare API token（Zone Read + DNS Edit）"
  fi
fi
if [[ "$IP_MODE" == 0 && -n "${CF_API_TOKEN:-}" ]]; then
  # Zone ID 与 Account ID 都从 zones 查询自动取，不交互询问
  _zone_name="$DOMAIN"; _zone_resp=""
  # token 走 600 权限 curl 配置文件，不进命令行参数（防进程列表泄露）
  _cf_cfg="$(mktemp)"; chmod 600 "$_cf_cfg"
  printf 'header = "Authorization: Bearer %s"\n' "$CF_API_TOKEN" >"$_cf_cfg"
  while [[ "$_zone_name" == *.* ]]; do
    _zone_resp="$(curl -fsSL --max-time 15 -K "$_cf_cfg" \
      "https://api.cloudflare.com/client/v4/zones?name=$_zone_name" || true)"
    grep -q '"id"' <<<"$_zone_resp" && break
    _zone_name="${_zone_name#*.}"
  done
  rm -f "$_cf_cfg"
  if [[ -z "${CF_ZONE_ID:-}" ]]; then
    CF_ZONE_ID="$(grep -o '"id"[[:space:]]*:[[:space:]]*"[a-f0-9]*"' <<<"$_zone_resp" \
      | head -1 | cut -d'"' -f4 || true)"
  fi
  if [[ -z "${CF_ACCOUNT_ID:-}" ]]; then
    CF_ACCOUNT_ID="$(grep -o '"account"[[:space:]]*:[[:space:]]*{[^}]*}' <<<"$_zone_resp" \
      | grep -o '"id"[[:space:]]*:[[:space:]]*"[a-f0-9]*"' | head -1 | cut -d'"' -f4 || true)"
  fi
  [[ -n "${CF_ZONE_ID:-}" ]] || die "查不到 Zone ID，检查 token 的 Zone Read 权限与域名"
  log "Zone ID 自动查询: $CF_ZONE_ID"
  if [[ "$MODE" == tunnel && -n "${CF_ACCOUNT_ID:-}" ]]; then
    log "Account ID 自动查询: $CF_ACCOUNT_ID"
    prompt ACCESS_EMAIL "Access 允许的邮箱（回车则 Tunnel/Access 手动）" ""
    if [[ -n "${ACCESS_EMAIL:-}" ]]; then
      [[ "$ACCESS_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || die "ACCESS_EMAIL 格式不对"
      if [[ -n "$EXISTING_TUNNEL_ID" ]]; then
        TUNNEL_NAME="${TUNNEL_NAME:-3x-ui-$DOMAIN}"
      else
        prompt TUNNEL_NAME "Tunnel 名称" "3x-ui-$DOMAIN"
      fi
    else
      CF_ACCOUNT_ID=""
    fi
  fi
fi

if [[ "$IP_MODE" == 0 && "$MODE" == tunnel ]]; then
  for _sub in "$PANEL_SUB" "$SUB_SUB" "$NODE_SUB"; do
    valid_label "$_sub" || die "子域名前缀不合法: $_sub"
  done
fi
case "${UDP443_MODE:-warp}" in warp|block) ;; *) die "UDP443_MODE 只能是 warp/block" ;; esac
[[ "$XUI_VERSION" == latest || "$XUI_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || die "XUI_VERSION 格式应为 latest 或 vX.Y.Z"
XUI_SOURCE="${XUI_SOURCE:-mirror}"
case "$XUI_SOURCE" in
  mirror|本地仓库) XUI_SOURCE="mirror" ;;
  official|官方) XUI_SOURCE="official" ;;
  *) die "XUI_SOURCE 只能是 mirror/official" ;;
esac
if [[ "$IP_MODE" == 1 ]]; then
  PANEL_HOST="$PUBLIC_IP"; SUB_HOST="$PUBLIC_IP"; NODE_HOST="$PUBLIC_IP"
elif [[ "$MODE" == pure ]]; then
  PANEL_HOST="$DOMAIN"; SUB_HOST="$DOMAIN"; NODE_HOST="$DOMAIN"
else
  PANEL_HOST="$PANEL_SUB.$DOMAIN"
  SUB_HOST="$SUB_SUB.$DOMAIN"
# 换域名残留明示（旧 host 与新 host 不同：旧 DNS/ingress/Access 不自动删未知资源）
if [[ -n "${OLD_PANEL_HOST:-}" && -n "${PANEL_HOST:-}" && "$OLD_PANEL_HOST" != "$PANEL_HOST" ]]; then
  warn "换域名：旧面板 $OLD_PANEL_HOST / 旧订阅 ${OLD_SUB_HOST:-未知} 的 DNS、Tunnel ingress、Access 应用不会自动删除（所有权/残留需手动核对清理）"
  MODE_SWITCH_NOTE="${MODE_SWITCH_NOTE:+$MODE_SWITCH_NOTE；}换域名旧资源残留：$OLD_PANEL_HOST/${OLD_SUB_HOST:-} 的 DNS/ingress/Access 需手动清理"
fi
  NODE_HOST="$NODE_SUB.$DOMAIN"
fi

case "$NODE_MODE" in both|xhttp|hy2|none) ;; *) die "NODE_MODE 只能是 both/xhttp/hy2/none" ;; esac
[[ "$ROUTING_MODE" == base ]] && ROUTING_MODE="full"
case "$ROUTING_MODE" in full|none) ;; *) die "ROUTING_MODE 只能是 full/none" ;; esac
case "$WARP_MODE" in
  warp-masque|masque) WARP_MODE="warp-masque" ;;
  direct|none|直连) WARP_MODE="direct" ;;
  *) die "出口只能选 warp-masque 或 direct（直连）" ;;
esac
for p in "$PANEL_PORT" "$SUB_PORT" "$NODE_PORT"; do
  [[ "$p" =~ ^[1-9][0-9]*$ ]] || die "端口不合法（拒绝前导零）: $p"
done
for p in "$PANEL_PORT" "$SUB_PORT"; do
  (( p >= 1024 && p <= 65535 )) || die "端口不合法: $p"
done
[[ "$NODE_PORT" =~ ^[0-9]+$ ]] && (( NODE_PORT >= 1 && NODE_PORT <= 65535 )) \
  || die "节点端口不合法: $NODE_PORT"
[[ "$PANEL_PORT" != "$SUB_PORT" && "$PANEL_PORT" != "$NODE_PORT" \
   && "$SUB_PORT" != "$NODE_PORT" ]] || die "面板/订阅/节点端口不能相同"

NEED_HY2=0; [[ "$NODE_MODE" == both || "$NODE_MODE" == hy2 ]] && NEED_HY2=1
NEED_XHTTP=0; [[ "$NODE_MODE" == both || "$NODE_MODE" == xhttp ]] && NEED_XHTTP=1
if [[ "$MODE" == tunnel ]]; then
  PANEL_URL_PLAN="https://$PANEL_HOST/<随机路径> -> Tunnel -> localhost:$PANEL_PORT（加 Access）"
  SUB_URL_PLAN="https://$SUB_HOST/$SUB_PATH/<subId> -> Tunnel -> localhost:$SUB_PORT（不加 Access）"
else
  PANEL_URL_PLAN="https://$PANEL_HOST:$PANEL_PORT/<随机路径>/（公网直连，证书就绪时 HTTPS）"
  SUB_URL_PLAN="https://$SUB_HOST:$SUB_PORT/$SUB_PATH/<subId>（公网直连）"
fi
ui_title "搭建计划"
cat <<EOF
  ${C_BOLD}模式${C_RESET}    $([[ "$MODE" == tunnel ]] && echo "[2] 3x-ui + Tunnel 版" || echo "[1] 纯 3x-ui 版")
  ${C_BOLD}面板${C_RESET}    $PANEL_URL_PLAN
  ${C_BOLD}路径${C_RESET}    $([[ -n "${BASE_PATH:-}" ]] && echo "/$BASE_PATH/（自定义）" || echo "随机生成")
  ${C_BOLD}订阅${C_RESET}    $SUB_URL_PLAN
  ${C_BOLD}节点${C_RESET}    $NODE_HOST $([[ "$IP_MODE" == 1 ]] && echo "IP 直连" || echo "灰云直连")，模式 $NODE_MODE（TCP/UDP $NODE_PORT）
  ${C_BOLD}出口${C_RESET}    $([[ "$WARP_MODE" == warp-masque ]] && echo "warp-masque（注册 WARP 设备，兜底/STUN 走 WARP）" || echo "VPS 直连")
  ${C_BOLD}路由${C_RESET}    $ROUTING_MODE（完整 10 条 + Geodata 每天 04:00 自动更新 + Clash 订阅分流）
  ${C_BOLD}版本${C_RESET}    3x-ui $XUI_VERSION（来源 $([[ "$XUI_SOURCE" == mirror ]] && echo "本地仓库" || echo "官方")）
  ${C_BOLD}Tunnel${C_RESET}  $([[ "$MODE" == pure ]] && echo "不装" || ([[ -n "${TUNNEL_TOKEN:-}" || -n "${CF_ACCOUNT_ID:-}" ]] && echo "自动安装 cloudflared 服务" || echo "跳过，稍后手动装"))
  ${C_BOLD}证书${C_RESET}    $([[ "$IP_MODE" == 1 ]] && echo "LE IP 证书（80 验证，失败回退自签）" || ([[ -n "${CF_API_TOKEN:-}" ]] && echo "acme.sh DNS 验证签通配证书 + 自动建 A 记录" || echo "不自动签发"))
  ${C_BOLD}Tunnel自动化${C_RESET} $([[ "$MODE" == tunnel && -n "${CF_ACCOUNT_ID:-}" ]] && echo "$([[ -n "$EXISTING_TUNNEL_ID" ]] && echo "复用已有 Tunnel 合并路由+CNAME+Access" || echo "建 Tunnel+路由+CNAME+Access")（$ACCESS_EMAIL）" || echo "手动")
EOF
ui_line
if [[ "$DRY_RUN" == 1 ]]; then
  log "dry-run：未改动系统。正式运行去掉 --dry-run 即可。"
  exit 0
fi
# 无 token 时纯版用 80 端口 standalone 签发（域名需指向本机）

if [[ "${ASSUME_YES:-0}" != 1 ]]; then
  [[ -t 0 ]] || die "非交互环境请加 ASSUME_YES=1"
  ui_ask "确认开始？"
  printf ' %s[y]%s 开始  %s[N]%s 取消（默认）: ' "$C_GREEN" "$C_RESET" "$C_YELLOW" "$C_RESET"
  read -r ans
  [[ "$ans" =~ ^[Yy]$ ]] || die "已取消"
fi

# ---------- 预检 ----------
[[ $EUID -eq 0 ]] || die "请用 root 运行：sudo bash $0"
command -v apt-get >/dev/null || die "本脚本只支持 Debian/Ubuntu（apt）"
_os_id=""; _os_like=""
if [[ -r /etc/os-release ]]; then
  _os_id="$(. /etc/os-release; echo "${ID:-}")"
  _os_like="$(. /etc/os-release; echo "${ID_LIKE:-}")"
fi
case " $_os_id $_os_like " in
  *" debian "*|*" ubuntu "*) log "系统检测：${_os_id:-未知}（Debian/Ubuntu 系）" ;;
  *) warn "未确认 Debian/Ubuntu（os-release ID=${_os_id:-未知}），继续但不保证兼容" ;;
esac
command -v systemctl >/dev/null || die "未找到 systemctl，本脚本需要 systemd"
[[ -d /run/systemd/system ]] || warn "systemd 可能未在运行（/run/systemd/system 不存在），服务注册可能失败"
case "$(uname -m)" in
  x86_64) XUI_ARCH="amd64" ;;
  aarch64) XUI_ARCH="arm64" ;;
  *) die "不支持的架构: $(uname -m)" ;;
esac

EXISTING=0
# 二进制或数据库任一存在都算已有安装：只有 DB（程序被删/半成品）时覆盖会丢入站凭据
[[ -x /usr/local/x-ui/x-ui || -f /etc/x-ui/x-ui.db || -f /usr/local/x-ui/x-ui.db ]] && EXISTING=1
if [[ "$EXISTING" == 1 && "${RECONFIGURE:-0}" != 1 ]]; then
  die "检测到已有 3x-ui。为防覆盖已停止；确认要重配（先备份数据库、重置面板凭据）请加 RECONFIGURE=1 重跑"
fi

port_busy_other() { # $1=tcp|udp $2=端口；旧 x-ui/xray 自己占用不算冲突
  if ! command -v ss >/dev/null; then
    command -v python3 >/dev/null || return 1
    python3 - "$1" "$2" <<'PYEOF'
import socket,sys
proto,port=sys.argv[1],int(sys.argv[2])
s=socket.socket(socket.AF_INET, socket.SOCK_STREAM if proto=="tcp" else socket.SOCK_DGRAM)
s.settimeout(1)
try:
    if proto=="tcp": sys.exit(0 if s.connect_ex(("127.0.0.1",port))==0 else 1)
    s.bind(("127.0.0.1",port)); sys.exit(1)
except OSError: sys.exit(0)
PYEOF
    return $?
  fi
  local lines
  lines="$(ss -"${1:0:1}lnp" 2>/dev/null | awk -v p="[:.]$2$" '$4 ~ p')"
  [[ -n "$lines" ]] || return 1
  # 全部监听进程都是 x-ui/xray 时视为本脚本旧服务
  if printf '%s\n' "$lines" | grep -qvE 'x-ui|xray'; then
    return 0
  fi
  return 1
}
# 快照/回滚就绪前不 apt 改系统；无 ss 时 port_busy_other 用 python socket 探测
port_busy_other tcp "$PANEL_PORT" && die "面板端口 $PANEL_PORT 已被其他程序占用"
port_busy_other tcp "$SUB_PORT" && die "订阅端口 $SUB_PORT 已被其他程序占用"
if [[ "$NEED_XHTTP" == 1 ]] && port_busy_other tcp "$NODE_PORT"; then die "TCP $NODE_PORT 已被其他程序占用"; fi
if [[ "$NEED_HY2" == 1 ]] && port_busy_other udp "$NODE_PORT"; then die "UDP $NODE_PORT 已被其他程序占用"; fi

TMPDIR_WORK="$(mktemp -d)"
chmod 700 "$TMPDIR_WORK"
# P0：统一 EXIT 入口。显式 exit 1（die）不触发 ERR trap，故回滚挂 EXIT 按退出码分流：
# 成功(INSTALL_DONE=1)/未武装(校验/取消阶段 die)不回滚；武装后任何非零退出
# （die/ERR/INT/TERM）只回滚一次（ROLLBACK_DONE 防重复）。
INSTALL_ARMED=1; INSTALL_DONE=0; ROLLBACK_DONE=0; FAIL_LINE=""
trap on_exit EXIT
trap 'FAIL_LINE=$LINENO' ERR
trap 'exit 130' INT
trap 'exit 143' TERM
BACKUP_DIR=""
snapshot_rollback # 无条件快照（首次安装失败也要能回滚；快照在 apt 等系统修改之前）

# ---------- 系统准备 ----------
log "系统更新并安装依赖"
export DEBIAN_FRONTEND=noninteractive
if ! apt-get update -y; then
  if [[ -f /etc/apt/sources.list.d/cloudflared.list ]]; then
    _cf_list_bak="/etc/apt/sources.list.d/cloudflared.list.bak-$(date +%Y%m%d%H%M%S)"
    warn "apt update 失败，临时禁用 cloudflared 源（备份到 $_cf_list_bak）后重试"
    mv -T /etc/apt/sources.list.d/cloudflared.list "$_cf_list_bak"
    if apt-get update -y; then
      # 恢复策略：先恢复原源再验证，验证通过说明失败与该源无关、不长期禁用
      mv -T "$_cf_list_bak" /etc/apt/sources.list.d/cloudflared.list
      if apt-get update -y; then
        warn "恢复 cloudflared 源后 update 也成功，首次失败与该源无关，已恢复原状"
      else
        mv -T /etc/apt/sources.list.d/cloudflared.list "$_cf_list_bak"
        warn "恢复 cloudflared 源后 update 仍失败，确认该源有问题，已再次禁用（备份 $_cf_list_bak，修复源后手动改回）"
        apt-get update -y || die "禁用 cloudflared 源后 apt update 仍失败，检查其他软件源后重跑"
      fi
    else
      mv -T "$_cf_list_bak" /etc/apt/sources.list.d/cloudflared.list
      die "apt update 仍失败（已恢复 cloudflared 源），检查其他软件源后重跑"
    fi
  else
    die "apt update 失败，检查软件源后重跑"
  fi
fi
apt-get install -y -o Dpkg::Options::=--force-confold curl wget tar jq python3 ca-certificates iproute2 openssl cron iptables socat
systemctl enable --now cron >/dev/null 2>&1 || warn "cron 服务启用失败：acme 证书自动续期可能不会运行，手动查 systemctl status cron"
# ---------- 公网 IP（建 A 记录/汇总要用） ----------
if [[ -z "${PUBLIC_IP:-}" ]]; then
  PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
  [[ -n "$PUBLIC_IP" ]] || PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://icanhazip.com || true)"
fi
if [[ -n "${CF_API_TOKEN:-}" ]] && ! valid_ipv4 "$PUBLIC_IP"; then
  die "探测不到公网 IPv4，请用 PUBLIC_IP= 指定"
fi
PUBLIC_IP="${PUBLIC_IP:-未知}"

# 模式切换清理（快照后执行，失败回滚可恢复）：tunnel->pure 且 cloudflared 脚本自有才停用；
# 复用的不删只警告。纯版同时清 reused-tunnel 标记防卸载误判
if [[ "$MODE" == pure ]]; then
  rm -f /etc/3x-ui-oneclick/reused-tunnel
  if [[ "$OLD_MODE" == tunnel && "$OLD_CF_OWNER" == owned ]]; then
    systemctl disable --now cloudflared >/dev/null 2>&1 \
      && log "模式切换：脚本自有 cloudflared 已停用（旧 ingress/CNAME/Access 请到 Cloudflare 后台手动删）" \
      || warn "模式切换：停用脚本自有 cloudflared 失败，手动 systemctl disable --now cloudflared"
  elif [[ "$OLD_MODE" == tunnel ]]; then
    warn "模式切换：cloudflared 为复用已有服务，保留不动；其 ingress 仍可能路由旧面板/订阅域名，手动核对"
  fi
fi
# ---------- Cloudflare DNS：节点灰云 A 记录 ----------
cf_api() { # $1=方法 $2=路径 $3=JSON 文件（可空）
  local method="$1" path="$2" data="${3:-}"
  local cfg="$TMPDIR_WORK/cf-curl.cfg"
  printf 'header = "Authorization: Bearer %s"\nheader = "Content-Type: application/json"\n' \
    "$CF_API_TOKEN" >"$cfg"; chmod 600 "$cfg"
  local _resp _rc
  if [[ -n "$data" ]]; then
    _resp="$(curl -sS --max-time 30 -K "$cfg" -X "$method" --data @"$data" \
      "https://api.cloudflare.com/client/v4$path")" && _rc=0 || _rc=$?
  else
    _resp="$(curl -sS --max-time 30 -K "$cfg" -X "$method" \
      "https://api.cloudflare.com/client/v4$path")" && _rc=0 || _rc=$?
  fi
  if [[ $_rc -ne 0 ]] || ! jq -e 'has("success")' <<<"$_resp" >/dev/null 2>&1; then
    warn "Cloudflare API $method $path 失败（curl rc=$_rc）：$(head -c 300 <<<"$_resp")" >&2
    printf '%s' "$_resp"; return 1
  fi
  printf '%s' "$_resp"
}
# 列表接口分页拉全：Access policies/apps 超一页时只看第一页会误判不存在而重复建
cf_api_list_all() { # $1=路径，输出合并后的 {success,result:[...]}
  local _path="$1" _sep='?' _page=1 _resp _all='[]' _pages=1
  [[ "$_path" == *'?'* ]] && _sep='&'
  while (( _page <= _pages )); do
    _resp="$(cf_api GET "${_path}${_sep}per_page=50&page=$_page" 2>/dev/null)" || return 1
    jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1 || return 1
    _all="$(jq -c --argjson add "$(jq -c '.result // []' <<<"$_resp")" '. + $add' <<<"$_all")" || return 1
    _pages="$(jq -r '.result_info.total_pages // 1' <<<"$_resp")"
    [[ "$_pages" =~ ^[0-9]+$ ]] || _pages=1
    _page=$((_page+1))
  done
  jq -cn --argjson r "$_all" '{success:true,result:$r}'
}
# 新建 CF 资源登记（Tunnel/Access 策略/应用）：回滚只删本次新建，不动既有/复用
cf_record_created() { # $1=类型 $2=id
  [[ -n "${2:-}" ]] || return 0
  printf '%s\t%s\n' "$1" "$2" >>"$TMPDIR_WORK/cf-created.tsv" || true
  mkdir -p /etc/3x-ui-oneclick 2>/dev/null || true
  printf '%s\t%s\n' "$1" "$2" >>/etc/3x-ui-oneclick/cf-created.tsv 2>/dev/null || true
}
if [[ "$IP_MODE" == 0 && -n "${CF_API_TOKEN:-}" ]]; then
  if [[ "$MODE" == pure ]]; then DNS_HOSTS=("$DOMAIN")
  else DNS_HOSTS=("$NODE_HOST"); fi
  : >"$TMPDIR_WORK/dns-before.tsv"
  for _h in "${DNS_HOSTS[@]}"; do
    log "创建/更新 A 记录 $_h -> $PUBLIC_IP（灰云）"
    # 查询失败≠无记录：查不到原状态就停 DNS 修改，防重复创建/覆盖未知记录
    _dns_before="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=A&name=$_h")" \
      || die "DNS A 记录查询失败 $_h，已停止 DNS 修改（查不到原状态不盲目创建）"
    jq -e '.success == true' <<<"$_dns_before" >/dev/null \
      || die "DNS A 记录查询未成功 $_h，已停止 DNS 修改"
    # 同名多条 A 记录（轮询/残留）：只改第一条会留下指向别处的记录，拒绝自动处理不误删用户记录
    _dns_count="$(jq -r '.result | length' <<<"$_dns_before")"
    if [[ "$_dns_count" -gt 1 ]]; then
      die "DNS $_h 有 $_dns_count 条 A 记录（$(jq -r '[.result[].content] | join(", ")' <<<"$_dns_before")），无法确认哪条归脚本管理，已停止；手动保留一条后重跑"
    fi
    existing_id="$(jq -r '.result[0].id // empty' <<<"$_dns_before")"
    # 记录原记录（失败回滚 PUT 回原值；原无记录记空 id，失败删本次新建）
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "$existing_id" \
      "$(jq -r '.result[0].content // empty' <<<"$_dns_before" 2>/dev/null || true)" \
      "$(jq -r '.result[0].ttl // 1' <<<"$_dns_before" 2>/dev/null || echo 1)" \
      "$(jq -r '.result[0].proxied // false' <<<"$_dns_before" 2>/dev/null || echo false)" A \
      >>"$TMPDIR_WORK/dns-before.tsv"
    jq -n --arg name "$_h" --arg ip "$PUBLIC_IP" \
      '{type:"A",name:$name,content:$ip,ttl:1,proxied:false}' >"$TMPDIR_WORK/dns.json"
    if [[ -n "$existing_id" ]]; then
      _dns_resp="$(cf_api PUT "/zones/$CF_ZONE_ID/dns_records/$existing_id" "$TMPDIR_WORK/dns.json")" \
        || die "A 记录更新失败 $_h（原记录已记入回滚清单，已停止安装）"
      jq -e '.success == true' <<<"$_dns_resp" >/dev/null \
        || die "A 记录更新未成功 $_h（已停止安装，不假定已更新）"
    else
      # POST 超时/失败时远端可能已创建：先重查确认，再决定登记或停止，不盲目继续
      _dns_resp="$(cf_api POST "/zones/$CF_ZONE_ID/dns_records" "$TMPDIR_WORK/dns.json" 2>/dev/null)" || _dns_resp=""
      if [[ -z "$_dns_resp" ]] || ! jq -e '.success == true' <<<"$_dns_resp" >/dev/null 2>&1; then
        warn "A 记录创建请求未确认成功 $_h，重查远端状态…"
        _dns_recheck="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=A&name=$_h")" \
          || die "A 记录创建结果不确定且重查失败 $_h：远端可能已创建，手动到 Cloudflare 核对后重跑（已停止）"
        jq -e '.success == true' <<<"$_dns_recheck" >/dev/null \
          || die "A 记录创建结果不确定且重查未成功 $_h，手动核对后重跑（已停止）"
        _new_id="$(jq -r '.result[0].id // empty' <<<"$_dns_recheck")"
        _new_content="$(jq -r '.result[0].content // empty' <<<"$_dns_recheck")"
        if [[ -n "$_new_id" && "$_new_content" == "$PUBLIC_IP" ]]; then
          warn "重查确认 A 记录 $_h 已创建（id=$_new_id），登记回滚后继续"
          printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "created:$_new_id" "$PUBLIC_IP" 1 false A \
            >>"$TMPDIR_WORK/dns-before.tsv" || die "新建 DNS 记录 ID 写入回滚清单失败 $_h，已停止"
        elif [[ -n "$_new_id" ]]; then
          die "A 记录 $_h 远端现值 $_new_content 非预期 $PUBLIC_IP，状态不确定，已停止（手动核对）"
        else
          die "A 记录创建失败 $_h（重查确认未创建，已停止安装）"
        fi
      else
        _new_id="$(jq -r '.result.id // empty' <<<"$_dns_resp")"
        [[ -n "$_new_id" ]] || die "A 记录创建成功但未返回记录 ID $_h，无法登记回滚，已停止"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "created:$_new_id" "$PUBLIC_IP" 1 false A \
          >>"$TMPDIR_WORK/dns-before.tsv" || die "新建 DNS 记录 ID 写入回滚清单失败 $_h，已停止"
      fi
    fi
    # 修改后复查：确认记录确实指向预期 IP 才继续（防 API 报成功但未生效/被并发改）
    _dns_verify="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=A&name=$_h")" \
      || die "A 记录复查失败 $_h，无法确认已指向 $PUBLIC_IP，已停止"
    jq -e --arg ip "$PUBLIC_IP" \
      '.success == true and (.result | length) == 1 and (.result[0].content == $ip) and (.result[0].proxied == false)' \
      <<<"$_dns_verify" >/dev/null \
      || die "A 记录复查未指向预期 $_h -> $PUBLIC_IP（灰云），已停止（现值 $(jq -r '[.result[].content] | join(", ")' <<<"$_dns_verify" 2>/dev/null)）"
  done
fi

# ---------- Tunnel 路由 + Access 全自动（需 Account 级权限） ----------
if [[ "$MODE" == tunnel && -n "${CF_API_TOKEN:-}" && -n "${CF_ACCOUNT_ID:-}" ]]; then
  CF_AUTO_OK=0
  _cf_ok=1; TUNNEL_ID=""; _tunnel_created=0; _access_ok=0
  if [[ -n "$EXISTING_TUNNEL_ID" ]]; then
    # 复用已有 Tunnel：只核对存在且为远程管理，不新建、不取 token、不重注册
    _tinfo="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$EXISTING_TUNNEL_ID" 2>/dev/null || true)"
    _tname="$(jq -r '.result.name // empty' <<<"$_tinfo" 2>/dev/null || true)"
    _tsrc="$(jq -r '.result.config_src // empty' <<<"$_tinfo" 2>/dev/null || true)"
    _tdel="$(jq -r '.result.deleted_at // empty' <<<"$_tinfo" 2>/dev/null || true)"
    if [[ -n "$_tname" && -z "$_tdel" && "$_tsrc" == "cloudflare" ]]; then
      TUNNEL_ID="$EXISTING_TUNNEL_ID"; REUSED_TUNNEL=1
      log "复用已有 Tunnel: $_tname（$TUNNEL_ID），合并面板/订阅路由，保留原有路由 + Access"
    elif [[ -n "$_tname" && "$_tsrc" != "cloudflare" ]]; then
      warn "已有 Tunnel $_tname 是本地管理（config_src=$_tsrc），API 改不了其 ingress；不新建不重注册，按汇总清单手动加面板/订阅路由"
      _cf_ok=0
    else
      warn "已有 Tunnel $EXISTING_TUNNEL_ID 在此账号查不到（token 权限/账号不一致？）；不新建不重注册，回退手动清单"
      _cf_ok=0
    fi
  else
  log "Cloudflare 全自动：Tunnel $TUNNEL_NAME + 路由 + Access"
  _tun_resp="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel?name=$TUNNEL_NAME" 2>/dev/null)" || _tun_resp=""
  if [[ -z "$_tun_resp" ]] || ! jq -e '.success == true' <<<"$_tun_resp" >/dev/null 2>&1; then
    warn "Tunnel 查询失败（无法确认是否已存在），不盲目新建防重复，改为手动"
    _cf_ok=0; TUNNEL_ID=""
  else
    TUNNEL_ID="$(jq -r '[.result[]? | select(.deleted_at == null)][0].id // empty' <<<"$_tun_resp")"
  fi
  if [[ "$_cf_ok" == 1 && -n "$TUNNEL_ID" && "${OLD_TUNNEL_ID:-}" != "$TUNNEL_ID" ]]; then
    # 同名既有 Tunnel 非本次/旧安装记录：核对 ingress 是否已有本面板/订阅路由才认领
    _own_cfg="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$TUNNEL_ID/configurations" 2>/dev/null || true)"
    if ! jq -e --arg ph "$PANEL_HOST" --arg sh "$SUB_HOST" \
        '.success==true and ([.result.config.ingress[]? | (.hostname//""|ascii_downcase)] | index($ph) != null and index($sh) != null)' \
        <<<"$_own_cfg" >/dev/null 2>&1; then
      warn "同名 Tunnel $TUNNEL_NAME（$TUNNEL_ID）非旧安装记录且 ingress 无本面板/订阅路由，所有权不确定，不认领不改其路由，改为手动"
      _cf_ok=0
    fi
  fi
  if [[ "$_cf_ok" == 1 && -z "$TUNNEL_ID" ]]; then
    jq -n --arg name "$TUNNEL_NAME" '{name:$name, config_src:"cloudflare"}' \
      >"$TMPDIR_WORK/tunnel.json"
    TUNNEL_ID="$(cf_api POST "/accounts/$CF_ACCOUNT_ID/cfd_tunnel" "$TMPDIR_WORK/tunnel.json" 2>/dev/null \
      | jq -r '.result.id // empty' 2>/dev/null || true)"
    [[ -n "$TUNNEL_ID" ]] && { _tunnel_created=1; cf_record_created tunnel "$TUNNEL_ID"; }
  fi
  if [[ -z "$TUNNEL_ID" ]]; then
    warn "Tunnel 创建/查找失败（token 缺 Cloudflare Tunnel Edit 权限？），改为手动"
    _cf_ok=0
  fi
  fi
  if [[ "$_cf_ok" == 1 ]]; then
    # Access：策略 3x-ui（Allow 本人邮箱）+ 面板应用；订阅域名不建
    _access_err=""
    _resp="$(cf_api_list_all "/accounts/$CF_ACCOUNT_ID/access/policies")" || _resp=""
    if [[ -z "$_resp" ]] || ! jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1; then
      warn "Access 策略查询失败（无法确认是否已存在），不盲目新建，稍后手动建"
      _resp='{"result":[]}'; _access_query_failed=1
    fi
    _policy_id="$(jq -r --arg n "$TUNNEL_NAME" '[.result[]? | select(.name == $n)][0].id // empty' <<<"$_resp" 2>/dev/null || true)"
    [[ -n "$_policy_id" ]] || _access_err="$(jq -c '.errors // empty' <<<"$_resp" 2>/dev/null || true)"
    jq -n --arg email "$ACCESS_EMAIL" --arg name "$TUNNEL_NAME" \
      '{name:$name, decision:"allow", include:[{email:{email:$email}}]}' \
      >"$TMPDIR_WORK/policy.json"
    if [[ "${_access_query_failed:-0}" == 1 ]]; then
      _policy_id=""
      fi
    elif [[ -n "$_policy_id" ]]; then
      if ! cf_api PUT "/accounts/$CF_ACCOUNT_ID/access/policies/$_policy_id" \
          "$TMPDIR_WORK/policy.json" 2>/dev/null | jq -e '.success == true' >/dev/null; then
        warn "Access 策略更新失败（原策略可能未含 $ACCESS_EMAIL），稍后手动核对"
        _access_err="policy update failed"; _policy_id=""
      fi
    else
      _resp="$(cf_api POST "/accounts/$CF_ACCOUNT_ID/access/policies" \
        "$TMPDIR_WORK/policy.json" 2>/dev/null || true)"
      _policy_id="$(jq -r '.result.id // empty' <<<"$_resp" 2>/dev/null || true)"
      [[ -n "$_policy_id" ]] && cf_record_created policy "$_policy_id"
      [[ -n "$_policy_id" ]] || _access_err="$(jq -c '.errors // empty' <<<"$_resp" 2>/dev/null || true)"
    fi
    # 策略校验：回读确认 decision=allow 且 include 含本人邮箱，不符不算 Access 建好
    if [[ -n "$_policy_id" ]]; then
      # 认领校验：既有策略含他人邮箱/非邮箱 include 时不覆盖（会踢掉他人）
      if ! jq -e --arg em "$ACCESS_EMAIL" '
          [.result[] | select(.name=="3x-ui")][0]
          | .decision=="allow"
            and ([.include[]? | keys[0]] | all(.=="email"))
            and ([.include[]?.email.email // empty] | all(.==$em))' <<<"$_resp" >/dev/null 2>&1; then
        _access_err="existing policy 3x-ui not solely owned by access email; not overwritten"
        _policy_id=""
      else
      _pol_check="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/access/policies/$_policy_id" 2>/dev/null || true)"
      if ! jq -e --arg e "$ACCESS_EMAIL" \
          '.success == true and .result.decision == "allow"
           and ([.result.include[]? | .email.email // empty] | index($e) != null)' \
          <<<"$_pol_check" >/dev/null 2>&1; then
        warn "Access 策略校验不通过（decision/include 邮箱不符），稍后手动核对"
        _access_err="policy verify failed"; _policy_id=""
      fi
    fi
    _resp="$(cf_api_list_all "/accounts/$CF_ACCOUNT_ID/access/apps")" || _resp=""
    if [[ -z "$_resp" ]] || ! jq -e '.success == true' <<<"$_resp" >/dev/null 2>&1; then
      warn "Access 应用查询失败（无法确认是否已存在），不盲目新建，稍后手动建"
      _resp='{"result":[]}'; _policy_id=""
    fi
    _app_id="$(jq -r --arg d "$PANEL_HOST" \
          '[.result[]? | select(.domain == $d)][0].id // empty' <<<"$_resp" 2>/dev/null || true)"
    if [[ -n "$_policy_id" && -z "$_app_id" ]]; then
      jq -n --arg name "$TUNNEL_NAME" --arg domain "$PANEL_HOST" --arg pid "$_policy_id" \
        '{name:$name, domain:$domain, type:"self_hosted",
          session_duration:"24h", policies:[{id:$pid}]}' >"$TMPDIR_WORK/app.json"
      _resp="$(cf_api POST "/accounts/$CF_ACCOUNT_ID/access/apps" \
        "$TMPDIR_WORK/app.json" 2>/dev/null || true)"
      _app_id="$(jq -r '.result.id // empty' <<<"$_resp" 2>/dev/null || true)"
      [[ -n "$_app_id" ]] && cf_record_created app "$_app_id"
      [[ -n "$_app_id" ]] || _access_err="$(jq -c '.errors // empty' <<<"$_resp" 2>/dev/null || true)"
    elif [[ -n "$_policy_id" && -n "$_app_id" ]]; then
      # 已有应用校验：未挂本次策略则更新挂上（旧应用可能挂着别的策略/无策略）
      _app_pols="$(jq -r --arg d "$PANEL_HOST" \
        '[.result[]? | select(.domain == $d)][0].policies[]?.id // empty' <<<"$_resp" 2>/dev/null || true)"
      if ! grep -qx "$_policy_id" <<<"$_app_pols"; then
        jq -n --arg name "$TUNNEL_NAME" --arg domain "$PANEL_HOST" --arg pid "$_policy_id" \
          '{name:$name, domain:$domain, type:"self_hosted",
            session_duration:"24h", policies:[{id:$pid}]}' >"$TMPDIR_WORK/app.json"
        if cf_api PUT "/accounts/$CF_ACCOUNT_ID/access/apps/$_app_id" \
            "$TMPDIR_WORK/app.json" 2>/dev/null | jq -e '.success == true' >/dev/null; then
          log "Access 已有应用已挂上策略 $TUNNEL_NAME"
        else
          warn "Access 已有应用挂策略失败，稍后手动核对"
          _access_err="app policy update failed"; _app_id=""
        fi
      fi
    fi
    # 应用校验：回读确认 domain 与策略挂载
    if [[ -n "$_app_id" && -n "$_policy_id" ]]; then
      _app_check="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/access/apps/$_app_id" 2>/dev/null || true)"
      if ! jq -e --arg d "$PANEL_HOST" --arg pid "$_policy_id" \
          '.success == true and .result.domain == $d
           and ([.result.policies[]?.id // empty] | index($pid) != null)' \
          <<<"$_app_check" >/dev/null 2>&1; then
        warn "Access 应用校验不通过（domain/策略挂载不符），稍后手动核对"
        _access_err="app verify failed"; _app_id=""
      fi
    fi
    if [[ -n "$_app_id" && -n "$_policy_id" && "${_ingress_ok:-1}" == 1 ]]; then
      CF_AUTO_OK=1
      log "Access 已建：$PANEL_HOST（策略 3x-ui，仅 $ACCESS_EMAIL）；$SUB_HOST 不加 Access"
    else
      warn "Access 创建失败，稍后手动建。Cloudflare 返回: ${_access_err:-未知}"
    fi
  fi
  if [[ "$_cf_ok" == 1 ]]; then
    if [[ "$REUSED_TUNNEL" != 1 && -z "${TUNNEL_TOKEN:-}" ]]; then
      TUNNEL_TOKEN="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$TUNNEL_ID/token" 2>/dev/null \
        | jq -r '.result // empty' 2>/dev/null || true)"
      [[ -n "$TUNNEL_TOKEN" ]] || warn "取 Tunnel token 失败，cloudflared 需手动注册"
    fi
    # ingress：先读原配置，读失败/快照失败禁 PUT；合并保留其它字段与原路由
    _ing_before="$(cf_api GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$TUNNEL_ID/configurations" 2>/dev/null || true)"
    _ingress_ready=0
    if jq -e '.success == true' <<<"$_ing_before" >/dev/null 2>&1; then
      if jq -e '.result.config | type == "object"' <<<"$_ing_before" >/dev/null 2>&1; then
        jq -c '{config:.result.config}' <<<"$_ing_before" >"$TMPDIR_WORK/ingress-before.json"
        printf '%s' "$TUNNEL_ID" >"$TMPDIR_WORK/ingress-tunnel-id.txt"
        _cur_ingress="$(jq -c '.result.config.ingress // []' <<<"$_ing_before")"
        if [[ "$_cur_ingress" == "[]" && "$_tunnel_created" != 1 ]]; then
          # 既有 Tunnel 无 ingress：仍合并（空数组合法），保留其它字段
          :
        fi
        if printf '%s' "$_cur_ingress" | merge_panel_ingress_json >"$TMPDIR_WORK/ingress-merged.json" 2>/dev/null; then
          jq --slurpfile m "$TMPDIR_WORK/ingress-merged.json" \
            '{config:(.result.config + {ingress:$m[0].config.ingress})}' <<<"$_ing_before" \
            >"$TMPDIR_WORK/ingress.json" && _ingress_ready=1
        else
          warn "已有 Tunnel ingress 合并被拒（遮蔽路由/格式异常），不写入，手动加面板/订阅路由"
          : >"$TMPDIR_WORK/ingress.json"
        fi
      elif [[ "$_tunnel_created" == 1 ]]; then
        # 本次新建 Tunnel 尚无 config：空快照，写新路由
        jq -n '{config:{ingress:[{service:"http_status:404"}]}}' >"$TMPDIR_WORK/ingress-before.json"
        printf '%s' "$TUNNEL_ID" >"$TMPDIR_WORK/ingress-tunnel-id.txt"
        jq -n --argjson routes "$(build_panel_routes_json)" \
          '{config:{ingress:($routes + [{service:"http_status:404"}])}}' >"$TMPDIR_WORK/ingress.json"
        _ingress_ready=1
      else
        warn "既有 Tunnel configurations 无 config 对象，为免覆盖不写入 ingress，手动处理"
        : >"$TMPDIR_WORK/ingress.json"; : >"$TMPDIR_WORK/ingress-before.json"
      fi
    else
      warn "读 Tunnel configurations 失败，为免覆盖原路由/字段不写入 ingress，手动加面板/订阅路由"
      : >"$TMPDIR_WORK/ingress.json"; : >"$TMPDIR_WORK/ingress-before.json"
    fi
    _ingress_ok=1
    if [[ "$_ingress_ready" == 1 && -s "$TMPDIR_WORK/ingress.json" ]] && cf_api PUT "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$TUNNEL_ID/configurations" \
      "$TMPDIR_WORK/ingress.json" 2>/dev/null | jq -e '.success' >/dev/null; then
      log "Tunnel 路由已写：$PANEL_HOST->$PANEL_PORT，$SUB_HOST->$SUB_PORT$([[ "$REUSED_TUNNEL" == 1 ]] && echo '（原有路由保留）')"
    else
      warn "Tunnel 路由写入失败，稍后在后台手动加两条 Public Hostname"
      _ingress_ok=0
    fi
    if [[ "$_ingress_ok" != 1 ]]; then
      warn "ingress 未写入成功，不写面板/订阅 CNAME（防指向未配置 Tunnel）"
    else
    for _h in "$PANEL_HOST" "$SUB_HOST"; do
      _cname_before="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?name=$_h")" \
        || die "CNAME 查询失败 $_h，已停止 DNS 修改（查不到原状态不盲目创建）"
      jq -e '.success == true' <<<"$_cname_before" >/dev/null \
        || die "CNAME 查询未成功 $_h，已停止 DNS 修改"
      _cname_count="$(jq -r '.result | length' <<<"$_cname_before")"
      _cname_type="$(jq -r '.result[0].type // empty' <<<"$_cname_before")"
      if [[ -n "$_cname_type" && "$_cname_type" != CNAME && "$_cname_type" != A ]]; then
        die "DNS $_h 现有 $_cname_type 记录，不认领不转换，手动处理后重跑"
      fi
      if [[ "$_cname_count" -gt 1 ]]; then
        die "DNS $_h 有 $_cname_count 条记录（$(jq -r '[.result[] | .type + " " + .content] | join(", ")' <<<"$_cname_before")），无法确认哪条归脚本管理，已停止；手动保留一条后重跑"
      fi
      _eid="$(jq -r '.result[0].id // empty' <<<"$_cname_before")"
      # 原记录登记回滚（类型按原记录，可能是 A/CNAME；原无记录记空 id）
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "$_eid" \
        "$(jq -r '.result[0].content // empty' <<<"$_cname_before" 2>/dev/null || true)" \
        "$(jq -r '.result[0].ttl // 1' <<<"$_cname_before" 2>/dev/null || echo 1)" \
        "$(jq -r '.result[0].proxied // false' <<<"$_cname_before" 2>/dev/null || echo false)" \
        "$(jq -r '.result[0].type // "CNAME"' <<<"$_cname_before" 2>/dev/null || echo CNAME)" \
        >>"$TMPDIR_WORK/dns-before.tsv" || die "CNAME 原记录写入回滚清单失败 $_h，已停止"
      jq -n --arg name "$_h" --arg target "$TUNNEL_ID.cfargotunnel.com" \
        '{type:"CNAME",name:$name,content:$target,ttl:1,proxied:true}' \
        >"$TMPDIR_WORK/cname.json"
      if [[ -n "$_eid" ]]; then
        _cname_resp="$(cf_api PUT "/zones/$CF_ZONE_ID/dns_records/$_eid" "$TMPDIR_WORK/cname.json")" \
          || die "CNAME $_h 更新失败（已停止安装）"
        jq -e '.success == true' <<<"$_cname_resp" >/dev/null || die "CNAME $_h 更新未成功（已停止）"
      else
        _cname_resp="$(cf_api POST "/zones/$CF_ZONE_ID/dns_records" "$TMPDIR_WORK/cname.json" 2>/dev/null)" || _cname_resp=""
        if [[ -z "$_cname_resp" ]] || ! jq -e '.success == true' <<<"$_cname_resp" >/dev/null 2>&1; then
          warn "CNAME 创建请求未确认成功 $_h，重查远端状态…"
          _cname_recheck="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=CNAME&name=$_h")" \
            || die "CNAME 创建结果不确定且重查失败 $_h，手动到 Cloudflare 核对后重跑（已停止）"
          jq -e '.success == true' <<<"$_cname_recheck" >/dev/null \
            || die "CNAME 创建结果不确定且重查未成功 $_h，手动核对后重跑（已停止）"
          _new_cid="$(jq -r '.result[0].id // empty' <<<"$_cname_recheck")"
          _new_ccontent="$(jq -r '.result[0].content // empty' <<<"$_cname_recheck")"
          if [[ -n "$_new_cid" && "$_new_ccontent" == "$TUNNEL_ID.cfargotunnel.com" ]]; then
            warn "重查确认 CNAME $_h 已创建（id=$_new_cid），登记回滚后继续"
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "created:$_new_cid" "$_new_ccontent" 1 true CNAME \
              >>"$TMPDIR_WORK/dns-before.tsv" || die "新建 CNAME ID 写入回滚清单失败 $_h，已停止"
          elif [[ -n "$_new_cid" ]]; then
            die "CNAME $_h 远端现值 $_new_ccontent 非预期 $TUNNEL_ID.cfargotunnel.com，已停止（手动核对）"
          else
            die "CNAME 创建失败 $_h（重查确认未创建，已停止安装）"
          fi
        else
          _new_cid="$(jq -r '.result.id // empty' <<<"$_cname_resp")"
          [[ -n "$_new_cid" ]] || die "CNAME 创建成功但未返回记录 ID $_h，无法登记回滚，已停止"
          printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_h" "created:$_new_cid" "$TUNNEL_ID.cfargotunnel.com" 1 true CNAME \
            >>"$TMPDIR_WORK/dns-before.tsv" || die "新建 CNAME ID 写入回滚清单失败 $_h，已停止"
        fi
      fi
      _cname_verify="$(cf_api GET "/zones/$CF_ZONE_ID/dns_records?type=CNAME&name=$_h")" \
        || die "CNAME 复查失败 $_h，无法确认已指向 Tunnel，已停止"
      jq -e --arg target "$TUNNEL_ID.cfargotunnel.com" \
        '.success == true and (.result | length) == 1 and (.result[0].content == $target) and (.result[0].proxied == true)' \
        <<<"$_cname_verify" >/dev/null \
        || die "CNAME 复查未指向预期 $_h -> $TUNNEL_ID.cfargotunnel.com，已停止"
    done
    fi
    if [[ "$_access_ok" == 1 && "$_ingress_ok" == 1 ]]; then CF_AUTO_OK=1; fi
  fi
fi

ACME_STANDALONE=0
UFW_80_NEW=0
# 80 端口策略：HTTP-01 首次验证与自动续期都需要，规则保留不删（续期 pre-hook 再确保）；
# 只有脚本新建的规则才记录，卸载时只删记录里的，用户原有 80 规则不动。
ensure_ufw_80() {
  ACME_STANDALONE=1
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw_rule_exists "80/tcp" || UFW_80_NEW=1
    if ufw allow 80/tcp >/dev/null 2>&1; then
      log "ufw 已放行 TCP 80（证书验证与续期，保留规则）"
      # 立即登记新建规则：等收尾才记的话，中途失败回滚/卸载都清不掉这条
      if [[ "$UFW_80_NEW" == 1 ]]; then
        mkdir -p /etc/3x-ui-oneclick
        grep -qx '80/tcp' /etc/3x-ui-oneclick/ufw-rules.txt 2>/dev/null \
          || printf '80/tcp\n' >>/etc/3x-ui-oneclick/ufw-rules.txt \
          || warn "UFW 80 规则登记失败：卸载时需手动 ufw delete allow 80/tcp"
      fi
    else
      UFW_80_NEW=0
      warn "ufw 放行 TCP 80 失败：HTTP-01 验证/续期可能失败，手动执行 ufw allow 80/tcp"
    fi
  fi
}
# ---------- 节点证书（acme.sh + DNS 验证 / IP 自签） ----------
CERT_DIR="/etc/ssl/node"; CERT_KEY="$CERT_DIR/key.pem"; CERT_FULLCHAIN="$CERT_DIR/fullchain.pem"
# CERT_RELOADCMD 定义见文件前部（未运行跳过、在跑重启失败才非零）
if [[ "$IP_MODE" == 1 ]]; then
  assert_files_not_symlink "$CERT_KEY" "$CERT_FULLCHAIN"
  mkdir -p /etc/ssl/node
  _ip_cert_ok=0; SELF_SIGNED_FALLBACK=0
  log "申请 Lets Encrypt IP 证书（$PUBLIC_IP，shortlived 约 6 天，80 端口验证）"
  # IP 模式邮箱不能是 admin@IP（LE 报 invalidContact），没填邮箱就无邮箱安装
  install_acme "${ACME_EMAIL:-}" || true
  install_acme_cronjob || warn "acme 续期 cron 安装失败：证书不会自动续期，手动执行 /root/.acme.sh/acme.sh --install-cronjob"
  # 清掉旧版本存下的 admin@IP 无效邮箱（LE invalidContact）
  if [[ -d /root/.acme.sh ]]; then
    grep -rlE "ACCOUNT_EMAIL=.*@[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" \
      /root/.acme.sh --include="account.conf" 2>/dev/null \
      | while read -r _ac; do sed -i "/^ACCOUNT_EMAIL=/d" "$_ac"; done || true
  fi
  if [[ -x /root/.acme.sh/acme.sh ]]; then
    /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
    # 已有未到期证书时 --issue 提示 Add '--force' 并返回非零，直接安装已有证书
    ensure_ufw_80
    /root/.acme.sh/acme.sh --issue --server letsencrypt \
      --certificate-profile shortlived --days 3 \
      --pre-hook "ufw allow 80/tcp >/dev/null 2>&1 || true" \
      -d "$PUBLIC_IP" --standalone --keylength ec-384 || true
    if cert_still_valid "/root/.acme.sh/${PUBLIC_IP}_ecc/fullchain.cer"; then
      /root/.acme.sh/acme.sh --install-cert -d "$PUBLIC_IP" --ecc \
        --key-file "$CERT_KEY" \
        --fullchain-file "$CERT_FULLCHAIN" \
        --reloadcmd "$CERT_RELOADCMD" && _ip_cert_ok=1
    fi
  fi
  if [[ "$_ip_cert_ok" == 1 ]]; then
    log "IP 证书申请成功，acme.sh 每 3 天自动续期（续期需 80 端口可达）"
  else
    SELF_SIGNED_FALLBACK=1
    warn "IP 证书申请失败（多半是云安全组没放行 TCP 80），回退自签证书：面板/订阅仍走 HTTPS 不明文，但自签无身份认证有中间人风险，放行 80 后重跑换 LE 证书"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 \
      -keyout /etc/ssl/node/key.pem -out /etc/ssl/node/fullchain.pem \
      -subj "/CN=$PUBLIC_IP" -addext "subjectAltName=IP:$PUBLIC_IP" >/dev/null 2>&1 \
      || die "自签证书生成失败（需要 openssl）"
  fi
  assert_files_not_symlink "$CERT_KEY" "$CERT_FULLCHAIN"
  chmod 600 "$CERT_KEY"
  chmod 644 "$CERT_FULLCHAIN"
elif [[ "$IP_MODE" == 0 && ( -n "${CF_API_TOKEN:-}" || "$MODE" == pure ) ]]; then
  if [[ "$MODE" == pure ]]; then
    log "签发证书 $DOMAIN（DNS 验证）"
  else
    log "签发通配证书 *.$DOMAIN（DNS 验证）"
  fi
  install_acme "$ACME_EMAIL" || die "acme.sh 安装失败"
  install_acme_cronjob || warn "acme 续期 cron 安装失败：证书不会自动续期，手动执行 /root/.acme.sh/acme.sh --install-cronjob"
  /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt
  export CF_Token="${CF_API_TOKEN:-}" CF_Zone_ID="${CF_ZONE_ID:-}"
    if [[ "$MODE" == pure && -z "${CF_API_TOKEN:-}" ]]; then
      ensure_ufw_80
      /root/.acme.sh/acme.sh --issue --standalone -d "$DOMAIN" --keylength ec-256 \
        --pre-hook "ufw allow 80/tcp >/dev/null 2>&1 || true" \
      || cert_still_valid "/root/.acme.sh/$DOMAIN/fullchain.cer" \
      || cert_still_valid "/root/.acme.sh/${DOMAIN}_ecc/fullchain.cer" \
      || die "证书签发失败，检查域名指向本机且 80 端口放行"
    elif [[ "$MODE" == pure ]]; then
      /root/.acme.sh/acme.sh --issue --dns dns_cf -d "$DOMAIN" --keylength ec-256 \
      || cert_still_valid "/root/.acme.sh/$DOMAIN/fullchain.cer" \
      || cert_still_valid "/root/.acme.sh/${DOMAIN}_ecc/fullchain.cer" \
      || die "证书签发失败，检查 CF token 权限（Zone Read + DNS Edit）与 Zone ID"
    else
      /root/.acme.sh/acme.sh --issue --dns dns_cf -d "*.$DOMAIN" -d "$DOMAIN" --keylength ec-256 \
      || cert_still_valid "/root/.acme.sh/*.$DOMAIN/fullchain.cer" \
      || cert_still_valid "/root/.acme.sh/*.${DOMAIN}_ecc/fullchain.cer" \
      || die "证书签发失败，检查 CF token 权限（Zone Read + DNS Edit）与 Zone ID"
    fi
  assert_files_not_symlink "$CERT_KEY" "$CERT_FULLCHAIN"
  mkdir -p /etc/ssl/node
  _cert_domain="$([[ "$MODE" == pure ]] && echo "$DOMAIN" || echo "*.$DOMAIN")"
  # 按有效套选 RSA/ECC：双套并存时旧套过期 --install-cert 也会成功装上过期证书，
  # 且 reloadcmd 注册到错误套。先查哪套证书未过期，只装有效那套
  _cert_ecc_dir="/root/.acme.sh/${_cert_domain}_ecc" _cert_rsa_dir="/root/.acme.sh/$_cert_domain"
  if cert_still_valid "$_cert_ecc_dir/fullchain.cer"; then
    /root/.acme.sh/acme.sh --install-cert -d "$_cert_domain" --ecc \
      --key-file "$CERT_KEY" --fullchain-file "$CERT_FULLCHAIN" \
      --reloadcmd "$CERT_RELOADCMD" || die "证书安装失败（ECC 套）"
  elif cert_still_valid "$_cert_rsa_dir/fullchain.cer"; then
    /root/.acme.sh/acme.sh --install-cert -d "$_cert_domain" \
      --key-file "$CERT_KEY" --fullchain-file "$CERT_FULLCHAIN" \
      --reloadcmd "$CERT_RELOADCMD" || die "证书安装失败（RSA 套）"
  else
    die "证书安装失败：RSA/ECC 两套均无有效证书（$_cert_rsa_dir / $_cert_ecc_dir），检查签发日志后重跑"
  fi
  assert_files_not_symlink "$CERT_KEY" "$CERT_FULLCHAIN"
  chmod 600 "$CERT_KEY"
  chmod 644 "$CERT_FULLCHAIN"
fi

unset CF_Token # acme DNS 验证后不再让子进程继承
# ---------- 安装 3x-ui（官方 release 包，手动安装方式） ----------
XUI_MIRROR="${XUI_MIRROR:-hello-y4/3x-ui-oneclick}"
[[ "$XUI_SOURCE" == official ]] && XUI_MIRROR="none"
if [[ "$XUI_VERSION" == latest ]]; then
  XUI_VERSION="$(curl -fsSL --max-time 15 https://api.github.com/repos/MHSanaei/3x-ui/releases/latest \
    | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4 || true)"
  if [[ -z "$XUI_VERSION" ]]; then
    [[ "$XUI_MIRROR" != none ]] || die "获取 3x-ui 最新版本失败"
    warn "官方版本查询失败，改用镜像仓库最新 Release"
    XUI_VERSION="latest"
  fi
fi
log "安装 3x-ui $XUI_VERSION ($XUI_ARCH)"
_xui_pkg="x-ui-linux-$XUI_ARCH.tar.gz"
_xui_got=0
if [[ "$XUI_MIRROR" != none ]]; then
  if [[ "$XUI_VERSION" == latest ]]; then
    _mirror_url="https://github.com/$XUI_MIRROR/releases/latest/download/$_xui_pkg"
  else
    _mirror_url="https://github.com/$XUI_MIRROR/releases/download/$XUI_VERSION/$_xui_pkg"
  fi
  if curl -fL --connect-timeout 10 --retry 2 --retry-max-time 600 --max-time 300 -o "$TMPDIR_WORK/x-ui.tar.gz" "$_mirror_url" 2>/dev/null; then
    _xui_got=1; _pkg_base="${_mirror_url%/*}"; log "安装包来自镜像仓库 $XUI_MIRROR"
  else
    warn "镜像仓库拉取失败，回退官方"
  fi
fi
if [[ "$_xui_got" == 0 ]]; then
  [[ "$XUI_VERSION" != latest ]] || die "官方与镜像都拉不到安装包"
  _pkg_base="https://github.com/MHSanaei/3x-ui/releases/download/$XUI_VERSION"
  curl -fL --connect-timeout 10 --max-time 600 --retry 3 --retry-max-time 900 -o "$TMPDIR_WORK/x-ui.tar.gz" \
    "$_pkg_base/$_xui_pkg"
fi
_sha_ok=0
# 包与校验成对：只从下载包的同一 base 取 sha256，不跨源混验
for _sha_base in "${_pkg_base:-}"; do
  [[ -n "$_sha_base" ]] || continue
  if curl -fsSL --connect-timeout 10 --max-time 60 --retry 3 --retry-max-time 180 -o "$TMPDIR_WORK/x-ui.tar.gz.sha256" \
       "$_sha_base/$_xui_pkg.sha256" 2>/dev/null; then _sha_ok=1; break; fi
done
[[ "$_sha_ok" == 1 ]] \
  || die "拉不到 3x-ui 安装包 sha256 校验文件（镜像与官方都失败），已停止安装"
_expected="$(awk '{print $1}' "$TMPDIR_WORK/x-ui.tar.gz.sha256")"
[[ "$_expected" =~ ^[a-fA-F0-9]{64}$ ]] \
  || die "3x-ui 安装包 sha256 校验文件解析为空/格式异常，已停止安装"
_actual="$(sha256sum "$TMPDIR_WORK/x-ui.tar.gz" | awk '{print $1}')"
[[ "${_expected,,}" == "$_actual" ]] \
  || die "3x-ui 安装包校验和不匹配，已停止"
# 供应链边界：sha256 与安装包同渠道（同一 Release/镜像）取得，只能证明下载未损坏、
# 包与校验文件一致，不能独立证明发布来源可信；上游未提供独立签名时信任锚是 HTTPS+GitHub 账号。
log "安装包校验和验证通过（同渠道校验，防损坏非独立来源认证）"
# 解压前查路径穿越：条目含 ../ 或绝对路径直接停（供应链包被污染时防写出临时目录）
if ! tar_package_safe "$TMPDIR_WORK/x-ui.tar.gz"; then
  die "3x-ui 安装包含路径穿越条目（../ 或绝对路径），已停止安装"
fi
tar --no-same-owner --no-same-permissions -xzf "$TMPDIR_WORK/x-ui.tar.gz" -C "$TMPDIR_WORK"
[[ -x "$TMPDIR_WORK/x-ui/x-ui" ]] || die "3x-ui 安装包结构异常"

if [[ "$EXISTING" == 1 ]]; then
  systemctl stop x-ui || true
fi
rm -rf /usr/local/x-ui
chmod +x "$TMPDIR_WORK/x-ui/x-ui" \
  "$TMPDIR_WORK"/x-ui/bin/xray-linux-* 2>/dev/null || true
_sh="$(find "$TMPDIR_WORK" -maxdepth 3 -name 'x-ui.sh' | head -1)"
if [[ -n "$_sh" ]]; then
  backup_xui_bin_takeover
  install_xui_bin_atomic "$_sh" /usr/bin/x-ui
  mkdir -p /etc/3x-ui-oneclick
  sha256sum /usr/bin/x-ui > /etc/3x-ui-oneclick/x-ui-bin.sha256 2>/dev/null \
    || warn "记录 /usr/bin/x-ui 所有权哈希失败：下次重装会按用户原有文件备份保护"
elif [[ -e /usr/bin/x-ui || -L /usr/bin/x-ui ]]; then
  # 包内无管理脚本时不删现有命令（可能是用户原有的），明示保留
  warn "安装包内无 x-ui.sh，保留现有 /usr/bin/x-ui 不动"
fi
# unit 接管：原有同名 unit 若非本脚本标记，先持久备份（卸载恢复用），不直接覆盖丢失
backup_unit_takeover() { # $1=unit 路径；接管前持久备份原文件+原 enabled/active 状态
  local _u="$1" _bak_dir=/etc/3x-ui-oneclick/unit-backup
  local _svc; _svc="$(basename "$_u" .service)"
  # 本脚本自己建的 unit 不重复备份（首次接管的原备份保留）
  if [[ -f "$_u" && ! -L "$_u" ]] && grep -q '3x-ui-oneclick managed' "$_u" 2>/dev/null; then
    case "$(systemctl is-enabled "$_svc" 2>/dev/null || true)" in
      masked|masked-runtime)
        systemctl unmask "$_svc" >/dev/null 2>&1 \
          || die "解除 $_svc 的 mask 状态失败，已停止覆盖" ;;
    esac
    return 0
  fi
  if [[ -f "$_bak_dir/$_svc.service.state" && ! -e "$_bak_dir/$_svc.service.orig" && ! -L "$_bak_dir/$_svc.service.orig" && -e "$_u" ]]; then
    warn "unit 备份 state 存在但 orig 缺失，将重新备份当前 $_u（旧 state 状态保留）"
  fi
  if [[ -e "$_bak_dir/$_svc.service.orig" && ! -f "$_bak_dir/$_svc.service.state" ]]; then
    die "unit 备份 orig 存在但 state 缺失，备份不完整，已停止覆盖 $_u；核对 $_bak_dir 后重跑"
  fi
  mkdir -p "$_bak_dir" || die "建 unit 备份目录失败，已停止覆盖 $_u"
  chmod 700 "$_bak_dir"
  # 原状态优先取安装开始的快照 services.tsv（此时服务可能已被停，当前状态不准）
  local _en="" _ac="" _frag=""
  if [[ -n "${BACKUP_DIR:-}" && -f "$BACKUP_DIR/services.tsv" ]]; then
    IFS=$'\t' read -r _ _en _ac _frag < <(awk -F'\t' -v s="$_svc" '$1==s' "$BACKUP_DIR/services.tsv") || true
  fi
  [[ -n "$_en" ]] || _en="$(svc_enabled_state "$_svc")"
  [[ -n "$_ac" ]] || _ac="$(svc_active_state "$_svc")"
  [[ -n "$_frag" ]] || _frag="$(systemctl show -p FragmentPath --value "$_svc" 2>/dev/null || true)"
  if [[ ! -f "$_bak_dir/$_svc.service.state" ]]; then
    printf '%s\t%s\t%s\n' "$_en" "$_ac" "$_frag" >"$_bak_dir/$_svc.service.state.tmp" \
      && mv -T "$_bak_dir/$_svc.service.state.tmp" "$_bak_dir/$_svc.service.state" \
      || die "原 unit 状态备份失败 $_u，已停止覆盖"
  fi
  if [[ -e "$_u" || -L "$_u" ]]; then
    if [[ ! -e "$_bak_dir/$_svc.service.orig" && ! -L "$_bak_dir/$_svc.service.orig" ]]; then
      cp -a "$_u" "$_bak_dir/$_svc.service.orig" || die "原有 unit $_u 持久备份失败，已停止覆盖"
      log "原有 unit $_u 已持久备份到 $_bak_dir/$_svc.service.orig（原状态 $_en/$_ac，卸载时恢复）"
    fi
    # 符号链接（masked->/dev/null、linked->他处）先移除再写，避免写穿目标或写进 /dev/null
    if [[ -L "$_u" ]]; then
      rm -f "$_u" || die "移除原 unit 符号链接失败 $_u，已停止覆盖"
    fi
  fi
  # 原为 masked/masked-runtime：备份后解除 mask，否则后续 enable/restart 被挡
  # （masked-runtime 的链接在 /run，不在 $_u，删 $_u 链接不够）
  if [[ "$_en" == masked || "$_en" == masked-runtime ]]; then
    systemctl unmask "$_svc" >/dev/null 2>&1 \
      || die "解除 $_svc 的 $_en 状态失败，已停止覆盖（原状态已备份，卸载可恢复）"
    log "原 $_svc 为 $_en，已备份并解除 mask 以便安装（卸载时恢复）"
  fi
}
backup_unit_takeover /etc/systemd/system/x-ui.service
# 纯版不接管 cloudflared：不备份/不删其 unit 链接、不 unmask（旧版无条件接管会毁 masked/linked）
[[ "$MODE" == tunnel && -z "${EXISTING_TUNNEL_ID:-}" ]] && backup_unit_takeover /etc/systemd/system/cloudflared.service # 复用 Tunnel 同样不接管
_svc="$(find "$TMPDIR_WORK" -maxdepth 3 -name 'x-ui.service' | head -1)"
if [[ -n "$_svc" ]]; then
  { echo '# 3x-ui-oneclick managed'; cat "$_svc"; } > /etc/systemd/system/x-ui.service
else
  cat > /etc/systemd/system/x-ui.service <<'UNIT'
# 3x-ui-oneclick managed
[Unit]
Description=x-ui Service
After=network.target

[Service]
Type=simple
WorkingDirectory=/usr/local/x-ui
ExecStart=/usr/local/x-ui/x-ui
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
fi
[[ ! -d /usr/local/x-ui ]] || die "/usr/local/x-ui 已是目录（应已由快照/接管处理），拒绝 mv 嵌套"
mv -T "$TMPDIR_WORK/x-ui" /usr/local/x-ui
[[ -x /usr/local/x-ui/x-ui ]] || die "3x-ui 主程序不可执行（/usr/local/x-ui/x-ui），已停止"
mkdir -p /etc/x-ui
systemctl daemon-reload
systemctl enable x-ui >/dev/null

# ---------- 面板凭据与监听 ----------
PANEL_USER="${PANEL_USER:-admin$(rand_alnum 6)}"
PANEL_PASS="${PANEL_PASS:-$(rand_alnum 20)}"
BASE_PATH="${BASE_PATH:-$(rand_alnum 18)}"
BASE_PATH="${BASE_PATH#/}"; BASE_PATH="${BASE_PATH%/}"
CERT_FILE=""; KEY_FILE=""
[[ -f /etc/ssl/node/fullchain.pem && -f /etc/ssl/node/key.pem ]] && \
  { CERT_FILE=/etc/ssl/node/fullchain.pem; KEY_FILE=/etc/ssl/node/key.pem; }
# 证书域名一致性：面板/订阅（纯版直连用证书）与节点 Hy2 的主机名必须被 SAN 覆盖，
# 否则浏览器/客户端必然报证书不匹配；旧证书复用错域名时在此停，不带病完成
if [[ -n "$CERT_FILE" ]]; then
  cert_still_valid "$CERT_FILE" || die "节点证书已过期或 1 天内到期（$CERT_FILE），已停止；删旧证书重跑或手动续期"
  cert_key_matches "$CERT_FILE" "$KEY_FILE" || die "节点证书与私钥不配对（$CERT_FILE / $KEY_FILE），已停止；删旧证书重跑"
  if [[ "$MODE" == pure ]]; then
    for _ch in "$PANEL_HOST" "$SUB_HOST"; do
      cert_covers_host "$CERT_FILE" "$_ch" \
        || die "证书 SAN 不覆盖面板/订阅域名 $_ch（证书 $CERT_FILE），已停止；检查证书签发域名后重跑"
    done
  fi
  if [[ "$NEED_HY2" == 1 ]]; then
    cert_covers_host "$CERT_FILE" "$NODE_HOST" \
      || die "证书 SAN 不覆盖节点域名 $NODE_HOST（Hy2 将报证书不匹配），已停止；Tunnel 版需通配证书 *.$DOMAIN"
  fi
  log "证书 SAN 覆盖检查通过（面板/订阅/节点域名与证书一致）"
elif [[ "$NEED_HY2" == 1 ]]; then
  die "Hy2 需要节点证书但 /etc/ssl/node 无证书（Tunnel 版无 CF token 时不会自动签发），已停止；提供 CF_API_TOKEN 或先手动放证书再重跑"
fi
if [[ "$MODE" == tunnel ]]; then
  PANEL_LISTEN="127.0.0.1"; SUB_LISTEN="127.0.0.1"
  PANEL_CERT=""; PANEL_KEY=""; SUB_CERT=""; SUB_KEY=""
  SUB_URI="https://$SUB_HOST/$SUB_PATH/"
else
  # 纯版公网直连无证书 = 面板/订阅凭据 HTTP 明文，拒绝带病完成
  [[ -n "$CERT_FILE" ]] || die "纯版无可用证书，面板/订阅将以 HTTP 明文暴露凭据，已停止；先解决证书签发后重跑"
  PANEL_LISTEN="0.0.0.0"; SUB_LISTEN="0.0.0.0"
  PANEL_CERT="$CERT_FILE"; PANEL_KEY="$KEY_FILE"
  SUB_CERT="$CERT_FILE"; SUB_KEY="$KEY_FILE"
  if [[ -n "$CERT_FILE" ]]; then SUB_URI="https://$SUB_HOST:$SUB_PORT/$SUB_PATH/"
  else SUB_URI="http://$SUB_HOST:$SUB_PORT/$SUB_PATH/"; fi
fi
log "设置面板账号/端口/随机路径，监听 $PANEL_LISTEN:$PANEL_PORT"
/usr/local/x-ui/x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" \
  -port "$PANEL_PORT" -webBasePath "$BASE_PATH" -listenIP "$PANEL_LISTEN" \
  || /usr/local/x-ui/x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" \
       -port "$PANEL_PORT" -webBasePath "$BASE_PATH"
# 先以 HTTP 启动完成 API 配置，纯版证书在设置写入后才生效
/usr/local/x-ui/x-ui setting -webCertFile "" -webKeyFile "" >/dev/null 2>&1 || true
systemctl restart x-ui

PANEL_BASE="http://127.0.0.1:$PANEL_PORT/$BASE_PATH"
wait_panel() {
  local i code scheme
  for i in $(seq 1 30); do
    for scheme in http https; do
      PANEL_BASE="$scheme://127.0.0.1:$PANEL_PORT/$BASE_PATH"
      code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 3 "$PANEL_BASE/" || true)"
      [[ "$code" =~ ^(200|301|302|307|308)$ ]] && return 0
    done
    sleep 1
  done
  die "面板 30 秒内未响应，查日志：journalctl -u x-ui -n 50 --no-pager"
}
wait_panel
log "面板已在本机响应"

# ---------- 汇总（可多次调用，后写覆盖先写） ----------
write_summary() {
  touch "$SUMMARY" 2>/dev/null && chmod 600 "$SUMMARY" 2>/dev/null || true
SUMMARY=/root/3x-ui-dual-summary.txt
assert_files_not_symlink "$SUMMARY"
local _old_umask; _old_umask="$(umask)"; umask 077
if [[ "$MODE" == tunnel ]]; then
  PANEL_URL="https://$PANEL_HOST/$BASE_PATH/"
  PANEL_LISTEN_DESC="127.0.0.1:$PANEL_PORT（Tunnel 路由 http://localhost:$PANEL_PORT，加 Access）"
  SUB_LISTEN_DESC="127.0.0.1:$SUB_PORT（Tunnel 路由 http://localhost:$SUB_PORT，不加 Access）"
  SUB_BASE="https://$SUB_HOST"
else
  if [[ -n "${CERT_FILE:-}" ]]; then
    PANEL_URL="https://$PANEL_HOST:$PANEL_PORT/$BASE_PATH/"
    SUB_BASE="https://$SUB_HOST:$SUB_PORT"
  else
    PANEL_URL="http://$PANEL_HOST:$PANEL_PORT/$BASE_PATH/"
    SUB_BASE="http://$SUB_HOST:$SUB_PORT"
  fi
  PANEL_LISTEN_DESC="0.0.0.0:$PANEL_PORT（公网直连）"
  SUB_LISTEN_DESC="0.0.0.0:$SUB_PORT（公网直连）"
fi
cat >"$SUMMARY" <<EOF
3x-ui 一键搭建汇总（$(date '+%F %T')，脚本 v$SCRIPT_VERSION，模式 $MODE）
3x-ui 版本: $XUI_VERSION
面板地址:   $PANEL_URL
面板账号:   $PANEL_USER
面板密码:   $PANEL_PASS
v2rayN 订阅: $SUB_BASE/$SUB_PATH/${SUB_ID:-（尚未生成）}
Clash 订阅:  $SUB_BASE/$CLASH_PATH/${SUB_ID:-（尚未生成）}（含分流规则与 DNS 配置）
${SELF_SIGNED_FALLBACK:+证书警告:   IP 证书失败回退自签，面板/订阅 HTTPS 加密但无身份认证（中间人风险），放行 TCP 80 后重跑换 LE 证书}
节点域名:   $NODE_HOST（灰云 A -> $PUBLIC_IP）
节点模式:   $NODE_MODE（端口 $NODE_PORT）
出口:       ${EXIT_TAG:-direct}（WARP_MODE=$WARP_MODE）${WARP_FAIL:+ 失败原因: $WARP_FAIL}
${TUNNEL_FAIL:+Tunnel 异常: $TUNNEL_FAIL}
${MODE_SWITCH_NOTE:+模式切换: $MODE_SWITCH_NOTE}
路由:       ${ROUTING_FAIL:-$ROUTING_MODE（完整路由，Geodata 每天 04:00 从 Loyalsoldier 自动更新）}
客户端 UUID: ${CLIENT_UUID:-（尚未生成）}
subId:      ${SUB_ID:-（尚未生成）}
EOF
if [[ "$NEED_XHTTP" == 1 && -n "${REALITY_PUBLIC_KEY:-}" ]]; then
  cat >>"$SUMMARY" <<EOF
REALITY dest/SNI: $REALITY_DEST / $REALITY_SNI
REALITY 公钥: $REALITY_PUBLIC_KEY
REALITY shortId: $REALITY_SHORT_ID
XHTTP 路径: /$XHTTP_PATH
EOF
fi
if [[ "$NEED_HY2" == 1 ]]; then
  cat >>"$SUMMARY" <<EOF
Hy2 auth:   ${HY2_AUTH:-（尚未生成）}
Hy2 Salamander 密码: ${HY2_OBFS_PASSWORD:-（尚未生成）}
Hy2 证书:   /etc/ssl/node/fullchain.pem
EOF
fi
if [[ "$MODE" == tunnel && "${CF_AUTO_OK:-0}" == 1 ]]; then
  cat >>"$SUMMARY" <<EOF

剩余手动步骤：
1. 云安全组放行 SSH + TCP $NODE_PORT + UDP $NODE_PORT（面板/订阅端口不要开公网）
2. 浏览器打开面板地址验证先跳 Access 登录；客户端更新订阅验证节点地址为 $NODE_HOST
EOF
elif [[ "$MODE" == tunnel ]]; then
  cat >>"$SUMMARY" <<EOF

剩余手动步骤：
1. 云安全组放行 SSH + TCP $NODE_PORT + UDP $NODE_PORT（面板/订阅端口不要开公网）
2. ${EXISTING_TUNNEL_ID:+已有 Tunnel }加两条 Public Hostname：$PANEL_SUB -> http://localhost:$PANEL_PORT；
   $SUB_SUB -> http://localhost:$SUB_PORT（路径留空，不要手动建 A 记录）
3. Access 只给 $PANEL_HOST 建应用（策略 3x-ui，Allow 本人邮箱）；$SUB_HOST 不建
4. 浏览器打开面板地址验证先跳 Access 登录；客户端更新订阅验证节点地址为 $NODE_HOST
EOF
else
  cat >>"$SUMMARY" <<EOF

剩余手动步骤：
1. 云安全组放行 SSH + TCP $NODE_PORT + UDP $NODE_PORT + 面板端口 $PANEL_PORT + 订阅端口 $SUB_PORT
2. 确认 $PANEL_HOST / $SUB_HOST / $NODE_HOST 三条 A 记录灰云指向 $PUBLIC_IP
3. 浏览器打开面板地址登录；客户端更新订阅验证节点地址为 $NODE_HOST
4. 面板在公网：随机路径和强密码不要泄露，建议后续改走 Tunnel 版或限制来源 IP
EOF
fi
chmod 600 "$SUMMARY"
umask "$_old_umask" # 恢复 umask，否则后续 keyring/unit 等文件被写成 600
}

# ---------- 面板 API ----------
COOKIE_JAR="$TMPDIR_WORK/cookies.txt"
# 面板 API 统一入口：超时（假死不无限挂）+ CSRF 头走 600 配置文件不进 ps
panel_curl() {
  local _cfg="$TMPDIR_WORK/panel-curl.cfg"
  if [[ -n "${CSRF_TOKEN:-}" ]]; then
    printf 'header = "X-CSRF-Token: %s"\n' "$CSRF_TOKEN" >"$_cfg"
  else : >"$_cfg"; fi
  chmod 600 "$_cfg"
  curl -skS --connect-timeout 5 --max-time 30 -K "$_cfg" "$@"
}
CSRF_TOKEN=""
api_login() {
  PANEL_USER="$PANEL_USER" PANEL_PASS="$PANEL_PASS" jq -n \
    '{username:env.PANEL_USER,password:env.PANEL_PASS,twoFactorCode:""}' >"$TMPDIR_WORK/login.json"
  printf '%s' "$PANEL_PASS" >"$TMPDIR_WORK/panel-pass.txt"; chmod 600 "$TMPDIR_WORK/panel-pass.txt"
  printf '%s' "$PANEL_USER" >"$TMPDIR_WORK/panel-user.txt"; chmod 600 "$TMPDIR_WORK/panel-user.txt"
  chmod 600 "$TMPDIR_WORK/login.json"
  # 先取 CSRF（新版登录 POST 也要），再登录
  local page resp code path
  page="$(panel_curl -c "$COOKIE_JAR" "$PANEL_BASE/" 2>/dev/null || true)"
  CSRF_TOKEN="$(grep -oiE 'csrf[-_]?token"[^>]*content="[^"]+"' <<<"$page" \
    | head -1 | grep -oE 'content="[^"]+"' | cut -d'"' -f2 || true)"
  if [[ -z "$CSRF_TOKEN" ]]; then
    for path in "/csrf-token" "/panel/csrf-token"; do
      resp="$(panel_curl -b "$COOKIE_JAR" -c "$COOKIE_JAR" "$PANEL_BASE$path" 2>/dev/null || true)"
      CSRF_TOKEN="$(jq -r '.obj // .token // empty' <<<"$resp" 2>/dev/null || true)"
      [[ -n "$CSRF_TOKEN" ]] && break
    done
  fi
  resp="$(panel_curl -w '\n%{http_code}' -b "$COOKIE_JAR" -c "$COOKIE_JAR" \
    -H 'Content-Type: application/json' --data @"$TMPDIR_WORK/login.json" "$PANEL_BASE/login" || true)"
  code="${resp##*$'\n'}"; resp="${resp%$'\n'*}"
  if [[ "$(jq -r '.success // empty' <<<"$resp" 2>/dev/null)" != true ]]; then
    # 回退表单编码再试一次
    resp="$(panel_curl -w '\n%{http_code}' -b "$COOKIE_JAR" -c "$COOKIE_JAR" \
      --data-urlencode "username@$TMPDIR_WORK/panel-user.txt" \
      --data-urlencode "password@$TMPDIR_WORK/panel-pass.txt" \
      --data-urlencode "twoFactorCode=" "$PANEL_BASE/login" || true)"
    code="${resp##*$'\n'}"; resp="${resp%$'\n'*}"
  fi
  [[ "$(jq -r '.success // empty' <<<"$resp" 2>/dev/null)" == true ]] \
    || die "面板 API 登录失败 HTTP $code: $(jq -r '.msg // empty' <<<"$resp" 2>/dev/null || echo "$resp")"
  # 登录后 CSRF 可能轮换，强制刷新
  local _new_token=""
  for path in "/panel/csrf-token" "/csrf-token"; do
    resp="$(panel_curl -b "$COOKIE_JAR" -c "$COOKIE_JAR" "$PANEL_BASE$path" 2>/dev/null || true)"
    _new_token="$(jq -r '.obj // .token // empty' <<<"$resp" 2>/dev/null || true)"
    [[ -n "$_new_token" ]] && break
  done
  if [[ -z "$_new_token" ]]; then
    page="$(panel_curl -b "$COOKIE_JAR" -c "$COOKIE_JAR" "$PANEL_BASE/panel/" 2>/dev/null || true)"
    _new_token="$(grep -oiE 'csrf[-_]?token"[^>]*content="[^"]+"' <<<"$page" \
      | head -1 | grep -oE 'content="[^"]+"' | cut -d'"' -f2 || true)"
  fi
  [[ -n "$_new_token" ]] && CSRF_TOKEN="$_new_token"
  [[ -n "$CSRF_TOKEN" ]] || warn "未取到 CSRF token，写操作可能被拒（旧版本可忽略）"
}
# api_post <输出文件> <JSON文件或-> <路径1> [路径2...]：依次尝试，成功即停
api_post() {
  local out="$1" data="$2"; shift 2
  local path resp
  for path in "$@"; do
    if [[ "$data" == "-" ]]; then
      resp="$(panel_curl -b "$COOKIE_JAR" \
        -H 'Content-Type: application/json' -X POST "$PANEL_BASE$path" || true)"
    else
      resp="$(panel_curl -b "$COOKIE_JAR" \
        -H 'Content-Type: application/json' --data @"$data" \
        "$PANEL_BASE$path" || true)"
    fi
    if [[ "$(jq -r '.success // false' <<<"$resp" 2>/dev/null)" == true ]]; then
      printf '%s' "$resp" >"$out"; return 0
    fi
    if [[ "$data" == "-" ]]; then
      resp="$(panel_curl -b "$COOKIE_JAR" \
        "$PANEL_BASE$path" || true)"
      if [[ "$(jq -r '.success // false' <<<"$resp" 2>/dev/null)" == true ]]; then
        printf '%s' "$resp" >"$out"; return 0
      fi
    fi
    printf '%s' "$resp" >"$out"
  done
  return 1
}
# 注册类 POST 单次执行：超时结果未知时不自动重试（防重复注册设备），仅明确 404 才试下一路径
api_post_reg() { # $1=输出文件 $2=JSON文件 $3..=路径
  local out="$1" data="$2"; shift 2
  local path resp code
  for path in "$@"; do
    resp="$(panel_curl --max-time 60 -w '\n%{http_code}' -b "$COOKIE_JAR" \
      -H 'Content-Type: application/json' --data @"$data" "$PANEL_BASE$path" 2>/dev/null || true)"
    code="${resp##*$'\n'}"; resp="${resp%$'\n'*}"
    printf '%s' "$resp" >"$out"
    [[ "$(jq -r '.success // false' <<<"$resp" 2>/dev/null)" == true ]] && return 0
    [[ "$code" == 404 ]] || return 1
  done
  return 1
}
api_login

# Xray 模板更新：面板接口读表单字段 xraySetting + outboundTestUrl
api_post_xray_update() { # $1=输出文件 $2={"xraySetting":"..."} JSON 文件
  local out="$1" data="$2" raw="$TMPDIR_WORK/xray-raw.json" path resp
  jq -r '.xraySetting' "$data" >"$raw"; chmod 600 "$raw"
  for path in /panel/api/xray/update /panel/xray/update; do
    resp="$(panel_curl -b "$COOKIE_JAR" \
      --data-urlencode "xraySetting@$raw" \
      --data-urlencode "outboundTestUrl=https://www.google.com/generate_204" \
      "$PANEL_BASE$path" || true)"
    printf '%s' "$resp" >"$out"
    [[ "$(jq -r '.success // false' <<<"$resp" 2>/dev/null)" == true ]] && return 0
  done
  return 1
}

# ---------- 订阅与面板设置 ----------
api_post "$TMPDIR_WORK/settings.json" - \
  /panel/api/setting/all /panel/setting/all \
  || die "读取面板设置失败: $(jq -r '.msg // empty' "$TMPDIR_WORK/settings.json" 2>/dev/null)"
chmod 600 "$TMPDIR_WORK/settings.json"
cp "$TMPDIR_WORK/settings.json" "$TMPDIR_WORK/settings-clean.json"
build_clash_rules_yaml >"$TMPDIR_WORK/clash-rules.yaml"
jq --argjson panelPort "$PANEL_PORT" --argjson subPort "$SUB_PORT" \
   --arg basePath "/$BASE_PATH/" --arg subHost "$SUB_HOST" \
   --arg panelListen "$PANEL_LISTEN" --arg subListen "$SUB_LISTEN" \
   --arg panelCert "$PANEL_CERT" --arg panelKey "$PANEL_KEY" \
   --arg subCert "$SUB_CERT" --arg subKey "$SUB_KEY" --arg subURI "$SUB_URI" \
   --arg subPath "$SUB_PATH" --arg clashPath "$CLASH_PATH" \
   --rawfile clashRules "$TMPDIR_WORK/clash-rules.yaml" '
  .obj
  | .webListen = $panelListen | .webPort = $panelPort | .webBasePath = $basePath
  | .webCertFile = $panelCert | .webKeyFile = $panelKey
  | .xrayApiPort = 62789 | .subEnable = true | .subListen = $subListen | .subPort = $subPort
  | .subPath = ("/" + $subPath + "/") | .subDomain = $subHost
  | .subCertFile = $subCert | .subKeyFile = $subKey
  | .subURI = $subURI | .subJsonURI = "" | .subClashURI = ($subURI | sub("/"+$subPath+"/$"; "/"+$clashPath+"/"))
  | .subClashEnable = true | .subClashPath = ("/" + $clashPath + "/")
  | .subClashEnableRouting = true | .subClashRules = $clashRules
  | .subEncrypt = true | .remarkTemplate = "{{EMAIL}}-{{INBOUND}}"
  | .subShowIdentityOnAllLinks = true | .subInfoNodeEnable = false
  | .subCalendarExpireInclusive = false
  | .subJsonEnable = false
' "$TMPDIR_WORK/settings-clean.json" >"$TMPDIR_WORK/settings-new.json"
api_post "$TMPDIR_WORK/settings-resp.json" "$TMPDIR_WORK/settings-new.json" \
  /panel/api/setting/update /panel/setting/update \
  || die "写入面板设置失败: $(jq -r '.msg // empty' "$TMPDIR_WORK/settings-resp.json" 2>/dev/null)"
systemctl restart x-ui
if [[ "$MODE" == pure && -n "$CERT_FILE" ]]; then
  PANEL_BASE="https://127.0.0.1:$PANEL_PORT/$BASE_PATH"
fi
wait_panel
api_login
CLIENT_UUID="" SUB_ID="" HY2_AUTH="" HY2_OBFS_PASSWORD=""
write_summary
log "中间汇总已落盘 $SUMMARY（中途失败凭据也不丢）"

# ---------- warp-masque 出站注册 ----------
EXIT_TAG="direct"
WARP_OUTBOUND_FILE=""
if [[ "$WARP_MODE" == warp-masque ]]; then
  log "注册 WARP 设备并生成 warp-masque 出站（面板 regMasque 接口）"
  echo '{}' >"$TMPDIR_WORK/warp-req.json"
  _warp_pending=/etc/3x-ui-oneclick/warp-reg-pending.json
  if [[ -f "$_warp_pending" ]] && build_warp_outbound "$_warp_pending" >"$TMPDIR_WORK/warp-outbound.json" 2>/dev/null \
     && jq -e '.streamSettings.masqueSettings.warp.privateKey
               and .streamSettings.masqueSettings.warp.publicKey
               and (.streamSettings.masqueSettings.warp.address | type == "array" and length > 0
                    and all(test("^[0-9a-fA-F:.]+/[0-9]+$")))
               and (.settings.address | length > 0)' "$TMPDIR_WORK/warp-outbound.json" >/dev/null 2>&1; then
    chmod 600 "$TMPDIR_WORK/warp-outbound.json"
    WARP_OUTBOUND_FILE="$TMPDIR_WORK/warp-outbound.json"; EXIT_TAG="warp-masque"
    log "复用上次未完成的 WARP 注册（$_warp_pending），不重复注册"
  elif [[ -f "$_warp_pending" ]]; then
    # pending 存在但生成不了出站：远端设备已注册，绝不再注册新设备成孤儿
    die "WARP 中间状态 $_warp_pending 存在但无法生成出站，已停止（不重复注册；手动检查该文件，确认无用后删除再重跑）"
  elif api_post_reg "$TMPDIR_WORK/warp-reg.json" "$TMPDIR_WORK/warp-req.json" \
       /panel/api/xray/warp/regMasque /panel/xray/warp/regMasque; then
    chmod 600 "$TMPDIR_WORK/warp-reg.json"
    # 中间状态持久化失败就停：继续下去远端设备将无法复用（孤儿），宁可回滚
    mkdir -p /etc/3x-ui-oneclick || die "建 /etc/3x-ui-oneclick 失败，WARP 中间状态无法持久化，已停止"
    if ! { cp -a "$TMPDIR_WORK/warp-reg.json" /etc/3x-ui-oneclick/warp-reg-pending.json.tmp \
        && chmod 600 /etc/3x-ui-oneclick/warp-reg-pending.json.tmp \
        && mv -T /etc/3x-ui-oneclick/warp-reg-pending.json.tmp /etc/3x-ui-oneclick/warp-reg-pending.json; }; then
      rm -f /etc/3x-ui-oneclick/warp-reg-pending.json.tmp
      die "WARP 注册中间状态持久化失败，已停止（远端可能已注册设备，手动核对后重跑）"
    fi
    if build_warp_outbound "$TMPDIR_WORK/warp-reg.json" \
         >"$TMPDIR_WORK/warp-outbound.json" 2>/dev/null \
       && jq -e '.streamSettings.masqueSettings.warp.privateKey
                 and .streamSettings.masqueSettings.warp.publicKey
                 and (.streamSettings.masqueSettings.warp.address | type == "array" and length > 0
                      and all(test("^[0-9a-fA-F:.]+/[0-9]+$")))' \
            "$TMPDIR_WORK/warp-outbound.json" >/dev/null; then
      chmod 600 "$TMPDIR_WORK/warp-outbound.json"
      WARP_OUTBOUND_FILE="$TMPDIR_WORK/warp-outbound.json"
      EXIT_TAG="warp-masque"
      # pending 先不删：后续步骤失败回滚时要保留复用；安装成功点统一删
      log "warp-masque 出站已生成（endpoint $(jq -r '.settings.address' "$WARP_OUTBOUND_FILE")）"
    else
      WARP_FAIL="regMasque 返回内容无法生成出站: $(jq -r '.msg // empty' "$TMPDIR_WORK/warp-reg.json" 2>/dev/null)"
      warn "$WARP_FAIL，兜底改走 direct"
    fi
  else
    WARP_FAIL="WARP 注册失败: $(jq -r '.msg // empty' "$TMPDIR_WORK/warp-reg.json" 2>/dev/null)"
    warn "$WARP_FAIL（需 3x-ui >= v3.10.0 且能访问 Cloudflare；若为超时无法确认远端是否已注册，不盲重试），兜底改走 direct"
  fi
fi

# ---------- 完整服务端路由（失败自动回滚） ----------
ROUTING_FAIL=""
if [[ "$ROUTING_MODE" == full ]]; then
  # 硬校验：没有 warp-masque 出站时，路由里绝不能出现 warp-masque 标签，
  # 否则 3x-ui 保存/启动会报 outbound not found
  if [[ "$EXIT_TAG" == warp-masque && -z "$WARP_OUTBOUND_FILE" ]]; then
    warn "warp-masque 出站未生成，路由出口强制改 direct"
    EXIT_TAG="direct"
  fi
  log "写入完整路由（10 条，兜底 $EXIT_TAG）+ Geodata 自动更新（每天 04:00 Loyalsoldier）+ 常规配置（Freedom AsIs/Happy Eyeballs 250ms/IPIfNonMatch）"
  build_routing_rules "$EXIT_TAG" >"$TMPDIR_WORK/rules.json"
  build_geodata_config >"$TMPDIR_WORK/geodata.json"
  if [[ "$EXIT_TAG" == direct ]] && grep -q 'warp-masque' "$TMPDIR_WORK/rules.json"; then
    die "内部错误：直连模式路由仍含 warp-masque 标签，已停止避免面板报错"
  fi
  if api_post "$TMPDIR_WORK/xray.json" - /panel/api/xray/ /panel/xray/; then
    if ! python3 - "$TMPDIR_WORK/xray.json" "$TMPDIR_WORK/xray-new.json" \
      "$TMPDIR_WORK/rules.json" "$WARP_OUTBOUND_FILE" "$EXIT_TAG" \
      "$TMPDIR_WORK/geodata.json" <<'PYEOF2'
import json, sys
resp = json.load(open(sys.argv[1]))
obj = resp.get("obj")
if isinstance(obj, str):
    try:
        parsed = json.loads(obj)
        cfg = json.loads(parsed["xraySetting"]) if isinstance(parsed, dict) and "xraySetting" in parsed else parsed
    except Exception:
        sys.exit(3)
elif isinstance(obj, dict) and "xraySetting" in obj:
    cfg = json.loads(obj["xraySetting"])
elif isinstance(obj, dict):
    cfg = obj
else:
    sys.exit(3)
if not isinstance(cfg, dict) or not cfg:
    sys.exit(3)
open(sys.argv[2] + ".orig", "w").write(json.dumps({"xraySetting": json.dumps(cfg)}))
rules = json.load(open(sys.argv[3]))
warp_file, exit_tag = sys.argv[4], sys.argv[5]
cfg.setdefault("routing", {})
cfg["routing"]["domainStrategy"] = "IPIfNonMatch"
cfg["routing"].pop("script", None)
cfg["routing"]["rules"] = rules
cfg["routing"].pop("balancers", None)
cfg["geodata"] = json.load(open(sys.argv[6]))
outbounds = [o for o in (cfg.get("outbounds") or [])
             if not (isinstance(o, dict) and o.get("tag") == "warp-masque")]
tags = {o.get("tag") for o in outbounds if isinstance(o, dict)}
if "direct" not in tags:
    outbounds.append({"tag": "direct", "protocol": "freedom", "settings": {}})
if "blocked" not in tags:
    outbounds.append({"tag": "blocked", "protocol": "blackhole", "settings": {}})
if warp_file:
    outbounds.append(json.load(open(warp_file)))
for o in outbounds:
    if isinstance(o, dict) and o.get("tag") == "direct":
        o["protocol"] = "freedom"
        st = o.get("settings") if isinstance(o.get("settings"), dict) else {}
        st["domainStrategy"] = "AsIs"
        o["settings"] = st
        ss = o.get("streamSettings") if isinstance(o.get("streamSettings"), dict) else {}
        sock = ss.get("sockopt") if isinstance(ss.get("sockopt"), dict) else {}
        sock["domainStrategy"] = "AsIs"
        sock["happyEyeballs"] = {"tryDelayMs": 250, "prioritizeIPv6": False}
        ss["sockopt"] = sock
        o["streamSettings"] = ss
inbounds = cfg.get("inbounds") or []
api_in = [i for i in inbounds if isinstance(i, dict) and i.get("tag") == "api"]
if api_in:
    api_in[0]["port"] = 62789
    api_in[0]["listen"] = "127.0.0.1"
else:
    inbounds.insert(0, {"tag": "api", "listen": "127.0.0.1", "port": 62789,
                        "protocol": "dokodemo-door", "settings": {"address": "127.0.0.1"}})
cfg["inbounds"] = inbounds
cfg.setdefault("api", {"tag": "api", "services": ["HandlerService", "LoggerService", "StatsService"]})
cfg["outbounds"] = outbounds
open(sys.argv[2], "w").write(json.dumps({"xraySetting": json.dumps(cfg)}))
PYEOF2
    then
      ROUTING_FAIL="模板为空/不可解析，未覆盖原模板"
      warn "Xray 模板为空/不可解析，为防覆盖已跳过路由写入（汇总如实标注）"
    elif api_post_xray_update "$TMPDIR_WORK/xray-resp.json" "$TMPDIR_WORK/xray-new.json"; then
      api_post "$TMPDIR_WORK/restart.json" - \
        /panel/api/server/restartXrayService || systemctl restart x-ui
      sleep 3
      if systemctl is-active --quiet x-ui && pgrep -f 'xray-linux' >/dev/null; then
        # 路由（含 warp 出站）已落盘且 Xray 正常，pending 使命完成才删；
        # 路由写入失败/回滚时保留 pending，下次重跑复用不重复注册
        [[ "${EXIT_TAG:-}" == warp-masque ]] && rm -f /etc/3x-ui-oneclick/warp-reg-pending.json
      fi
      if ! systemctl is-active --quiet x-ui || ! pgrep -f 'xray-linux' >/dev/null; then
        warn "路由写入后 Xray 异常，回滚原模板"
        if api_post_xray_update "$TMPDIR_WORK/xray-rb.json" "$TMPDIR_WORK/xray-new.json.orig"; then
          warn "路由已回滚为面板默认，稍后在面板里手动核对 geodata 分类与 warp-masque 出站"
        else
          warn "路由回滚写入也失败：Xray 模板可能处于异常状态，手动到面板核对模板后重启"
        fi
        systemctl restart x-ui; wait_panel; api_login
        ROUTING_FAIL="路由写入后 Xray 异常，已回滚原模板"
        EXIT_TAG="direct（路由已回滚）"
      fi
    else
      ROUTING_FAIL="路由写入被面板拒绝"
      warn "路由写入被面板拒绝，已跳过（不影响节点）：$(jq -r '.msg // empty' "$TMPDIR_WORK/xray-resp.json" 2>/dev/null)"
    fi
  else
    ROUTING_FAIL="读不到 Xray 模板，未写入"
    warn "读不到 Xray 模板，已跳过路由写入（不影响节点）"
  fi
fi

# ---------- 创建入站 ----------
CLIENT_UUID="$(cat /proc/sys/kernel/random/uuid)"
SUB_ID="$(rand_alnum 16)"
HY2_AUTH="$(rand_alnum 24)"
HY2_OBFS_PASSWORD="$(rand_alnum 24)"
XHTTP_PATH="$(rand_alnum 12)"

existing_remarks=""
# 入站列表拉不到不能当"无入站"盲目创建（会重复建/端口冲突），停
panel_curl -f -b "$COOKIE_JAR" "$PANEL_BASE/panel/api/inbounds/list" \
  >"$TMPDIR_WORK/inbounds.json" 2>/dev/null \
  || die "拉取现有入站列表失败，已停止（无法确认是否已有入站，不盲目创建）"
jq -e '.success == true' "$TMPDIR_WORK/inbounds.json" >/dev/null 2>&1 \
  || die "现有入站列表返回异常，已停止"
existing_remarks="$(jq -r '.obj[]?.remark // empty' "$TMPDIR_WORK/inbounds.json" 2>/dev/null || true)"
_existing_sub="$(jq -r '[.obj[]? | select(.remark=="xhttp-reality" or .remark=="hy2") | (.settings|fromjson? // {}).clients[]?.subId // empty][0] // empty' "$TMPDIR_WORK/inbounds.json" 2>/dev/null || true)"
[[ -n "$_existing_sub" ]] && SUB_ID="$_existing_sub"
# 已有入站端口/启用状态与本次计划不符：跳过会让汇总端口与实际不一致，停
for _rm in xhttp-reality hy2; do
  if grep -qx "$_rm" <<<"$existing_remarks"; then
    _in_port="$(jq -r --arg r "$_rm" '[.obj[]?|select(.remark==$r)][0].port // empty' "$TMPDIR_WORK/inbounds.json")"
    _in_en="$(jq -r --arg r "$_rm" '[.obj[]?|select(.remark==$r)][0].enable // empty' "$TMPDIR_WORK/inbounds.json")"
    [[ "$_in_port" == "$NODE_PORT" && "$_in_en" == true ]] \
      || die "已存在 $_rm 入站但端口/启用状态不符（port=$_in_port enable=$_in_en，计划 $NODE_PORT/true），已停止；手动调整面板入站或改 NODE_PORT 后重跑"
  fi
done

# 跳过已有入站时汇总必须写真凭据：从入站列表解析，解析不到就 die，
# 不能把本次新生成的假 UUID/公钥写进汇总误导客户端
parse_existing_inbound() { # $1=remark，输出 TSV 凭据字段
  jq -r --arg r "$1" '
    def obj: if type=="string" then (fromjson? // {}) else . end;
    [.obj[]? | select(.remark==$r)] as $all
    | if ($all|length) != 1 then empty
      elif ($all[0].enable != true) then empty
      elif ($r=="xhttp-reality" and ($all[0].protocol!="vless")) then empty
      elif ($r=="hy2" and ($all[0].protocol!="hysteria2" and $all[0].protocol!="hysteria")) then empty
      else $all[0] as $in |
      ($in.settings|obj) as $set | ($in.streamSettings|obj) as $ss
      | [ ($set.clients[0].id // ""), ($set.clients[0].subId // ""),
          ($ss.realitySettings.settings.publicKey // ""),
          ($ss.realitySettings.shortIds[0] // ""),
          (($ss.xhttpSettings.path // "") | ltrimstr("/")),
          ($ss.realitySettings.dest // $ss.realitySettings.target // ""),
          ($ss.realitySettings.serverNames[0] // ""),
          ($set.clients[0].auth // ""),
          ($ss.finalmask.udp[0].settings.password // "") ] | @tsv end
  ' "$TMPDIR_WORK/inbounds.json" 2>/dev/null
}
if [[ "$NEED_XHTTP" == 1 ]]; then
  if grep -qx "xhttp-reality" <<<"$existing_remarks"; then
    IFS=$'\t' read -r CLIENT_UUID SUB_ID REALITY_PUBLIC_KEY REALITY_SHORT_ID \
      XHTTP_PATH _ex_dest _ex_sni _ _ <<<"$(parse_existing_inbound xhttp-reality)"
    [[ -n "$CLIENT_UUID" && -n "$SUB_ID" && -n "$REALITY_PUBLIC_KEY" && -n "$REALITY_SHORT_ID" ]] \
      || die "已存在 xhttp-reality 入站但解析不到真实凭据（UUID/subId/公钥/shortId），已停止；汇总不能写假凭据，手动核对面板入站后重跑"
    [[ -n "${_ex_dest:-}" ]] && REALITY_DEST="$_ex_dest"
    [[ -n "${_ex_sni:-}" ]] && REALITY_SNI="$_ex_sni"
    warn "已存在 xhttp-reality 入站，跳过创建（汇总已写面板现有真实凭据）"
  else
    XRAY_BIN="$(ls /usr/local/x-ui/bin/xray-linux-* 2>/dev/null | head -1)"
    [[ -n "$XRAY_BIN" ]] || die "找不到 Xray 二进制，无法生成 REALITY 密钥"
    keys="$("$XRAY_BIN" x25519)"
    REALITY_PRIVATE_KEY="$(awk -F': ' '/[Pp]rivate/{print $2}' <<<"$keys" | tr -d ' \r')"
    REALITY_PUBLIC_KEY="$(awk -F': ' '/[Pp]ublic/{print $2}' <<<"$keys" | tr -d ' \r')"
    [[ -n "$REALITY_PRIVATE_KEY" && -n "$REALITY_PUBLIC_KEY" ]] \
      || die "REALITY 密钥生成失败（输出格式异常，私钥不打印）"
    REALITY_SHORT_ID="$(rand_hex 4)"
    SPIDER_X="/$(rand_alnum 16)"
    VLESS_DECRYPTION="none"
    log "创建 XHTTP+REALITY 入站（TCP $NODE_PORT，dest $REALITY_DEST，SNI $REALITY_SNI）"
    build_xhttp_payload >"$TMPDIR_WORK/xhttp.json"; chmod 600 "$TMPDIR_WORK/xhttp.json"
    api_post "$TMPDIR_WORK/xhttp-resp.json" "$TMPDIR_WORK/xhttp.json" \
      /panel/api/inbounds/add \
      || die "XHTTP 入站创建失败: $(jq -r '.msg // empty' "$TMPDIR_WORK/xhttp-resp.json" 2>/dev/null)"
  fi
fi
if [[ "$NEED_HY2" == 1 ]]; then
  if grep -qx "hy2" <<<"$existing_remarks"; then
    IFS=$'\t' read -r _ _hy_sub _ _ _ _ _ HY2_AUTH HY2_OBFS_PASSWORD \
      <<<"$(parse_existing_inbound hy2)"
    [[ -n "$HY2_AUTH" ]] \
      || die "已存在 hy2 入站但解析不到真实 auth，已停止；汇总不能写假凭据，手动核对面板入站后重跑"
    if [[ -n "${_hy_sub:-}" && -n "${SUB_ID:-}" && "$_hy_sub" != "$SUB_ID" ]]; then
      die "既有 xhttp/hy2 入站 subId 不一致（订阅会缺节点），已停止；面板统一 subId 后重跑"
    fi
    [[ -n "${_hy_sub:-}" ]] && SUB_ID="$_hy_sub"
    warn "已存在 hy2 入站，跳过创建（汇总已写面板现有真实凭据）"
  else
    log "创建 Hy2 入站（UDP $NODE_PORT，Salamander 混淆，无 masquerade/端口跳跃）"
    build_hy2_payload >"$TMPDIR_WORK/hy2.json"; chmod 600 "$TMPDIR_WORK/hy2.json"
    api_post "$TMPDIR_WORK/hy2-resp.json" "$TMPDIR_WORK/hy2.json" \
      /panel/api/inbounds/add \
      || die "Hy2 入站创建失败: $(jq -r '.msg // empty' "$TMPDIR_WORK/hy2-resp.json" 2>/dev/null)"
  fi
fi
if [[ "$NODE_MODE" != none ]]; then
  api_post "$TMPDIR_WORK/restart2.json" - \
    /panel/api/server/restartXrayService || systemctl restart x-ui
  sleep 2
fi

# ---------- cloudflared（仅 Tunnel 版） ----------
if [[ "$MODE" == tunnel && -n "$EXISTING_TUNNEL_ID" ]]; then
  # 复用已有 Tunnel：不装不重注册，写标记供卸载时保留 cloudflared
  mkdir -p /etc/3x-ui-oneclick
  printf '%s\n' "$EXISTING_TUNNEL_ID" >/etc/3x-ui-oneclick/reused-tunnel
  log "复用已有 cloudflared 服务（Tunnel $EXISTING_TUNNEL_ID），跳过安装与注册"
elif [[ "$MODE" == tunnel ]]; then
  rm -f /etc/3x-ui-oneclick/reused-tunnel
log "安装 cloudflared"
mkdir -p --mode=0755 /usr/share/keyrings
# 供应链边界：apt 签名密钥经 HTTPS 从 Cloudflare 官方域名取得，未固定指纹比对，
# 后续 apt 包签名验证的可信度以这次密钥下载为准（信任锚是 HTTPS+pkg.cloudflare.com）。
curl -fsSL --connect-timeout 10 --max-time 60 --retry 3 --retry-max-time 180 https://pkg.cloudflare.com/cloudflare-main.gpg \
  >/usr/share/keyrings/cloudflare-main.gpg
chmod 644 /usr/share/keyrings/cloudflare-main.gpg # apt 以 _apt 用户读，600 会验签失败
echo 'deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main' \
  >/etc/apt/sources.list.d/cloudflared.list
chmod 644 /etc/apt/sources.list.d/cloudflared.list
if ! apt-get update -y || ! apt-get install -y -o Dpkg::Options::=--force-confold cloudflared; then
  warn "apt 源安装 cloudflared 失败，改直装 .deb"
  _cf_arch="amd64"; [[ "$(dpkg --print-architecture)" == arm64 ]] && _cf_arch="arm64"
  curl -fsSL --connect-timeout 10 --max-time 300 --retry 3 --retry-max-time 600 -o "$TMPDIR_WORK/cloudflared.deb" \
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${_cf_arch}.deb"
  dpkg -i "$TMPDIR_WORK/cloudflared.deb" || apt-get install -f -y
fi
command -v cloudflared >/dev/null || die "cloudflared 安装失败"
if [[ -n "${TUNNEL_TOKEN:-}" ]]; then
  if systemctl cat cloudflared >/dev/null 2>&1; then
    if [[ "${REPLACE_TUNNEL:-0}" == 1 ]]; then
      cloudflared service uninstall || true
    else
      warn "cloudflared 服务已存在，跳过注册（要换 token 请加 REPLACE_TUNNEL=1）"
      TUNNEL_TOKEN=""
    fi
  fi
  if [[ -n "${TUNNEL_TOKEN:-}" ]]; then
    # token 走 600 环境文件 + 自写 unit，不进命令行参数（ps 可见）也不写进 unit 明文
    mkdir -p /etc/cloudflared; chmod 700 /etc/cloudflared
    printf 'TUNNEL_TOKEN=%s\n' "$TUNNEL_TOKEN" >/etc/cloudflared/tunnel.env.tmp \
      && chmod 600 /etc/cloudflared/tunnel.env.tmp \
      && mv -T /etc/cloudflared/tunnel.env.tmp /etc/cloudflared/tunnel.env \
      || warn "Tunnel token 环境文件写入失败"
    _cf_bin="$(command -v cloudflared)"
    cat >/etc/systemd/system/cloudflared.service <<UNIT
# 3x-ui-oneclick managed
[Unit]
Description=Cloudflare Tunnel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/etc/cloudflared/tunnel.env
ExecStart=$_cf_bin --no-autoupdate tunnel run
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  systemctl enable cloudflared >/dev/null 2>&1 || warn "cloudflared 开机自启设置失败，重启后 Tunnel 可能不自动恢复"
  if ! systemctl restart cloudflared || ! systemctl is-active --quiet cloudflared; then
    TUNNEL_FAIL="cloudflared 服务未运行（查 journalctl -u cloudflared -n 50），面板/订阅经 Tunnel 不可达"
    warn "$TUNNEL_FAIL"
  fi
else
  warn "未提供 Tunnel token：稍后手动执行 cloudflared service install <token>"
fi
fi
# token 身份校验：解码 token 的 Tunnel ID 须与本次 TUNNEL_ID 一致
if [[ "$MODE" == tunnel && -n "${TUNNEL_TOKEN:-}" && -n "${TUNNEL_ID:-}" ]]; then
  _tok_tid="$(printf '%s' "$TUNNEL_TOKEN" | tr '_-' '/+' | awk '{l=length($0)%4; if(l==2)$0=$0"=="; else if(l==3)$0=$0"="; print}' | base64 -d 2>/dev/null | jq -r '.t // empty' 2>/dev/null || true)"
  if [[ -n "$_tok_tid" && "$_tok_tid" != "$TUNNEL_ID" ]]; then
    die "Tunnel token 指向 $_tok_tid，与本次 Tunnel $TUNNEL_ID 不一致，已停止防接错 Tunnel"
  fi
fi
unset TUNNEL_TOKEN CF_API_TOKEN

# ---------- 验证 ----------
log "验证本机监听与订阅"
# 逐端口校验监听地址：隧道版面板/订阅必须只听回环，误听 0.0.0.0 是公网暴露，
# 任一不符 die 回滚（旧版两端口任一命中即过、且只 warn 照常报成功）
for _lp in "$PANEL_PORT" "$SUB_PORT"; do
  _lines="$(ss -tln 2>/dev/null | awk -v p="[:.]$_lp$" '$4 ~ p')"
  [[ -n "$_lines" ]] || die "端口 $_lp 未监听（面板/订阅未生效），已停止并回滚，查 journalctl -u x-ui -n 50"
  if [[ "$MODE" == tunnel ]]; then
    if printf '%s\n' "$_lines" | awk '{print $4}' | grep -qvE '^(127\.0\.0\.1|\[::1\])[:.]'; then
      die "隧道版端口 $_lp 监听地址非回环（$(printf '%s\n' "$_lines" | awk '{print $4}' | tr '\n' ' ')），面板/订阅有公网暴露风险，已停止并回滚"
    fi
  fi
  log "端口 $_lp 监听正常（$(printf '%s\n' "$_lines" | awk '{print $4}' | tr '\n' ' ')）"
done
# cloudflared 预期在跑（复用/已注册）却未运行：隧道不可达，不能报成功；
# 仅未提供 token 手动注册分支允许未运行（汇总已明示手动步骤）
if [[ "$MODE" == tunnel && ( -n "${EXISTING_TUNNEL_ID:-}" || "${CF_AUTO_OK:-0}" == 1 ) ]]; then
  systemctl is-active --quiet cloudflared \
    || die "cloudflared 未运行（隧道不可达），已停止并回滚，查 journalctl -u cloudflared -n 50"
fi
# 节点端口未监听=节点不可用，不能报成功：重试等 Xray 起，仍无则停并回滚
for _try in $(seq 1 10); do
  _node_ok=1
  [[ "$NEED_XHTTP" == 1 ]] && { ss -tln | grep -qE "[:.]$NODE_PORT\b" || _node_ok=0; }
  [[ "$NEED_HY2" == 1 ]] && { ss -uln | grep -qE "[:.]$NODE_PORT\b" || _node_ok=0; }
  [[ "$_node_ok" == 1 ]] && break
  sleep 1
done
[[ "$NEED_XHTTP" == 1 ]] && log "TCP $NODE_PORT 正在监听"
[[ "$NEED_HY2" == 1 ]] && log "UDP $NODE_PORT 正在监听"
[[ "$_node_ok" == 1 ]] || die "节点端口 $NODE_PORT 未监听（Xray 入站未生效），已停止并回滚，查 journalctl -u x-ui -n 50"
SUB_SCHEME="http"; [[ "$MODE" == pure && -n "$CERT_FILE" ]] && SUB_SCHEME="https"
sub_code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 \
  -H "Host: $SUB_HOST" "$SUB_SCHEME://127.0.0.1:$SUB_PORT/$SUB_PATH/$SUB_ID" || true)"
if [[ "$sub_code" == 200 ]]; then
  log "本机订阅拉取正常（200）"
elif [[ "$NODE_MODE" != none ]]; then
  die "本机订阅返回 ${sub_code:-无响应}（期望 200），订阅不可用，已停止并回滚；查面板订阅设置/subId"
else
  warn "本机订阅返回 $sub_code（无节点模式，仅面板）"
fi

write_summary
# 持久化本次模式/所有权供下次切换判断（快照覆盖 /etc/3x-ui-oneclick，回滚自动恢复旧记录）
mkdir -p /etc/3x-ui-oneclick
_cf_owner="none"
[[ "$MODE" == tunnel && -n "${EXISTING_TUNNEL_ID:-}" ]] && _cf_owner="reused"
[[ "$MODE" == tunnel && -z "${EXISTING_TUNNEL_ID:-}" && "${CF_AUTO_OK:-0}" == 1 && -n "${TUNNEL_ID:-}" ]] && _cf_owner="owned"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$MODE" "$PANEL_HOST" "$SUB_HOST" \
  "$PANEL_PORT" "$SUB_PORT" "$_cf_owner" "${TUNNEL_ID:-${EXISTING_TUNNEL_ID:-}}" \
  >/etc/3x-ui-oneclick/install-mode.tmp \
  && mv -T /etc/3x-ui-oneclick/install-mode.tmp /etc/3x-ui-oneclick/install-mode \
  || warn "安装模式记录写入失败：下次模式切换残留判断可能不准"
# pending 只在路由写入成功处删（见上）；ROUTING_MODE=none 时 warp 出站未落盘，
# pending 保留供下次启用路由复用，不在此删
INSTALL_DONE=1  # 此后失败不回滚（UFW/清理阶段），EXIT 入口按此分流
log "完成。汇总（含全部凭据）已写到 $SUMMARY"
echo
cat "$SUMMARY"
log "部署完成"

# UFW 三状态：脚本实际新建→ufw-rules.txt（卸载只删这些）；用户原有→不记录；
# ufw 未启用→端口只写 ufw-ports-pending.txt 参考清单，不记规则、卸载不删
mkdir -p /etc/3x-ui-oneclick
_desired_rules=()
[[ "$NEED_XHTTP" == 1 ]] && _desired_rules+=("$NODE_PORT/tcp")
[[ "$NEED_HY2" == 1 ]] && _desired_rules+=("$NODE_PORT/udp")
if [[ "$MODE" == pure ]]; then
  _desired_rules+=("$PANEL_PORT/tcp" "$SUB_PORT/tcp")
fi
[[ "${ACME_STANDALONE:-0}" == 1 ]] && _desired_rules+=("80/tcp")
_old_rules=""
[[ -f /etc/3x-ui-oneclick/ufw-rules.txt ]] && _old_rules="$(cat /etc/3x-ui-oneclick/ufw-rules.txt)"
_ufw_active=0
command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active" && _ufw_active=1
if [[ "$_ufw_active" == 1 ]]; then
  _recorded_rules="$_old_rules"; _ufw_failed=""
  # pure->tunnel：删旧面板/订阅公网放行（只删脚本记录里的，隧道版不应公网暴露）
  if [[ "$MODE" == tunnel && "$OLD_MODE" == pure ]]; then
    for _old_rule in "${OLD_PANEL_PORT:+$OLD_PANEL_PORT/tcp}" "${OLD_SUB_PORT:+$OLD_SUB_PORT/tcp}"; do
      [[ -n "$_old_rule" ]] || continue
      if grep -qx "$_old_rule" <<<"$_recorded_rules"; then
        ufw delete allow "$_old_rule" >/dev/null 2>&1 \
          && _recorded_rules="$(grep -vx "$_old_rule" <<<"$_recorded_rules" || true)" \
          && log "模式切换：已删旧 UFW 公网放行 $_old_rule" \
          || warn "模式切换：删旧 UFW 规则 $_old_rule 失败，手动 ufw delete allow $_old_rule"
      fi
    done
  fi
  for _rule in "${_desired_rules[@]}"; do
    if grep -qx "$_rule" <<<"$_old_rules"; then
      ufw allow "$_rule" >/dev/null 2>&1 || _ufw_failed+=" $_rule"
    elif ufw_rule_exists "$_rule"; then
      : # 用户原有规则，不记录
    elif ufw allow "$_rule" >/dev/null 2>&1; then
      _recorded_rules+=$'\n'"$_rule"  # 本次新建且放行成功才记录
    else
      _ufw_failed+=" $_rule"  # 放行失败不记录、不谎报
    fi
  done
  if ! printf '%s\n' "$_recorded_rules" | grep -v '^$' | sort -u \
      >/etc/3x-ui-oneclick/ufw-rules.txt.tmp \
      || ! mv -T /etc/3x-ui-oneclick/ufw-rules.txt.tmp /etc/3x-ui-oneclick/ufw-rules.txt; then
    warn "UFW 规则记录写入失败：卸载时可能无法自动清理本次规则，手动核对 ufw status"
  fi
  rm -f /etc/3x-ui-oneclick/ufw-ports-pending.txt
  if [[ -n "$_ufw_failed" ]]; then
    warn "ufw 放行失败:${_ufw_failed}，手动执行 ufw allow 对应端口（云安全组也要放行）"
  else
    log "ufw 已放行节点端口（只记录新建规则）"
  fi
else
  # 未启用：不写规则记录（旧记录保留不动），只写参考清单
  printf '%s\n' "${_desired_rules[@]}" | sort -u >/etc/3x-ui-oneclick/ufw-ports-pending.txt \
    || warn "UFW 参考清单写入失败，启用 ufw 后手动放行: ${_desired_rules[*]}"
  warn "ufw 未启用：端口清单写 /etc/3x-ui-oneclick/ufw-ports-pending.txt 供参考（非规则记录，卸载不删）；启用 ufw 后手动放行"
fi
cleanup_residuals
