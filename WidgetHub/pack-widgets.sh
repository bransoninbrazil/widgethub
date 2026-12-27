#!/bin/zsh
# 把自带组件各打成一个能单独下载的包，给 gitmefive 商城用
#   zsh WidgetHub/pack-widgets.sh          生成 build/widgets/组件名-版本号.zip 和 catalog.json
# 格式见 Shared/组件格式.md。每次都全部重新编译，不沿用旧的
set -e
cd "$(dirname "$0")/.."
OUT=build/widgets
REUSE= zsh WidgetHub/build.sh build/pack
mkdir -p "$OUT"
rm -f "$OUT"/*.zip(N) "$OUT/catalog.json"
# 用户名后面要像地址才算，只看「用户名@」的话，用户名很短时会撞上程序里的普通字节
ME=$(id -un)
PRIVATE="/Users/|$ME@[A-Za-z0-9-]+\.[A-Za-z]|$ME@$(hostname -s)|同步空间"
for app in build/pack/WidgetHub.app/Contents/Helpers/*.app; do
  codesign --verify --deep --strict "$app"
  # 不能带上编译这台电脑的个人信息
  if grep -rqaE "$PRIVATE" "$app"; then
    echo "✗ ${app:t} 里有这台电脑的路径："; grep -rlaE "$PRIVATE" "$app"; exit 1
  fi
  ditto -c -k --keepParent "$app" "$OUT/${app:t:r}.zip"
done
# 别人下载的 IP 地址提醒器里不能有自己服务器的地址
if grep -rqai "creaduck\.com" build/pack/WidgetHub.app/Contents/Helpers/IPWidget.app/Contents/MacOS; then echo "✗ IPWidget 里有自己服务器的地址"; exit 1; fi
/usr/bin/python3 - "$OUT" <<'PY'
import hashlib, json, os, plistlib, sys
out = sys.argv[1]
pack = json.load(open("WidgetHub/BasePack.json", encoding="utf-8"))
items = []
for w in pack["widgets"]:
    f = f"{out}/{w['app']}.zip"
    data = open(f, "rb").read()
    with open(f"build/pack/WidgetHub.app/Contents/Helpers/{w['app']}.app/Contents/Info.plist", "rb") as p: info = plistlib.load(p)
    # 文件名带版本号：组件名-版本号.zip，和关于页、章程里的版本一致
    named = f"{out}/{w['app']}-{info['CFBundleShortVersionString']}.zip"
    os.rename(f, named); f = named
    items.append(dict(id=w["bundleID"], kind="widget", name=w["name"], summary=w["summary"], creator=pack["creator"],
                      version=info["CFBundleShortVersionString"], file=os.path.basename(f), size=len(data),
                      sha256=hashlib.sha256(data).hexdigest()))
json.dump(items, open(f"{out}/catalog.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)
print(f"✓ {len(items)} 个组件包在 {out}")
PY
