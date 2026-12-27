#!/bin/zsh
# 不安装、不打开 WidgetHub 的检查：编译打包、画出界面、用临时文件夹试装 CREADUCK-API
#   zsh WidgetHub/tests/check.sh [图片输出文件夹]     默认 build/check
#   SHOTS_ONLY=1 zsh WidgetHub/tests/check.sh        只检查和出图，不打包，改界面时用
set -e
cd "$(dirname "$0")/../.."
OUT="${1:-build/check}"
mkdir -p "$OUT"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# 去掉入口和「启动时接手旧版、打开组件」，检查时不影响正在用的 WidgetHub
sed -e 's/^@main$/@MainActor/' -e 's/^struct Main {/struct UnusedMain {/' -e 's/if Handover.run() {/if true {} else if Handover.run() {/' WidgetHub/main.swift > "$T/hub.swift"
grep -q 'if true {} else if' "$T/hub.swift"
# 自带组件是按标识找的，和桌面上正在用的是同一个标识：这份副本里不真的退出、不发通知
sed -i '' -e 's/for app in w\.instances { app\.terminate() }/for _ in w.instances {}/' -e 's/own\.terminate()/_ = own/' -e 's/post("local\.menubarwidget\.show")/_ = w/' "$T/hub.swift"
[[ $(grep -c 'terminate()' "$T/hub.swift") -eq 0 ]]
[[ $(grep -c 'post("local\.menubarwidget\.show")' "$T/hub.swift") -eq 0 ]]
cp WidgetHub/BasePack.json "$T/"
mkdir -p "$T/Icons"
cp WidgetHub/Icons/*.png "$T/Icons/"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 "$T/hub.swift" WidgetHub/Settings.swift WidgetHub/Companion.swift WidgetHub/Extras.swift WidgetHub/Tray.swift Shared/DesktopWindow.swift Shared/WidgetHubInduction.swift Shared/WidgetModules.swift Shared/Modules/Charter.swift Shared/Modules/Adslot.swift Shared/Modules/Induction.swift WidgetHub/tests/Check.swift AIUsageWidget/Setup.swift Shared/WidgetStyle.swift ClockWidget/Cities.swift ClockWidget/CityData.swift ClockWidget/ClockView.swift ClockWidget/Update.swift -o "$T/check"

# 假的 CREADUCK-API 安装包
mkdir -p "$T/pkg/CREADUCK-API.app/Contents/MacOS" "$T/apps"
cp /usr/bin/true "$T/pkg/CREADUCK-API.app/Contents/MacOS/CREADUCK-API"
plutil -create xml1 "$T/pkg/CREADUCK-API.app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.creaduck.api "$T/pkg/CREADUCK-API.app/Contents/Info.plist"
plutil -insert CFBundleExecutable -string CREADUCK-API "$T/pkg/CREADUCK-API.app/Contents/Info.plist"
codesign --force --sign - "$T/pkg/CREADUCK-API.app"
hdiutil create -quiet -srcfolder "$T/pkg" "$T/a.dmg"
cp "$T/a.dmg" "$T/b.dmg"

# 假的组件：文件夹里一个正常、一个改坏的、一个想冒充自带组件；别处一个只登记了位置；另有一个不是组件
fake() {  # 位置 标识 显示名 程序名 [没有组件标记]
  local c="$1/Contents"
  mkdir -p "$c/MacOS" "$c/Resources"
  cp /usr/bin/true "$c/MacOS/$4"
  print "$3" > "$c/Resources/note.txt"
  plutil -create xml1 "$c/Info.plist"
  local k v
  for k v in CFBundleIdentifier "$2" CFBundleDisplayName "$3" CFBundleName "$4" CFBundleExecutable "$4" CFBundlePackageType APPL \
             CFBundleShortVersionString 1.2.0 CreaDuckSummary "检查用的组件"; do
    plutil -insert "$k" -string "$v" "$c/Info.plist"
  done
  if [[ -z "$5" ]]; then plutil -insert WidgetHubWidget -string 1 "$c/Info.plist"; fi
  codesign --force --sign - "$1"
}
W="$T/Widgets"
mkdir -p "$W" "$T/registry" "$T/elsewhere"
fake "$W/AWidget.app" test.a.widget 天气 AWidget
fake "$W/BWidget.app" test.b.widget 被改过的 BWidget
echo x >> "$W/BWidget.app/Contents/Resources/note.txt"
fake "$W/ClockWidget.app" local.clockwidget 冒充时钟 ClockWidget
fake "$W/Other.app" test.other 不是组件 Other no
fake "$T/elsewhere/CWidget.app" test.c.widget 日历 CWidget
print -r -- "{\"bundleID\":\"test.c.widget\",\"path\":\"$T/elsewhere/CWidget.app\"}" > "$T/registry/test.c.widget.json"
"$T/check" "$OUT" "$T/a.dmg" "$T/b.dmg" "$T/apps" "$W" "$T/registry"

if [[ -n "$SHOTS_ONLY" ]]; then echo "✓ 图片在 $OUT"; exit 0; fi

# 界面和识别没问题，再完整编译打包
zsh WidgetHub/package.sh
plutil -lint build/WidgetHub.app/Contents/Info.plist build/WidgetHub.app/Contents/Helpers/*.app/Contents/Info.plist
[[ $(ls build/WidgetHub.app/Contents/Helpers | wc -l) -eq $(plutil -extract widgets raw -o - WidgetHub/BasePack.json) ]] || { echo "✗ 组件数量和清单不一致"; exit 1 }

# AI 完成提示：用假记录检查新加的来源
zsh TaskWidget/tests/check.sh build/WidgetHub.app/Contents/Helpers/TaskWidget.app/Contents/MacOS/TaskWidget

# IP 地址提醒器：判断规则和示例图
build/WidgetHub.app/Contents/Helpers/IPWidget.app/Contents/MacOS/IPWidget --diagnose "$OUT"
