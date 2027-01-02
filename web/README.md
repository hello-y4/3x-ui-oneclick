# 3x-ui 一键搭建 Web UI

网页填目标 VPS 的 SSH（主机/端口/用户/密码或私钥）和搭建参数，点「开始部署」：后端 SSH 登录目标 VPS 拉取并执行 `install-3x-ui-dual.sh`（参数以环境变量传入，`ASSUME_YES=1` 无人值守），日志实时回显，部署完成显示面板/订阅地址可一键复制。进度圆圈点击打开终端（9 个快捷命令 + 自定义命令），另有「测试 SSH」。
SSH 密码/私钥、CF token 只在后端内存中使用，不落盘、不记日志（VPS 版可选持久保存的部署记录也只存主机/状态/日志，加密存、最多 20 条）。

三种部署选一种，另有可选的 Pages 前端对接：

## 一、VPS 部署（Docker）

前后端单体，一个容器，只绑本机 127.0.0.1:8787：

```bash
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
docker compose up -d
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8787/   # 返回 200 正常
```

注意：镜像不带 git，后台「更新」不可用；compose 未挂数据卷，证书与设置/密码重建容器即丢。需要这些用下面的一键脚本版。

## 二、VPS 部署（不用 Docker，一键脚本）

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/web/install-web.sh -o /tmp/install-web.sh && sudo bash /tmp/install-web.sh
# 修改端口（值自定，不填默认 8787；安装目录默认 /root/3x-ui-oneclick，可用 DIR= 改）:
PORT=端口 sudo -E bash /tmp/install-web.sh
```

自动装 Node、拉仓库（已有则 `git pull --ff-only`）、装依赖、建 systemd 服务 `3x-ui-web` 并启动，监听 0.0.0.0:端口。已有 `/etc/ssl/node/fullchain.pem`+`key.pem` 域名证书时自动 HTTPS，证书文件更新后自动加载不用重启。

手动版（只监听 127.0.0.1:8787，`HOST=`/`PORT=` 可改；常驻运行直接用上面的一键脚本，它生成的就是 systemd 服务）：

```bash
apt-get update && apt-get install -y nodejs npm git
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
npm install --omit=dev
node server.js
```

VPS 版暴露（两种都适用）：Cloudflare Tunnel 加路由 你的域名 → `http://localhost:8787`（改过端口填实际端口），再给域名加 Access 只允许你的邮箱。主页免登录即可发起 SSH 部署，不要把端口裸奔公网（一键脚本版监听 0.0.0.0，靠 Tunnel+Access 或防火墙挡）。

VPS 版后台 `/admin`：首次打开设置密码（至少 8 位，哈希存、设置加密存），会话 15 分钟；可改密码/端口（保存并重启生效）/搭建脚本地址（空=本仓库默认）/Pages 放行域名/部署日志保存开关，证书申请（填域名，CF token 可选：填了走 DNS 验证、不填走 80 端口验证需域名指向本机；acme.sh 自动续期）、更新（拉取仓库最新版后自动重启）与重启服务分开。

## 三、Cloudflare Worker 部署（前后端都在 CF）

`worker/` 用 edgeport（Workers 原生 SSH 库）在 Worker 里直接 SSH 部署，前端静态资源同 Worker 托管。Worker 版无后台（`/admin` 跳回主页）、不保存记录，部署/测试 SSH/终端功能一样。Workers 免费版 CPU 时间有限，部署中途被限就改用 VPS 版。

方式一：连接 GitHub 部署（推荐）

1. Cloudflare 后台 → Workers 和 Pages → 创建 → 连接 Git，选仓库 `hello-y4/3x-ui-oneclick`
2. 根目录填 `web/worker`，构建命令填 `npm install`，部署命令填 `npx wrangler deploy`
3. 保存并部署，完成后打开给的 `*.workers.dev` 地址
4. 要给主页加密码：Worker 设置 → 变量 → 加 `ADMIN_PASSWORD`（值自定；不加免登录，加了打开主页先输此密码）

方式二：本地命令部署（不能复制粘贴代码部署，要装 edgeport 依赖）

```bash
cd web/worker
npm install
npx wrangler deploy
```

## 四、CF Pages 前端 + VPS 后端（可选）

前端 `public/index.html` 放 Cloudflare Pages，后端按上面一/二部署在 VPS 并经 Tunnel 暴露。
打开 Pages 页面时网址带 `?api=https://后端域名`（后端域名即 Tunnel 暴露的域名），并在后端 `/admin` 的「允许对接的 Pages 域名」填 Pages 域名（如 `https://xxx.pages.dev`）放行跨域，留空只同源。
