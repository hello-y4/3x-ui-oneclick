#!/usr/bin/env bash
# =============================================================================
# Xray 内核一键节点脚本（无面板版）
#
#   节点：XHTTP+REALITY（TCP）/ Hysteria2（UDP），可单选或全选，各自端口，灰云直连
#   出口默认 warp-masque（脚本直连 Cloudflare 注册 WARP 设备，无需面板）；
#   完整路由 9 条：国内 DNS/HTTPDNS 拦截 -> 私有 IP/广告/BT 拦截 ->
#   CN 域名/IP 直连 -> STUN/TURN 走 warp-masque -> TCP+UDP 兜底走 warp-masque。
#   出口选直连时兜底改 direct。Geodata 每天 04:00 自动更新（Loyalsoldier）。
#   装完打印订阅：v2rayN 链接 + Clash/Mihomo 完整配置（含分流规则），
#   并内置订阅短链服务（自定义端口+路径，v2rayN/Clash 两条，有真证书走 HTTPS）。
#   没有面板；汇总写 /root/xray-node-summary.txt（600），
#   Clash 配置写 /root/xray-node-clash.yaml。
#
# 用法：
#   sudo bash install-xray-node.sh            # 交互输入
#   sudo bash install-xray-node.sh --dry-run  # 只打印计划
#   bash install-xray-node.sh --self-test     # 本地自检（需 jq）
# 无人值守示例：
#   DOMAIN=example.com NODE_SUB=node CF_API_TOKEN=xxx ASSUME_YES=1 \
#   sudo -E bash install-xray-node.sh
#
# 环境变量：
#   DOMAIN        根域名（回车/不填 = 用公网 IP 直连，自动申请 IP 证书）
#   NODE_SUB      节点子域名前缀（回车随机生成）
#   NODE_MODE     both | xhttp | hy2，默认 both（菜单可选单节点）
#   XHTTP_PORT    XHTTP 端口（TCP），默认 443
#   HY2_PORT      Hy2 端口（UDP），默认与 XHTTP 同端口；填别的就是双端口
#   HY2_HOPPING   Hy2 端口跳跃 on | off，默认 off
#   HY2_HOP_RANGE 跳跃端口段，默认 20000-30000（不能包含 HY2_PORT）
#   REALITY_SNI   只填 SNI 域名，目标自动识别为 域名:443（填 域名:端口 可改目标端口）
#   REALITY_DEST  可选，预设目标 域名:端口（给了就不再问 SNI）
#   WARP_MODE     出口 warp-masque | direct（直连），默认 warp-masque
#   ROUTING_MODE  full | none，默认 full
#   XRAY_VERSION  默认 latest，可填 v26.12.22
#   SUB_MODE      订阅短链服务 on | off，默认 on
#   SUB_PORT      订阅端口（回车随机分配）
#   SUB_PATH      v2rayN 短链路径（自定义 / 回车随机 16 位）
#   CLASH_SUB_PATH Clash 短链路径（自定义 / 回车默认 <SUB_PATH>-clash）
#   CF_API_TOKEN  Cloudflare API token（可跳过）。权限 Zone Read + DNS Edit；
#                 给了就自动建灰云 A 记录 + DNS 验证签证书
#   ACME_EMAIL/PUBLIC_IP/RECONFIGURE/ASSUME_YES
#
# 仍需手动：云安全组放行节点端口 TCP+UDP（无 token 且用域名时还要放行
# TCP 80 给证书验证；域名 A 记录灰云指向本机）。
# =============================================================================
set -Eeuo pipefail

