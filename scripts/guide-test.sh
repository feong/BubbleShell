#!/bin/bash
# 用一个读不了的假消息库模拟没有权限的情况，走一遍授权引导并截图：
# 第一次打开不要任何权限、在设置里打开收 iMessage 后自动弹出、做到一半重新打开能接着显示、给了权限后自动变成已完成、更新后失效能认出来。
# 不碰真的消息库，也不改系统里的授权。需要终端有"辅助功能"和"录屏"权限。
# 用法：scripts/guide-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
WORK="$(mktemp -d)"
DB="$WORK/chat.db"
mkdir -p "$OUT"
# 引入共用的函数。
source scripts/ui.sh

echo '{ "messaging": { "opensMessagesAtLaunch": false } }' > "$WORK/settings.json"
sqlite3 "$DB" <<'SQL'
CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, service TEXT, date INTEGER,
  handle_id INTEGER, is_from_me INTEGER, item_type INTEGER, associated_message_type INTEGER, associated_message_guid TEXT);
CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
SQL

start() { start_app BUBBLESHELL_TEST_DATABASE="$DB" BUBBLESHELL_TEST_MACOS="$1"; }
GUIDE=sheet
guide_shown() { dump "$GUIDE" > /dev/null; }
wait_guide() { for _ in $(seq 1 15); do guide_shown && return; sleep 1; done; fail "$1"; }

# 第一次打开，还没有用到 iMessage：不应该要任何权限，也不碰消息库
chmod 000 "$DB"
start 27.3
shot guide-0-first-run
guide_shown && fail "没有用到 iMessage，却弹出了授权引导"
[ ! -e "$WORK/cursor.json" ] || fail "没有打开收 iMessage，却读了消息库"

# 在设置里打开收 iMessage：引导弹出来，自带的命令放好，能执行任意命令的那个是关着的
keys , "command down" 2
press - iMessage
press - messaging.receive
wait_guide "打开收 iMessage 后，引导没有自动弹出"
[ -x "$WORK/Scripts/状态.sh" ] || fail "自带的命令没有放进来"
sleep 1
plutil -extract scripts json -o - "$WORK/settings.json" | python3 -c '
import json, sys
command = json.load(sys.stdin)["命令.sh"]
sys.exit(command["isEnabled"] or command["message"]["allowed"] != [])' || fail "执行任意命令的脚本不是关着的"
shot guide-1-folder
expect "$GUIDE" "还没有授权" "没有说明还没授权"
press "$GUIDE" "绕过系统保护"
sleep 1; shot guide-2-whole

# 点按钮重新打开：换了进程，引导接着显示
OLD="$PID"
press "$GUIDE" guide.relaunch
for _ in $(seq 1 30); do PID="$(running)"; [ -n "$PID" ] && [ "$PID" != "$OLD" ] && break; sleep 1; done
[ -n "$PID" ] && [ "$PID" != "$OLD" ] || { PID="$OLD"; fail "没有重新打开"; }
sleep 5
wait_guide "重新打开后引导没有接着显示"

# 给了权限，不用做什么就变成已完成
chmod 600 "$DB"
expect "$GUIDE" "已完成，能读到" "给了权限后没有自动变成已完成"
shot guide-3-reading-done
grep -q readingBuild "$WORK/access.json" || fail "没有记下授权过的版本"
stop_app

# 换了版本，旧系统的界面
sed -i '' -E 's/("readingBuild" : )"[^"]*"/\1"older"/; s/("isGuideOpen" : )true/\1false/' "$WORK/access.json"
chmod 000 "$DB"
start 26.0
wait_guide "更新后权限失效时引导没有弹出"
expect "$GUIDE" "换过版本" "没有认出是更新后失效"
shot guide-4-after-update
press "$GUIDE" guide.later
sleep 2; guide_shown && fail "引导关不掉"
shot guide-5-closed
stop_app

# 点过"以后再说"，同一个版本不再自动弹
start 26.0
guide_shown && fail "点过“以后再说”还是弹出来了"
PASSED=yes
echo "通过：第一次打开不要权限，授权引导会在需要时弹出、能接着做、能自动认出授权成功和更新后失效"
