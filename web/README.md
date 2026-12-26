# 3x-ui 一键搭建 Web UI（后端 SSH 直接部署）

网页填 SSH 和搭建参数，后端 SSH 登录目标 VPS 执行 `install-3x-ui-dual.sh`，日志实时回显。

## 运行

```bash
cd web
npm install
ADMIN_TOKEN=换成你的长随机串 npm start
# 打开 http://127.0.0.1:8787
```

## 安全

- 必须设置 `ADMIN_TOKEN`（至少 12 位），网页请求都要带它。
- 默认只听 `127.0.0.1:8787`。要远程访问请放 Cloudflare Tunnel + Access 后面，或反代加 HTTPS，不要裸奔公网。
- SSH 密码/私钥、CF token 只在后端内存中使用，不落盘、不记日志。
- 部署参数以环境变量传给脚本（`ASSUME_YES=1` 无人值守），脚本从 GitHub 拉最新版。

## CF + VPS 共存

- 前端 `public/index.html` 放 Cloudflare Pages（静态托管）。
- 后端 `server.js` 放 VPS，Cloudflare Tunnel 暴露为后端域名并加 Access。
- 打开 Pages 前端，API 地址填后端域名，填 ADMIN_TOKEN 使用。
- 后端已开 CORS，接口仍校验 ADMIN_TOKEN。
