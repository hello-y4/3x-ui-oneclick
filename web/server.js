// 3x-ui 一键搭建 Web UI 后端：SSH 登录目标 VPS 执行 install-3x-ui-dual.sh
// 主页开放 SSH 部署；后台 /admin 密码哈希存，设置加密存，会话 15 分钟。
// SSH 密码/私钥、CF token 只在内存中使用，不落盘、不记日志。
const http = require("http"), https = require("https"), fs = require("fs");
const path = require("path"), crypto = require("crypto");
const { Client } = require("ssh2");
const { exec, execFile, execFileSync } = require("child_process");
const HOST = process.env.HOST || "127.0.0.1";
const DATA_DIR = process.env.DATA_DIR || __dirname;
try { fs.mkdirSync(DATA_DIR, { recursive: true }); } catch {}
const TOKEN_FILE = process.env.TOKEN_FILE || path.join(DATA_DIR, ".admin-token");
const SETTINGS_FILE = process.env.SETTINGS_FILE || path.join(DATA_DIR, "settings.json");
const SETTINGS_KEY_FILE = path.join(DATA_DIR, ".settings-key");
const JOBS_FILE = path.join(DATA_DIR, "jobs.enc");
const CERT_FILE = process.env.CERT_FILE || "/etc/ssl/node/fullchain.pem";
const KEY_FILE = process.env.KEY_FILE || "/etc/ssl/node/key.pem";
const SCRIPT_URL = process.env.SCRIPT_URL ||
  "https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh";
const ALLOWED_ENV = ["MODE", "DOMAIN", "PANEL_SUB", "SUB_SUB", "NODE_SUB", "PANEL_PORT", "SUB_PORT",
  "NODE_PORT", "BASE_PATH", "PANEL_USER", "PANEL_PASS", "SUB_PATH", "CLASH_PATH", "NODE_MODE",
  "WARP_MODE", "UDP443_MODE", "REALITY_DEST", "REALITY_SNI", "ROUTING_MODE", "XUI_VERSION",
  "XUI_SOURCE", "CF_API_TOKEN", "ACCESS_EMAIL", "TUNNEL_NAME", "ACME_EMAIL", "RECONFIGURE", "REPLACE_TUNNEL"];
