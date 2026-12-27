// Variables used by Scriptable.
// These must be at the very top of the file. Do not edit.
// icon-color: orange; icon-glyph: sf:wand.and.stars;
// AI 用量 —— iPhone 桌面小组件（Scriptable）
// 数据由 Mac 上的「AI 用量」桌面组件每分钟写入 iCloud Drive，这里只负责显示。
// 支持小 / 中 / 大三种尺寸：小号显示前 2 项，中号 3 项，大号最多 6 项。

const CARD_TOP = new Color("#6F5C9C")      // 与桌面组件相近的紫粉玻璃色
const CARD_BOTTOM = new Color("#B07A8C")
const WHITE = Color.white()
const DIM = new Color("#FFFFFF", 0.65)
const TRACK = new Color("#FFFFFF", 0.22)

// ---------- 读数据 ----------
// 小组件里 iCloud 文件常常还没下载、下载又可能卡住：最多等 4 秒，读不到就用上一次成功读到的本地缓存
const LOCAL = FileManager.local()
const CACHE = LOCAL.joinPath(LOCAL.documentsDirectory(), "ai-usage-cache.json")

// ---------- 云端中转：手机直接联网读 Mac 刚上传的数据，不等 iCloud ----------
// 地址和 ID 由 Mac 写进 Scriptable 文件夹的 ai-relay.json（只需同步一次）；没有这个文件时只走 iCloud
async function relayConfig() {
  const fm = FileManager.iCloud()
  const p = fm.joinPath(fm.documentsDirectory(), "ai-relay.json")
  try {
    if (!fm.fileExists(p)) return null
    if (!fm.isFileDownloaded(p)) {
      await Promise.race([fm.downloadFileFromiCloud(p), new Promise(r => Timer.schedule(4000, false, r))])
      if (!fm.isFileDownloaded(p)) return null
    }
    const c = JSON.parse(fm.readString(p))
    if (c.url && c.id) {
      try { LOCAL.writeString(LOCAL.joinPath(LOCAL.documentsDirectory(), "ai-relay.json"), JSON.stringify(c)) } catch (e) {}
      return c
    }
  } catch (e) {}
  // iCloud 一时读不到：用上次存在本机的那份
  try { return JSON.parse(LOCAL.readString(LOCAL.joinPath(LOCAL.documentsDirectory(), "ai-relay.json"))) } catch (e) { return null }
}

async function relayCall(cfg, what, method = "GET") {
  const r = new Request(`${cfg.url}/v1/${cfg.id}/${what}`)
  r.method = method
  r.timeoutInterval = 8
  return await r.loadJSON()
}

async function loadSnapshot() {
  const cfg = await relayConfig()
  if (cfg) {
    try {
      const s = await relayCall(cfg, "snapshot")
      if (s && s.tools) {
        try { LOCAL.writeString(CACHE, JSON.stringify(s)) } catch (e) {}
        return s
      }
    } catch (e) { /* 没网或中转不可用：退回 iCloud */ }
  }
  const fm = FileManager.iCloud()
  const candidates = [fm.joinPath(fm.documentsDirectory(), "ai-usage.json")]
  // 备用：在 Scriptable 设置 → File Bookmarks 里把 iCloud Drive/AI用量 文件夹加为书签“AI用量”
  if (fm.bookmarkExists("AI用量")) candidates.push(fm.joinPath(fm.bookmarkedPath("AI用量"), "usage.json"))
  let best = null
  for (const p of candidates) {
    try {
      if (!fm.fileExists(p)) continue
      if (!fm.isFileDownloaded(p)) {
        await Promise.race([fm.downloadFileFromiCloud(p), new Promise(r => Timer.schedule(4000, false, r))])
        if (!fm.isFileDownloaded(p)) continue
      }
      const s = JSON.parse(fm.readString(p))
      if (s && s.tools && (!best || s.generatedAt > best.generatedAt)) best = s
    } catch (e) { /* 试下一个 */ }
  }
  let cached = null
  try { if (LOCAL.fileExists(CACHE)) cached = JSON.parse(LOCAL.readString(CACHE)) } catch (e) {}
  if (best && (!cached || best.generatedAt >= cached.generatedAt)) {
    try { LOCAL.writeString(CACHE, JSON.stringify(best)) } catch (e) {}
    return best
  }
  return cached || best
}

