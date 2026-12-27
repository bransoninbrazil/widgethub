// 生成 ../CityData.swift：国家和地区 → 城市 → 时区
//   npm i cldr-dates-full cldr-localenames-full pinyin-pro opencc-js（放在别处，不进仓库），再 node 生成.mjs <那个文件夹> <首都.json>
// 来源：IANA 时区库的 zone.tab（哪个国家用哪些时区）、Unicode CLDR（国家和城市的中英文名）、Wikidata（首都，查询见 首都.rq，CC0）
// 规则：同一个国家里全年时间都一样的时区只留一个；每个国家至少有首都；再加下面这些重点城市
import fs from 'node:fs'
import { createRequire } from 'node:module'
const [lib, capFile] = process.argv.slice(2)
const need = createRequire(lib + '/')
const { pinyin } = need('pinyin-pro')
const t2s = need('opencc-js').Converter({ from: 't', to: 'cn' })
const json = f => JSON.parse(fs.readFileSync(f, 'utf8'))
const exemplar = l => json(`${lib}/node_modules/cldr-dates-full/main/${l}/timeZoneNames.json`).main[l].dates.timeZoneNames.zone
const land = l => json(`${lib}/node_modules/cldr-localenames-full/main/${l}/territories.json`).main[l].localeDisplayNames.territories
const zhZ = exemplar('zh'), enZ = exemplar('en'), zhC = land('zh'), enC = land('en')

const skip = new Set(['AQ', 'TF', 'UM', 'GS', 'IO'])      // 没有常住居民
const nameOf = { HK: '中国香港', MO: '中国澳门', TW: '中国台湾', AE: '阿联酋', CD: '刚果（金）', CG: '刚果（布）', PS: '巴勒斯坦' }
const also = { GB: '英格兰 苏格兰 威尔士 北爱尔兰 UK Britain England Scotland Wales', US: 'USA America', AE: 'UAE 阿拉伯联合酋长国', KR: '南韩 Korea', KP: '北韩 North Korea',
  AU: '澳洲', NZ: '纽西兰', RU: '俄国', NL: 'Holland', ID: '印尼', SA: '沙特', CZ: 'Czech Republic', TR: 'Turkey', MM: 'Burma', HK: '香港 HK', MO: '澳门 Macao', TW: '台湾 Taiwan',
  CN: '大陆 PRC', BR: 'Brasil', DE: 'Deutschland', ES: 'España', IT: 'Italia', CI: '象牙海岸 Ivory Coast', CD: 'Congo Kinshasa', CG: 'Congo Brazzaville', SZ: 'Swaziland', MK: 'Macedonia' }
// 首都所在时区不是该国第一个时区的，以及 Wikidata 里要改的名字
const capital = { CN: [['北京', 'Beijing']], US: [['华盛顿', 'Washington']], TW: [['台北', 'Taipei']], JP: [['东京', 'Tokyo']], HK: [['香港', 'Hong Kong']], MO: [['澳门', 'Macau']],
  MP: [['塞班', 'Saipan']], BQ: [['克拉伦代克', 'Kralendijk']], EH: [['阿尤恩', 'El Aaiun']], SJ: [['朗伊尔城', 'Longyearbyen']], TK: [['法考福', 'Fakaofo']], LK: [['科伦坡', 'Colombo']],
  PS: [['拉姆安拉', 'Ramallah']], GQ: [['马拉博', 'Malabo']], NR: [['亚伦', 'Yaren']], KZ: [['阿斯塔纳', 'Astana']], VA: [['梵蒂冈', 'Vatican City']] }
