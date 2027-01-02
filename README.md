# 3x-ui 一键搭建（双菜单版，脚本 v2.29.29）

Debian/Ubuntu（x86_64/arm64）VPS 上一键搭建 3x-ui，两种模式二选一：

1. **纯 3x-ui 版**：面板/订阅公网直连（有证书走 HTTPS）；根域名回车则用公网 IP 直连（自动纯版，IP 证书失败回退自签）
2. **3x-ui + Cloudflare Tunnel 版**：面板/订阅只听 127.0.0.1，经 Tunnel 暴露，面板加 Access，订阅不加

两版相同：节点可选 XHTTP+REALITY / Hysteria2（Salamander 混淆）/ 两者 / 不建（默认两者）、warp-masque/直连出口二选一（默认 warp-masque）、完整服务端路由（10 条，`UDP443_MODE=block` 时 11 条）、Geodata 自动更新（每天 04:00 从 Loyalsoldier 拉 geoip.dat/geosite.dat 热重载，随完整路由一并写入）、Clash 订阅分流。

## 一键部署（VPS 上执行）

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh -o /tmp/install-3x-ui-dual.sh && sudo bash /tmp/install-3x-ui-dual.sh
```

3x-ui 本体自动下载并校验 sha256，无需手动下载：不预设版本时默认官方最新（交互时也可改选「本地现有」即本仓库 Release）；预设 `XUI_VERSION` 时安装包默认从本仓库镜像拉、失败回退官方，`XUI_SOURCE=official` 强制官方（`XUI_MIRROR` 可改镜像仓库，见 `--help`）。校验文件与安装包同渠道，只防下载损坏。

安装成功后只清理本次记录在案的临时目录与回滚备份（不动用户同名文件、汇总、Clash 配置、证书、配置）。汇总（含全部凭据）写到 `/root/3x-ui-dual-summary.txt`（权限 600）。

## 使用

```bash
sudo bash install-3x-ui-dual.sh                    # 交互：选菜单后逐项输入
sudo bash install-3x-ui-dual.sh --dry-run          # 只打印计划
bash install-3x-ui-dual.sh --help                  # 全部环境变量
bash install-3x-ui-dual.sh --self-test             # 本地自检（需 jq；含 Clash YAML 解析）
bash install-3x-ui-dual.sh --self-test-scenarios   # dry-run 场景矩阵自检
bash install-3x-ui-dual.sh --self-test-lifecycle   # 真机生命周期清单+只读检查
```

交互项（括号内为回车默认）：模式（Tunnel）、根域名（公网 IP）、面板/订阅/节点子域名前缀（随机；纯版/IP 版不问）、面板/订阅/节点端口（随机）、节点模式（两者）、面板路径/用户名/密码（随机）、订阅路径（`sub`）、Clash 路径（`clash`）、REALITY 目标（`aws.amazon.com:443`）/SNI（跟随目标）、出口（warp-masque）、路由（完整）、3x-ui 版本（官方最新）、acme.sh 邮箱（`admin@<域名>`）、Cloudflare API token（跳过）、Access 邮箱与 Tunnel 名称（`3x-ui-<域名>`，全自动时才问）。

无人值守（未填的前缀/端口/路径/账号密码按上面默认或随机，结果看汇总）：

```bash
MODE=tunnel DOMAIN=example.com \
CF_API_TOKEN=xxx ACCESS_EMAIL=you@example.com \
ASSUME_YES=1 sudo -E bash install-3x-ui-dual.sh
```

值来源：`DOMAIN` 是你已接入 Cloudflare 的根域名；`CF_API_TOKEN` 在 Cloudflare 后台「我的个人资料 → API 令牌 → 创建令牌」按下一节权限建；`ACCESS_EMAIL` 是允许登录面板的邮箱。Zone/Account ID 由脚本用 token 自动查，不用填。全部环境变量见 `--help`，含 `WARP_ENDPOINT`（WARP 端点，默认用注册返回的 endpoint）。

## Cloudflare 全自动（可选）与仍需手动

API token 给足权限后，DNS、Tunnel 路由和 Access 也自动建（不填 token 则 Tunnel/Access 手动，纯版证书走 80 端口 standalone、域名需指向本机）：

| 权限 | 用途 |
|---|---|
| Zone Read + DNS Edit | 节点 A 记录、Tunnel CNAME、acme.sh DNS 验证签证书（Tunnel 版通配、纯版根域名） |
| Account: Cloudflare Tunnel Edit | 建 Tunnel、写路由、取 token |
| Account: Access: Apps and Policies Edit | 建 Access 应用与策略（策略名默认 `3x-ui-<域名>`，仅面板域名） |

本机已有 cloudflared 在跑时复用已有 Tunnel：不新建、不重注册，只把面板/订阅路由合并进其 ingress（保留原路由），DNS 指向已有 Tunnel；卸载时凭标记保留 cloudflared。`REPLACE_TUNNEL=1` 则不复用。

仍需手动：云安全组放行节点端口 TCP+UDP（纯版还要放行面板/订阅端口，standalone/IP 证书还要放行 TCP 80；本机 ufw 在用时脚本自动放行并记录，卸载时只删自己记录的规则）。

## Web UI 版

网页填 SSH 直接部署，VPS（Docker / Node）或 Cloudflare Worker 三种部署，见 [web/README.md](web/README.md)。

## 附属脚本

```bash
# VPS 系统优化：菜单选 BBR/系统更新/上海时区+时间同步/Swap 添加/删除/开放本机防火墙全部端口/全部执行（Swap 除外）
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/vps-optimize.sh -o /tmp/vps-optimize.sh && sudo bash /tmp/vps-optimize.sh
# 卸载：菜单选 3x-ui（面板+节点+证书+汇总）/cloudflared/Web UI/全选，默认取消；复用的 Tunnel 与归属不明的服务保留不动
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
# 设置管理员密码：设 root 密码（至少 8 位）并开启 SSH 密码登录与 PermitRootLogin，重启 ssh
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/set-admin-password.sh -o /tmp/set-admin-password.sh && sudo bash /tmp/set-admin-password.sh
# 一键清理 VPS：先列清单，输入 yes 才清后装软件/自定义服务/Docker 数据/残留文件（含 /root、/home 下文件），保留系统与 SSH 密钥；建议先备份
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/clean-vps.sh -o /tmp/clean-vps.sh && sudo bash /tmp/clean-vps.sh
```