// ---------- DeepSeek：手机直接查余额（官方接口，不经过 Mac） ----------
// API Key 只存在这台 iPhone 的钥匙串里，不写进 iCloud 文件，也不会同步到 Mac
const DS_KEY = "deepseek_api_key"

async function fetchDeepSeek() {
  if (!Keychain.contains(DS_KEY)) return null
  try {
    const req = new Request("https://api.deepseek.com/user/balance")
    req.headers = { "Authorization": `Bearer ${Keychain.get(DS_KEY)}`, "Accept": "application/json" }
    req.timeoutInterval = 8
    const d = await req.loadJSON()
    if (req.response.statusCode === 401) return { error: "API Key 无效，在 Scriptable 里运行本脚本重新设置" }
    const info = (d.balance_infos || []).find(b => b.currency === "CNY") || (d.balance_infos || [])[0]
    if (!info) return null
    const sign = info.currency === "USD" ? "$" : "¥"
    const granted = parseFloat(info.granted_balance || "0")
    return {
      amount: `${sign}${parseFloat(info.total_balance).toFixed(2)}`,
      window: granted > 0 ? `余额 · 含赠送 ${sign}${granted.toFixed(2)}` : (d.is_available === false ? "余额不足" : "余额 · 手机直查"),
      updatedAt: Date.now() / 1000,
    }
  } catch (e) { return null }   // 没网等：继续用 Mac 同步来的数值
}

async function withDeepSeek(snap) {
  const ds = await fetchDeepSeek()
  if (!ds) return snap
  const base = { id: "deepseek", name: "DeepSeek", plan: "按量", symbol: "fish.fill", color: "#4D6BFE" }
  const row = ds.error ? { note: ds.error } : { amount: ds.amount, window: ds.window, updatedAt: ds.updatedAt }
  if (!snap || !snap.tools) return { generatedAt: Date.now() / 1000, tools: [{ ...base, ...row }] }
  const i = snap.tools.findIndex(t => t.id === "deepseek")
  if (i < 0) return snap                       // 在 Mac 上被隐藏了：手机也不显示
  if (ds.error) snap.tools[i] = { ...snap.tools[i], extra: ds.error }
  else snap.tools[i] = { ...snap.tools[i], ...row, percent: undefined, note: undefined }
  return snap
}

async function setupDeepSeekKey() {
  const a = new Alert()
  a.title = "DeepSeek 余额"
  a.message = Keychain.contains(DS_KEY)
    ? "已设置 API Key，小组件会直接查询余额。"
    : "填入 DeepSeek API Key（platform.deepseek.com → API keys 创建），手机就能直接查余额，不用等 Mac。"
  a.addSecureTextField("sk-…", "")
  a.addAction(Keychain.contains(DS_KEY) ? "更换 Key" : "保存")
  if (Keychain.contains(DS_KEY)) a.addDestructiveAction("删除 Key")
  a.addCancelAction(Keychain.contains(DS_KEY) ? "直接预览" : "跳过")
  const r = await a.present()
  const key = a.textFieldValue(0).trim()
  if (r === 0 && key) Keychain.set(DS_KEY, key)
  else if (r === 1 && Keychain.contains(DS_KEY)) Keychain.remove(DS_KEY)
}

// ---------- 小工具 ----------
function relativeReset(ts) {
  if (!ts) return null
  const s = ts - Date.now() / 1000
  if (s <= 0) return "已重置"
  const h = Math.floor(s / 3600)
  if (h >= 24) return `${Math.floor(h / 24)} 天 ${h % 24} 小时后重置`
  if (h >= 1) return `${h} 小时后重置`
  return `${Math.max(Math.floor(s / 60), 1)} 分钟后重置`
}

function barColor(p) {
  if (p >= 90) return new Color("#FF6B66")
  if (p >= 70) return new Color("#FFB84D")
  return new Color("#FFFFFF", 0.92)
}