// 重点城市：中文、英文、时区（不写就用该国第一个时区）、其他搜索词
const major = {
  CN: [], JP: [['大阪', 'Osaka']], VN: [['胡志明市', 'Ho Chi Minh City', , 'Saigon 西贡']], IN: [['孟买', 'Mumbai'], ['班加罗尔', 'Bangalore'], ['加尔各答', 'Kolkata']], PK: [['卡拉奇', 'Karachi']], KZ: [['阿拉木图', 'Almaty']],
  AE: [['迪拜', 'Dubai']], IL: [['特拉维夫', 'Tel Aviv']], TR: [['伊斯坦布尔', 'Istanbul']], SA: [['吉达', 'Jeddah']], MM: [['仰光', 'Yangon']], TH: [['清迈', 'Chiang Mai'], ['普吉', 'Phuket']], ID: [['巴厘岛', 'Bali', 'Asia/Makassar']],
  CH: [['苏黎世', 'Zurich'], ['日内瓦', 'Geneva']], DE: [['慕尼黑', 'Munich'], ['法兰克福', 'Frankfurt'], ['汉堡', 'Hamburg']], IT: [['米兰', 'Milan']], ES: [['巴塞罗那', 'Barcelona']], GB: [['曼彻斯特', 'Manchester'], ['爱丁堡', 'Edinburgh']],
  NL: [['鹿特丹', 'Rotterdam']], PT: [['波尔图', 'Porto']], FR: [['里昂', 'Lyon']], RU: [['圣彼得堡', 'Saint Petersburg', 'Europe/Moscow'], ['萨马拉', 'Samara', 'Europe/Samara'], ['海参崴', 'Vladivostok', 'Asia/Vladivostok', '符拉迪沃斯托克']],
  ZA: [['约翰内斯堡', 'Johannesburg']], NG: [['拉各斯', 'Lagos']], MA: [['卡萨布兰卡', 'Casablanca']], TZ: [['达累斯萨拉姆', 'Dar es Salaam']], CI: [['阿比让', 'Abidjan']],
  US: [['纽约', 'New York', 'America/New_York'], ['洛杉矶', 'Los Angeles', 'America/Los_Angeles'], ['芝加哥', 'Chicago', 'America/Chicago'], ['旧金山', 'San Francisco', 'America/Los_Angeles'], ['硅谷', 'Silicon Valley', 'America/Los_Angeles'], ['西雅图', 'Seattle', 'America/Los_Angeles'], ['拉斯维加斯', 'Las Vegas', 'America/Los_Angeles'],
    ['休斯敦', 'Houston', 'America/Chicago'], ['达拉斯', 'Dallas', 'America/Chicago'], ['迈阿密', 'Miami', 'America/New_York'], ['波士顿', 'Boston', 'America/New_York'], ['檀香山', 'Honolulu', 'Pacific/Honolulu', 'Hawaii 夏威夷 火奴鲁鲁'], ['安克雷奇', 'Anchorage', 'America/Anchorage', 'Alaska 阿拉斯加'], ['凤凰城', 'Phoenix', 'America/Phoenix']],
  CA: [['多伦多', 'Toronto'], ['蒙特利尔', 'Montreal'], ['温哥华', 'Vancouver', 'America/Vancouver'], ['卡尔加里', 'Calgary', 'America/Edmonton']],
  BR: [['圣保罗', 'São Paulo', 'America/Sao_Paulo'], ['里约热内卢', 'Rio de Janeiro', 'America/Sao_Paulo'], ['玛瑙斯', 'Manaus', 'America/Manaus']], MX: [['坎昆', 'Cancún', 'America/Cancun'], ['瓜达拉哈拉', 'Guadalajara', 'America/Mexico_City']], EC: [['瓜亚基尔', 'Guayaquil']], BO: [],
  AU: [['悉尼', 'Sydney', 'Australia/Sydney'], ['墨尔本', 'Melbourne', 'Australia/Melbourne'], ['布里斯班', 'Brisbane', 'Australia/Brisbane']], NZ: [['奥克兰', 'Auckland']],
}
const capZone = { US: 'America/New_York', CA: 'America/Toronto', AU: 'Australia/Sydney', BR: 'America/Sao_Paulo', RU: 'Europe/Moscow', MX: 'America/Mexico_City', KZ: 'Asia/Almaty', FM: 'Pacific/Pohnpei', UA: 'Europe/Kyiv', UZ: 'Asia/Tashkent' }
// 最常用的不是首都，重点城市排前面
const majorFirst = new Set(['US', 'CA', 'AU', 'BR', 'NZ', 'CH', 'TR', 'ZA'])
// 旧系统只认旧写法
const oldID = { 'Europe/Kyiv': 'Europe/Kiev' }
const rename = { 拉巴斯城: '拉巴斯城', 吉布提市: '吉布提', 卢森堡市: '卢森堡', 突尼斯市: '突尼斯', 哈密尔顿: '哈密尔顿', 斯里巴加湾市: '斯里巴加湾', 爱德华七世角: '' }
// 中国都用北京时间，搜其他城市也出来北京
const extraWords = { 北京: '上海 广州 深圳 杭州 成都 重庆 天津 武汉 南京 西安 苏州 厦门 青岛 长沙 郑州 福州 昆明 沈阳 哈尔滨 乌鲁木齐 拉萨 Shanghai Guangzhou Shenzhen' }
// 没有搜索时排在前面的国家
const hot = 'CN HK TW MO JP KR SG US GB FR DE BR AE AU CA TH VN MY ID PH IN RU IT ES CH NL PT TR SA QA MX AR ZA EG NZ'.split(' ')