SCRIPT_VERSION="0.4.5"
DRY_RUN=0
SELF_TEST=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --self-test) SELF_TEST=1 ;;
    -h|--help) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数: $arg（--help 查看用法）" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# 交互界面配色（非终端输出时自动关闭，不污染日志）
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m' C_BOLD=$'\033[1m' C_DIM=$'\033[2m'
  C_CYAN=$'\033[1;36m' C_GREEN=$'\033[1;32m' C_YELLOW=$'\033[1;33m' C_RED=$'\033[1;31m'
else
  C_RESET="" C_BOLD="" C_DIM="" C_CYAN="" C_GREEN="" C_YELLOW="" C_RED=""
fi
ui_line()  { printf '%s━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%s\n' "$C_CYAN" "$C_RESET"; }
ui_title() { printf '\n'; ui_line; printf '  %s%s%s\n' "$C_BOLD" "$1" "$C_RESET"; ui_line; }
ui_ask() { printf '  %s›%s %s%s%s' "$C_CYAN" "$C_RESET" "$C_BOLD" "$1" "$C_RESET"; }
ui_opt() { # $1=编号 $2=标题 $3=说明 $4=徽标(可空) $5=编号颜色(默认黄)
  printf '  %s[%s]%s %s%s%s' "${5:-$C_YELLOW}" "$1" "$C_RESET" "$C_BOLD" "$2" "$C_RESET"
  [[ -n "${4:-}" ]] && printf ' %s（%s）%s' "$C_GREEN" "$4" "$C_RESET"
  printf '\n'
  if [[ -n "${3:-}" ]]; then printf '      %s%s%s\n' "$C_DIM" "$3" "$C_RESET"; fi
  return 0
}

rand_alnum() { # $1=长度（不用 tr|head，避免 pipefail 下 SIGPIPE）
  local chars="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" out="" i
  for ((i=0; i<$1; i++)); do out+="${chars:RANDOM%62:1}"; done
  printf '%s' "$out"
}
rand_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

INSTALL_DIR="/usr/local/xray-node"
CONFIG_DIR="/etc/xray-node"
CERT_DIR="$CONFIG_DIR/cert"
SUMMARY="/root/xray-node-summary.txt"
CLASH_FILE="/root/xray-node-clash.yaml"

# ---------- 配置生成（self-test 与正式运行共用，依赖全局变量） ----------
build_routing_rules() { # $1=出口标签 warp-masque|direct
  jq -n --arg exit "$1" '
  [
    {type: "field", comment: "拦截53,853端口",
     ip: ["geoip:cn"], port: "53,853", network: "tcp,udp",
     outboundTag: "blocked"},
    {type: "field", comment: "拦截国内DNS",
     domain: ["geosite:category-httpdns-cn"], outboundTag: "blocked"},
    {type: "field", comment: "拦截私有 IP",
     ip: ["geoip:private"], outboundTag: "blocked"},
    {type: "field", comment: "拦截广告",
     domain: ["geosite:category-ads-all"], outboundTag: "blocked"},
    {type: "field", comment: "拦截 BT 下载",
     protocol: ["bittorrent"], outboundTag: "blocked"},
    {type: "field", comment: "国内域名直连",
     domain: ["geosite:cn", "regexp:.*\\.cn$"], outboundTag: "direct"},
    {type: "field", comment: "国内IP直连",
     ip: ["geoip:cn"], outboundTag: "direct"},
    {type: "field",
     comment: (if $exit == "warp-masque" then "语音/STUN 走 WARP" else "语音/STUN 直连" end),
     network: "udp", port: "3478,5349,19302-19309", outboundTag: $exit},
    {type: "field",
     comment: (if $exit == "warp-masque" then "兜底走 WARP" else "兜底直连" end),
     network: "tcp,udp", outboundTag: $exit}
  ]'
}

build_geodata_config() {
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

# 由 WARP 注册结果 JSON 生成 warp-masque 出站（$1=注册结果文件）
build_warp_outbound() {
  jq '
    (.endpoint // "162.159.198.2") as $ep
    | {
        tag: "warp-masque", protocol: "masque",
        settings: {address: $ep, port: 443,
                   remoteDNS: ["1.1.1.1", "2606:4700:4700::1111"]},
        streamSettings: {
          network: "masque", method: "masque", security: "tls",
          masqueSettings: {warp: {
            privateKey: .privateKey,
            publicKey: .publicKey,
            address: [.address[]
              | if contains("/") then .
                elif contains(":") then . + "/128" else . + "/32" end]
          }},
          tlsSettings: {serverName: "consumer-masque.cloudflareclient.com",
                        alpn: ["h3"], fingerprint: "chrome"}
        }
      }' "$1"
}

# 完整 Xray 配置。$1=warp 出站文件（可空）；出口标签由 EXIT_TAG 决定，
# 没有 warp 出站时 EXIT_TAG 必须是 direct，路由里不许出现 warp-masque。
build_xray_config() {
  local warp_file="${1:-}"
  local warp_json='[]'
  [[ -n "$warp_file" && -f "$warp_file" ]] && warp_json="[$(cat "$warp_file")]"
  jq -n \
    --arg uuid "$CLIENT_UUID" --arg target "$REALITY_DEST" --arg sni "$REALITY_SNI" \
    --arg priv "$REALITY_PRIVATE_KEY" --arg sid "$REALITY_SHORT_ID" \
    --arg path "/$XHTTP_PATH" --arg host "$NODE_HOST" \
    --arg auth "$HY2_AUTH" --arg obfs "$HY2_OBFS_PASSWORD" \
    --arg cert "$CERT_DIR/fullchain.pem" --arg key "$CERT_DIR/key.pem" \
    --argjson xhttpPort "${XHTTP_PORT:-443}" --argjson hy2Port "${HY2_PORT:-443}" \
    --argjson needXhttp "${NEED_XHTTP:-1}" --argjson needHy2 "${NEED_HY2:-1}" \
    --argjson warpOutbounds "$warp_json" \
    --argjson rules "$(build_routing_rules "$EXIT_TAG")" \
    --argjson geodata "$(build_geodata_config)" \
    --arg routingMode "$ROUTING_MODE" '
  {
    log: {loglevel: "warning"},
    inbounds: (
      (if $needXhttp == 1 then [{
        tag: "xhttp-in", listen: "0.0.0.0", port: $xhttpPort, protocol: "vless",
        settings: {clients: [{id: $uuid, flow: "", email: "user1"}],
                   decryption: "none", fallbacks: []},
        streamSettings: {
          network: "xhttp", security: "reality",
          realitySettings: {show: false, xver: 0, target: $target,
                            serverNames: [$sni], privateKey: $priv,
                            shortIds: [$sid]},
          xhttpSettings: {path: $path, host: "", mode: "auto"}
        },
        sniffing: {enabled: true,
                   destOverride: ["http", "tls", "quic", "fakedns"],
                   metadataOnly: false, routeOnly: false}
      }] else [] end)
      + (if $needHy2 == 1 then [{
        tag: "hy2-in", listen: "0.0.0.0", port: $hy2Port, protocol: "hysteria",
        settings: {version: 2, clients: [{auth: $auth, email: "user1"}]},
        streamSettings: {
          network: "hysteria", security: "tls",
          hysteriaSettings: {version: 2, auth: "", udpIdleTimeout: 60},
          tlsSettings: {
            serverName: $host, alpn: ["h3"], minVersion: "1.2",
            maxVersion: "1.3",
            certificates: [{certificateFile: $cert, keyFile: $key}]
          },
          finalmask: {udp: [{type: "salamander", settings: {password: $obfs}}]}
        },
        sniffing: {enabled: true,
                   destOverride: ["http", "tls", "quic", "fakedns"],
                   metadataOnly: false, routeOnly: false}
      }] else [] end)
    ),
    outbounds: (
      [{tag: "direct", protocol: "freedom"},
       {tag: "blocked", protocol: "blackhole"}]
      + $warpOutbounds
    ),
    routing: {
      domainStrategy: "IPIfNonMatch",
      rules: (if $routingMode == "full" then $rules
              else [$rules[-1]] end)
    }
  }
  + (if $routingMode == "full" then {geodata: $geodata} else {} end)'
}

build_vless_link() {
  printf 'vless://%s@%s:%s?encryption=none&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=xhttp&path=%%2F%s&mode=auto#xhttp-reality' \
    "$CLIENT_UUID" "$NODE_HOST" "${XHTTP_PORT:-443}" "$REALITY_SNI" \
    "$REALITY_PUBLIC_KEY" "$REALITY_SHORT_ID" "$XHTTP_PATH"
}
build_hy2_link() {
  local mport=""
  [[ "${HY2_HOPPING:-off}" == on && -n "${HY2_HOP_RANGE:-}" ]] && mport="&mport=$HY2_HOP_RANGE"
  printf 'hy2://%s@%s:%s?obfs=salamander&obfs-password=%s&sni=%s&alpn=h3&insecure=%s%s#hy2' \
    "$HY2_AUTH" "$NODE_HOST" "${HY2_PORT:-443}" "$HY2_OBFS_PASSWORD" \
    "$NODE_HOST" "${HY2_INSECURE:-0}" "$mport"
}

# Clash/Mihomo 完整配置：节点 + 现用分流规则（策略组 include-all 纳入节点）
build_clash_yaml() {
  echo "proxies:"
  if [[ "${NEED_XHTTP:-1}" == 1 ]]; then
  cat <<EOF
  - name: "xhttp-reality"
    type: vless
    server: $NODE_HOST
    port: ${XHTTP_PORT:-443}
    uuid: $CLIENT_UUID
    network: xhttp
    tls: true
    udp: true
    servername: $REALITY_SNI
    client-fingerprint: chrome
    reality-opts:
      public-key: $REALITY_PUBLIC_KEY
      short-id: "$REALITY_SHORT_ID"
    xhttp-opts:
      path: /$XHTTP_PATH
      mode: auto
EOF
  fi
  if [[ "${NEED_HY2:-1}" == 1 ]]; then
  cat <<EOF
  - name: "hy2"
    type: hysteria2
    server: $NODE_HOST
    port: ${HY2_PORT:-443}
    password: $HY2_AUTH
    obfs: salamander
    obfs-password: $HY2_OBFS_PASSWORD
    sni: $NODE_HOST
    alpn:
      - h3
    skip-cert-verify: $([[ "${HY2_INSECURE:-0}" == 1 ]] && echo true || echo false)
EOF
    if [[ "${HY2_HOPPING:-off}" == on && -n "${HY2_HOP_RANGE:-}" ]]; then
      echo "    ports: \"$HY2_HOP_RANGE\""
    fi
  fi
  echo
  cat <<'YAML'
# ============================================================
# Mihomo 规则配置（xray-node 脚本生成，节点在文件开头 proxies）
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
    - "+.xmwav.net"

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
  - DOMAIN-SUFFIX,xmwav.net,DIRECT
  - DOMAIN-SUFFIX,apple.com,DIRECT
  - DOMAIN-SUFFIX,microsoft.com,DIRECT
  - DOMAIN-SUFFIX,dnshe.com,DIRECT
  
  # 避免被国内规则集误判直连
  - DOMAIN-SUFFIX,browserleaks.com,🚀 节点选择
  

  # 国内域名 / 国内 IP 直连
  - GEOSITE,private,DIRECT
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

# 订阅短链服务（python3 标准库，只认两条精确路径，其余 404，不记访问日志）
build_sub_server_py() {
  cat <<'PYEOF'
import os, ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ["SUB_PORT"])
ROUTES = {
    "/" + os.environ["SUB_PATH"]: (os.environ["SUB_FILE"], "text/plain; charset=utf-8"),
    "/" + os.environ["CLASH_SUB_PATH"]: (os.environ["CLASH_SERVE_FILE"], "text/yaml; charset=utf-8"),
}

class Handler(BaseHTTPRequestHandler):
    def _serve(self, head_only=False):
        route = ROUTES.get(self.path.split("?", 1)[0])
        if route is None:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        try:
            with open(route[0], "rb") as f:
                body = f.read()
        except OSError:
            self.send_response(500)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", route[1])
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if not head_only:
            self.wfile.write(body)
    def do_GET(self):
        self._serve()
    def do_HEAD(self):
        self._serve(head_only=True)
    def log_message(self, *args):
        pass

server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
cert = os.environ.get("SUB_CERT", "")
key = os.environ.get("SUB_KEY", "")
if cert and key:
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
server.serve_forever()
PYEOF
}

if [[ "$SELF_TEST" == 1 ]]; then
  command -v jq >/dev/null || die "self-test 需要 jq"
  CLIENT_UUID="00000000-0000-4000-8000-000000000000"
  NODE_HOST="node.example.com" XHTTP_PORT=443 HY2_PORT=8443 NEED_XHTTP=1 NEED_HY2=1
  REALITY_DEST="aws.amazon.com:443" REALITY_SNI="aws.amazon.com"
  REALITY_PRIVATE_KEY="priv" REALITY_PUBLIC_KEY="pub" REALITY_SHORT_ID="abcd1234"
  XHTTP_PATH="testpath" HY2_AUTH="testauth" HY2_OBFS_PASSWORD="testobfs"
  ROUTING_MODE="full" EXIT_TAG="direct"
  build_xray_config "" | jq -e '
    (.inbounds | length) == 2
    and .inbounds[0].streamSettings.network == "xhttp"
    and .inbounds[0].streamSettings.realitySettings.target == "aws.amazon.com:443"
    and .inbounds[1].protocol == "hysteria"
    and .inbounds[1].settings.version == 2
    and .inbounds[1].streamSettings.finalmask.udp[0].type == "salamander"
    and (.routing.rules | length) == 9
    and .routing.rules[-1].outboundTag == "direct"
    and .geodata.cron == "0 4 * * *"
    and ([.outbounds[].tag] | index("warp-masque") | not)' >/dev/null
  _warp_tmp="$(mktemp)"
  echo '{"privateKey":"priv","publicKey":"pub","address":["172.16.0.2","2606:4700:110::2"],"endpoint":"162.159.198.2"}' >"$_warp_tmp"
  EXIT_TAG="warp-masque"
  build_warp_outbound "$_warp_tmp" >"$_warp_tmp.out"
  build_xray_config "$_warp_tmp.out" | jq -e '
    ([.outbounds[].tag] | index("warp-masque") != null)
    and .routing.rules[-1].outboundTag == "warp-masque"' >/dev/null
  rm -f "$_warp_tmp" "$_warp_tmp.out"
  ROUTING_MODE="none" EXIT_TAG="direct"
  build_xray_config "" | jq -e '(.routing.rules | length) == 1
    and (has("geodata") | not)' >/dev/null
  build_vless_link | grep 'type=xhttp&path=%2Ftestpath' >/dev/null
  build_hy2_link | grep 'obfs=salamander' >/dev/null
  build_clash_yaml | grep 'name: "xhttp-reality"' >/dev/null
  build_clash_yaml | grep 'type: hysteria2' >/dev/null
  build_clash_yaml | grep 'MATCH,🐟 漏网之鱼' >/dev/null
  build_clash_yaml | grep 'port: 8443' >/dev/null
  NEED_HY2=0
  build_xray_config "" | jq -e '(.inbounds | length) == 1
    and .inbounds[0].tag == "xhttp-in"' >/dev/null
  build_clash_yaml | grep 'name: "xhttp-reality"' >/dev/null
  if build_clash_yaml | grep 'type: hysteria2' >/dev/null; then
    die "self-test 失败：单 XHTTP 时 Clash 不应有 hy2"
  fi
  NEED_XHTTP=0 NEED_HY2=1
  build_xray_config "" | jq -e '(.inbounds | length) == 1
    and .inbounds[0].tag == "hy2-in" and .inbounds[0].port == 8443' >/dev/null
  NEED_XHTTP=1
  if command -v python3 >/dev/null; then
    _sub_tmp="$(mktemp)"
    build_sub_server_py >"$_sub_tmp"
    python3 -m py_compile "$_sub_tmp" || die "self-test 失败：订阅服务 python 语法"
    rm -f "$_sub_tmp"
  fi
  bash -n "$0"
  log "self-test 通过：Xray 配置、路由、Geodata、warp-masque 出站、订阅链接、Clash 配置、订阅短链服务、语法均正常"
  exit 0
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
prompt_yn() { # $1=变量名 $2=标题 $3=y说明 $4=n说明 $5=y时值 $6=n时值 $7=默认 y|n（默认 y）
  local var="$1" text="$2" ytext="$3" ntext="$4" yval="$5" nval="$6" def="${7:-y}" val=""
  if [[ -n "${!var:-}" ]]; then return; fi
  if [[ -t 0 ]]; then
    while true; do
      ui_ask "$text"
      if [[ "$def" == y ]]; then
        printf '  %s[y]%s %s %s（默认）%s  %s[n]%s %s: ' \
          "$C_GREEN" "$C_RESET" "$ytext" "$C_GREEN" "$C_RESET" \
          "$C_YELLOW" "$C_RESET" "$ntext"
      else
        printf '  %s[y]%s %s  %s[n]%s %s %s（默认）%s: ' \
          "$C_GREEN" "$C_RESET" "$ytext" \
          "$C_YELLOW" "$C_RESET" "$ntext" "$C_GREEN" "$C_RESET"
      fi
      read -r val || true
      case "${val:-$def}" in
        y|Y) printf -v "$var" '%s' "$yval"; return ;;
        n|N) printf -v "$var" '%s' "$nval"; return ;;
        *) printf '  %s请输入 y 或 n%s\n' "$C_RED" "$C_RESET" ;;
      esac
    done
  fi
  if [[ "$def" == y ]]; then printf -v "$var" '%s' "$yval"; else printf -v "$var" '%s' "$nval"; fi
}

ui_title "Xray 节点搭建（无面板，XHTTP + Hy2）"
prompt DOMAIN "根域名（如 example.com，回车用公网 IP）" ""
DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN%/}"
IP_MODE=0
if [[ -z "$DOMAIN" ]]; then
  IP_MODE=1
  if [[ -z "${PUBLIC_IP:-}" ]]; then
    PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
    [[ -n "$PUBLIC_IP" ]] || PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://icanhazip.com || true)"
  fi
  [[ "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "探测不到公网 IPv4，请用 PUBLIC_IP= 指定"
  NODE_HOST="$PUBLIC_IP"
  log "IP 直连模式: $PUBLIC_IP（自动申请 IP 证书，失败回退自签）"
else
  [[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "域名格式不对: $DOMAIN"
  if [[ -z "${NODE_SUB:-}" && -t 0 ]]; then
    ui_ask "节点子域名前缀"
    printf ' %s（自定义输入 / 回车随机生成）%s: ' "$C_DIM" "$C_RESET"
    read -r NODE_SUB || true
  fi
  if [[ -z "${NODE_SUB:-}" ]]; then
    _chars="abcdefghijklmnopqrstuvwxyz0123456789" NODE_SUB=""
    for _i in 1 2 3 4 5 6; do NODE_SUB+="${_chars:RANDOM%36:1}"; done
    [[ "$NODE_SUB" =~ ^[0-9] ]] && NODE_SUB="a${NODE_SUB:1}"
    printf '      %s→ 随机前缀: %s%s\n' "$C_GREEN" "$NODE_SUB" "$C_RESET"
  fi
  [[ "$NODE_SUB" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] \
    || die "子域名前缀不合法: $NODE_SUB"
  NODE_HOST="$NODE_SUB.$DOMAIN"
fi

if [[ -z "${NODE_MODE:-}" && -t 0 ]]; then
  ui_title "请选择节点模式"
  ui_opt 1 "单一 XHTTP+REALITY" "TCP"
  ui_opt 2 "单一 Hysteria2" "UDP"
  ui_opt 3 "全选（XHTTP + Hy2）" "" "默认" "$C_GREEN"
  ui_line
  while true; do
    ui_ask "输入 1/2/3"
    printf ' %s[3]%s: ' "$C_GREEN" "$C_RESET"
    read -r _node_ans || true
    case "${_node_ans:-3}" in
      1) NODE_MODE="xhttp"; break ;;
      2) NODE_MODE="hy2"; break ;;
      3) NODE_MODE="both"; break ;;
      *) printf '  %s只能选 1/2/3，重新输入%s\n' "$C_RED" "$C_RESET" ;;
    esac
  done
fi
NODE_MODE="${NODE_MODE:-both}"
case "$NODE_MODE" in both|xhttp|hy2) ;; *) die "NODE_MODE 只能是 both/xhttp/hy2" ;; esac
NEED_XHTTP=0; [[ "$NODE_MODE" == both || "$NODE_MODE" == xhttp ]] && NEED_XHTTP=1
NEED_HY2=0; [[ "$NODE_MODE" == both || "$NODE_MODE" == hy2 ]] && NEED_HY2=1

