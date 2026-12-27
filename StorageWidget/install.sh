#!/bin/zsh
# 编译并安装桌面储存空间小组件，并设置开机自启
set -e
cd "$(dirname "$0")"

APP="$HOME/Applications/StorageWidget.app"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -parse-as-library -target arm64-apple-macosx26.0 main.swift ../Shared/DesktopWindow.swift -o "$APP/Contents/MacOS/StorageWidget"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.storagewidget</string>
  <key>CFBundleName</key><string>StorageWidget</string>
  <key>CFBundleExecutable</key><string>StorageWidget</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
EOF

codesign --force --sign - "$APP"

# 开机启动由「组件开关」(WidgetHub) 统一负责；这里只在组件已运行时重启它
if pgrep -x StorageWidget >/dev/null; then
  pkill -x StorageWidget; sleep 1; open -g "$APP"
fi
echo "已安装: $APP"
