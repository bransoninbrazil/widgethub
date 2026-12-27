#!/bin/zsh
# 编译并安装桌面世界时钟组件（开机启动由「组件开关」WidgetHub 统一负责）
set -e
cd "$(dirname "$0")"

APP="$HOME/Applications/ClockWidget.app"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -parse-as-library -target arm64-apple-macosx26.0 main.swift Cities.swift ClockView.swift ../Shared/DesktopWindow.swift ../Shared/WidgetStyle.swift -o "$APP/Contents/MacOS/ClockWidget"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.clockwidget</string>
  <key>CFBundleName</key><string>ClockWidget</string>
  <key>CFBundleExecutable</key><string>ClockWidget</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
EOF

codesign --force --sign - "$APP"

# 已运行时重启它
if pgrep -x ClockWidget >/dev/null; then
  pkill -x ClockWidget; sleep 1; open -g "$APP"
fi
echo "已安装: $APP"