// 原子写 0600 文件；失败返回 false，调用方不得假报成功
function write600(file, data) {
  const tmp = file + ".tmp-" + crypto.randomBytes(4).toString("hex");
  try { fs.writeFileSync(tmp, data, { mode: 0o600 }); fs.renameSync(tmp, file); return true; }
  catch { try { fs.unlinkSync(tmp); } catch {} return false; }
}
function encryptText(plain) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", settingsKey, iv);
  const data = Buffer.concat([cipher.update(plain), cipher.final()]);
  return ["enc", iv.toString("hex"), cipher.getAuthTag().toString("hex"),
          data.toString("hex")].join("$");
}
function decryptText(raw) {
  const [, iv, tag, data] = raw.split("$");
  const decipher = crypto.createDecipheriv("aes-256-gcm", settingsKey, Buffer.from(iv, "hex"));
  decipher.setAuthTag(Buffer.from(tag, "hex"));
  return Buffer.concat([decipher.update(Buffer.from(data, "hex")), decipher.final()]).toString();
}
// 设置加密密钥：已有密钥损坏时不擅自换新（会让旧设置永远解不开），保存时报错
let settingsKey = null;
try {
  const k = Buffer.from(fs.readFileSync(SETTINGS_KEY_FILE, "utf8").trim(), "hex");
  if (k.length === 32) settingsKey = k;
  else console.error("设置密钥文件损坏，设置将无法保存，请手动处理", SETTINGS_KEY_FILE);
} catch {
  settingsKey = crypto.randomBytes(32);
  if (!write600(SETTINGS_KEY_FILE, settingsKey.toString("hex")))
    console.error("设置密钥写盘失败，重启后加密设置将无法解密");
}
// 后台密码：scrypt 哈希存；空=未设置（首次 /admin 设置）；损坏=锁定，不开放重设
let PASSWORD_HASH = "", SETUP_REQUIRED = false;
const HASH_RE = /^scrypt\$[0-9a-f]{32}\$[0-9a-f]{64}$/;
function hashPassword(pw) {
  const salt = crypto.randomBytes(16).toString("hex");
  return "scrypt$" + salt + "$" + crypto.scryptSync(pw, salt, 32).toString("hex");
}
function savePassword(pw) {
  const hash = hashPassword(pw);
  if (!write600(TOKEN_FILE, hash)) return false;
  PASSWORD_HASH = hash; SETUP_REQUIRED = false; return true;
}
function verifyPassword(pw) {
  if (!HASH_RE.test(PASSWORD_HASH) || typeof pw !== "string" || !pw) return false;
  const [, salt, hash] = PASSWORD_HASH.split("$");
  return crypto.timingSafeEqual(crypto.scryptSync(pw, salt, 32), Buffer.from(hash, "hex"));
}
if (process.env.LOGIN_PASSWORD) PASSWORD_HASH = hashPassword(process.env.LOGIN_PASSWORD);
else {
  try {
    const saved = fs.readFileSync(TOKEN_FILE, "utf8").trim();
    if (!saved) SETUP_REQUIRED = true;
    else if (HASH_RE.test(saved)) PASSWORD_HASH = saved;
    else if (saved.startsWith("scrypt$")) {
      PASSWORD_HASH = "invalid";
      console.error("后台密码文件损坏，已锁定后台，请手动删除", TOKEN_FILE);
    } else {  // 旧明文迁移
      PASSWORD_HASH = hashPassword(saved);
      if (!write600(TOKEN_FILE, PASSWORD_HASH))
        console.error("旧明文密码迁移写盘失败");
    }
  } catch { SETUP_REQUIRED = true; }
}
// 后台设置：脚本地址 + 默认搭建参数，加密存
let settings = { scriptUrl: "", defaults: {}, port: 0, apiBase: "", allowedOrigin: "", saveLogs: false };
function sanitizeEnv(obj) {
  const out = {};
  if (!obj || typeof obj !== "object") return out;
  for (const k of ALLOWED_ENV) {
    const v = obj[k];
    if (["string", "number", "boolean"].includes(typeof v) && String(v) !== ""
        && String(v).length <= 4096 && !/[\0\r\n]/.test(String(v))) out[k] = String(v);
  }
  return out;
}
try {
  const raw = fs.readFileSync(SETTINGS_FILE, "utf8").trim();
  const parsed = JSON.parse(raw.startsWith("enc$") ? decryptText(raw) : raw);
  settings = { ...settings, ...parsed, defaults: sanitizeEnv(parsed.defaults) };
} catch (e) {
  if (fs.existsSync(SETTINGS_FILE)) console.error("设置文件读取/解密失败，使用默认设置:", e.message);
}
function saveSettings() {
  if (!settingsKey) return false;
  try { return write600(SETTINGS_FILE, encryptText(JSON.stringify(settings))); } catch { return false; }
}
const PORT = Number(settings.port) || Number(process.env.PORT || 8787);
const jobs = new Map();
function saveJobs() {
  if (!settings.saveLogs) { try { fs.unlinkSync(JOBS_FILE); } catch {} return; }
  if (!settingsKey) return;
  try {
    const data = [...jobs.values()].filter((j) => j.status !== "running")
      .slice(-20).map((j) => ({ id: j.id, host: j.host, status: j.status, log: j.log }));
    write600(JOBS_FILE, encryptText(JSON.stringify(data)));
  } catch {}
}
try {  // 恢复的记录不给可用令牌，空令牌不得读日志/状态
  for (const j of JSON.parse(decryptText(fs.readFileSync(JOBS_FILE, "utf8").trim())))
    jobs.set(j.id, { ...j, token: crypto.randomBytes(16).toString("hex"), clients: new Set() });
} catch {}
function json(res, code, obj) {
  res.writeHead(code, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
  res.end(JSON.stringify(obj));
}
function readJson(req, res, limit, cb) {
  const chunks = []; let size = 0, done = false;
  req.on("data", (d) => {
    size += d.length;
    if (size > limit && !done) { done = true; json(res, 413, { error: "请求太大" }); req.destroy(); }
    else if (!done) chunks.push(d);
  });
  req.on("end", () => {
    if (done) return;
    try { cb(JSON.parse(Buffer.concat(chunks).toString() || "{}")); }
    catch { json(res, 400, { error: "JSON 格式不对" }); }
  });
  req.on("error", () => {});
}
const shellQuote = (v) => "'" + String(v).replace(/'/g, "'\\''") + "'";
function tokenEq(a, b) {
  return typeof a === "string" && a.length > 0 && a.length === b.length
    && crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b));
}
// 会话：只有登录发出的随机令牌算数，密码本身不能当令牌用（不绕过 15 分钟过期）
const sessions = new Map();  // token -> expiry
function issueSession() {
  const t = crypto.randomBytes(24).toString("hex");
  sessions.set(t, Date.now() + 15 * 60 * 1000);
  return t;
}
function sessionValid(req) {
  const t = req.headers["x-admin-token"] || "";
  if (sessions.get(t) > Date.now()) return true;
  sessions.delete(t); return false;
}
const loginFails = new Map();  // ip -> {n, until}
const loginLimited = (req) => (loginFails.get(req.socket.remoteAddress || "")?.until || 0) > Date.now();
function loginFailed(req) {
  const ip = req.socket.remoteAddress || "";
  const rec = loginFails.get(ip) || { n: 0, until: 0 };
  if (++rec.n >= 5) { rec.until = Date.now() + 10 * 60 * 1000; rec.n = 0; }
  loginFails.set(ip, rec);
  if (loginFails.size > 1000)  // 防内存无限涨
    for (const [k, v] of loginFails) if (v.until <= Date.now()) loginFails.delete(k);
}
function requireAdmin(req, res) {
  if (sessionValid(req)) { loginFails.delete(req.socket.remoteAddress || ""); return true; }
  if (loginLimited(req)) { json(res, 429, { error: "尝试过多，10 分钟后再试" }); return false; }
  loginFailed(req);
  json(res, 401, { error: "请先登录后台" });
  return false;
}
// SSH 参数校验：类型/端口/主机字符集，防对象注入让 ssh2 抛错拖垮进程
function validSsh(ssh) {
  if (!ssh || typeof ssh !== "object") return null;
  const host = typeof ssh.host === "string" ? ssh.host.trim() : "";
  const port = Number(ssh.port || 22);
  const username = typeof ssh.username === "string" && ssh.username ? ssh.username : "root";
  const password = typeof ssh.password === "string" ? ssh.password : "";
  const privateKey = typeof ssh.privateKey === "string" ? ssh.privateKey : "";
  if (!/^[A-Za-z0-9][A-Za-z0-9._:-]{0,252}$/.test(host)) return null;
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  if (username.length > 64 || /[\s\0]/.test(username)) return null;
  if (!password && !privateKey) return null;
  return { host, port, username,
           password: password || undefined, privateKey: privateKey || undefined };
}
function sshConnect(ssh, onReady, onError) {
  const conn = new Client();
  conn.on("ready", () => onReady(conn));
  conn.on("error", onError);
  if (ssh.password)
    conn.on("keyboard-interactive", (n, i, l, prompts, finish) =>
      finish(prompts.map(() => ssh.password)));
  try { conn.connect({ ...ssh, tryKeyboard: !!ssh.password, readyTimeout: 20000 }); }
  catch (e) { process.nextTick(() => onError(e)); }  // 私钥格式错等同步抛错不拖垮进程
  return conn;
}
// 一次性远程命令：超时/输出上限/只回调一次
function sshExec(ssh, cmd, cb) {
  let out = "", done = false;
  const finish = (code, note) => {
    if (done) return; done = true; clearTimeout(timer);
    try { conn.end(); } catch {}
    cb(code, note ? out + note : out);
  };
  const timer = setTimeout(() => finish(null, "\n[超时 120 秒，已断开]\n"), 120000);
  const append = (d) => { if (out.length < 200000) out += d.toString().slice(0, 200000 - out.length); };
  const conn = sshConnect(ssh, (c) =>
    c.exec("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; " + cmd,
      (err, stream) => {
        if (err) return finish(null, err.message);
        stream.on("data", append); stream.stderr.on("data", append);
        stream.on("close", (code) => finish(code));
      }),
    (e) => finish(null, e.message));
}
function startJob(ssh, envIn) {
  const job = { id: crypto.randomUUID(), host: ssh.host, ssh,
                token: crypto.randomBytes(16).toString("hex"),
                status: "running", log: "", clients: new Set() };
  jobs.set(job.id, job);
  while (jobs.size > 50) {  // 只留最近任务，SSH 凭据不无限期驻留
    const old = [...jobs.values()].find((j) => j.status !== "running" && j.id !== job.id);
    if (!old) break;
    jobs.delete(old.id);
  }
  const emit = (text) => {
    job.log = (job.log + text).slice(-500000);
    for (const res of job.clients) res.write(`data: ${JSON.stringify(text)}\n\n`);
  };
  let finished = false;
  const finish = (status) => {
    if (finished) return; finished = true;
    job.status = status;
    emit(`\n[结束] ${status}\n`);
    for (const res of job.clients) res.end();
    job.clients.clear();
    saveJobs();
  };
  const env = { ASSUME_YES: "1", ...(settings.defaults || {}), ...sanitizeEnv(envIn) };
  const envStr = Object.entries(env).map(([k, v]) => `${k}=${shellQuote(v)}`).join(" ");
  const scriptUrl = settings.scriptUrl || SCRIPT_URL;
  const sep = scriptUrl.includes("?") ? "&" : "?";
  const cmd =
    `command -v curl >/dev/null || (rm -f /etc/apt/sources.list.d/cloudflared.list; apt-get update && apt-get install -y --reinstall curl); curl -fsSL ${shellQuote(scriptUrl + sep + "t=" + Date.now())} -o /root/install-3x-ui-dual.sh` +
    ` && ${envStr} bash /root/install-3x-ui-dual.sh`;
  sshConnect(ssh, (conn) => {
    emit(`已连接 ${ssh.host}，开始部署…\n`);
    conn.exec(cmd, (err, stream) => {
      if (err) { emit("执行失败: " + err.message + "\n"); conn.end(); return finish("failed"); }
      stream.on("data", (d) => emit(d.toString()));
      stream.stderr.on("data", (d) => emit(d.toString()));
      stream.on("close", (code) => { conn.end(); finish(code === 0 ? "done" : "failed"); });
    });
  }, (err) => { emit("SSH 错误: " + err.message + "\n"); finish("failed"); });
  return job;
}
let certState = { status: "idle", domain: "", log: "" }, updateState = { status: "idle", log: "" };
let cachedVersion = null;
const STATIC = {};
for (const name of ["index.html", "admin.html"]) {
  try { STATIC[name] = fs.readFileSync(path.join(__dirname, "public", name)); }
  catch { STATIC[name] = null; }
}
const handler = (req, res) => {
  const url = new URL(req.url, "http://x");
  const origin = req.headers.origin || "";
  if (settings.allowedOrigin && origin === settings.allowedOrigin) {
    res.setHeader("Access-Control-Allow-Origin", origin);
    res.setHeader("Access-Control-Allow-Headers", "Content-Type, x-admin-token");
    res.setHeader("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
  }
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Referrer-Policy", "no-referrer");
  res.setHeader("X-Frame-Options", "DENY");
  if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }
  if (req.method === "GET" && ["/", "/index.html", "/admin"].includes(url.pathname)) {
    const page = STATIC[url.pathname === "/admin" ? "admin.html" : "index.html"];
    if (!page) return json(res, 500, { error: "页面文件缺失" });
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-cache" });
    return res.end(page);
  }
  if (!url.pathname.startsWith("/api/")) return json(res, 404, { error: "not found" });
  if (req.method === "GET" && url.pathname === "/api/public-config")
    return json(res, 200, { apiBase: settings.apiBase || "" });
  if (req.method === "GET" && url.pathname === "/api/status")
    return json(res, 200, { setup: SETUP_REQUIRED, auth: !!PASSWORD_HASH });
  if (req.method === "POST" && url.pathname === "/api/admin/setup") {
    if (!SETUP_REQUIRED) return json(res, 400, { error: "已设置过" });
    SETUP_REQUIRED = false;  // 先占位，防并发两个请求都通过检查后互相覆盖密码
    return readJson(req, res, 10000, (cfg) => {
      const pw = typeof cfg.password === "string" ? cfg.password : "";
      if (pw.length < 8) { SETUP_REQUIRED = true; return json(res, 400, { error: "密码至少 8 位" }); }
      if (!savePassword(pw)) { SETUP_REQUIRED = true; return json(res, 500, { error: "密码保存失败" }); }
      json(res, 200, { ok: true, session: issueSession() });
    });
  }
  if (req.method === "POST" && url.pathname === "/api/admin/login") {
    if (sessionValid(req))  // 已有会话直接续用，不延长过期时间
      return json(res, 200, { ok: true, session: req.headers["x-admin-token"] });
    if (loginLimited(req)) return json(res, 429, { error: "尝试过多，10 分钟后再试" });
    if (verifyPassword(req.headers["x-admin-token"] || "")) {
      loginFails.delete(req.socket.remoteAddress || "");
      return json(res, 200, { ok: true, session: issueSession() });
    }
    loginFailed(req);
    return json(res, 401, { error: "密码不对" });
  }
  const adminOnly = ["/api/admin/settings", "/api/admin/password", "/api/admin/restart", "/api/admin/jobs",
                     "/api/admin/update", "/api/admin/cert", "/api/admin/info"];
  if (adminOnly.includes(url.pathname) && !requireAdmin(req, res)) return;
  if (req.method === "POST" && url.pathname === "/api/admin/restart") {
    json(res, 200, { ok: true });
    return setTimeout(() => process.exit(0), 300);  // systemd Restart=always 拉起
  }
  if (req.method === "GET" && url.pathname === "/api/admin/settings")
    return json(res, 200, settings);
  if (req.method === "POST" && url.pathname === "/api/admin/password")
    return readJson(req, res, 10000, (cfg) => {
      if (process.env.LOGIN_PASSWORD)
        return json(res, 400, { error: "密码由 LOGIN_PASSWORD 环境变量管理，改环境变量后重启" });
      const pw = typeof cfg.password === "string" ? cfg.password : "";
      if (pw.length < 8) return json(res, 400, { error: "密码至少 8 位" });
      if (!savePassword(pw)) return json(res, 500, { error: "密码保存失败" });
      sessions.clear();  // 改密后旧会话全部失效
      json(res, 200, { ok: true, session: issueSession() });
    });
  if (req.method === "POST" && url.pathname === "/api/admin/settings")
    return readJson(req, res, 50000, (cfg) => {
      const next = { ...settings };
      const badUrl = (v, originOnly) => {
        if (v === "") return false;
        try {
          const u = new URL(v);
          return !["http:", "https:"].includes(u.protocol)
            || (originOnly && u.origin !== v);
        } catch { return true; }
      };
      for (const [k, msg, originOnly] of [["scriptUrl", "脚本地址不对（需 http/https）"],
          ["apiBase", "API 地址不对"], ["allowedOrigin", "Pages 域名不对", true]]) {
        if (typeof cfg[k] !== "string") continue;
        next[k] = cfg[k].trim(); if (k !== "scriptUrl") next[k] = next[k].replace(/\/$/, "");
        if (badUrl(next[k], originOnly)) return json(res, 400, { error: msg });
      }
      if (typeof cfg.saveLogs === "boolean") next.saveLogs = cfg.saveLogs;
      if (cfg.port !== undefined) {
        const port = cfg.port === "" ? 0 : Number(cfg.port);
        if (!Number.isInteger(port) || port < 0 || port > 65535)
          return json(res, 400, { error: "端口不对" });
        next.port = port;
      }
      if (cfg.defaults && typeof cfg.defaults === "object")
        next.defaults = sanitizeEnv(cfg.defaults);
      const prev = settings;
      settings = next;
      if (!saveSettings()) { settings = prev; return json(res, 500, { error: "设置保存失败" }); }
      if (prev.saveLogs !== next.saveLogs) saveJobs();
      json(res, 200, { ok: true });
    });
  if (req.method === "POST" && url.pathname === "/api/admin/update") {
    if (updateState.status === "running") return json(res, 409, { error: "正在更新" });
    if ([...jobs.values()].some((j) => j.status === "running"))
      return json(res, 409, { error: "有部署正在进行，完成后再更新" });
    updateState = { status: "running", log: "" };
    json(res, 200, { ok: true, log: "更新中，完成后自动重启" });
    const repo = path.join(__dirname, "..");
    const step = (file, args, opts) => new Promise((resolve) =>
      execFile(file, args, { timeout: 180000, ...opts },
        (err, stdout, stderr) => resolve({ err, out: String(stdout) + String(stderr) })));
    (async () => {
      for (const [file, args, opts] of [
        ["git", ["-C", repo, "fetch", "origin"], {}],
        ["git", ["-C", repo, "reset", "--hard", "origin/main"], {}],
        ["npm", ["ci", "--omit=dev"], { cwd: __dirname }],
      ]) {
        const { err, out } = await step(file, args, opts);
        if (err) {  // 更新失败不重启、不假报完成
          updateState = { status: "failed", log: out.slice(-1000) };
          return;
        }
      }
      updateState = { status: "done", log: "" };
      setTimeout(() => process.exit(0), 300);  // systemd 拉起新版
    })();
    return;
  }
  if (req.method === "POST" && url.pathname === "/api/admin/cert")
    return readJson(req, res, 10000, (cfg) => {
      const domain = typeof cfg.domain === "string" ? cfg.domain.trim().toLowerCase() : "";
      if (!/^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/.test(domain))
        return json(res, 400, { error: "域名不对" });
      if (certState.status === "running") return json(res, 409, { error: "证书正在申请" });
      const cfToken = typeof cfg.cfToken === "string" ? cfg.cfToken : "";
      certState = { status: "running", domain, log: "申请中" };
      json(res, 200, { ok: true, log: "证书申请中，约 1 分钟后刷新" });
      const env = cfToken ? `CF_Token=${shellQuote(cfToken)} ` : "";
      const dns = cfToken ? "--dns dns_cf" : "--standalone";
      // && 串联：签发失败就不装旧证书冒充成功
      const cmd =
        `(command -v acme.sh >/dev/null || curl -fsSL https://get.acme.sh | sh -s email=admin@${domain})` +
        ` && export PATH="$HOME/.acme.sh:$PATH" && mkdir -p /etc/ssl/node` +
        ` && ${env}acme.sh --issue ${dns} -d ${shellQuote(domain)} --keylength ec-256 --force` +
        ` && acme.sh --install-cert -d ${shellQuote(domain)} --ecc` +
        ` --fullchain-file /etc/ssl/node/fullchain.pem --key-file /etc/ssl/node/key.pem`;
      exec(cmd, { timeout: 300000, shell: "/bin/bash" }, (err, stdout, stderr) => {
        let ok = !err;
        if (ok) { try { new crypto.X509Certificate(fs.readFileSync(CERT_FILE)); }
                  catch { ok = false; } }
        certState = { status: ok ? "done" : "failed", domain,
                      log: (stdout + stderr).slice(-500) };
      });
    });
  if (req.method === "GET" && url.pathname === "/api/admin/info") {
    let cert = null;
    try {
      const x = new crypto.X509Certificate(fs.readFileSync(CERT_FILE));
      cert = { subject: x.subject, validTo: x.validTo };
    } catch {}
    if (cachedVersion === null) {
      try {
        cachedVersion = execFileSync("git",
          ["-C", path.join(__dirname, ".."), "rev-parse", "--short", "HEAD"],
          { timeout: 5000 }).toString().trim();
      } catch { cachedVersion = ""; }
    }
    return json(res, 200, { version: cachedVersion, cert, certState, updateState });
  }
  if (req.method === "GET" && url.pathname === "/api/admin/jobs")
    return json(res, 200, [...jobs.values()]
      .map((j) => ({ id: j.id, host: j.host, status: j.status, log: j.log })).reverse());
  if (req.method === "DELETE" && url.pathname === "/api/admin/jobs") {
    for (const [id, j] of jobs) if (j.status !== "running") jobs.delete(id);
    try { fs.unlinkSync(JOBS_FILE); }
    catch (e) { if (e.code !== "ENOENT") return json(res, 500, { error: "记录文件删除失败" }); }
    return json(res, 200, { ok: true });
  }
  if (req.method === "POST" && url.pathname === "/api/test-ssh")
    return readJson(req, res, 200000, (cfg) => {
      const ssh = validSsh(cfg.ssh);
      if (!ssh) return json(res, 400, { error: "SSH 主机/端口和密码/私钥必填" });
      let done = false;
      sshConnect(ssh,
        (conn) => { if (!done) { done = true; conn.end(); json(res, 200, { ok: true }); } },
        (e) => { if (!done) { done = true; json(res, 400, { error: e.message }); } });
    });
  if (req.method === "POST" && url.pathname === "/api/deploy")
    return readJson(req, res, 200000, (cfg) => {
      const ssh = validSsh(cfg.ssh);
      if (!ssh) return json(res, 400, { error: "SSH 主机/端口和密码/私钥必填" });
      if ([...jobs.values()].some((j) => j.host === ssh.host && j.status === "running"))
        return json(res, 409, { error: "该主机正在部署中" });
      const job = startJob(ssh, cfg.env);
      json(res, 200, { jobId: job.id, jobToken: job.token });
    });
  if (req.method === "POST" && url.pathname === "/api/exec")
    return readJson(req, res, 200000, (cfg) => {
      const ssh = validSsh(cfg.ssh);
      if (!ssh || typeof cfg.cmd !== "string" || !cfg.cmd || cfg.cmd.length > 10000)
        return json(res, 400, { error: "SSH 和命令必填" });
      sshExec(ssh, cfg.cmd, (code, out) => json(res, 200, { ok: true, code, out }));
    });
  const me = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/exec$/);
  if (req.method === "POST" && me) {
    const job = jobs.get(me[1]);
    if (!job?.ssh) return json(res, 404, { error: "任务不存在" });
    return readJson(req, res, 10000, (cfg) => {
      if (!tokenEq(cfg.t, job.token)) return json(res, 401, { error: "令牌不对" });
      if (typeof cfg.cmd !== "string" || !cfg.cmd || cfg.cmd.length > 10000)
        return json(res, 400, { error: "命令为空" });
      sshExec(job.ssh, cfg.cmd, (code, out) => {
        job.log = (job.log + "\n$ " + cfg.cmd + "\n" + out).slice(-500000);
        saveJobs();
        json(res, 200, { ok: true, code, out });
      });
    });
  }
  const ms = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/status$/);
  if (req.method === "GET" && ms) {
    const job = jobs.get(ms[1]);
    if (!job) return json(res, 404, { error: "任务不存在或已过期" });
    if (!tokenEq(url.searchParams.get("t"), job.token))
      return json(res, 401, { error: "令牌不对" });
    const result = job.log.split("\n")
      .filter((l) => /面板|订阅/.test(l) && /https?:\/\//.test(l) && !/<随机路径>|<subId>/.test(l));
    return json(res, 200, { status: job.status, lines: job.log.split("\n").filter(Boolean).length, result });
  }
  const m = url.pathname.match(/^\/api\/jobs\/([\w-]+)\/log$/);
  if (req.method === "GET" && m) {
    const job = jobs.get(m[1]);
    if (!job) return json(res, 404, { error: "任务不存在或已过期" });
    if (!sessionValid(req) && !tokenEq(url.searchParams.get("t"), job.token))
      return json(res, 401, { error: "日志在后台看" });
    res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-cache", Connection: "keep-alive" });
    if (job.log) res.write(`data: ${JSON.stringify(job.log)}\n\n`);
    if (job.status !== "running") return res.end();
    job.clients.add(res);
    req.on("close", () => job.clients.delete(res));
    return;
  }
  json(res, 404, { error: "not found" });
};
// HTTPS：CERT_FILE/KEY_FILE 指定，或自动用 /etc/ssl/node 下已有域名证书
let server;
try { server = https.createServer({ cert: fs.readFileSync(CERT_FILE), key: fs.readFileSync(KEY_FILE) }, handler); }
catch { server = http.createServer(handler); }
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
  }, 60 * 1000).unref();
}
server.on("error", (e) => { console.error("启动失败:", e.message); process.exit(1); });
server.listen(PORT, HOST, () => {
  console.log(`3x-ui Web UI: ${server instanceof https.Server ? "https" : "http"}://${HOST}:${PORT}`);
  console.log(SETUP_REQUIRED ? "首次运行：打开 /admin 设置后台密码"
                            : "后台密码: " + (PASSWORD_HASH ? "已设置（哈希存）" : "未设置"));
});
