#!/bin/zsh
# 生成安装包 build/WidgetHub-版本.dmg：打开后把 WidgetHub 拖进「应用程序」
# 目前是临时签名，没有苹果开发者证书和公证，别人的 Mac 第一次打开会被系统拦下
set -e
cd "$(dirname "$0")/.."
VERSION=$(<VERSION)
zsh WidgetHub/build.sh build
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto build/WidgetHub.app "$STAGE/WidgetHub.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname WidgetHub -srcfolder "$STAGE" -format UDZO -ov "build/WidgetHub-$VERSION.dmg"
hdiutil verify "build/WidgetHub-$VERSION.dmg"
echo "✓ 安装包: build/WidgetHub-$VERSION.dmg"