function barImage(width, pct) {
  const h = 4
  const ctx = new DrawContext()
  ctx.size = new Size(width, h)
  ctx.opaque = false
  ctx.respectScreenScale = true
  const track = new Path()
  track.addRoundedRect(new Rect(0, 0, width, h), h / 2, h / 2)
  ctx.addPath(track); ctx.setFillColor(TRACK); ctx.fillPath()
  const w = Math.max(width * Math.min(pct / 100, 1), h)
  const fill = new Path()
  fill.addRoundedRect(new Rect(0, 0, w, h), h / 2, h / 2)
  ctx.addPath(fill); ctx.setFillColor(barColor(pct)); ctx.fillPath()
  return ctx.getImage()
}

function addIcon(stack, t, size) {
  const box = stack.addStack()
  box.size = new Size(size, size)
  box.cornerRadius = size * 0.26
  box.backgroundColor = new Color(t.color || "#888888")
  box.centerAlignContent()
  const sym = SFSymbol.named(t.symbol || "sparkles")
  if (sym) {
    sym.applyFont(Font.semiboldSystemFont(size * 0.5))
    const img = box.addImage(sym.image)
    img.tintColor = WHITE
    img.imageSize = new Size(size * 0.56, size * 0.56)
  }
}

function addText(stack, s, font, color = WHITE) {
  const t = stack.addText(s)
  t.font = font
  t.textColor = color
  t.lineLimit = 1
  return t
}

// ---------- 一行 ----------
function addRow(parent, t, rowWidth, compact) {
  const row = parent.addStack()
  row.layoutHorizontally()
  row.centerAlignContent()
  addIcon(row, t, compact ? 20 : 24)
  row.addSpacer(compact ? 7 : 9)

  const col = row.addStack()
  col.layoutVertically()

  const head = col.addStack()
  head.layoutHorizontally()
  head.centerAlignContent()
  addText(head, t.name, Font.semiboldSystemFont(compact ? 11.5 : 13))
  if (t.plan && !compact) {
    head.addSpacer(5)
    const chip = head.addStack()
    chip.setPadding(1, 5, 1, 5)
    chip.cornerRadius = 6
    chip.backgroundColor = new Color("#FFFFFF", 0.2)
    addText(chip, t.plan, Font.boldSystemFont(9))
  }
  head.addSpacer()
  const value = t.percent != null ? `${Math.round(t.percent)}%` : (t.amount || "")
  if (value) addText(head, value, Font.semiboldMonospacedSystemFont(compact ? 11.5 : 13))

  col.addSpacer(3)
  const textW = rowWidth - (compact ? 27 : 33)
  if (t.percent != null) {
    const img = col.addImage(barImage(textW, t.percent))
    img.imageSize = new Size(textW, 4)
    if (!compact) {
      col.addSpacer(3)
      const sub = [t.window, relativeReset(t.resetsAt)].filter(Boolean).join(" · ")
      addText(col, sub, Font.mediumSystemFont(9.5), DIM)
    }
  } else {
    addText(col, t.amount ? (t.window || "") : (t.note || ""), Font.mediumSystemFont(9.5), DIM)
  }
  if (t.extra && !compact) {
    col.addSpacer(2)
    addText(col, t.extra, Font.mediumSystemFont(9.5), DIM)
  }
}

