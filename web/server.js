// 3x-ui 一键搭建 Web UI 后端：SSH 登录目标 VPS 执行 install-3x-ui-dual.sh
// 安全：登录密码自定义（LOGIN_PASSWORD 环境变量），不设置则自动生成存 .admin-token。
// SSH 密码/私钥、CF token 只在内存中使用，不落盘、不记日志。
const http = require("http");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { Client } = require("ssh2");

const PORT = Number(process.env.PORT || 8787);
const HOST = process.env.HOST || "127.0.0.1";
// 登录密码：LOGIN_PASSWORD 环境变量自定义；没有就读/写 token 文件自动生成，重启不变
const TOKEN_FILE = process.env.TOKEN_FILE || path.join(__dirname, ".admin-token");
let LOGIN_PASSWORD = process.env.LOGIN_PASSWORD || process.env.ADMIN_TOKEN || "";
if (!LOGIN_PASSWORD) {
  try { LOGIN_PASSWORD = fs.readFileSync(TOKEN_FILE, "utf8").trim(); } catch {}
  if (!LOGIN_PASSWORD) {
    LOGIN_PASSWORD = crypto.randomBytes(24).toString("hex");
    try { fs.writeFileSync(TOKEN_FILE, LOGIN_PASSWORD, { mode: 0o600 }); } catch {}
  }
}
const SCRIPT_URL =
  process.env.SCRIPT_URL ||
  "https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh";

const ALLOWED_ENV = [
  "MODE", "DOMAIN", "PANEL_SUB", "SUB_SUB", "NODE_SUB",
  "PANEL_PORT", "SUB_PORT", "NODE_PORT", "BASE_PATH", "PANEL_USER", "PANEL_PASS",
  "SUB_PATH", "CLASH_PATH", "NODE_MODE", "WARP_MODE", "UDP443_MODE",
  "REALITY_DEST", "REALITY_SNI", "ROUTING_MODE", "XUI_VERSION", "XUI_SOURCE",
  "CF_API_TOKEN", "ACCESS_EMAIL", "TUNNEL_NAME", "ACME_EMAIL",
  "RECONFIGURE", "REPLACE_TUNNEL",
];
const jobs = new Map();

function json(res, code, obj) {
  res.writeHead(code, { "Content-Type": "application/json; charset=utf-8" });
  res.end(JSON.stringify(obj));
}
function authed(req) {
  const t = req.headers["x-admin-token"] || "";
  return t.length === LOGIN_PASSWORD.length &&
    crypto.timingSafeEqual(Buffer.from(t), Buffer.from(LOGIN_PASSWORD));
}
function shellQuote(v) {
  return "'" + String(v).replace(/'/g, "'\\''") + "'";
}

function startJob(cfg) {
  const id = crypto.randomUUID();
  const job = { id, status: "running", log: "", clients: new Set() };
  jobs.set(id, job);
  const emit = (text) => {
    job.log += text;
    if (job.log.length > 500000) job.log = job.log.slice(-500000);
    for (const res of job.clients) res.write(`data: ${JSON.stringify(text)}\n\n`);
  };
  const finish = (status) => {
    job.status = status;
    emit(`\n[结束] ${status}\n`);
    for (const res of job.clients) res.end();
    job.clients.clear();
    setTimeout(() => jobs.delete(id), 30 * 60 * 1000);
  };

  const env = { ASSUME_YES: "1" };
  for (const k of ALLOWED_ENV) {
    const v = cfg.env && cfg.env[k];
    if (v !== undefined && v !== "") env[k] = String(v);
  }
  const envStr = Object.entries(env)
    .map(([k, v]) => `${k}=${shellQuote(v)}`).join(" ");
  const cmd =
    `curl -fsSL ${shellQuote(SCRIPT_URL + "?t=" + Date.now())} -o /root/install-3x-ui-dual.sh` +
    ` && ${envStr} bash /root/install-3x-ui-dual.sh`;

  const conn = new Client();
  conn.on("ready", () => {
    emit(`已连接 ${cfg.ssh.host}，开始部署…\n`);
    conn.exec(cmd, (err, stream) => {
      if (err) { emit("执行失败: " + err.message + "\n"); conn.end(); return finish("failed"); }
      stream.on("data", (d) => emit(d.toString()));
      stream.stderr.on("data", (d) => emit(d.toString()));
      stream.on("close", (code) => {
        conn.end();
        finish(code === 0 ? "done" : "failed");
      });
    });
  });
  conn.on("error", (err) => { emit("SSH 错误: " + err.message + "\n"); finish("failed"); });
  conn.connect({
    host: cfg.ssh.host,
    port: Number(cfg.ssh.port || 22),
    username: cfg.ssh.username || "root",
    password: cfg.ssh.password || undefined,
    privateKey: cfg.ssh.privateKey || undefined,
    readyTimeout: 20000,
  });
  return id;
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  // 前端可放 CF Pages 跨域调用（仍需 ADMIN_TOKEN）
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type, x-admin-token");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
  if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }
  if (req.method === "GET" && (url.pathname === "/" || url.pathname === "/index.html")) {
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
    return res.end(fs.readFileSync(path.join(__dirname, "public", "index.html")));
  }
  if (!url.pathname.startsWith("/api/")) return json(res, 404, { error: "not found" });
  if (req.method === "POST" && url.pathname === "/api/login") {
    return authed(req) ? json(res, 200, { ok: true })
                       : json(res, 401, { error: "密码不对" });
  }
  if (!authed(req)) return json(res, 401, { error: "请先登录" });

  if (req.method === "POST" && url.pathname === "/api/deploy") {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 200000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (!cfg.ssh || !cfg.ssh.host || (!cfg.ssh.password && !cfg.ssh.privateKey)) {
        return json(res, 400, { error: "SSH 主机和密码/私钥必填" });
      }
      json(res, 200, { jobId: startJob(cfg) });
    });
    return;
  }
  const m = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/log$/);
  if (req.method === "GET" && m) {
    const job = jobs.get(m[1]);
    if (!job) return json(res, 404, { error: "任务不存在或已过期" });
    res.writeHead(200, {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      Connection: "keep-alive",
    });
    if (job.log) res.write(`data: ${JSON.stringify(job.log)}\n\n`);
    if (job.status !== "running") return res.end();
    job.clients.add(res);
    req.on("close", () => job.clients.delete(res));
    return;
  }
  json(res, 404, { error: "not found" });
});
server.listen(PORT, HOST, () => {
  console.log(`3x-ui Web UI: http://${HOST}:${PORT}`);
  console.log("登录密码: " + LOGIN_PASSWORD);
});
