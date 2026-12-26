# 3x-ui 一键搭建 Web UI

网页填 SSH 和搭建参数，后端 SSH 登录目标 VPS 执行 `install-3x-ui-dual.sh`，日志实时回显。
SSH 密码/私钥、CF token 只在后端内存中使用，不落盘、不记日志。

三种部署，选一种：

## 一、VPS 部署（Docker）

前后端单体，一个容器。

```bash
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
openssl rand -hex 24   # 生成 ADMIN_TOKEN，填进 docker-compose.yml
docker compose up -d
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8787/   # 返回 200 正常
```

## 二、VPS 部署（不用 Docker）

```bash
apt-get update && apt-get install -y nodejs npm git
git clone https://github.com/hello-y4/3x-ui-oneclick.git
cd 3x-ui-oneclick/web
npm install
ADMIN_TOKEN=$(openssl rand -hex 24) node server.js   # 记下这个 token，网页里要填
```

常驻运行（systemd），把 ADMIN_TOKEN 换成你定的长随机串：

```bash
cat > /etc/systemd/system/3x-ui-web.service <<'EOF'
[Unit]
Description=3x-ui oneclick web
After=network.target
[Service]
WorkingDirectory=/root/3x-ui-oneclick/web
Environment=ADMIN_TOKEN=换成你的长随机串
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

```bash
cd web/worker
npm install
npx wrangler secret put ADMIN_TOKEN   # 输入你定的长随机串
npx wrangler deploy
```

建议给 Worker 域名再加 Cloudflare Access。Workers 免费版 CPU 时间有限，部署中途被限就改用 VPS 版。

## 四、CF Pages 前端 + VPS 后端（可选）

前端 `public/index.html` 放 Cloudflare Pages，后端按上面一/二部署在 VPS 并经 Tunnel 暴露。
打开 Pages 页面，API 地址填后端域名，ADMIN_TOKEN 填后端定的那个。

## ADMIN_TOKEN 是什么

自己定的长随机串（至少 12 位），相当于这个 Web UI 的管理密码。
服务端启动时设置，网页里填同一个，不对就拒绝部署。生成：`openssl rand -hex 24`。

## 使用

打开页面，填 ADMIN_TOKEN、目标 VPS 的 SSH（主机/端口/用户/密码或私钥）和搭建参数，点「开始部署」看日志。
参数以环境变量传给脚本（`ASSUME_YES=1` 无人值守），脚本从 GitHub 拉最新版。
