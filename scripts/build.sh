#!/bin/bash
# 编译 Release 版，成品放在 dist/ 里。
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
ditto -c -k --keepParent "$APP" "dist/BubbleShell.zip"
echo "完成：$APP"