# 端口占用检测（首次安装时用；重装时端口是自己的服务占着，不检测）
port_in_use() { # $1=tcp|udp $2=端口
  [[ -x "$INSTALL_DIR/xray" ]] && return 1
  command -v python3 >/dev/null || return 1
  python3 - "$1" "$2" <<'PYEOF' 2>/dev/null
import socket, sys
proto, port = sys.argv[1], int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
try:
    s.bind(("0.0.0.0", port))
except OSError:
    sys.exit(0)
s.close()
sys.exit(1)
PYEOF
}
prompt_port() { # $1=变量名 $2=提示 $3=默认值（默认 443） $4=协议 tcp|udp
  local var="$1" text="$2" def="${3:-443}" proto="${4:-tcp}"
  if [[ -n "${!var:-}" ]]; then return; fi
  while true; do
    prompt "$var" "$text" "$def"
    if [[ "${!var}" =~ ^[0-9]+$ ]] && (( ${!var} >= 1 && ${!var} <= 65535 )); then
      if port_in_use "$proto" "${!var}"; then
        printf '  %s%s %s 已被占用，换一个端口%s\n' "$C_RED" "${proto^^}" "${!var}" "$C_RESET"
      else
        break
      fi
    else
      printf '  %s端口不合法，重新输入%s\n' "$C_RED" "$C_RESET"
    fi
    printf -v "$var" '%s' ""
    [[ -t 0 ]] || die "$var 不合法或已被占用"
  done
}
[[ "$NEED_XHTTP" == 1 ]] && prompt_port XHTTP_PORT "XHTTP 端口（TCP）" 443 tcp
if [[ "$NEED_HY2" == 1 && "$NEED_XHTTP" == 1 ]]; then
  prompt_port HY2_PORT "Hy2 端口（UDP，回车与 XHTTP 同端口，填别的就是双端口）" "$XHTTP_PORT" udp
