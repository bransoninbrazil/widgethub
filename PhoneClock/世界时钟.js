// 世界时钟 —— iPhone 桌面小组件（Scriptable），与 Mac 上的「世界时钟」组件一致
// 七个城市按时区从东到西排，北京第一；第一行 4 个、第二行 3 个
// 每格：☀︎/🌅/🌙 + 城市、当地时间（实时走动）、昨天/今天/明天 · 时差；工作时间 9–18 点亮显，本地城市带浅色底
// 改城市：编辑下面的 CITIES（与 Mac 端 ClockWidget/main.swift 同一份列表）

const CITIES = [
  ["北京", "Asia/Shanghai"],
  ["东京", "Asia/Tokyo"],
  ["新加坡", "Asia/Singapore"],
  ["巴黎", "Europe/Paris"],
  ["伦敦", "Europe/London"],
  ["纽约", "America/New_York"],
  ["洛杉矶", "America/Los_Angeles"],
]

const CARD_TOP = new Color("#6F5C9C")      // 与「AI用量」手机组件同一套紫粉色
const CARD_BOTTOM = new Color("#B07A8C")
const WHITE = Color.white()
const DIM = new Color("#FFFFFF", 0.6)
const SUN = new Color("#FFD973")

// ---------- 时区计算 ----------
function partsIn(tz, d = new Date()) {
  const f = new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23",
    year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" })
  const p = {}
  for (const x of f.formatToParts(d)) p[x.type] = x.value
  return { y: +p.year, mo: +p.month, d: +p.day, h: +p.hour % 24, mi: +p.minute, s: +p.second }
}

// 相对 UTC 的偏移（分钟）
function offsetMin(tz) {
  const now = new Date(); now.setMilliseconds(0)
  const p = partsIn(tz, now)
  return Math.round((Date.UTC(p.y, p.mo - 1, p.d, p.h, p.mi, p.s) - now.getTime()) / 60000)
}
const localOffset = () => -new Date().getTimezoneOffset()

// 该城市今天 0 点对应的真实时刻：小组件从它开始计时，显示的就是当地时间，而且一直在走
function midnightIn(tz) {
  const now = new Date(); now.setMilliseconds(0)
  const p = partsIn(tz, now)
  return new Date(now.getTime() - (p.h * 3600 + p.mi * 60 + p.s) * 1000)
}

function dayLabel(tz) {
  const a = partsIn(Intl.DateTimeFormat().resolvedOptions().timeZone), b = partsIn(tz)
  const diff = Math.round((Date.UTC(b.y, b.mo - 1, b.d) - Date.UTC(a.y, a.mo - 1, a.d)) / 86400000)
  return diff < 0 ? "昨天" : diff > 0 ? "明天" : "今天"
}

function offsetLabel(tz) {
  const diff = (offsetMin(tz) - localOffset()) / 60
  if (diff === 0) return "本地"
  const n = Number.isInteger(diff) ? `${Math.abs(diff)}` : Math.abs(diff).toFixed(1)
  return `${diff > 0 ? "+" : "−"}${n}小时`
}

// 东到西排序，北京始终第一
function sortedCities() {
  return CITIES.map(([name, tz]) => ({ name, tz, off: offsetMin(tz) }))
    .sort((a, b) => a.tz === "Asia/Shanghai" ? -1 : b.tz === "Asia/Shanghai" ? 1 : b.off - a.off)
}

// ---------- 视图 ----------
function addText(stack, s, font, color = WHITE) {
  const t = stack.addText(s)
  t.font = font
  t.textColor = color
  t.lineLimit = 1
  t.minimumScaleFactor = 0.7
  return t
}

function centered(parent, build) {
  const r = parent.addStack()
  r.layoutHorizontally()
  r.centerAlignContent()
  r.addSpacer()
  build(r)
  r.addSpacer()
  return r
}

function cityCell(parent, c, width, big) {
  const h = partsIn(c.tz).h
  const working = h >= 9 && h < 18
  const dusk = (h >= 6 && h < 9) || (h >= 18 && h < 22)
  const isLocal = c.off === localOffset()

  const cell = parent.addStack()
  cell.layoutVertically()
  cell.size = new Size(width, 0)
  cell.setPadding(4, 2, 4, 2)
  cell.cornerRadius = 10
  if (isLocal) cell.backgroundColor = new Color("#FFFFFF", 0.14)

  centered(cell, r => {
    const sym = SFSymbol.named(working ? "sun.max.fill" : dusk ? "sun.horizon.fill" : "moon.fill")
    sym.applyFont(Font.semiboldSystemFont(8))
    const img = r.addImage(sym.image)
    img.imageSize = new Size(big ? 11 : 9, big ? 11 : 9)
    img.tintColor = working ? SUN : DIM
    r.addSpacer(3)
    addText(r, c.name, Font.semiboldSystemFont(big ? 13 : 11))
  })
  cell.addSpacer(1)
  centered(cell, r => {
    const t = r.addDate(midnightIn(c.tz))
    t.applyTimerStyle()
    t.centerAlignText()
    t.font = Font.lightMonospacedSystemFont(big ? 22 : 17)
    t.textColor = working ? WHITE : new Color("#FFFFFF", 0.72)
    t.lineLimit = 1
    t.minimumScaleFactor = 0.7
  })
  cell.addSpacer(1)
  centered(cell, r => addText(r, `${dayLabel(c.tz)} · ${offsetLabel(c.tz)}`, Font.mediumSystemFont(big ? 10 : 8.5), DIM))
}

function buildWidget(family) {
  const w = new ListWidget()
  const g = new LinearGradient()
  g.colors = [CARD_TOP, CARD_BOTTOM]
  g.locations = [0, 1]
  w.backgroundGradient = g

  const list = sortedCities()
  // 下一个城市跨午夜时刷新，让计时器从新的 0 点重新开始；平时 15 分钟刷新一次（更新图标、明暗）
  const nextMidnight = Math.min(...list.map(c => midnightIn(c.tz).getTime() + 86400000))
  w.refreshAfterDate = new Date(Math.min(nextMidnight + 5000, Date.now() + 15 * 60 * 1000))

  if (family === "small") {
    // 小号：北京 + 本地
    w.setPadding(10, 8, 10, 8)
    const local = list.find(c => c.off === localOffset())
    const two = [list[0], local && local !== list[0] ? local : list[1]]
    two.forEach((c, i) => { if (i > 0) w.addSpacer(); cityCell(w, c, 140, true) })
    return w
  }

  const big = family === "large"
  const width = big ? 80 : 79
  w.setPadding(10, 8, 10, 8)
  if (big) w.addSpacer()
  const rows = [list.slice(0, 4), list.slice(4)]
  rows.forEach((items, i) => {
    if (i > 0) w.addSpacer(big ? 24 : 6)
    centered(w, r => items.forEach((c, j) => { if (j > 0) r.addSpacer(2); cityCell(r, c, width, big) }))
  })
  if (big) w.addSpacer()
  return w
}

const family = config.widgetFamily || "medium"
const widget = buildWidget(family)
if (config.runsInWidget) Script.setWidget(widget)
else if (family === "small") await widget.presentSmall()
else if (family === "large") await widget.presentLarge()
else await widget.presentMedium()
Script.complete()