// ---------- 组装 ----------
async function buildWidget(family) {
  const w = new ListWidget()
  const g = new LinearGradient()
  g.colors = [CARD_TOP, CARD_BOTTOM]
  g.locations = [0, 1]
  w.backgroundGradient = g
  w.refreshAfterDate = new Date(Date.now() + 5 * 60 * 1000)

  const snap = await withDeepSeek(await loadSnapshot())
  if (!snap || !snap.tools) {
    w.setPadding(14, 14, 14, 14)
    addText(w, "AI 用量", Font.semiboldSystemFont(14))
    w.addSpacer(6)
    addText(w, "还没收到 Mac 的数据。请确认 Mac 上的「AI 用量」组件在运行，并已登录 iCloud。", Font.mediumSystemFont(11), DIM).lineLimit = 4
    return w
  }

  const limits = { small: 2, medium: 3, large: 6, extraLarge: 6 }
  const tools = snap.tools.slice(0, limits[family] || 3)
  const compact = family === "small"
  const width = { small: 158, medium: 338, large: 338 }[family] || 338
  const pad = compact ? 12 : (family === "medium" ? 12 : 15)
  w.setPadding(pad, pad, pad, pad)

  if (family === "large") {
    const top = w.addStack()
    top.centerAlignContent()
    addText(top, "AI 用量", Font.semiboldSystemFont(15))
    top.addSpacer()
    w.addSpacer(10)
  }

  tools.forEach((t, i) => {
    if (i > 0) w.addSpacer()
    addRow(w, t, width - pad * 2, compact)
  })
  w.addSpacer()

  // 底部：数据时间 + 右下角 ↻（点一下让 Mac 立即刷新）
  const age = Date.now() / 1000 - snap.generatedAt
  const df = new DateFormatter()
  df.dateFormat = "HH:mm"
  const when = df.string(new Date(snap.generatedAt * 1000))
  const foot = w.addStack()
  foot.layoutHorizontally()
  foot.centerAlignContent()
  foot.addSpacer()
  addText(foot, age > 20 * 60 ? `Mac 未在线 · 数据更新于 ${when}` : `更新于 ${when}`,
          Font.mediumSystemFont(8.5), age > 20 * 60 ? new Color("#FFD27A") : DIM)
  foot.addSpacer(5)
  const btn = foot.addStack()
  btn.size = new Size(16, 16)
  btn.cornerRadius = 8
  btn.backgroundColor = new Color("#FFFFFF", 0.2)
  btn.centerAlignContent()
  const sym = SFSymbol.named("arrow.clockwise")
  sym.applyFont(Font.boldSystemFont(8))
  const icon = btn.addImage(sym.image)
  icon.tintColor = WHITE
  icon.imageSize = new Size(8, 8)
  btn.url = `scriptable:///run/${encodeURIComponent(Script.name())}?refresh=1`
  return w
}

// 点了 ↻：写一个请求文件给 Mac，等最多 25 秒拿到新数据
async function requestRefresh() {
  const fm = FileManager.iCloud()
  const dir = fm.documentsDirectory()
  const asked = Date.now() / 1000
  // 有中转时直接发到云端（Mac 10 秒内收到）；iCloud 请求文件照写一份作备用
  const cfg = await relayConfig()
  if (cfg) { try { await relayCall(cfg, "refresh", "POST") } catch (e) {} }
  fm.writeString(fm.joinPath(dir, "ai-refresh-request.json"), JSON.stringify({ requestedAt: asked }))
  for (let i = 0; i < 25; i++) {
    await new Promise(r => Timer.schedule(1000, false, r))
    const snap = await loadSnapshot()
    if (snap && snap.generatedAt > asked) return true
  }
  return false
}

// ---------- 自我更新：从中转下载最新脚本覆盖自己（下次运行生效），不再依赖 iCloud 把新脚本下载到手机 ----------
async function selfUpdate() {
  const cfg = await relayConfig()
  if (!cfg) return
  try {
    const r = new Request(`${cfg.url}/v1/${cfg.id}/script`)
    r.timeoutInterval = 8
    const code = await r.loadString()
    if (r.response.statusCode !== 200 || !code.includes("AI 用量 —— iPhone 桌面小组件")) return
    const fm = FileManager.iCloud()
    const me = module.filename
    let current = ""
    try { current = fm.readString(me) } catch (e) {}
    if (current !== code) fm.writeString(me, code)
  } catch (e) { /* 没网：下次再试 */ }
}
await selfUpdate()

const family = config.widgetFamily || "large"
if (!config.runsInWidget && args.queryParameters && args.queryParameters.refresh) {
  const ok = await requestRefresh()
  const n = new Notification()
  n.title = "AI 用量"
  n.body = ok ? "已刷新，小组件稍后更新" : "Mac 暂未响应，请确认 Mac 开机联网"
  await n.schedule()
  App.close()
}
// 在 Scriptable 里直接运行（不是点 ↻）：先问是否设置 / 更换 DeepSeek API Key
if (!config.runsInWidget && !(args.queryParameters && args.queryParameters.refresh)) await setupDeepSeekKey()
const widget = await buildWidget(family)
if (config.runsInWidget) {
  Script.setWidget(widget)
} else if (!(args.queryParameters && args.queryParameters.refresh)) {
  // 在 Scriptable 里直接运行时预览
  if (family === "small") await widget.presentSmall()
  else if (family === "medium") await widget.presentMedium()
  else await widget.presentLarge()
}
Script.complete()