elif [[ "$NEED_HY2" == 1 ]]; then
  prompt_port HY2_PORT "Hy2 端口（UDP）" 443 udp
fi
if [[ "$NEED_HY2" == 1 ]]; then
  prompt_yn HY2_HOPPING "Hy2 端口跳跃" "开启" "关闭" "on" "off" "n"
  if [[ "$HY2_HOPPING" == on && -z "${HY2_HOP_RANGE:-}" ]]; then
    while true; do
      prompt HY2_HOP_RANGE "跳跃端口段（起始-结束）" "20000-30000"
      if [[ "$HY2_HOP_RANGE" =~ ^([0-9]+)-([0-9]+)$ ]] \
         && (( BASH_REMATCH[1] >= 1024 && BASH_REMATCH[2] <= 65535 && BASH_REMATCH[1] < BASH_REMATCH[2] )) \
         && (( HY2_PORT < BASH_REMATCH[1] || HY2_PORT > BASH_REMATCH[2] )); then
        break
      fi
      printf '  %s端口段不合法或包含 Hy2 端口 %s，重新输入%s\n' "$C_RED" "$HY2_PORT" "$C_RESET"
      HY2_HOP_RANGE=""
      [[ -t 0 ]] || die "HY2_HOP_RANGE 不合法"
    done
  fi
else
  HY2_HOPPING="off"
fi
XHTTP_PORT="${XHTTP_PORT:-443}"
HY2_PORT="${HY2_PORT:-443}"
if [[ "$NEED_XHTTP" == 1 ]]; then
  # 只填 SNI，目标自动识别：域名 -> 域名:443；填 域名:端口 则目标用该端口
  if [[ -z "${REALITY_DEST:-}" ]]; then
    prompt REALITY_SNI "REALITY SNI（目标自动用 域名:443）" "aws.amazon.com"
    REALITY_SNI="${REALITY_SNI#https://}"; REALITY_SNI="${REALITY_SNI#http://}"
    REALITY_SNI="${REALITY_SNI%/}"
    if [[ "$REALITY_SNI" == *:* ]]; then
      REALITY_DEST="$REALITY_SNI"
      REALITY_SNI="${REALITY_SNI%:*}"
    else
      REALITY_DEST="$REALITY_SNI:443"
    fi
  else
    [[ "$REALITY_DEST" == *:* ]] || REALITY_DEST="$REALITY_DEST:443"
    REALITY_SNI="${REALITY_SNI:-${REALITY_DEST%:*}}"
  fi
else
  REALITY_DEST="${REALITY_DEST:-aws.amazon.com:443}"
  REALITY_SNI="${REALITY_SNI:-aws.amazon.com}"
fi
prompt_yn WARP_MODE "出口" "warp-masque" "直连" "warp-masque" "direct"
prompt_yn ROUTING_MODE "服务端路由" "完整写入" "不写" "full" "none"
prompt_yn SUB_MODE "订阅短链" "开启（自定义端口+路径）" "不开" "on" "off"
if [[ "$SUB_MODE" == on ]]; then
  if [[ -z "${SUB_PORT:-}" ]]; then
    while true; do
      ui_ask "订阅端口"
      printf ' %s（自定义填数字 / 回车随机分配）%s: ' "$C_DIM" "$C_RESET"
      _sub_port_ans=""
      [[ -t 0 ]] && { read -r _sub_port_ans || true; }
      if [[ -n "$_sub_port_ans" ]]; then
        SUB_PORT="$_sub_port_ans"
      else
        while true; do
          SUB_PORT=$(( (RANDOM % 40000) + 20000 ))
          [[ "$NEED_XHTTP" == 1 && "$SUB_PORT" == "$XHTTP_PORT" ]] && continue
          port_in_use tcp "$SUB_PORT" && continue
          break
        done
        printf '      %s→ 随机端口: %s%s\n' "$C_GREEN" "$SUB_PORT" "$C_RESET"
      fi
      if [[ "$SUB_PORT" =~ ^[0-9]+$ ]] && (( SUB_PORT >= 1024 && SUB_PORT <= 65535 )); then
        if [[ "$NEED_XHTTP" == 1 && "$SUB_PORT" == "$XHTTP_PORT" ]]; then
          printf '  %s订阅端口不能和 XHTTP 端口重复（都是 TCP %s），重新输入%s\n' "$C_RED" "$XHTTP_PORT" "$C_RESET"
        elif port_in_use tcp "$SUB_PORT"; then
          printf '  %sTCP %s 已被占用，换一个端口%s\n' "$C_RED" "$SUB_PORT" "$C_RESET"
        else
          break
        fi
      else
        printf '  %s端口不合法（1024-65535），重新输入%s\n' "$C_RED" "$C_RESET"
      fi
      SUB_PORT=""
      [[ -t 0 ]] || die "SUB_PORT 不合法"
    done
  fi
  if [[ -z "${SUB_PATH:-}" && -t 0 ]]; then
    ui_ask "v2rayN 短链路径"
    printf ' %s（自定义输入 / 回车随机生成）%s: ' "$C_DIM" "$C_RESET"
    read -r SUB_PATH || true
  fi
  if [[ -z "${SUB_PATH:-}" ]]; then
    SUB_PATH="$(rand_alnum 16)"
    printf '      %s→ 随机路径: /%s%s\n' "$C_GREEN" "$SUB_PATH" "$C_RESET"
  fi
  SUB_PATH="${SUB_PATH#/}"; SUB_PATH="${SUB_PATH%/}"
  prompt CLASH_SUB_PATH "Clash 短链路径（自定义输入 / 回车默认）" "$SUB_PATH-clash"
  CLASH_SUB_PATH="${CLASH_SUB_PATH#/}"; CLASH_SUB_PATH="${CLASH_SUB_PATH%/}"
fi
XRAY_VERSION="${XRAY_VERSION:-latest}"
if [[ "$NEED_HY2" == 1 && "$IP_MODE" == 0 ]]; then
  prompt ACME_EMAIL "acme.sh 邮箱" "admin@$DOMAIN"
elif [[ "$NEED_HY2" == 1 ]]; then
  # IP 模式邮箱不能是 admin@IP（LE 会报 invalidContact），回车不填也可以
  prompt ACME_EMAIL "acme.sh 邮箱（回车不填）" ""
fi
[[ "$IP_MODE" == 1 ]] || prompt_secret CF_API_TOKEN "Cloudflare API token（Zone Read + DNS Edit）"

case "$WARP_MODE" in
  warp-masque|masque) WARP_MODE="warp-masque" ;;
  direct|none|直连) WARP_MODE="direct" ;;
  *) die "出口只能选 warp-masque 或 direct（直连）" ;;
esac
case "$ROUTING_MODE" in full|none) ;; *) die "ROUTING_MODE 只能是 full/none" ;; esac
case "$SUB_MODE" in on|off) ;; *) die "SUB_MODE 只能是 on/off" ;; esac
case "$HY2_HOPPING" in on|off) ;; *) die "HY2_HOPPING 只能是 on/off" ;; esac
if [[ "$HY2_HOPPING" == on ]]; then
  HY2_HOP_RANGE="${HY2_HOP_RANGE:-20000-30000}"
  [[ "$HY2_HOP_RANGE" =~ ^([0-9]+)-([0-9]+)$ ]] || die "跳跃端口段格式应为 起始-结束，如 20000-30000"
  _hop_lo="${BASH_REMATCH[1]}"; _hop_hi="${BASH_REMATCH[2]}"
  (( _hop_lo >= 1024 && _hop_hi <= 65535 && _hop_lo < _hop_hi )) \
    || die "跳跃端口段不合法: $HY2_HOP_RANGE（1024-65535，起始小于结束）"
  (( HY2_PORT < _hop_lo || HY2_PORT > _hop_hi )) \
    || die "跳跃端口段不能包含 Hy2 端口 $HY2_PORT"
