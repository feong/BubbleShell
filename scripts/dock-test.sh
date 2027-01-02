#!/bin/bash
# 启动编译好的 app，看程序坞里的图标：有窗口时在，窗口都关掉以后不在，只留屏幕右上角的；再打开窗口时回来。
# 数据都是编的，放在单独的目录里，不会发送消息。需要给终端"辅助功能"和"录屏"权限。用法：scripts/dock-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
TOOL="$APP/Contents/MacOS/BubbleShell"
WORK="$(mktemp -d)"
export BUBBLESHELL_HOME="$WORK"
mkdir -p "$OUT" "$WORK/Scripts"
source scripts/ui.sh

printf '#!/bin/bash\n# 每分钟看一眼\necho "$BUBBLE_RUN"\n' > "$WORK/Scripts/看一眼.sh"
printf '#!/bin/bash\n# 先问一声\nbubble confirm 要继续吗？ && echo 继续了\n' > "$WORK/Scripts/问一声.sh"
chmod 700 "$WORK/Scripts/"*
cat > "$WORK/settings.json" <<'JSON'
{
  "messaging": { "isReceiving": false, "opensMessagesAtLaunch": false },
  "scripts": { "看一眼.sh": { "schedules": [ { "id": "00000000-0000-0000-0000-000000000051", "spec": { "every": { "seconds": 60 } }, "arguments": [], "isPaused": false } ] } }
}
JSON
history() { sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" "$1"; }

# 程序坞里现在有哪些图标
icons() { osascript -e 'tell application "System Events" to tell process "Dock" to get name of UI elements of list 1'; }
front() { osascript -e 'tell application "System Events" to get name of first process whose frontmost is true'; }
# 等图标出来（yes）或者收起来（no）
icon() {
  local now=""
  for _ in $(seq 1 16); do
    now=no; [[ ", $(icons), " == *", BubbleShell, "* ]] && now=yes
    [ "$now" = "$1" ] && return; sleep 0.5
  done
  echo "程序坞里有：$(icons)"; echo "系统说它是：$(lsappinfo info -only ApplicationType "$PID")"; fail "$2"
}
windows() { ui -e 'count windows'; }
extra() { "$AX" extra "$PID" - "$1" || fail "右上角的菜单里点不了“$1”"; sleep 2; }

# 系统会把用过的 app 留在程序坞的"最近使用"那一段，关掉这个开关才看得出图标有没有收起来。只在 GitHub 的一次性机器上替你关。
HINT="关掉窗口后，程序坞里还有图标"
recents() { [ "$(defaults read com.apple.dock show-recents 2>/dev/null || echo 1)" != 0 ]; }
start_app
icon yes "有窗口，程序坞里却没有图标"
keys , "command down" 2
press - "通用"
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  defaults write com.apple.dock show-recents -bool true; killall Dock; sleep 5
  keys w "command down" 1; keys , "command down" 2
  expect - "$HINT" "系统会留着图标，设置里没有说"
  shot dock-0-hint
  dark true; shot dock-0-hint-dark; dark false
  defaults write com.apple.dock show-recents -bool false; killall Dock; sleep 5
  keys w "command down" 1; keys , "command down" 2
elif recents; then
  fail "先到 系统设置 > 桌面与程序坞 关掉“在程序坞中显示建议 App 和最近使用的 App”，再跑这个检查"
fi
[[ "$(dump -)" != *"$HINT"* ]] || fail "开关已经关了，设置里还在说"
keys w "command down" 1

# 还有别的窗口开着，就还在
keys , "command down" 2
keys w "command down" 2
icon yes "关了设置，主窗口还在，图标却没了"
keys , "command down" 2
ui -e 'click (first button of window 2 whose subrole is "AXCloseButton")'; sleep 2
[ "$(windows)" = 1 ] || fail "主窗口没有关掉"
icon yes "设置还开着，图标却没了"
keys w "command down" 2

# 都关掉
icon no "窗口都关了，程序坞里还有图标"
kill -0 "$PID" || fail "关掉窗口后 app 退出了"
echo "窗口都关掉以后，最前面的是：$(front)"
shot dock-1-closed
"$AX" extra "$PID" - "" || fail "屏幕右上角没有图标"
shot dock-2-menu
ui -e 'key code 53'; sleep 1
icon no "只是打开菜单，图标却回来了"

# 没有窗口也照常定时运行
BEFORE="$(history "SELECT COUNT(*) FROM runs WHERE origin = 'schedule'")"
for _ in $(seq 1 40); do [ "$(history "SELECT COUNT(*) FROM runs WHERE origin = 'schedule'")" -gt "$BEFORE" ] && break; sleep 2; done
[ "$(history "SELECT COUNT(*) FROM runs WHERE origin = 'schedule'")" -gt "$BEFORE" ] || fail "窗口关掉以后，定时没有运行"

# 脚本提问时只弹出小窗口
"$TOOL" run 问一声 > "$WORK/answer" &
for _ in $(seq 1 20); do [ "$(windows)" = 1 ] && break; sleep 0.5; done
expect "等你回答" "要继续吗？" "没有弹出提问"
icon no "提问的小窗口不该让图标回来"
shot dock-3-question
RIGHT="$(ui -e 'set {x, y} to position of window 1' -e 'set {w, h} to size of window 1' -e 'x + w')"
[ "$RIGHT" -le "$(sips -g pixelWidth "$OUT/dock-3-question.png" | awk '/pixelWidth/ {print $2}')" ] || fail "提问的小窗口跑到屏幕外面了：右边在 $RIGHT"
press "等你回答" "是"; wait $! || true
grep -q 继续了 "$WORK/answer" || fail "回答以后没有接着运行：$(cat "$WORK/answer")"

# 从右上角再打开
extra 脚本
icon yes "从右上角打开了窗口，图标没有回来"
[ "$(windows)" = 1 ] || fail "窗口没有打开"
[ "$(front)" = BubbleShell ] || fail "打开的窗口不在最前面，在前面的是 $(front)"
expect - "看一眼.sh" "没有打开脚本那一页"
shot dock-4-reopened
[ "$(ui -e 'get selected of menu bar item "文件" of menu bar 1')" = false ] || fail "顶部的“文件”一直亮着"
# 顶部的菜单也能用
ui -e 'click menu item "显示面板" of menu 1 of menu bar item "脚本" of menu bar 1'; sleep 1
expect - "面板还是空的" "顶部的菜单点不动"

# 收进程序坞的窗口还在，图标要留着
ui -e 'set value of attribute "AXMinimized" of window 1 to true'; sleep 3
icon yes "窗口只是收起来了，图标却没了"
open "$APP"; sleep 3
[ "$(ui -e 'get value of attribute "AXMinimized" of window 1')" = false ] || fail "收起来的窗口没有回来"
# 隐藏也一样
keys h "command down" 3
icon yes "只是隐藏，图标却没了"
open "$APP"; sleep 3
keys w "command down" 2
icon no "再关一次，图标没有收起来"

# 从"应用程序"里又打开一次
open "$APP"; sleep 3
icon yes "又打开一次，图标没有回来"
[ "$(windows)" = 1 ] || fail "又打开一次，窗口没有回来"
[ "$(front)" = BubbleShell ] || fail "又打开一次，窗口不在最前面，在前面的是 $(front)"
keys w "command down" 2
icon no "又关一次，图标没有收起来"

# 只打开设置
extra 设置…
icon yes "只打开设置，图标没有回来"
[ "$(front)" = BubbleShell ] || fail "设置不在最前面，在前面的是 $(front)"
shot dock-5-settings
keys w "command down" 2
icon no "关了设置，图标没有收起来"

PASSED=yes
echo "通过：窗口都关掉以后程序坞里没有图标，定时和提问照常；从右上角或者再打开一次，窗口和图标都回来"
