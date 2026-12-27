#!/bin/zsh
# 编译 WidgetHub.app（开关 + 基础组件包），只生成文件，不安装、不碰正在用的版本
#   zsh WidgetHub/build.sh [输出文件夹]          默认 build/
#   REUSE=/Applications/WidgetHub.app zsh WidgetHub/build.sh …   源码没变的组件沿用已装好的，避免重新授权
# 组件清单在 BasePack.json，加组件只改那里。组件有自己的版本：改了哪个组件，就把它的 version 提高
set -e
cd "$(dirname "$0")/.."
OUT="${1:-build}"
VERSION=$(<VERSION)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
APP="$TMP/WidgetHub.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" "$OUT"

plist() {  # 目标文件 标识 名称 版本 [图标]
  cat > "$1" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleName</key><string>$3</string>
  <key>CFBundleDisplayName</key><string>$3</string>
  <key>CFBundleExecutable</key><string>$3</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$4</string>
  <key>CFBundleVersion</key><string>$4</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>${5:+
  <key>CFBundleIconFile</key><string>$5</string>}
</dict></plist>
EOF
}

compile() {  # 输出 源文件...
  local out="$1" f o; shift
  local -a src
  for f in "$@"; do     # C 文件先单独编译
    if [[ "$f" == *.c ]]; then
      o="$TMP/${f:t:r}.o"
      clang -O2 -target arm64-apple-macosx26.0 -c "$f" -o "$o"
      src+=("$o")
    else src+=("$f"); fi
  done
  swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 $src Shared/DesktopWindow.swift $MODULES -o "$out"
}

MODULES=(Shared/WidgetHubInduction.swift Shared/WidgetModules.swift Shared/Modules/Charter.swift Shared/Modules/Adslot.swift)

module() { sed -n 's/.*static let version = "\([0-9.]*\)".*/\1/p' "Shared/Modules/$1.swift"; }     # 模块的版本