fi
if [[ "$SUB_MODE" == on ]]; then
  [[ "$SUB_PORT" =~ ^[0-9]+$ ]] && (( SUB_PORT >= 1024 && SUB_PORT <= 65535 )) \
    || die "订阅端口不合法: $SUB_PORT"
  [[ "$NEED_XHTTP" == 0 || "$SUB_PORT" != "$XHTTP_PORT" ]] \
    || die "订阅端口不能和 XHTTP 端口相同（都是 TCP）"
  [[ "$SUB_PATH" =~ ^[A-Za-z0-9_-]+$ ]] || die "短链路径只能是字母、数字、-、_"
  [[ "$CLASH_SUB_PATH" =~ ^[A-Za-z0-9_-]+$ ]] || die "Clash 短链路径只能是字母、数字、-、_"
  [[ "$SUB_PATH" != "$CLASH_SUB_PATH" ]] || die "两条短链路径不能相同"
fi
[[ "$XRAY_VERSION" == latest || "$XRAY_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || die "XRAY_VERSION 格式应为 latest 或 vX.Y.Z"
for _p in "$XHTTP_PORT" "$HY2_PORT"; do
  [[ "$_p" =~ ^[0-9]+$ ]] && (( _p >= 1 && _p <= 65535 )) \
    || die "节点端口不合法: $_p"
done
NODE_DESC=""
[[ "$NEED_XHTTP" == 1 ]] && NODE_DESC="XHTTP+REALITY TCP $XHTTP_PORT（目标 $REALITY_DEST，SNI $REALITY_SNI）"
if [[ "$NEED_HY2" == 1 ]]; then
  [[ -n "$NODE_DESC" ]] && NODE_DESC="$NODE_DESC + "
  NODE_DESC="${NODE_DESC}Hysteria2 UDP $HY2_PORT（Salamander 混淆$([[ "$HY2_HOPPING" == on ]] && echo "，端口跳跃 $HY2_HOP_RANGE" || true)）"
fi

ui_title "搭建计划"
cat <<EOF
  ${C_BOLD}节点${C_RESET}    $NODE_HOST（$([[ "$IP_MODE" == 1 ]] && echo "IP 直连" || echo "灰云直连")）
  ${C_BOLD}协议${C_RESET}    $NODE_DESC
  ${C_BOLD}出口${C_RESET}    $([[ "$WARP_MODE" == warp-masque ]] && echo "warp-masque（注册 WARP 设备，兜底/STUN 走 WARP）" || echo "VPS 直连")
  ${C_BOLD}路由${C_RESET}    $ROUTING_MODE（完整 9 条 + Geodata 每天 04:00 自动更新）
  ${C_BOLD}版本${C_RESET}    Xray-core $XRAY_VERSION（官方）
  ${C_BOLD}证书${C_RESET}    $([[ "$NEED_HY2" == 0 ]] && echo "不需要（单 XHTTP+REALITY）" || ([[ "$IP_MODE" == 1 ]] && echo "LE IP 证书（80 验证，失败回退自签）" || ([[ -n "${CF_API_TOKEN:-}" ]] && echo "acme.sh DNS 验证 + 自动建灰云 A 记录" || echo "acme.sh 80 端口验证（域名需先指向本机）")))
  ${C_BOLD}订阅${C_RESET}    $([[ "$SUB_MODE" == on ]] && echo "短链服务 TCP $SUB_PORT，路径 /$SUB_PATH 与 /$CLASH_SUB_PATH（有真证书走 HTTPS）" || echo "不开启短链，只打印链接 + Clash 配置文件")
EOF
ui_line
if [[ "$DRY_RUN" == 1 ]]; then
  log "dry-run：未改动系统。正式运行去掉 --dry-run 即可。"
  exit 0
fi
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
case "$(uname -m)" in
  x86_64) XRAY_ARCH="64" ;;
  aarch64) XRAY_ARCH="arm64-v8a" ;;
  *) die "不支持的架构: $(uname -m)" ;;
esac

EXISTING=0
[[ -x "$INSTALL_DIR/xray" ]] && EXISTING=1
if [[ "$EXISTING" == 1 ]]; then
  log "检测到已有 xray-node 安装：默认全新重装（旧配置先备份，全部凭据重新生成）"
fi

port_busy() { # $1=tcp|udp $2=端口
  ss -"${1:0:1}ln" 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$2\$"
}
if [[ "$EXISTING" == 0 ]]; then
  command -v ss >/dev/null || apt-get install -y iproute2 >/dev/null
  if [[ "$NEED_XHTTP" == 1 ]] && port_busy tcp "$XHTTP_PORT"; then die "TCP $XHTTP_PORT 已被占用"; fi
  if [[ "$NEED_HY2" == 1 ]] && port_busy udp "$HY2_PORT"; then die "UDP $HY2_PORT 已被占用"; fi
  if [[ "$SUB_MODE" == on ]] && port_busy tcp "$SUB_PORT"; then die "订阅端口 TCP $SUB_PORT 已被占用"; fi
fi

TMPDIR_WORK="$(mktemp -d)"
chmod 700 "$TMPDIR_WORK"
trap 'rm -rf "$TMPDIR_WORK"' EXIT
trap 'warn "脚本在第 $LINENO 行出错，已停止。已完成步骤不会自动回滚，修复后直接重跑即可"' ERR

# ---------- 系统准备 ----------
log "系统更新并安装依赖"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y || { warn "apt update 失败，移除 cloudflared 源后重试"; rm -f /etc/apt/sources.list.d/cloudflared.list; apt-get update -y; }
apt-get install -y -o Dpkg::Options::=--force-confold curl wget unzip jq python3 ca-certificates iproute2 openssl cron socat
systemctl enable --now cron >/dev/null 2>&1 || true

if [[ -z "${PUBLIC_IP:-}" ]]; then
  PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
  [[ -n "$PUBLIC_IP" ]] || PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://icanhazip.com || true)"
fi
if [[ -n "${CF_API_TOKEN:-}" && -z "${PUBLIC_IP:-}" ]]; then
  die "探测不到公网 IPv4，请用 PUBLIC_IP= 指定"
fi
PUBLIC_IP="${PUBLIC_IP:-未知}"

# ---------- Cloudflare DNS：节点灰云 A 记录 ----------
if [[ -n "${CF_API_TOKEN:-}" ]]; then
  _zone_name="$DOMAIN" _zone_resp=""
  while [[ "$_zone_name" == *.* ]]; do
    _zone_resp="$(curl -fsSL --max-time 15 \
      -H "Authorization: Bearer $CF_API_TOKEN" \
      "https://api.cloudflare.com/client/v4/zones?name=$_zone_name" || true)"
    grep -q '"id"' <<<"$_zone_resp" && break
    _zone_name="${_zone_name#*.}"
  done
  CF_ZONE_ID="${CF_ZONE_ID:-$(jq -r '.result[0].id // empty' <<<"$_zone_resp" 2>/dev/null || true)}"
  [[ -n "$CF_ZONE_ID" ]] || die "查不到 Zone ID，检查 token 的 Zone Read 权限与域名"
  log "Zone ID 自动查询: $CF_ZONE_ID"
  _cfg="$TMPDIR_WORK/cf-curl.cfg"
  printf 'header = "Authorization: Bearer %s"\nheader = "Content-Type: application/json"\n' \
    "$CF_API_TOKEN" >"$_cfg"; chmod 600 "$_cfg"
  log "创建/更新 A 记录 $NODE_HOST -> $PUBLIC_IP（灰云）"
  _existing_id="$(curl -fsS -K "$_cfg" \
    "https://api.cloudflare.com/client/v4/zones/$CF_ZONE_ID/dns_records?type=A&name=$NODE_HOST" \
    | jq -r '.result[0].id // empty')"
  jq -n --arg name "$NODE_HOST" --arg ip "$PUBLIC_IP" \
    '{type:"A",name:$name,content:$ip,ttl:1,proxied:false}' >"$TMPDIR_WORK/dns.json"
  if [[ -n "$_existing_id" ]]; then
    curl -fsS -K "$_cfg" -X PUT --data @"$TMPDIR_WORK/dns.json" \
      "https://api.cloudflare.com/client/v4/zones/$CF_ZONE_ID/dns_records/$_existing_id" \
      | jq -e '.success' >/dev/null || warn "A 记录更新失败（可能与现有 CNAME 冲突），继续"
  else
    curl -fsS -K "$_cfg" -X POST --data @"$TMPDIR_WORK/dns.json" \
      "https://api.cloudflare.com/client/v4/zones/$CF_ZONE_ID/dns_records" \
      | jq -e '.success' >/dev/null || warn "A 记录创建失败（可能与现有 CNAME 冲突），继续"
  fi
