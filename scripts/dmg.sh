#!/bin/bash
# 把编译好的 app 装进 dist/BubbleShell.dmg，打开后把 BubbleShell 拖到“应用程序”上就装好了。只用系统自带的工具。
# 要在有桌面的 Mac 上运行：图标的位置和背景由“访达”来摆，第一次会问是否允许控制它。
# 自己编译自己用的话不需要这一步，见 docs/安装.md。
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=BubbleShell
APP="${APP:-dist/$NAME.app}"
OUT="${OUT:-dist/$NAME.dmg}"
VOLUME="/Volumes/$NAME"
WORK="$(mktemp -d)"
[ -d "$APP" ] || { echo "失败：没有 $APP，先运行 scripts/build.sh"; exit 1; }
[ ! -e "$VOLUME" ] || { echo "失败：已经打开着一个叫 $NAME 的磁盘，先推出它"; exit 1; }
trap 'hdiutil detach -quiet -force "$VOLUME" 2>/dev/null || true; rm -rf "$WORK"' EXIT

swift scripts/dmg-background.swift "$WORK/background.tiff"
SIZE="$(du -sm "$APP" | cut -f1)"
hdiutil create -quiet -size "$((SIZE + 30))m" -fs HFS+ -volname "$NAME" "$WORK/draft.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$WORK/draft.dmg"
ditto "$APP" "$VOLUME/$NAME.app"
ln -s /Applications "$VOLUME/应用程序"
mkdir "$VOLUME/.background"
cp "$WORK/background.tiff" "$VOLUME/.background/background.tiff"

# 磁盘刚出现时，访达偶尔还不认得它，多试两次。
arrange() {
  osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$NAME"
    open
    tell container window
      set current view to icon view
      set toolbar visible to false
      set statusbar visible to false
      set bounds to {200, 120, 840, 548}
    end tell
    set options to icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to 112
    set text size of options to 13
    set background picture of options to file ".background:background.tiff"
    set position of item "$NAME.app" of container window to {170, 180}
    set position of item "应用程序" of container window to {470, 180}
    close
    open
    delay 1
    close
  end tell
end tell
APPLESCRIPT
}
arrange || { sleep 3; arrange; } || { sleep 10; arrange; }

# 摆好的样子存在这个文件里，访达过一会儿才写。
for _ in $(seq 1 20); do [ -s "$VOLUME/.DS_Store" ] && break; sleep 0.5; done
[ -s "$VOLUME/.DS_Store" ] || { echo "失败：访达没有存下窗口的样子"; exit 1; }
sync
rm -rf "$VOLUME/.fseventsd" "$VOLUME/.Trashes"
for _ in 1 2 3 4 5; do hdiutil detach -quiet "$VOLUME" && break; sleep 2; done
[ ! -e "$VOLUME" ] || { echo "失败：磁盘推不出来"; exit 1; }
rm -f "$OUT"
hdiutil convert -quiet "$WORK/draft.dmg" -format ULFO -o "$OUT"
hdiutil verify -quiet "$OUT"
echo "完成：$OUT"