factory() {  # 软件.app 程序名 版本：放进章程、署名、许可和法律文件（出厂/生成.mjs 生成）
  local r="$1/Contents/Resources" from="出厂/$2"
  [[ "$(plutil -extract app.version raw -o - "$from/charter.json")" == "$3" ]] || { echo "✗ $2 的章程不是 $3 版，先运行 node 出厂/生成.mjs"; exit 1 }
  mkdir -p "$r/legal"
  cp "$from/charter.json" "$from/NOTICE" LICENSE "$r/"
  cp 出厂/legal/*.html "$r/legal/"
  plutil -insert CreaDuckCharter -string "$(module Charter)" "$1/Contents/Info.plist"
  plutil -insert CreaDuckCharterSHA256 -string "$(<"$from/sha256")" "$1/Contents/Info.plist"
  plutil -insert CreaDuckAdslot -string "$(module Adslot)" "$1/Contents/Info.plist"
}

describe() {  # 组件.app 程序名：写上组件格式要求的说明和图标，同一份既能放进 WidgetHub，也能单独分发
  local set="$TMP/$2.iconset" s
  mkdir -p "$set"
  for s in 16 32 128 256 512; do
    sips -z $s $s "WidgetHub/Icons/$2.png" --out "$set/icon_${s}x$s.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "WidgetHub/Icons/$2.png" --out "$set/icon_${s}x$s@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$1/Contents/Resources/$2.icns"
  /usr/bin/python3 - "$1/Contents/Info.plist" "$2" <<'PY'
import json, plistlib, re, sys
path, app = sys.argv[1:]
pack = json.load(open("WidgetHub/BasePack.json", encoding="utf-8"))
w = next(w for w in pack["widgets"] if w["app"] == app)
with open(path, "rb") as f: p = plistlib.load(f)
# CFBundleDisplayName 保留程序名：拖动时靠「…Widget」这个窗口所属名避开别的组件（DesktopWindow.swift）
p["WidgetHubInduction"] = re.search(r'let version = "([^"]+)"', open("Shared/WidgetHubInduction.swift", encoding="utf-8").read())[1]
p.update(WidgetHubWidget="1", WidgetHubName=w["name"], CFBundleIconFile=app,
         CreaDuckSummary=w["summary"], CreaDuckCreator=pack["creator"])
if "editNotification" in w: p["WidgetHubEditNotification"] = w["editNotification"]
if "editTitle" in w: p["WidgetHubEditTitle"] = w["editTitle"]
p.update(w.get("plist", {}))     # 个别组件自己要的设置
with open(path, "wb") as f: plistlib.dump(p, f)
PY
}

# 每个组件都要带 WidgetHub Induction，漏了不给编译
bound() { grep -qE '^ *WidgetHubInduction\.adopt\(\)' "$@" || { echo "✗ $1 没有接入 WidgetHubInduction.adopt()"; exit 1 }
  grep -qE '^ *guard WidgetModules\.start\(\)' "$@" || { echo "✗ $1 没有接入 WidgetModules.start()"; exit 1 } }

# 一个组件用到的全部文件的指纹。记在 WidgetHub.app 的 Resources/sources.plist 里，下次靠它判断能不能沿用。
# 只比文件时间不可靠：解压出来的源码时间可能比已装的程序还早
digest() { find "$@" -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1 }
SUMS="$TMP/sources.plist"
plutil -create xml1 "$SUMS"

widget() {  # 名称 标识 版本 源文件(|分隔) 资源(|分隔)
  local name="$1" id="$2" version="$3" f
  local -a src=("${(@s:|:)4}") res=("${(@s:|:)5}")
  res=(${res:#})
  bound ${(M)src:#*.swift}
  local dest="$APP/Contents/Helpers/$name.app" have="${REUSE:-/nonexistent}/Contents/Helpers/$name.app"
  local bin="$have/Contents/MacOS/$name" changed=
  local sum=$(digest $src $res $MODULES Shared/DesktopWindow.swift 出厂/$name 出厂/legal)
  local old=$(plutil -extract "$name" raw -o - "${REUSE:-/nonexistent}/Contents/Resources/sources.plist" 2>/dev/null || true)
  # 旧版没记指纹时，可以用 SEED_SUMS 指定一份人工核对过的指纹（plist），过渡用
  if [[ -z "$old" && -n "$SEED_SUMS" ]]; then old=$(plutil -extract "$name" raw -o - "$SEED_SUMS" 2>/dev/null || true); fi
  if [[ -f "$bin" ]]; then
    if [[ -n "$old" ]]; then
      [[ "$old" == "$sum" ]] || changed=1
    else for f in $src $res $MODULES Shared/DesktopWindow.swift 出厂/$name/* 出厂/legal/*; do
      if [[ "$f" -nt "$bin" ]]; then changed=1; fi
    done; fi     # 旧版没记指纹，这一次还按文件时间
    [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$have/Contents/Info.plist")" == "$version" ]] || changed=1
    if [[ -z "$changed" ]]; then
      echo "沿用 $name"
      ditto "$have" "$dest"
      if [[ -n "$old" ]]; then plutil -insert "$name" -string "$old" "$SUMS"; fi
      return
    fi
  fi
  echo "编译 $name"
  mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
  compile "$dest/Contents/MacOS/$name" $src
  plist "$dest/Contents/Info.plist" "$id" "$name" "$version"
  for f in $res; do ditto "$f" "$dest/Contents/Resources/${f:t}"; done
  describe "$dest" "$name"
  factory "$dest" "$name" "$version"
  xattr -cr "$dest"
  codesign --force --sign - "$dest"
  plutil -insert "$name" -string "$sum" "$SUMS"
}

/usr/bin/python3 - > "$TMP/list" <<'PY'
import json
for w in json.load(open("WidgetHub/BasePack.json", encoding="utf-8"))["widgets"]:
    print("\t".join([w["app"], w["bundleID"], w["version"], "|".join(w["sources"]), "|".join(w.get("resources", []))]))
PY
while IFS=$'\t' read -r name id version src res; do widget "$name" "$id" "$version" "$src" "$res"; done < "$TMP/list"

echo "编译 WidgetHub"
compile "$APP/Contents/MacOS/WidgetHub" WidgetHub/main.swift WidgetHub/Settings.swift WidgetHub/Companion.swift WidgetHub/Extras.swift WidgetHub/Tray.swift Shared/Modules/Induction.swift
plist "$APP/Contents/Info.plist" local.widgethub WidgetHub "$VERSION" AppIcon
mkdir -p "$APP/Contents/Resources/Icons"
cp WidgetHub/Icons/*.png "$APP/Contents/Resources/Icons/"
cp WidgetHub/Icons/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp WidgetHub/BasePack.json "$APP/Contents/Resources/"
factory "$APP" WidgetHub "$VERSION"
cp "$SUMS" "$APP/Contents/Resources/sources.plist"
# WidgetHub 是软件，由 CREADUCK-API 收纳；组件不写这一项，它们归 WidgetHub 管
# 不写 CreaDuckKit：WidgetHub 只带 CDK 里的 Induction 和 Adslot，没有登录和模型那部分，包里有什么才写什么
plutil -insert CreaDuckInduction -string "$(module Induction)" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

rm -rf "$OUT/WidgetHub.app"
ditto "$APP" "$OUT/WidgetHub.app"
echo "✓ 已生成: $OUT/WidgetHub.app（$VERSION）"