fi

# ---------- 节点证书（Hy2 用；XHTTP+REALITY 不需要） ----------
mkdir -p "$CERT_DIR"
HY2_INSECURE=0
install_acme() {
  if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    if [[ -n "${ACME_EMAIL:-}" ]]; then
      curl -fsSL https://get.acme.sh | sh -s "email=$ACME_EMAIL"
    else
      curl -fsSL https://get.acme.sh | sh
    fi
  fi
  # 清掉旧版本存下的 admin@IP 无效邮箱（LE invalidContact），否则不填邮箱也会带上
  if [[ -d /root/.acme.sh ]]; then
    grep -rlE "ACCOUNT_EMAIL=.*@[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" \
      /root/.acme.sh --include="account.conf" 2>/dev/null \
      | while read -r _ac; do sed -i "/^ACCOUNT_EMAIL=/d" "$_ac"; done || true
  fi
  # 已装 acme.sh 时用本次邮箱注册/更新账号
  if [[ -n "${ACME_EMAIL:-}" && -x /root/.acme.sh/acme.sh ]]; then
    /root/.acme.sh/acme.sh --register-account -m "$ACME_EMAIL" >/dev/null 2>&1 \
      || /root/.acme.sh/acme.sh --update-account --accountemail "$ACME_EMAIL" >/dev/null 2>&1 \
      || true
  fi
  /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
}
if [[ "$NEED_HY2" == 0 ]]; then
  log "单 XHTTP+REALITY，不需要证书，跳过签发"
elif [[ "$IP_MODE" == 1 ]]; then
  _ip_cert_ok=0
  log "申请 Lets Encrypt IP 证书（$PUBLIC_IP，shortlived 约 6 天，80 端口验证）"
  install_acme || true
  if [[ -x /root/.acme.sh/acme.sh ]]; then
    # 已有未到期证书时 --issue 会提示 Add '--force' 并返回非零，此时直接安装已有证书
    /root/.acme.sh/acme.sh --issue --server letsencrypt \
      --certificate-profile shortlived --days 3 \
      -d "$PUBLIC_IP" --standalone --keylength ec-384 || true
    if [[ -f "/root/.acme.sh/${PUBLIC_IP}_ecc/fullchain.cer" ]]; then
      /root/.acme.sh/acme.sh --install-cert -d "$PUBLIC_IP" --ecc \
        --key-file "$CERT_DIR/key.pem" \
        --fullchain-file "$CERT_DIR/fullchain.pem" \
        --reloadcmd "systemctl restart xray-node xray-node-sub || true" && _ip_cert_ok=1
    fi
  fi
  if [[ "$_ip_cert_ok" == 1 ]]; then
    log "IP 证书申请成功，acme.sh 自动续期（续期需 80 端口可达）"
  else
    warn "IP 证书申请失败（看上方 acme 报错，常见是云安全组没放行 TCP 80），回退自签证书，Hy2 链接带 insecure=1"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
      -keyout "$CERT_DIR/key.pem" -out "$CERT_DIR/fullchain.pem" \
      -subj "/CN=$PUBLIC_IP" -addext "subjectAltName=IP:$PUBLIC_IP" >/dev/null 2>&1 \
      || die "自签证书生成失败（需要 openssl）"
    HY2_INSECURE=1
  fi
else
  install_acme
  if [[ -n "${CF_API_TOKEN:-}" ]]; then
    log "签发证书 $NODE_HOST（DNS 验证）"
    export CF_Token="$CF_API_TOKEN" CF_Zone_ID="$CF_ZONE_ID"
    /root/.acme.sh/acme.sh --issue --dns dns_cf -d "$NODE_HOST" \
      || [[ -f "/root/.acme.sh/$NODE_HOST/fullchain.cer" \
         || -f "/root/.acme.sh/${NODE_HOST}_ecc/fullchain.cer" ]] \
      || die "证书签发失败，检查 CF token 权限（Zone Read + DNS Edit）与 Zone ID"
  else
    log "签发证书 $NODE_HOST（80 端口验证，域名需已灰云指向本机）"
    /root/.acme.sh/acme.sh --issue --standalone -d "$NODE_HOST" \
      || [[ -f "/root/.acme.sh/$NODE_HOST/fullchain.cer" \
         || -f "/root/.acme.sh/${NODE_HOST}_ecc/fullchain.cer" ]] \
      || die "证书签发失败，检查域名指向本机且 80 端口放行"
  fi
  /root/.acme.sh/acme.sh --install-cert -d "$NODE_HOST" \
    --key-file "$CERT_DIR/key.pem" \
    --fullchain-file "$CERT_DIR/fullchain.pem" \
    --reloadcmd "systemctl restart xray-node xray-node-sub || true" \
  || /root/.acme.sh/acme.sh --install-cert -d "$NODE_HOST" --ecc \
    --key-file "$CERT_DIR/key.pem" \
    --fullchain-file "$CERT_DIR/fullchain.pem" \
    --reloadcmd "systemctl restart xray-node xray-node-sub || true" \
  || die "证书安装失败"
fi
if [[ "$NEED_HY2" == 1 ]]; then
  chmod 600 "$CERT_DIR/key.pem"
  chmod 644 "$CERT_DIR/fullchain.pem"
fi

# ---------- 安装 Xray-core（官方 release） ----------
if [[ "$XRAY_VERSION" == latest ]]; then
  XRAY_VERSION="$(curl -fsSL --max-time 15 https://api.github.com/repos/XTLS/Xray-core/releases/latest \
    | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4 || true)"
  if [[ -z "$XRAY_VERSION" ]]; then
    # API 限流时走 releases/latest 跳转取 tag
    XRAY_VERSION="$(curl -fsSI --max-time 15 https://github.com/XTLS/Xray-core/releases/latest \
      | grep -i '^location:' | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
  fi
  [[ -n "$XRAY_VERSION" ]] || die "获取 Xray-core 最新版本失败"
fi
log "安装 Xray-core $XRAY_VERSION ($XRAY_ARCH)"
_xray_pkg="Xray-linux-$XRAY_ARCH.zip"
curl -fL --retry 3 -o "$TMPDIR_WORK/xray.zip" \
  "https://github.com/XTLS/Xray-core/releases/download/$XRAY_VERSION/$_xray_pkg"
if curl -fsSL --max-time 15 -o "$TMPDIR_WORK/xray.zip.dgst" \
     "https://github.com/XTLS/Xray-core/releases/download/$XRAY_VERSION/$_xray_pkg.dgst" 2>/dev/null; then
  _expected="$(grep -oiE 'SHA2-256=[[:space:]]*[a-f0-9]{64}' "$TMPDIR_WORK/xray.zip.dgst" | grep -oiE '[a-f0-9]{64}' | head -1 || true)"
  _actual="$(sha256sum "$TMPDIR_WORK/xray.zip" | awk '{print $1}')"
  if [[ -n "$_expected" ]]; then
    [[ "$_expected" == "$_actual" ]] || die "Xray 安装包校验和不匹配，已停止"
    log "安装包校验和验证通过"
  fi
fi
mkdir -p "$TMPDIR_WORK/xray-pkg"
unzip -o -q "$TMPDIR_WORK/xray.zip" -d "$TMPDIR_WORK/xray-pkg"
[[ -x "$TMPDIR_WORK/xray-pkg/xray" ]] || die "Xray 安装包结构异常"

if [[ "$EXISTING" == 1 ]]; then
  BACKUP_DIR="/root/xray-node-backup-$(date +%Y%m%d%H%M%S)"
  mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
  [[ -f "$CONFIG_DIR/config.json" ]] && cp -a "$CONFIG_DIR/config.json" "$BACKUP_DIR/"
  [[ -f "$SUMMARY" ]] && cp -a "$SUMMARY" "$BACKUP_DIR/"
  log "旧配置已备份到 $BACKUP_DIR"
  systemctl stop xray-node || true
fi
mkdir -p "$INSTALL_DIR" "$CONFIG_DIR"
install -m 755 "$TMPDIR_WORK/xray-pkg/xray" "$INSTALL_DIR/xray"
log "下载 Geodata（Loyalsoldier geoip/geosite）"
for _dat in geoip.dat geosite.dat; do
  curl -fL --retry 3 -o "$INSTALL_DIR/$_dat" \
    "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/$_dat" \
    || die "下载 $_dat 失败"
done

