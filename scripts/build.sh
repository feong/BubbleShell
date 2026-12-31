#!/bin/bash
# 编译 Release 版，成品是 dist/BubbleShell.app。要做成安装包，接着运行 scripts/dmg.sh。
# 默认用临时签名。设置 SIGN_IDENTITY 可以换成钥匙串里的证书，见 docs/安装.md。
set -euo pipefail
cd "$(dirname "$0")/.."

rm -rf dist
mkdir -p dist

xcodebuild \
  -project BubbleShell.xcodeproj \
  -scheme BubbleShell \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="${SIGN_IDENTITY:--}" \
  build

APP="dist/BubbleShell.app"
ditto "build/Build/Products/Release/BubbleShell.app" "$APP"
codesign --verify --strict --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/BubbleShell"
echo "完成：$APP"
