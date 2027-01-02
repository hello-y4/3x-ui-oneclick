// 3x-ui 一键搭建 Worker 版：前端静态资源 + 后端 edgeport SSH 直接部署
// 部署：wrangler deploy。主页开放 SSH 部署（与 VPS 版一致），无后台。
import { connect } from "edgeport/ssh";
const SCRIPT_URL = "https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh";
const ALLOWED_ENV = ["MODE", "DOMAIN", "PANEL_SUB", "SUB_SUB", "NODE_SUB", "PANEL_PORT", "SUB_PORT",
  "NODE_PORT", "BASE_PATH", "PANEL_USER", "PANEL_PASS", "SUB_PATH", "CLASH_PATH", "NODE_MODE",
  "WARP_MODE", "UDP443_MODE", "REALITY_DEST", "REALITY_SNI", "ROUTING_MODE", "XUI_VERSION",
  "XUI_SOURCE", "CF_API_TOKEN", "ACCESS_EMAIL", "TUNNEL_NAME", "ACME_EMAIL", "RECONFIGURE", "REPLACE_TUNNEL"];
const quote = (v) => "'" + String(v).replace(/'/g, "'\\''") + "'";
const PATH_PREFIX = "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; ";
// 常量时间比较（先哈希再逐字节比，避免长度/前缀时序泄露）
async function tokenEq(a, b) {
  const enc = new TextEncoder();
  const [ha, hb] = await Promise.all([a, b].map((s) =>
    crypto.subtle.digest("SHA-256", enc.encode(s || ""))));
  const x = new Uint8Array(ha), y = new Uint8Array(hb);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}
function validSsh(ssh) {
  if (!ssh || typeof ssh !== "object") return null;
  const host = typeof ssh.host === "string" ? ssh.host.trim() : "";
  const port = Number(ssh.port || 22);
  const username = typeof ssh.username === "string" && ssh.username ? ssh.username : "root";
  if (!/^[A-Za-z0-9][A-Za-z0-9._:-]{0,252}$/.test(host)) return null;
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  if (username.length > 64 || /[\s\0]/.test(username)) return null;
  if (typeof ssh.password !== "string" && typeof ssh.privateKey !== "string") return null;
  if (!ssh.password && !ssh.privateKey) return null;
  return { hostname: host, port, username,
           ...(ssh.password ? { password: ssh.password } : {}),
           ...(ssh.privateKey ? { privateKey: { pem: ssh.privateKey } } : {}) };
}
async function pump(stream, onChunk) {
  const reader = stream.getReader();
  for (;;) { const { done, value } = await reader.read(); if (done) break; await onChunk(value); }
}
export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (url.pathname === "/admin" || url.pathname === "/admin.html")
      return Response.redirect(url.origin + "/", 302);
    if (url.pathname === "/api/status")
      return Response.json({ auth: !!env.ADMIN_PASSWORD, worker: true });
    const authed = !env.ADMIN_PASSWORD
      || await tokenEq(req.headers.get("x-admin-token"), env.ADMIN_PASSWORD);
    if (url.pathname === "/api/login" && req.method === "POST")
      return Response.json({ ok: authed }, { status: authed ? 200 : 401 });
    if (!authed) return Response.json({ error: "请先登录" }, { status: 401 });
    if (!["/api/deploy", "/api/test-ssh", "/api/exec"].includes(url.pathname)
        || req.method !== "POST")
      return env.ASSETS.fetch(req);
    let cfg;
    try { cfg = await req.json(); } catch { return Response.json({ error: "JSON 格式不对" }, { status: 400 }); }
    const sshCfg = validSsh(cfg?.ssh);
    if (!sshCfg)
      return Response.json({ error: "SSH 主机/端口和密码/私钥必填" }, { status: 400 });
    if (url.pathname === "/api/test-ssh" || url.pathname === "/api/exec") {
      if (url.pathname === "/api/exec"
          && (typeof cfg.cmd !== "string" || !cfg.cmd || cfg.cmd.length > 10000))
        return Response.json({ error: "命令为空" }, { status: 400 });
      let ssh;
      try {
        ssh = await connect(sshCfg);
        if (url.pathname === "/api/test-ssh") return Response.json({ ok: true });
        const ch = await ssh.execStream(PATH_PREFIX + cfg.cmd);
        await ch.eof();
        let out = "";
        const dec = new TextDecoder();
        const collect = (v) => {  // 边收边截断，输出再大也不爆内存
          if (out.length < 200000) out += dec.decode(v, { stream: true }).slice(0, 200000 - out.length);
        };
        await Promise.all([pump(ch.stdout, collect), pump(ch.stderr, collect)]);
        const { code } = await ch.exit;
        return Response.json({ ok: true, code, out });
      } catch (e) { return Response.json({ error: e?.message || String(e) }, { status: 400 }); }
      finally { try { await ssh?.close(); } catch {} }
    }
    const vars = { ASSUME_YES: "1" };
    for (const k of ALLOWED_ENV) {
      const v = cfg.env?.[k];
      if (["string", "number", "boolean"].includes(typeof v) && String(v) !== ""
          && String(v).length <= 4096 && !/[\0\r\n]/.test(String(v))) vars[k] = String(v);
    }
    const envStr = Object.entries(vars).map(([k, v]) => `${k}=${quote(v)}`).join(" ");
    const cmd =
      `command -v curl >/dev/null || (rm -f /etc/apt/sources.list.d/cloudflared.list; apt-get update && apt-get install -y --reinstall curl); curl -fsSL ${quote(SCRIPT_URL + "?t=" + Date.now())} -o /root/install-3x-ui-dual.sh` +
      ` && ${envStr} bash /root/install-3x-ui-dual.sh`;
    const { readable, writable } = new TransformStream();
    const writer = writable.getWriter();
    const enc = new TextEncoder();
    let clientGone = false;
    const write = async (t) => {
      if (clientGone) return;
      try { await writer.write(typeof t === "string" ? enc.encode(t) : t); }
      catch { clientGone = true; }  // 浏览器断开后不再写，避免未处理拒绝
    };
    (async () => {
      let ssh;
      try {
        await write(`连接 ${sshCfg.hostname}…\n`);
        ssh = await connect(sshCfg);
        const ch = await ssh.execStream(PATH_PREFIX + cmd);
        await ch.eof();
        await Promise.all([pump(ch.stdout, write), pump(ch.stderr, write)]);
        const { code } = await ch.exit;
        await write(`\n[结束] ${code === 0 ? "done" : "failed (" + code + ")"}\n`);
      } catch (e) {
        await write("\nSSH 错误: " + (e?.message || e) + "\n[结束] failed\n");
      } finally {
        try { await ssh?.close(); } catch {}
        try { await writer.close(); } catch {}
      }
    })();
    return new Response(readable, { headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-cache" } });
  },
};
