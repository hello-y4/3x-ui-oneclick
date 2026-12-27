// 3x-ui 一键搭建 Worker 版：前端静态资源 + 后端 edgeport SSH 直接部署
// 部署：wrangler deploy。主页开放 SSH 部署（与 VPS 版一致），无后台。
import { connect } from "edgeport/ssh";

const SCRIPT_URL =
  "https://raw.githubusercontent.com/hello-y4/3x-ui-oneclick/main/install-3x-ui-dual.sh";
const ALLOWED_ENV = [
  "MODE", "DOMAIN", "PANEL_SUB", "SUB_SUB", "NODE_SUB",
  "PANEL_PORT", "SUB_PORT", "NODE_PORT", "BASE_PATH", "PANEL_USER", "PANEL_PASS",
  "SUB_PATH", "CLASH_PATH", "NODE_MODE", "WARP_MODE", "UDP443_MODE",
  "REALITY_DEST", "REALITY_SNI", "ROUTING_MODE", "XUI_VERSION", "XUI_SOURCE",
  "CF_API_TOKEN", "ACCESS_EMAIL", "TUNNEL_NAME", "ACME_EMAIL",
  "RECONFIGURE", "REPLACE_TUNNEL",
];
const quote = (v) => "'" + String(v).replace(/'/g, "'\\''") + "'";

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (url.pathname === "/admin" || url.pathname === "/admin.html") {
      return Response.redirect(url.origin + "/", 302);
    }
    if (url.pathname === "/api/status") {
      return Response.json({ auth: !!env.ADMIN_PASSWORD, worker: true });
    }
    if (url.pathname === "/api/login" && req.method === "POST") {
      const ok = !env.ADMIN_PASSWORD || req.headers.get("x-admin-token") === env.ADMIN_PASSWORD;
      return Response.json({ ok }, { status: ok ? 200 : 401 });
    }
    if (env.ADMIN_PASSWORD && req.headers.get("x-admin-token") !== env.ADMIN_PASSWORD) {
      return Response.json({ error: "请先登录" }, { status: 401 });
    }
    if (!["/api/deploy", "/api/test-ssh", "/api/exec"].includes(url.pathname) || req.method !== "POST") {
      return env.ASSETS.fetch(req);
    }
    let cfg;
    try { cfg = await req.json(); } catch {
      return Response.json({ error: "JSON 格式不对" }, { status: 400 });
    }
    if (!cfg.ssh?.host || (!cfg.ssh.password && !cfg.ssh.privateKey)) {
      return Response.json({ error: "SSH 主机和密码/私钥必填" }, { status: 400 });
    }
    if (url.pathname === "/api/test-ssh" || url.pathname === "/api/exec") {
      try {
        const ssh = await connect({
          hostname: cfg.ssh.host, port: Number(cfg.ssh.port || 22),
          username: cfg.ssh.username || "root",
          ...(cfg.ssh.password ? { password: cfg.ssh.password } : {}),
          ...(cfg.ssh.privateKey ? { privateKey: { pem: cfg.ssh.privateKey } } : {}),
        });
        if (url.pathname === "/api/test-ssh") {
          await ssh.close();
          return Response.json({ ok: true });
        }
        const ch = await ssh.execStream("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; "+(cfg.cmd||""));
        await ch.eof();
        let out = "";
        const pump = async (stream) => {
          const reader = stream.getReader();
          for (;;) { const { done, value } = await reader.read();
            if (done) break; out += new TextDecoder().decode(value); }
        };
        await Promise.all([pump(ch.stdout), pump(ch.stderr)]);
        const { code } = await ch.exit;
        await ssh.close();
        return Response.json({ ok: true, code, out: out.slice(0, 200000) });
      } catch (e) {
        return Response.json({ error: e?.message || String(e) }, { status: 400 });
      }
    }
    const vars = { ASSUME_YES: "1" };
    for (const k of ALLOWED_ENV) {
      const v = cfg.env?.[k];
      if (v !== undefined && v !== "") vars[k] = String(v);
    }
    const envStr = Object.entries(vars).map(([k, v]) => `${k}=${quote(v)}`).join(" ");
    const cmd =
      `command -v curl >/dev/null || (rm -f /etc/apt/sources.list.d/cloudflared.list; apt-get update && apt-get install -y --reinstall curl); curl -fsSL ${quote(SCRIPT_URL + "?t=" + Date.now())} -o /root/install-3x-ui-dual.sh` +
      ` && ${envStr} bash /root/install-3x-ui-dual.sh`;

    const { readable, writable } = new TransformStream();
    const writer = writable.getWriter();
    const enc = new TextEncoder();
    const write = (t) => writer.write(typeof t === "string" ? enc.encode(t) : t);
    (async () => {
      let ssh;
      try {
        await write(`连接 ${cfg.ssh.host}…\n`);
        ssh = await connect({
          hostname: cfg.ssh.host,
          port: Number(cfg.ssh.port || 22),
          username: cfg.ssh.username || "root",
          ...(cfg.ssh.password ? { password: cfg.ssh.password } : {}),
          ...(cfg.ssh.privateKey ? { privateKey: { pem: cfg.ssh.privateKey } } : {}),
        });
        const ch = await ssh.execStream("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH; "+cmd);
        await ch.eof();
        const pump = async (stream) => {
          const reader = stream.getReader();
          for (;;) {
            const { done, value } = await reader.read();
            if (done) break;
            await write(value);
          }
        };
        await Promise.all([pump(ch.stdout), pump(ch.stderr)]);
        const { code } = await ch.exit;
        await write(`\n[结束] ${code === 0 ? "done" : "failed (" + code + ")"}\n`);
      } catch (e) {
        await write("\nSSH 错误: " + (e?.message || e) + "\n[结束] failed\n");
      } finally {
        try { await ssh?.close(); } catch {}
        await writer.close();
      }
    })();
    return new Response(readable, {
      headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-cache" },
    });
  },
};
