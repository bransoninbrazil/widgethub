// AI 用量中转（Cloudflare Worker + KV）
// Mac 把最新快照 PUT 上来，iPhone 小组件 GET 读取；iPhone 点 ↻ 时 POST 一个刷新请求，Mac 每隔几秒来看一眼。
// 没有账号体系：每台设备共用一串 ≥32 位的随机 ID（只存在 Mac 和手机的配置文件里），服务端只保存它的 SHA-256。
//
// 路由（<id> 为随机 ID）：
//   PUT  /v1/<id>/snapshot   body = 快照 JSON（≤ 64 KB）
//   GET  /v1/<id>/snapshot   → 快照 JSON（没有时 404）
//   POST /v1/<id>/refresh    → 记下“请求刷新”的时间
//   GET  /v1/<id>/refresh    → {"requestedAt": 秒}
//   PUT  /v1/<id>/script     body = 手机端脚本文本（≤ 256 KB）
//   GET  /v1/<id>/script     → 脚本文本（手机自我更新用，不依赖 iCloud 下载）
//
// 需要绑定一个 KV 命名空间，变量名 USAGE。

const MAX_BODY = 64 * 1024;

async function keyOf(id) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(id));
  return [...new Uint8Array(d)].map(b => b.toString(16).padStart(2, "0")).join("");
}

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

export default {
  async fetch(req, env) {
    const m = new URL(req.url).pathname.match(/^\/v1\/([A-Za-z0-9_-]{32,128})\/(snapshot|refresh|script)$/);
    if (!m) return json({ error: "not found" }, 404);
    const [, id, what] = m;
    const k = await keyOf(id);

    if (what === "snapshot") {
      if (req.method === "GET") {
        const v = await env.USAGE.get(`snap:${k}`);
        return v ? new Response(v, { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } })
                 : json({ error: "no data" }, 404);
      }
      if (req.method === "PUT") {
        const body = await req.text();
        if (body.length > MAX_BODY) return json({ error: "too large" }, 413);
        try { JSON.parse(body); } catch { return json({ error: "invalid json" }, 400); }
        await env.USAGE.put(`snap:${k}`, body);
        return json({ ok: true });
      }
    }

    if (what === "script") {
      if (req.method === "GET") {
        const v = await env.USAGE.get(`script:${k}`);
        return v ? new Response(v, { headers: { "content-type": "text/javascript; charset=utf-8", "cache-control": "no-store" } })
                 : json({ error: "no data" }, 404);
      }
      if (req.method === "PUT") {
        const body = await req.text();
        if (body.length > 4 * MAX_BODY) return json({ error: "too large" }, 413);
        await env.USAGE.put(`script:${k}`, body);
        return json({ ok: true });
      }
    }

    if (what === "refresh") {
      if (req.method === "POST") {
        const t = Date.now() / 1000;
        await env.USAGE.put(`req:${k}`, String(t));
        return json({ ok: true, requestedAt: t });
      }
      if (req.method === "GET") {
        const v = await env.USAGE.get(`req:${k}`);
        return json({ requestedAt: v ? Number(v) : 0 });
      }
    }
    return json({ error: "method not allowed" }, 405);
  },
};