# ---------- 生成凭据 ----------
CLIENT_UUID="$("$INSTALL_DIR/xray" uuid)"
_keys="$("$INSTALL_DIR/xray" x25519)"
REALITY_PRIVATE_KEY="$(awk -F': ' '/PrivateKey|Private key/{print $2}' <<<"$_keys" | tr -d ' \r')"
REALITY_PUBLIC_KEY="$(awk -F': ' '/PublicKey|Public key|Password/{print $2}' <<<"$_keys" | tr -d ' \r')"
[[ -n "$REALITY_PRIVATE_KEY" && -n "$REALITY_PUBLIC_KEY" ]] \
  || die "REALITY 密钥生成失败: $_keys"
REALITY_SHORT_ID="$(rand_hex 4)"
XHTTP_PATH="$(rand_alnum 12)"
HY2_AUTH="$(rand_alnum 24)"
HY2_OBFS_PASSWORD="$(rand_alnum 24)"

# ---------- WARP MASQUE 注册（无面板，直连 Cloudflare） ----------
EXIT_TAG="direct"
WARP_OUTBOUND_FILE=""
WARP_FAIL=""
register_warp_masque() { # 成功时写 $TMPDIR_WORK/warp-reg.json 并返回 0
  local base="https://api.cloudflareclient.com/v0a4471"
  local ver="a-6.35-4471" host_name wg_pub reg_id reg_token
  host_name="$(hostname)"
  # 注册先要一个 WireGuard 公钥占位（enroll MASQUE 密钥时会替换它）
  openssl genpkey -algorithm X25519 -out "$TMPDIR_WORK/wg.pem" >/dev/null 2>&1 || return 1
  wg_pub="$(openssl pkey -in "$TMPDIR_WORK/wg.pem" -pubout -outform DER 2>/dev/null \
    | tail -c 32 | base64 -w0)"
  [[ -n "$wg_pub" ]] || return 1
  jq -n --arg key "$wg_pub" --arg name "$host_name" \
    --arg tos "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" \
    '{key:$key, tos:$tos, type:"PC", model:"xray-node", name:$name}' \
    >"$TMPDIR_WORK/warp-reg-body.json"
  curl -fsS --max-time 20 -X POST "$base/reg" \
    -H "CF-Client-Version: $ver" -H "User-Agent: WARP for Android" \
    -H "Content-Type: application/json" \
    --data @"$TMPDIR_WORK/warp-reg-body.json" \
    -o "$TMPDIR_WORK/warp-reg-resp.json" 2>/dev/null || return 1
  reg_id="$(jq -r '.id // empty' "$TMPDIR_WORK/warp-reg-resp.json")"
  reg_token="$(jq -r '.token // empty' "$TMPDIR_WORK/warp-reg-resp.json")"
  [[ -n "$reg_id" && -n "$reg_token" ]] || return 1
  # enroll ECDSA P-256 密钥
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
    -out "$TMPDIR_WORK/masque-key.pem" >/dev/null 2>&1 || return 1
  local pub_der_b64
  pub_der_b64="$(openssl pkey -in "$TMPDIR_WORK/masque-key.pem" -pubout -outform DER 2>/dev/null | base64 -w0)"
  [[ -n "$pub_der_b64" ]] || return 1
  jq -n --arg key "$pub_der_b64" --arg name "$host_name" \
    '{key:$key, key_type:"secp256r1", tunnel_type:"masque", name:$name}' \
    >"$TMPDIR_WORK/warp-enroll-body.json"
  curl -fsS --max-time 20 -X PATCH "$base/reg/$reg_id" \
    -H "CF-Client-Version: $ver" -H "User-Agent: WARP for Android" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $reg_token" \
    --data @"$TMPDIR_WORK/warp-enroll-body.json" \
    -o "$TMPDIR_WORK/warp-enroll-resp.json" 2>/dev/null || return 1
  jq -n \
    --rawfile priv "$TMPDIR_WORK/masque-key.pem" \
    --slurpfile r "$TMPDIR_WORK/warp-enroll-resp.json" '
    ($r[0].config) as $c
    | {privateKey: $priv,
       publicKey: $c.peers[0].public_key,
       address: ([$c.interface.addresses.v4, $c.interface.addresses.v6]
                 | map(select(. != null and . != ""))),
       endpoint: (($c.peers[0].endpoint.v4 // "162.159.198.2")
                  | sub(":[0-9]+$"; ""))}' \
    >"$TMPDIR_WORK/warp-reg.json" || return 1
  jq -e '.publicKey and (.address | length > 0)' "$TMPDIR_WORK/warp-reg.json" >/dev/null
}
if [[ "$WARP_MODE" == warp-masque ]]; then
  log "注册 WARP 设备并生成 warp-masque 出站"
  if register_warp_masque; then
    build_warp_outbound "$TMPDIR_WORK/warp-reg.json" >"$TMPDIR_WORK/warp-outbound.json"
    WARP_OUTBOUND_FILE="$TMPDIR_WORK/warp-outbound.json"
    EXIT_TAG="warp-masque"
    log "warp-masque 出站已生成（endpoint $(jq -r '.settings.address' "$WARP_OUTBOUND_FILE")）"
  else
    WARP_FAIL="WARP 注册失败，出口回退直连"
    warn "$WARP_FAIL"
  fi
fi

# ---------- 写配置并校验 ----------
build_xray_config "$WARP_OUTBOUND_FILE" >"$TMPDIR_WORK/config.json"
if ! "$INSTALL_DIR/xray" run -test -config "$TMPDIR_WORK/config.json" \
     >"$TMPDIR_WORK/xray-test.log" 2>&1; then
  cat "$TMPDIR_WORK/xray-test.log" >&2
  if [[ "$EXISTING" == 1 && -f "$BACKUP_DIR/config.json" ]]; then
    cp -a "$BACKUP_DIR/config.json" "$CONFIG_DIR/config.json"
    systemctl restart xray-node || true
    die "新配置被 Xray 拒绝，已回滚旧配置并重启"
  fi
  die "配置被 Xray 拒绝，已停止（上方是内核报错）"
fi
log "Xray 配置校验通过"
install -m 600 "$TMPDIR_WORK/config.json" "$CONFIG_DIR/config.json"

cat >/etc/systemd/system/xray-node.service <<EOF
[Unit]
Description=Xray Node (XHTTP+REALITY / Hysteria2)
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
WorkingDirectory=$INSTALL_DIR
ExecStart=$INSTALL_DIR/xray run -config $CONFIG_DIR/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable xray-node >/dev/null
systemctl restart xray-node
sleep 2
if ! systemctl is-active --quiet xray-node; then
  journalctl -u xray-node -n 30 --no-pager >&2 || true
  die "xray-node 启动失败，查上方日志"
fi
log "xray-node 已启动（$NODE_DESC）"

# 本机防火墙（ufw 在用才开；云安全组仍需手动放行）
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
  [[ "$NEED_XHTTP" == 1 ]] && ufw allow "$XHTTP_PORT/tcp" >/dev/null
  [[ "$NEED_HY2" == 1 ]] && ufw allow "$HY2_PORT/udp" >/dev/null
  [[ "$HY2_HOPPING" == on ]] && ufw allow "${HY2_HOP_RANGE/-/:}/udp" >/dev/null
  [[ "$SUB_MODE" == on ]] && ufw allow "$SUB_PORT/tcp" >/dev/null
  log "ufw 已放行节点端口"
fi

# ---------- 汇总与订阅打印 ----------
# ---------- Hy2 端口跳跃（iptables NAT 转发，systemd 持久化） ----------
cat >"$INSTALL_DIR/hop.sh" <<HOP_EOF
#!/usr/bin/env bash
# xray-node Hy2 端口跳跃规则（脚本生成，勿手改）
set -u
for IPT in iptables ip6tables; do
  command -v "\$IPT" >/dev/null || continue
  "\$IPT" -t nat -D PREROUTING -p udp -j XRAY_NODE_HOP 2>/dev/null || true
  "\$IPT" -t nat -F XRAY_NODE_HOP 2>/dev/null || true
  "\$IPT" -t nat -X XRAY_NODE_HOP 2>/dev/null || true
HOP_EOF
if [[ "$HY2_HOPPING" == on ]]; then
  cat >>"$INSTALL_DIR/hop.sh" <<HOP_EOF
  "\$IPT" -t nat -N XRAY_NODE_HOP
  "\$IPT" -t nat -A XRAY_NODE_HOP -p udp --dport ${HY2_HOP_RANGE/-/:} -j REDIRECT --to-ports $HY2_PORT
  "\$IPT" -t nat -A PREROUTING -p udp -j XRAY_NODE_HOP
HOP_EOF
fi
cat >>"$INSTALL_DIR/hop.sh" <<'HOP_EOF'
done
exit 0
HOP_EOF
chmod 755 "$INSTALL_DIR/hop.sh"
cat >/etc/systemd/system/xray-node-hop.service <<EOF
[Unit]
Description=Xray Node Hy2 Port Hopping Rules
After=network-pre.target
Before=xray-node.service

[Service]
Type=oneshot
ExecStart=$INSTALL_DIR/hop.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
if [[ "$HY2_HOPPING" == on ]]; then
  systemctl enable xray-node-hop >/dev/null
  "$INSTALL_DIR/hop.sh" || die "端口跳跃 iptables 规则写入失败"
  log "Hy2 端口跳跃已开启：UDP $HY2_HOP_RANGE → $HY2_PORT（重启自动恢复）"
else
  "$INSTALL_DIR/hop.sh" || true
  systemctl disable xray-node-hop >/dev/null 2>&1 || true
fi

VLESS_LINK=""; HY2_LINK=""; LINKS_BLOCK=""
if [[ "$NEED_XHTTP" == 1 ]]; then
  VLESS_LINK="$(build_vless_link)"
  LINKS_BLOCK="$VLESS_LINK"
fi
if [[ "$NEED_HY2" == 1 ]]; then
  HY2_LINK="$(build_hy2_link)"
  [[ -n "$LINKS_BLOCK" ]] && LINKS_BLOCK="$LINKS_BLOCK
"
  LINKS_BLOCK="${LINKS_BLOCK}$HY2_LINK"
fi
XHTTP_SUMMARY=""; HY2_SUMMARY=""
if [[ "$NEED_XHTTP" == 1 ]]; then
  XHTTP_SUMMARY="客户端 UUID: $CLIENT_UUID
REALITY dest/SNI: $REALITY_DEST / $REALITY_SNI
REALITY 公钥: $REALITY_PUBLIC_KEY
REALITY shortId: $REALITY_SHORT_ID
XHTTP 路径: /$XHTTP_PATH
"
fi
if [[ "$NEED_HY2" == 1 ]]; then
  HY2_SUMMARY="Hy2 密码:   $HY2_AUTH
Hy2 混淆密码: $HY2_OBFS_PASSWORD
"
fi
build_clash_yaml >"$CLASH_FILE"
chmod 600 "$CLASH_FILE"

# ---------- 订阅短链服务 ----------
SUB_V2RAYN_URL=""; SUB_CLASH_URL=""; SUB_SUMMARY=""
if [[ "$SUB_MODE" == on ]]; then
  printf '%s' "$LINKS_BLOCK" | base64 -w0 >"$CONFIG_DIR/sub.txt"
  cp "$CLASH_FILE" "$CONFIG_DIR/clash.yaml"
  chmod 600 "$CONFIG_DIR/sub.txt" "$CONFIG_DIR/clash.yaml"
  build_sub_server_py >"$INSTALL_DIR/sub-server.py"
  chmod 755 "$INSTALL_DIR/sub-server.py"
  # 有真证书才走 HTTPS（自签证书客户端会拒，退回 HTTP）
  SUB_SCHEME="http"; _sub_cert=""; _sub_key=""
  if [[ "$NEED_HY2" == 1 && "${HY2_INSECURE:-0}" == 0 \
        && -f "$CERT_DIR/fullchain.pem" && -f "$CERT_DIR/key.pem" ]]; then
    SUB_SCHEME="https"
    _sub_cert="$CERT_DIR/fullchain.pem"
    _sub_key="$CERT_DIR/key.pem"
  fi
  umask 077
  cat >"$CONFIG_DIR/sub.env" <<EOF
SUB_PORT=$SUB_PORT
SUB_PATH=$SUB_PATH
CLASH_SUB_PATH=$CLASH_SUB_PATH
SUB_FILE=$CONFIG_DIR/sub.txt
CLASH_SERVE_FILE=$CONFIG_DIR/clash.yaml
SUB_CERT=$_sub_cert
SUB_KEY=$_sub_key
EOF
  chmod 600 "$CONFIG_DIR/sub.env"
  cat >/etc/systemd/system/xray-node-sub.service <<EOF
[Unit]
Description=Xray Node Subscription Short Links
After=network.target

[Service]
Type=simple
User=root
EnvironmentFile=$CONFIG_DIR/sub.env
ExecStart=/usr/bin/python3 $INSTALL_DIR/sub-server.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable xray-node-sub >/dev/null
  systemctl restart xray-node-sub
  sleep 1
  if ! systemctl is-active --quiet xray-node-sub; then
    journalctl -u xray-node-sub -n 30 --no-pager >&2 || true
    die "订阅短链服务启动失败，查上方日志"
  fi
  # 本机自测两条短链
  _curl_opt=(-fsS --max-time 5)
  [[ "$SUB_SCHEME" == https ]] && _curl_opt+=(-k)
  curl "${_curl_opt[@]}" "$SUB_SCHEME://127.0.0.1:$SUB_PORT/$SUB_PATH" >/dev/null \
    || die "订阅短链本机自测失败（v2rayN 路径）"
  curl "${_curl_opt[@]}" "$SUB_SCHEME://127.0.0.1:$SUB_PORT/$CLASH_SUB_PATH" >/dev/null \
    || die "订阅短链本机自测失败（Clash 路径）"
  SUB_V2RAYN_URL="$SUB_SCHEME://$NODE_HOST:$SUB_PORT/$SUB_PATH"
  SUB_CLASH_URL="$SUB_SCHEME://$NODE_HOST:$SUB_PORT/$CLASH_SUB_PATH"
  SUB_SUMMARY="v2rayN 短链: $SUB_V2RAYN_URL
Clash 短链:  $SUB_CLASH_URL
"
  log "订阅短链已开启并自测通过（$SUB_SCHEME，TCP $SUB_PORT）"
else
  systemctl stop xray-node-sub >/dev/null 2>&1 || true
  systemctl disable xray-node-sub >/dev/null 2>&1 || true
fi
umask 077
cat >"$SUMMARY" <<EOF
Xray 节点汇总（$(date '+%F %T')，脚本 v$SCRIPT_VERSION，无面板）
Xray 版本:  $XRAY_VERSION
节点域名:   $NODE_HOST（$([[ "$IP_MODE" == 1 ]] && echo "IP 直连" || echo "灰云 A -> $PUBLIC_IP")）
节点模式:   $NODE_MODE（$NODE_DESC）
出口:       $EXIT_TAG（WARP_MODE=$WARP_MODE）${WARP_FAIL:+ 失败原因: $WARP_FAIL}
路由:       $ROUTING_MODE（完整 9 条，Geodata 每天 04:00 从 Loyalsoldier 自动更新）
${XHTTP_SUMMARY}${HY2_SUMMARY}配置文件:   $CONFIG_DIR/config.json
Clash 配置: $CLASH_FILE
${SUB_SUMMARY}服务:       systemctl status xray-node

v2rayN 订阅:
$LINKS_BLOCK
EOF
chmod 600 "$SUMMARY"

ui_title "完成：订阅"
cat <<EOF
$([[ "$SUB_MODE" == on ]] && printf '  %sv2rayN 短链%s: %s\n  %sClash 短链%s:  %s\n' "$C_BOLD" "$C_RESET" "$SUB_V2RAYN_URL" "$C_BOLD" "$C_RESET" "$SUB_CLASH_URL" || printf '  %sv2rayN%s（复制导入）:\n%s\n' "$C_BOLD" "$C_RESET" "$(printf '%s\n' "$LINKS_BLOCK" | sed 's/^/  /')")
  ${C_BOLD}Clash/Mihomo${C_RESET}: 完整配置已写 $CLASH_FILE（含节点与分流规则）
  ${C_BOLD}汇总${C_RESET}: $SUMMARY
  ${C_BOLD}出口${C_RESET}: $EXIT_TAG${WARP_FAIL:+（$WARP_FAIL）}
EOF
ui_line
_fw_hint=""
[[ "$NEED_XHTTP" == 1 ]] && _fw_hint="TCP $XHTTP_PORT"
if [[ "$NEED_HY2" == 1 ]]; then
  [[ -n "$_fw_hint" ]] && _fw_hint="$_fw_hint 和 "
  _fw_hint="${_fw_hint}UDP $HY2_PORT"
fi
[[ "$HY2_HOPPING" == on ]] && _fw_hint="$_fw_hint 和跳跃 UDP $HY2_HOP_RANGE"
[[ "$SUB_MODE" == on ]] && _fw_hint="$_fw_hint 和订阅 TCP $SUB_PORT"
warn "云安全组记得放行 $_fw_hint；节点域名保持灰云（DNS only）"
