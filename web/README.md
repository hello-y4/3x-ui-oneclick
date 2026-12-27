# 3x-ui 一键搭建 Web UI

网页填 SSH 和搭建参数，后端 SSH 登录目标 VPS 执行 `install-3x-ui-dual.sh`，日志实时回显。
SSH 密码/私钥、CF token 只在后端内存中使用，不落盘、不记日志。

三种部署，选一种：

## 一、VPS 部署（Docker）

前后端单体，一个容器。

```bash
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
docker compose up -d
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8787/   # 返回 200 正常
```

## 二、VPS 部署（不用 Docker，一键脚本）

```bash
curl -fsSL https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/web/install-web.sh -o /tmp/install-web.sh && sudo bash /tmp/install-web.sh
# 修改端口: PORT=端口 sudo -E bash /tmp/install-web.sh
```

自动装 Node、拉仓库、装依赖、建 systemd 服务并启动。修改端口 PORT=端口，不填默认 8787。主页开放 SSH 部署；后台 `/admin` 首次设置密码（至少 8 位），密码哈希存、设置加密存，后台管密码/端口/脚本地址/Pages 放行域名。已有 `/etc/ssl/node` 域名证书时自动 HTTPS。

手动版：

```bash
apt-get update && apt-get install -y nodejs npm git
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
npm install
node server.js
```

常驻运行（systemd）：

```bash
cat > /etc/systemd/system/3x-ui-web.service <<'EOF'
[Unit]
Description=3x-ui oneclick web
After=network.target
[Service]
WorkingDirectory=/root/3x-ui-oneclick/web
ExecStart=/usr/bin/node server.js
Restart=always
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload && systemctl enable --now 3x-ui-web
```

VPS 版暴露：Cloudflare Tunnel 加路由 你的域名 → `http://localhost:8787`，再给域名加 Access 只允许你的邮箱。不要把 8787 裸奔公网。

## 三、Cloudflare Worker 部署（前后端都在 CF）

`worker/` 用 edgeport（Workers 原生 SSH 库）在 Worker 里直接 SSH 部署，前端静态资源同 Worker 托管。

方式一：连接 GitHub 部署（推荐）

1. Cloudflare 后台 → Workers 和 Pages → 创建 → 连接 Git，选仓库 `hello-y4/3x-ui-oneclick`
2. 根目录填 `web/worker`
3. 构建命令填 `npm install`
4. 部署命令填 `npx wrangler deploy`
5. 保存并部署，完成后打开给的 `*.workers.dev` 地址
6. 要密码登录：Worker 设置 → 变量 → 加 `ADMIN_PASSWORD`（不加免登录）

方式二：本地命令部署

```bash
cd web/worker
npm install
npx wrangler deploy
```

不能复制粘贴代码部署，要装 edgeport 依赖。Worker 版无后台管理，部署/测试 SSH/终端功能一样，不保存记录。Workers 免费版 CPU 时间有限，部署中途被限就改用 VPS 版。

## 四、CF Pages 前端 + VPS 后端（可选）

前端 `public/index.html` 放 Cloudflare Pages，后端按上面一/二部署在 VPS 并经 Tunnel 暴露。
打开 Pages 页面时网址带 `?api=https://后端域名`，并在后端 `/admin` 填 Pages 域名放行跨域（留空只同源）。


## 使用

打开主页填目标 VPS 的 SSH（主机/端口/用户/密码或私钥）和搭建参数，点「开始部署」看日志。
参数以环境变量传给脚本（`ASSUME_YES=1` 无人值守），脚本从 GitHub 拉最新版。

## 功能

- 主页免登录：SSH 部署、测试 SSH、进度圆圈点击打开终端（6 个快捷命令 + 自定义命令）
- 后台 `/admin`：密码必填 8 位以上，会话 15 分钟；改密码/端口/脚本地址/Pages 域名、证书申请、部署日志、更新/重启
- 证书：后台填域名申请（CF token 可选），acme.sh 自动续期，自动加载不用重启
- 部署完成主页显示面板/订阅地址，可一键复制