const zones = {}
for (const l of fs.readFileSync('/usr/share/zoneinfo/zone.tab', 'utf8').split('\n')) {
  if (!l || l[0] === '#') continue
  const [c, , z] = l.split('\t')
  if (!skip.has(c)) (zones[c] ??= []).push(z)
}
zones.CN = ['Asia/Shanghai']
zones.UA = ['Europe/Kyiv']      // 只留首都的时区
const caps = {}
for (const r of json(capFile).results.bindings) {
  const zh = t2s((r.cn || r.hans || r.zh)?.value ?? '')
  if (zh && r.en) (caps[r.iso.value] ??= []).push([rename[zh] ?? zh, r.en.value])
}
const at = (z, d) => new Intl.DateTimeFormat('en', { timeZone: z, timeZoneName: 'longOffset' }).formatToParts(d).find(p => p.type === 'timeZoneName').value
// 全年每半个月看一次，都一样才算同一个
const year = Array.from({ length: 24 }, (_, i) => new Date(Date.UTC(2027, i >> 1, 1 + (i % 2) * 15)))
const same = z => year.map(d => at(z, d)).join()
const zonePart = (t, z) => z.split('/').reduce((o, k) => o?.[k], t)?.exemplarCity
const plain = s => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[ʻ’'.,]/g, '')
function words(zh, en, more = '') {
  const py = pinyin(zh.replace(/[^\u4e00-\u9fff]/g, ''), { toneType: 'none', type: 'array', v: true })
  const list = [py.join(''), py.map(s => s[0]).join(''), plain(en).replace(/[ -]/g, ''), ...plain(more).split(' ')]
  for (const w of more.split(' ').filter(w => /[\u4e00-\u9fff]/.test(w))) list.push(pinyin(w, { toneType: 'none', type: 'array', v: true }).join(''))
  return [...new Set(list.filter(Boolean).map(s => s.toLowerCase()))].join(' ')
}

const rows = []
for (const c of Object.keys(zones)) {
  const groups = new Map()
  for (const z of zones[c]) if (!groups.has(same(z))) groups.set(same(z), z)
  const first = capZone[c] ?? zones[c][0], out = [], seen = new Set()
  const push = (zh, en, z, more) => {
    const k = plain(en).toLowerCase().replace(/[ -]/g, '')
    if (!zh || seen.has(k) || out.some(o => o.zh === zh)) return
    seen.add(k); out.push({ zh, en, z, more })
  }
  const heads = (capital[c] ?? caps[c] ?? []).map(([zh, en]) => [zh, en, first]), key = (major[c] ?? []).map(([zh, en, z, more]) => [zh, en, z ?? first, more])
  for (const x of majorFirst.has(c) ? [...key, ...heads] : [...heads, ...key]) push(...x)
  // 每种时间至少有一个城市
  for (const [k, z] of groups) if (!out.some(o => same(o.z) === k)) push(zonePart(zhZ, z) ?? '', zonePart(enZ, z) ?? z.split('/').pop().replace(/_/g, ' '), z)
  for (const [k, z] of groups) if (!out.some(o => same(o.z) === k)) console.error('缺', c, z)
  const zh = nameOf[c] ?? zhC[c]
  rows.push({ c, zh, w: words(zh, enC[c], also[c]), out: out.map(o => ({ ...o, w: words(o.zh, o.en, [o.more, extraWords[o.zh]].filter(Boolean).join(' ')) })) })
}
const rank = r => (hot.indexOf(r.c) + 1 || 999)
rows.sort((a, b) => rank(a) - rank(b) || a.zh.localeCompare(b.zh, 'zh-Hans-CN'))
const body = rows.map(r => [`${r.zh}|${r.w}`, ...r.out.map(o => ` ${o.zh}|${oldID[o.z] ?? o.z}|${o.w}`)].join('\n')).join('\n')
fs.writeFileSync(new URL('../CityData.swift', import.meta.url), `// 由 城市库/生成.mjs 生成，不要手改。来源：IANA 时区库、Unicode CLDR（© Unicode, Inc.，Unicode License v3）、Wikidata（CC0）
// 顶格是国家和地区：名称|搜索词。空一格是它的城市：名称|时区|搜索词
let cityData = """
${body}
"""
`)
console.log(rows.length, '个国家和地区', rows.reduce((n, r) => n + r.out.length, 0), '个城市')
