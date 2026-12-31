#!/bin/bash
# 直接从安装包里打开 app：应该先提醒放进“应用程序”，选“退出”就什么都不做。
# 需要终端有"辅助功能"和"录屏"权限。用法：scripts/location-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP=/Volumes/BubbleShell/BubbleShell.app
WORK="$(mktemp -d)"
mkdir -p "$OUT"
source scripts/ui.sh

hdiutil attach -quiet -noautoopen dist/BubbleShell.dmg
open -n --env BUBBLESHELL_HOME="$WORK" "$APP"
for _ in $(seq 1 30); do PID="$(running)"; [ -n "$PID" ] && break; sleep 1; done
[ -n "$PID" ] || fail "app 没有启动"
expect - "先把 BubbleShell 放进" "从安装包里打开，没有提醒"
sleep 1; shot 12-location
[ ! -e "$WORK/bubble.sock" ] || fail "还没回答就开始工作了"
press - "退出"
for _ in $(seq 1 20); do [ -z "$(running)" ] && break; sleep 0.5; done
[ -z "$(running)" ] || fail "选了退出，没有退出"
[ ! -e "$WORK/bubble.sock" ] || fail "选了退出，却开始工作了"

# 选“先这样用”，就照常用。
open -n --env BUBBLESHELL_HOME="$WORK" "$APP"
for _ in $(seq 1 30); do PID="$(running)"; [ -n "$PID" ] && break; sleep 1; done
expect - "先把 BubbleShell 放进" "第二次打开，没有提醒"
press - "先这样用"
for _ in $(seq 1 20); do [ -e "$WORK/bubble.sock" ] && break; sleep 0.5; done
[ -e "$WORK/bubble.sock" ] || fail "选了先这样用，却没有开始工作"
stop_app
hdiutil detach -quiet /Volumes/BubbleShell || hdiutil detach -quiet -force /Volumes/BubbleShell
PASSED=yes
echo "通过：没放进“应用程序”时会提醒，选退出就什么都不做"
