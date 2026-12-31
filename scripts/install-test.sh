#!/bin/bash
# 像用户那样从安装包装一次：打开 dmg，用鼠标把 BubbleShell 拖到“应用程序”上，确认和编译出来的是同一份。
# 会动鼠标，需要给终端"辅助功能"权限；给了参数还要"录屏"权限。
# 之后的检查可以都用装好的这一份：APP=/Applications/BubbleShell.app scripts/smoke-test.sh
# 用法：scripts/install-test.sh [截图放在哪个文件夹]
set -euo pipefail
cd "$(dirname "$0")/.."

DMG=dist/BubbleShell.dmg
VOLUME=/Volumes/BubbleShell
INSTALLED=/Applications/BubbleShell.app
fail() { echo "失败：$1"; exit 1; }

[ ! -e "$INSTALLED" ] || fail "“应用程序”里已经有 BubbleShell，不去覆盖它"
[ ! -e "$VOLUME" ] || fail "已经打开着一个叫 BubbleShell 的磁盘"
hdiutil verify -quiet "$DMG" || fail "安装包不完整"
WORK="$(mktemp -d)"
trap 'hdiutil detach -quiet -force "$VOLUME" 2>/dev/null || true; rm -rf "$WORK"' EXIT

# 和双击一样，由系统来打开。
open "$DMG"
for _ in $(seq 1 30); do [ -d "$VOLUME/BubbleShell.app" ] && break; sleep 1; done
[ -d "$VOLUME/BubbleShell.app" ] || fail "安装包打不开"
[ "$(readlink "$VOLUME/应用程序")" = /Applications ] || fail "“应用程序”的快捷方式不对"
[ -s "$VOLUME/.background/background.tiff" ] && [ -s "$VOLUME/.DS_Store" ] || fail "窗口的背景或者布局丢了"
[ ! -w "$VOLUME" ] || fail "安装包不是只读的"
if [ -d dist/BubbleShell.app ]; then diff -r dist/BubbleShell.app "$VOLUME/BubbleShell.app" || fail "安装包里的和编译出来的不是同一份"; fi

if [ -n "${1:-}" ]; then
  mkdir -p "$1"
  dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"; }
  sleep 4; screencapture -x "$1/12-dmg.png"
  dark true; sleep 4; screencapture -x "$1/12-dmg-dark.png"; dark false
fi

# 真的用鼠标拖一次。图标在窗口里的位置是 dmg.sh 摆好的，窗口放不下时访达会挪动它，所以先问在哪里。
cat > "$WORK/drag.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let corner = CommandLine.arguments[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
// 标题栏高 28 到 32，图标的中心在它下面 180 的地方。
let start = CGPoint(x: corner[0] + 170, y: corner[1] + 210), end = CGPoint(x: corner[0] + 470, y: corner[1] + 210)
func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(40_000)
}
post(.mouseMoved, start)
usleep(300_000)
post(.leftMouseDown, start)
usleep(600_000)
for step in 1...40 { post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * Double(step) / 40, y: start.y)) }
usleep(600_000)
post(.leftMouseUp, end)
SWIFT
for _ in 1 2; do
  osascript -e 'tell application "Finder" to activate' -e 'tell application "Finder" to open disk "BubbleShell"' > /dev/null
  sleep 3
  swift "$WORK/drag.swift" "$(osascript -e 'tell application "Finder" to get bounds of container window of disk "BubbleShell"')"
  for _ in $(seq 1 15); do [ -d "$INSTALLED" ] && break 2; sleep 1; done
done
[ -d "$INSTALLED" ] || { screencapture -x "${1:-$WORK}/failed-drag.png" || true; fail "拖过去以后，“应用程序”里没有 BubbleShell"; }
for _ in $(seq 1 20); do diff -r "$VOLUME/BubbleShell.app" "$INSTALLED" > /dev/null && break; sleep 1; done
diff -r "$VOLUME/BubbleShell.app" "$INSTALLED" || fail "拖到“应用程序”里的不完整"
codesign --verify --strict "$INSTALLED" || fail "装好以后签名不完整，下载的人会打不开"
echo "通过：安装包能打开，拖进“应用程序”的和编译出来的是同一份"
