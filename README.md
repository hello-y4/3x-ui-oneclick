# 3x-ui 一键搭建（双菜单版）

Debian/Ubuntu VPS 上一键搭建 3x-ui，两种模式二选一：

1. **纯 3x-ui 版**：面板/订阅公网直连（有证书走 HTTPS）
2. **3x-ui + Cloudflare Tunnel 版**：面板/订阅只听 127.0.0.1，经 Tunnel 暴露，面板加 Access，订阅不加

两版相同：XHTTP+REALITY + Hysteria2（Salamander 混淆）节点、warp-masque/直连出口二选一（默认 warp-masque）、完整服务端路由、Geodata 自动更新（每天 04:00 从 Loyalsoldier 拉 geoip.dat/geosite.dat 热重载，随完整路由一并写入）、Clash 订阅分流。

## 一键部署（VPS 上执行）

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh -o /tmp/install-3x-ui-dual.sh && sudo bash /tmp/install-3x-ui-dual.sh
```

3x-ui 本体由脚本自动拉取最新版官方 release 并校验安装，无需手动下载。

- 安装成功后自动清理残余：/tmp 临时/下载文件、/root 与 /tmp 的 wget 副本（*.sh.1 等）、旧备份目录（仅自己的 3x-ui-backup-*）；汇总、Clash 配置、证书、配置不动

## 使用

```bash
sudo bash install-3x-ui-dual.sh            # 交互：选菜单后逐项输入
sudo bash install-3x-ui-dual.sh --dry-run  # 只打印计划
bash install-3x-ui-dual.sh --self-test     # 本地自检（需 jq；含 Clash YAML 解析）
```

交互项：根域名（回车用 IP）、面板/订阅/节点子域名前缀（自定义或回车随机，纯版不问）、端口（自定义或回车随机）、面板路径/账号/密码、订阅路径、节点模式、REALITY 目标/SNI（默认 aws.amazon.com）、出口、路由、版本、Cloudflare API token、Access 邮箱。

汇总（含全部凭据）写到 `/root/3x-ui-dual-summary.txt`（权限 600）。

## Cloudflare 全自动（可选）

API token 给足权限后，Tunnel 路由和 Access 也自动建：

| 权限 | 用途 |
|---|---|
| Zone Read + DNS Edit | 节点 A 记录、Tunnel CNAME、acme.sh DNS 验证签通配证书 |
| Account: Cloudflare Tunnel Edit | 建 Tunnel、写路由、取 token |
| Account: Access: Apps and Policies Edit | 建 Access 应用与策略 UI（仅面板域名） |

运行时填 API token 和 Access 允许的邮箱即可，Zone/Account ID 自动查；不填则 Tunnel/Access 手动。
本机已有 cloudflared 在跑时复用已有 Tunnel：不新建、不重注册，只把面板/订阅路由合并进其 ingress（保留原路由），DNS 指向已有 Tunnel；卸载时凭标记保留 cloudflared。

## 无人值守

```bash
MODE=tunnel DOMAIN=example.com PANEL_SUB=mb SUB_SUB=sub NODE_SUB=node \
PORT_MODE=auto CF_API_TOKEN=xxx CF_ZONE_ID=xxx CF_ACCOUNT_ID=xxx \
ACCESS_EMAIL=you@example.com ASSUME_YES=1 sudo -E bash install-3x-ui-dual.sh
```

全部环境变量见脚本头注释（`bash install-3x-ui-dual.sh --help`），含 `WARP_ENDPOINT`（WARP 端点 IP）。

## 仍需手动

- 云安全组放行节点端口 TCP+UDP（纯版还要放行面板/订阅端口；本机 ufw 在用时脚本自动放行并记录，卸载时删除；standalone 签证书自动放行 TCP 80）
- 未给 Cloudflare 权限时：后台建 Tunnel、加两条路由、给面板域名建 Access

## VPS 系统优化（独立脚本）

BBR、系统更新、上海时区+时间同步、Swap 添加/删除、开放本机防火墙：

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/vps-optimize.sh -o /tmp/vps-optimize.sh && sudo bash /tmp/vps-optimize.sh
```

## Web UI 版

网页填 SSH 直接部署，VPS（Docker / Node）或 Cloudflare Worker 三种部署，见 [web/README.md](web/README.md)。

## 卸载

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/uninstall.sh -o /tmp/uninstall.sh && sudo bash /tmp/uninstall.sh
```

## 设置管理员密码

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/set-admin-password.sh -o /tmp/set-admin-password.sh && sudo bash /tmp/set-admin-password.sh
```

## 一键清理 VPS

清掉后装软件、自定义服务、Docker 数据和残留文件，保留系统与 SSH 密钥。先列清单，输入 yes 才清理：

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/clean-vps.sh -o /tmp/clean-vps.sh && sudo bash /tmp/clean-vps.sh
```
