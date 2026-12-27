// 按 BasePack.json 和 VERSION 生成 WidgetHub 和每个组件的章程、署名、指纹，再跑一遍出厂检查。改了版本就要重新运行
//   node 出厂/生成.mjs <Charter 文件夹> <法律文件网页版文件夹> <CDK 的 creaduck-ai.js>
import { createRequire } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const [charterDir, legalDir, cdk] = process.argv.slice(2).map((p) => path.resolve(p));
if (!cdk) { console.error('用法见文件开头'); process.exit(2); }
const charter = createRequire(import.meta.url)(path.join(charterDir, 'js/charter.js'));
const here = import.meta.dirname, root = path.dirname(here);
const pack = JSON.parse(fs.readFileSync(path.join(root, 'WidgetHub/BasePack.json'), 'utf8'));
const list = [{ app: 'WidgetHub', bundleID: 'local.widgethub', name: 'WidgetHub', version: fs.readFileSync(path.join(root, 'VERSION'), 'utf8').trim() }, ...pack.widgets];

let failed = false;
for (const w of list) {
  const owner = charter.SIGNATURE.owner;
  const c = {
    charter: charter.VERSION,
    app: { id: w.bundleID, name: w.name, version: w.version },
    channel: 'gitmefive',
    roles: { original_author: { name: owner }, cd_developer: { name: owner }, modified_by: [] },
    copyright: `© 2026 ${owner}`,
    distributor: charter.DISTRIBUTOR,
    access: 'free', open_source: true, openness: 'open',
    license: { spdx: charter.HOUSE_LICENSE },
    source_url: 'https://github.com/bransoninbrazil/widgethub',
    upstream: null, modifications: [], legal: {}, third_party: w.thirdParty ?? [],
  };
  const dir = path.join(here, w.app);
  fs.mkdirSync(dir, { recursive: true });
  // 内容没变就不重写，免得没改过的组件被重新编译
  const put = (f, s) => { const p = path.join(dir, f); if (!fs.existsSync(p) || fs.readFileSync(p, 'utf8') !== s) fs.writeFileSync(p, s); };
  put('charter.json', JSON.stringify(c, null, 2) + '\n');
  put('NOTICE', charter.notice(c));
  put('sha256', charter.fingerprint(c) + '\n');

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'charter-'));
  for (const f of ['NOTICE', 'charter.json']) fs.copyFileSync(path.join(dir, f), path.join(tmp, f));
  fs.copyFileSync(path.join(root, 'LICENSE'), path.join(tmp, 'LICENSE'));
  fs.copyFileSync(path.join(root, 'creaduck-ai.json'), path.join(tmp, 'creaduck-ai.json'));
  const errs = charter.validate(c, { root: tmp, legalDir, cdk });
  fs.rmSync(tmp, { recursive: true });
  console.log(errs.length ? `✗ ${w.name}` : `✓ ${w.name} ${w.version}`);
  for (const e of errs) { console.log('   ' + e.message); failed = true; }
}
charter.bundleLegal({ legal: {} }, legalDir, path.join(here, 'legal'));
process.exit(failed ? 1 : 0);
