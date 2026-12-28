// 3x-ui 一键搭建 Web UI 后端：SSH 登录目标 VPS 执行 install-3x-ui-dual.sh
// 主页开放 SSH 部署；后台 /admin 密码哈希存，设置加密存。
// SSH 密码/私钥、CF token 只在内存中使用，不落盘、不记日志。
const http = require("http");
const https = require("https");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { Client } = require("ssh2");

const HOST = process.env.HOST || "127.0.0.1";
// 登录密码：LOGIN_PASSWORD 环境变量自定义；没有就读/写 token 文件自动生成，重启不变
const TOKEN_FILE = process.env.TOKEN_FILE || path.join(__dirname, ".admin-token");
// 后台密码后端哈希存（scrypt），文件里不存明文；空文件=不用密码
let PASSWORD_HASH = "";
let SETUP_REQUIRED = false;
function hashPassword(pw) {
  const salt = crypto.randomBytes(16).toString("hex");
  return "scrypt$" + salt + "$" + crypto.scryptSync(pw, salt, 32).toString("hex");
}
function savePassword(pw) {
  PASSWORD_HASH = pw ? hashPassword(pw) : "";
  SETUP_REQUIRED = false;
  try { fs.writeFileSync(TOKEN_FILE, PASSWORD_HASH, { mode: 0o600 }); } catch {}
}
if (process.env.LOGIN_PASSWORD) {
  PASSWORD_HASH = hashPassword(process.env.LOGIN_PASSWORD);
} else {
  try {
    const saved = fs.readFileSync(TOKEN_FILE, "utf8").trim();
    PASSWORD_HASH = saved.startsWith("scrypt$") ? saved : (saved ? hashPassword(saved) : "");
    if (saved && !saved.startsWith("scrypt$")) savePassword(saved);  // 旧明文迁移
    if (!PASSWORD_HASH) SETUP_REQUIRED = true;  // 后台必须设密码
  } catch { SETUP_REQUIRED = true; }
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
// 后台设置（/admin 管理）：脚本地址 + 默认搭建参数，存 settings.json
const SETTINGS_FILE = process.env.SETTINGS_FILE || path.join(__dirname, "settings.json");
// 设置后端加密存（AES-256-GCM，密钥文件 .settings-key）
const SETTINGS_KEY_FILE = path.join(__dirname, ".settings-key");
let settingsKey;
try { settingsKey = Buffer.from(fs.readFileSync(SETTINGS_KEY_FILE, "utf8").trim(), "hex"); }
catch {
  settingsKey = crypto.randomBytes(32);
  try { fs.writeFileSync(SETTINGS_KEY_FILE, settingsKey.toString("hex"), { mode: 0o600 }); } catch {}
}
let settings = { scriptUrl: "", defaults: {}, port: 0, apiBase: "", allowedOrigin: "", saveLogs: false };
try {
  const raw = fs.readFileSync(SETTINGS_FILE, "utf8").trim();
  if (raw.startsWith("enc$")) {
    const [, iv, tag, data] = raw.split("$");
    const decipher = crypto.createDecipheriv("aes-256-gcm", settingsKey, Buffer.from(iv, "hex"));
    decipher.setAuthTag(Buffer.from(tag, "hex"));
    const plain = Buffer.concat([decipher.update(Buffer.from(data, "hex")), decipher.final()]);
    settings = { ...settings, ...JSON.parse(plain.toString()) };
  } else {
    settings = { ...settings, ...JSON.parse(raw) };  // 旧明文，下次保存转加密
  }
} catch {}
const PORT = Number(settings.port) || Number(process.env.PORT || 8787);
const JOBS_FILE = path.join(__dirname, "jobs.enc");
function saveJobs() {
  if (!settings.saveLogs) {
    try { fs.unlinkSync(JOBS_FILE); } catch {}
    return;
  }
  try {
    const data = [...jobs.values()].filter((j) => j.status !== "running")
      .slice(-20).map((j) => ({ id: j.id, host: j.host, status: j.status, log: j.log }));
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", settingsKey, iv);
    const enc = Buffer.concat([cipher.update(JSON.stringify(data)), cipher.final()]);
    fs.writeFileSync(JOBS_FILE,
      ["enc", iv.toString("hex"), cipher.getAuthTag().toString("hex"),
       enc.toString("hex")].join("$"), { mode: 0o600 });
  } catch {}
}
try {
  const raw = fs.readFileSync(JOBS_FILE, "utf8").trim();
  const [, iv, tag, data] = raw.split("$");
  const decipher = crypto.createDecipheriv("aes-256-gcm", settingsKey, Buffer.from(iv, "hex"));
  decipher.setAuthTag(Buffer.from(tag, "hex"));
  const list = JSON.parse(Buffer.concat(
    [decipher.update(Buffer.from(data, "hex")), decipher.final()]).toString());
  for (const j of list) jobs.set(j.id, { ...j, token: "", clients: new Set() });
} catch {}
function saveSettings() {
  try {
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv("aes-256-gcm", settingsKey, iv);
    const data = Buffer.concat([cipher.update(JSON.stringify(settings)), cipher.final()]);
    const out = ["enc", iv.toString("hex"), cipher.getAuthTag().toString("hex"),
                 data.toString("hex")].join("$");
    fs.writeFileSync(SETTINGS_FILE, out, { mode: 0o600 });
  } catch {}
}

function json(res, code, obj) {
  res.writeHead(code, { "Content-Type": "application/json; charset=utf-8" });
  res.end(JSON.stringify(obj));
}
let certState = { status: "idle", domain: "", log: "" };
const sessions = new Map();  // token -> expiry
function authed(req) {
  if (!PASSWORD_HASH) return false;  // 未设密码先去 /admin 设置
  const t = req.headers["x-admin-token"] || "";
  if (sessions.has(t)) {
    if (sessions.get(t) > Date.now()) return true;
    sessions.delete(t);
    return false;
  }
  const [, salt, hash] = PASSWORD_HASH.split("$");
  const calc = crypto.scryptSync(t, salt, 32);
  return crypto.timingSafeEqual(calc, Buffer.from(hash, "hex"));
}
const loginFails = new Map();  // ip -> {n, until}
function loginLimited(req) {
  const ip = req.socket.remoteAddress || "";
  const rec = loginFails.get(ip);
  return rec && rec.until > Date.now();
}
function loginFailed(req) {
  const ip = req.socket.remoteAddress || "";
  const rec = loginFails.get(ip) || { n: 0, until: 0 };
  rec.n++;
  if (rec.n >= 5) { rec.until = Date.now() + 10 * 60 * 1000; rec.n = 0; }
  loginFails.set(ip, rec);
}
function requireAdmin(req, res) {
  if (loginLimited(req)) { json(res, 429, { error: "尝试过多，10 分钟后再试" }); return false; }
  if (authed(req)) { loginFails.delete(req.socket.remoteAddress || ""); return true; }
  loginFailed(req);
  json(res, 401, { error: "请先登录后台" });
  return false;
}
function shellQuote(v) {
  return "'" + String(v).replace(/'/g, "'\\''") + "'";
}

function startJob(cfg) {
  const id = crypto.randomUUID();
  const job = { id, host: cfg.ssh.host, ssh: cfg.ssh, token: crypto.randomBytes(16).toString("hex"),
                status: "running", log: "", clients: new Set() };
  jobs.set(id, job);
  const emit = (text) => {
    job.log += text;
    if (job.status === "running" && job.log.includes("部署完成")) job.status = "done";
    if (job.log.length > 500000) job.log = job.log.slice(-500000);
    for (const res of job.clients) res.write(`data: ${JSON.stringify(text)}\n\n`);
  };
  const finish = (status) => {
    job.status = status;
    emit(`\n[结束] ${status}\n`);
    for (const res of job.clients) res.end();
    job.clients.clear();
    saveJobs();
  };

  const env = { ASSUME_YES: "1", ...(settings.defaults || {}) };
  for (const k of ALLOWED_ENV) {
    const v = cfg.env && cfg.env[k];
    if (v !== undefined && v !== "") env[k] = String(v);
  }
  const envStr = Object.entries(env)
    .map(([k, v]) => `${k}=${shellQuote(v)}`).join(" ");
  const scriptUrl = settings.scriptUrl || SCRIPT_URL;
  const cmd =
    `command -v curl >/dev/null || (rm -f /etc/apt/sources.list.d/cloudflared.list; apt-get update && apt-get install -y --reinstall curl); curl -fsSL ${shellQuote(scriptUrl + "?t=" + Date.now())} -o /root/install-3x-ui-dual.sh` +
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
  return job;
}

const handler = (req, res) => {
  const url = new URL(req.url, "http://x");
  // 前端可放 CF Pages 跨域调用（仍需 ADMIN_TOKEN）
  const origin = req.headers.origin || "";
  if (settings.allowedOrigin && origin === settings.allowedOrigin) {
    res.setHeader("Access-Control-Allow-Origin", origin);
  }
  res.setHeader("Access-Control-Allow-Headers", "Content-Type, x-admin-token");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
  if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }
  if (req.method === "GET" && (url.pathname === "/" || url.pathname === "/index.html")) {
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
    return res.end(fs.readFileSync(path.join(__dirname, "public", "index.html")));
  }
  if (req.method === "GET" && url.pathname === "/admin") {
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
    return res.end(fs.readFileSync(path.join(__dirname, "public", "admin.html")));
  }
  if (!url.pathname.startsWith("/api/")) return json(res, 404, { error: "not found" });
  if (req.method === "GET" && url.pathname === "/api/public-config") {
    return json(res, 200, { apiBase: settings.apiBase || "" });
  }
  if (req.method === "GET" && url.pathname === "/api/status") {
    return json(res, 200, { setup: SETUP_REQUIRED, auth: !!PASSWORD_HASH });
  }
  if (req.method === "POST" && url.pathname === "/api/admin/setup") {
    if (!SETUP_REQUIRED) return json(res, 400, { error: "已设置过" });
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 10000) req.destroy(); });
    req.on("end", () => {
      let pw = "";
      try { pw = JSON.parse(body).password || ""; } catch {}
      if (pw.length < 8) return json(res, 400, { error: "密码至少 8 位" });
      savePassword(pw);
      json(res, 200, { ok: true });
    });
    return;
  }
  if (req.method === "POST" && url.pathname === "/api/admin/login") {
    if (loginLimited(req)) return json(res, 429, { error: "尝试过多，10 分钟后再试" });
    if (authed(req)) {
      const token = crypto.randomBytes(24).toString("hex");
      sessions.set(token, Date.now() + 15 * 60 * 1000);
      return json(res, 200, { ok: true, session: token });
    }
    loginFailed(req);
    return json(res, 401, { error: "密码不对" });
  }
  const adminOnly = ["/api/admin/settings", "/api/admin/password", "/api/admin/restart", "/api/admin/jobs", "/api/admin/update", "/api/admin/cert", "/api/admin/info"];
  if (adminOnly.includes(url.pathname) && !requireAdmin(req, res)) return;
  if (req.method === "POST" && url.pathname === "/api/admin/restart") {
    json(res, 200, { ok: true });
    setTimeout(() => process.exit(0), 300);  // systemd Restart=always 拉起
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/admin/settings") {
    return json(res, 200, settings);
  }
  if (req.method === "POST" && (url.pathname === "/api/admin/settings" || url.pathname === "/api/admin/password")) {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 50000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (url.pathname === "/api/admin/password") {
        const pw = cfg.password || "";
        if (pw.length < 8) return json(res, 400, { error: "密码至少 8 位" });
        savePassword(pw);
        return json(res, 200, { ok: true });
      }
      if (typeof cfg.scriptUrl === "string") settings.scriptUrl = cfg.scriptUrl.trim();
      if (typeof cfg.apiBase === "string") settings.apiBase = cfg.apiBase.trim().replace(/\/$/, "");
      if (typeof cfg.allowedOrigin === "string") settings.allowedOrigin = cfg.allowedOrigin.trim().replace(/\/$/, "");
      if (typeof cfg.saveLogs === "boolean") { settings.saveLogs = cfg.saveLogs; saveJobs(); }
      if (cfg.port !== undefined) {
        const port = Number(cfg.port) || 0;
        if (port && (port < 1 || port > 65535)) return json(res, 400, { error: "端口不对" });
        settings.port = port;
      }
      if (cfg.defaults && typeof cfg.defaults === "object") {
        settings.defaults = {};
        for (const k of ALLOWED_ENV) {
          if (cfg.defaults[k]) settings.defaults[k] = String(cfg.defaults[k]);
        }
      }
      saveSettings();
      json(res, 200, { ok: true });
    });
    return;
  }

  if (req.method === "POST" && url.pathname === "/api/admin/update") {
    json(res, 200, { ok: true, log: "更新中，完成后自动重启" });
    const { exec } = require("child_process");
    exec("git -C " + path.join(__dirname, "..") + " fetch origin && git -C " + path.join(__dirname, "..") + " reset --hard origin/main && npm install --omit=dev",
      { cwd: __dirname, timeout: 180000 }, () => {
        setTimeout(() => process.exit(0), 300);  // systemd 拉起新版
      });
    return;
  }
  if (req.method === "POST" && url.pathname === "/api/admin/cert") {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 10000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      const domain = (cfg.domain || "").trim();
      if (!/^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/.test(domain)) {
        return json(res, 400, { error: "域名不对" });
      }
      certState = { status: "running", domain, log: "申请中" };
      json(res, 200, { ok: true, log: "证书申请中，约 1 分钟后刷新" });
      const { exec } = require("child_process");
      const env = cfg.cfToken ? `CF_Token=${shellQuote(cfg.cfToken)} ` : "";
      const dns = cfg.cfToken ? "--dns dns_cf" : "--standalone";
      const cmd =
        `command -v acme.sh >/dev/null || curl -fsSL https://get.acme.sh | sh -s email=admin@${domain}; ` +
        `export PATH="$HOME/.acme.sh:$PATH"; mkdir -p /etc/ssl/node; ` +
        `${env}acme.sh --issue ${dns} -d ${shellQuote(domain)} --keylength ec-256 --force; ` +
        `acme.sh --install-cert -d ${shellQuote(domain)} --ecc ` +
        `--fullchain-file /etc/ssl/node/fullchain.pem --key-file /etc/ssl/node/key.pem`;
      exec(cmd, { timeout: 300000, shell: "/bin/bash" }, (err, stdout, stderr) => {
        certState = { status: err ? "failed" : "done", domain,
                      log: (stdout + stderr).slice(-500) };
        console.log("证书申请", domain, err ? "失败" : "完成");
        console.log((stdout + stderr).slice(-1000));
      });
    });
    return;
  }
  if (req.method === "GET" && url.pathname === "/api/admin/info") {
    let cert = null;
    try {
      const x = new crypto.X509Certificate(fs.readFileSync(CERT_FILE));
      cert = { subject: x.subject, validTo: x.validTo };
    } catch {}
    let version = "";
    try {
      const { execSync } = require("child_process");
      version = execSync("git -C " + path.join(__dirname, "..") + " rev-parse --short HEAD",
        { timeout: 5000 }).toString().trim();
    } catch {}
    return json(res, 200, { version, cert, certState });
  }
  if (req.method === "POST" && url.pathname === "/api/test-ssh") {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 200000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (!cfg.ssh?.host || (!cfg.ssh.password && !cfg.ssh.privateKey)) {
        return json(res, 400, { error: "SSH 主机和密码/私钥必填" });
      }
      const conn = new Client();
      conn.on("ready", () => { conn.end(); json(res, 200, { ok: true }); });
      conn.on("error", (e) => json(res, 400, { error: e.message }));
      conn.connect({
        host: cfg.ssh.host, port: Number(cfg.ssh.port || 22),
        username: cfg.ssh.username || "root",
        password: cfg.ssh.password || undefined,
        privateKey: cfg.ssh.privateKey || undefined,
        readyTimeout: 15000,
      });
    });
    return;
  }
  if (req.method === "POST" && url.pathname === "/api/deploy") {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 200000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (!cfg.ssh || !cfg.ssh.host || (!cfg.ssh.password && !cfg.ssh.privateKey)) {
        return json(res, 400, { error: "SSH 主机和密码/私钥必填" });
      }
      for (const j of jobs.values()) {
        if (j.host === cfg.ssh.host && j.status === "running") {
          return json(res, 409, { error: "该主机正在部署中" });
        }
      }
      const job = startJob(cfg);
      json(res, 200, { jobId: job.id, jobToken: job.token });
    });
    return;
  }
  if (req.method === "DELETE" && url.pathname === "/api/admin/jobs") {
    for (const [id, j] of jobs) if (j.status !== "running") jobs.delete(id);
    try { fs.unlinkSync(JOBS_FILE); } catch {}
    return json(res, 200, { ok: true });
  }
  if (req.method === "GET" && url.pathname === "/api/admin/jobs") {
    return json(res, 200, [...jobs.values()].map((j) => ({
      id: j.id, host: j.host, status: j.status, log: j.log,
    })).reverse());
  }
  const ms = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/status$/);
  if (req.method === "GET" && ms) {
    const job = jobs.get(ms[1]);
    if (!job) return json(res, 404, { error: "任务不存在或已过期" });
    if (url.searchParams.get("t") !== job.token) {
      return json(res, 401, { error: "令牌不对" });
    }
    const lines = job.log.split("\n").filter(Boolean).length;
    const result = job.log.split("\n")
      .filter((l) => /面板|订阅/.test(l) && /https?:\/\//.test(l) && !/<随机路径>|<subId>/.test(l));
    return json(res, 200, { status: job.status, lines, result });
  }
  if (req.method === "POST" && url.pathname === "/api/exec") {
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 200000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (!cfg.ssh?.host || (!cfg.ssh.password && !cfg.ssh.privateKey) || !cfg.cmd) {
        return json(res, 400, { error: "SSH 和命令必填" });
      }
      const conn = new Client(); let out = "", done = false;
      const finish = (code, note) => { if (done) return; done = true; clearTimeout(timer);
        try { conn.end(); } catch {} if (note) out += note; json(res, 200, { ok: true, code, out }); };
      const timer = setTimeout(() => finish(null, "\n[超时 120 秒，已断开]\n"), 120000);
      const append = (d) => { if (out.length < 200000) out += d.toString().slice(0, 200000 - out.length); };
      conn.on("ready", () => conn.exec("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; "+cfg.cmd, (err, stream) => {
        if (err) return finish(null, err.message);
        stream.on("data", append); stream.stderr.on("data", append);
        stream.on("close", (code) => finish(code));
      }));
      conn.on("error", (e) => finish(null, e.message));
      conn.connect({ host: cfg.ssh.host, port: Number(cfg.ssh.port || 22),
        username: cfg.ssh.username || "root", password: cfg.ssh.password || undefined,
        privateKey: cfg.ssh.privateKey || undefined, readyTimeout: 15000 });
    });
    return;
  }
  const me = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/exec$/);
  if (req.method === "POST" && me) {
    const job = jobs.get(me[1]);
    if (!job || !job.ssh) return json(res, 404, { error: "任务不存在" });
    let body = "";
    req.on("data", (d) => { body += d; if (body.length > 10000) req.destroy(); });
    req.on("end", () => {
      let cfg;
      try { cfg = JSON.parse(body); } catch { return json(res, 400, { error: "JSON 格式不对" }); }
      if (cfg.t !== job.token) return json(res, 401, { error: "令牌不对" });
      if (!cfg.cmd) return json(res, 400, { error: "命令为空" });
      const conn = new Client();
      let out = "", done = false;
      const finishExec = (code, note) => {
        if (done) return; done = true;
        clearTimeout(timer);
        try { conn.end(); } catch {}
        if (note) out += note;
        job.log += "\n$ " + cfg.cmd + "\n" + out;
        json(res, 200, { ok: true, code, out });
      };
      const timer = setTimeout(() => finishExec(null, "\n[超时 120 秒，已断开]\n"), 120000);
      const append = (d) => { if (out.length < 200000) out += d.toString().slice(0, 200000 - out.length); };
      conn.on("ready", () => {
        conn.exec("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; "+cfg.cmd, (err, stream) => {
          if (err) { if (!done) { done = true; clearTimeout(timer); conn.end(); json(res, 500, { error: err.message }); } return; }
          stream.on("data", append);
          stream.stderr.on("data", append);
          stream.on("close", (code) => finishExec(code));
        });
      });
      conn.on("error", (e) => { if (!done) { done = true; clearTimeout(timer); json(res, 400, { error: e.message }); } });
      conn.connect({
        host: job.ssh.host, port: Number(job.ssh.port || 22),
        username: job.ssh.username || "root",
        password: job.ssh.password || undefined,
        privateKey: job.ssh.privateKey || undefined,
        readyTimeout: 15000,
      });
    });
    return;
  }
  const m = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/log$/);
  if (req.method === "GET" && m) {
    const job = jobs.get(m[1]);
    if (!job) return json(res, 404, { error: "任务不存在或已过期" });
    if (!authed(req) && url.searchParams.get("t") !== job.token) return json(res, 401, { error: "日志在后台看" });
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
};
// HTTPS：CERT_FILE/KEY_FILE 指定，或自动用 /etc/ssl/node 下已有域名证书
const CERT_FILE = process.env.CERT_FILE || "/etc/ssl/node/fullchain.pem";
const KEY_FILE = process.env.KEY_FILE || "/etc/ssl/node/key.pem";
let server;
try {
  server = https.createServer(
    { cert: fs.readFileSync(CERT_FILE), key: fs.readFileSync(KEY_FILE) }, handler);
} catch { server = http.createServer(handler); }
if (server instanceof https.Server) {
  let certMtime = 0;
  setInterval(() => {
    try {
      const m = fs.statSync(CERT_FILE).mtimeMs;
      if (certMtime && m !== certMtime) {
        server.setSecureContext({
          cert: fs.readFileSync(CERT_FILE), key: fs.readFileSync(KEY_FILE) });
        console.log("证书已更新，自动加载");
      }
      certMtime = m;
    } catch {}
  }, 60 * 1000);
}
server.listen(PORT, HOST, () => {
  console.log(`3x-ui Web UI: ${server instanceof https.Server ? "https" : "http"}://${HOST}:${PORT}`);
  console.log(SETUP_REQUIRED ? "首次运行：打开 /admin 设置后台密码" : "后台密码: " + (PASSWORD_HASH ? "已设置（哈希存）" : "未设置"));
});
