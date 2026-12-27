#!/bin/zsh
# 编译并安装到 /Applications/WidgetHub.app。旧版不删除，改名后放进备份文件夹
set -e
cd "$(dirname "$0")/.."
APP=/Applications/WidgetHub.app
LEGACY="$HOME/Applications/WidgetHub.app"          # 3.0 之前的位置
OLD="$HOME/Library/Application Support/WidgetHub/旧版本"
AGENT="$HOME/Library/LaunchAgents/local.widgethub.plist"   # 3.0 之前的开机启动，现在由软件自己登记

if [[ -d "$APP" ]]; then REUSE="$APP"; else REUSE="$LEGACY"; fi
export REUSE
zsh WidgetHub/build.sh build

# 全部编译成功后才替换
launchctl bootout gui/$(id -u)/local.widgethub 2>/dev/null || true
for n in WidgetHub StorageWidget AIUsageWidget ClockWidget MenuBarWidget IPWidget TaskWidget CreaDuckWidget; do pkill -x $n || true; done
sleep 1
mkdir -p "$OLD"
STAMP=$(date +%Y%m%d-%H%M%S)
# 备份不能叫 .app，否则系统可能把它们当成正在用的软件
if [[ -d "$APP" ]]; then mv "$APP" "$OLD/WidgetHub-$STAMP.app.bak"; fi
if [[ -d "$LEGACY" ]]; then mv "$LEGACY" "$OLD/WidgetHub-$STAMP-个人文件夹.app.bak"; fi
if [[ -f "$AGENT" ]]; then mv "$AGENT" "$OLD/local.widgethub-$STAMP.plist"; fi
ditto build/WidgetHub.app "$APP"
open "$APP"
echo "✓ 已安装: $APP"
