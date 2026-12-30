#!/bin/bash
# 启动编译好的 app，逐页截图。数据都是编的，放在单独的目录里，不影响正常使用的设置，也不会发送消息。
# 需要给终端"辅助功能"和"录屏"权限。用法：scripts/screenshots.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="$PWD/dist/BubbleShell.app"
WORK="$(mktemp -d)"
mkdir -p "$OUT" "$WORK/Scripts"

cat > "$WORK/config.json" <<'JSON'
{
  "opensMessagesAtLaunch": false,
  "preventsSleep": false,
  "contacts": [
    { "id": "00000000-0000-0000-0000-000000000001", "name": "我的 iPhone", "handle": "+15555550100",
      "permissions": ["query", "script", "shell", "schedule", "ai"] },
    { "id": "00000000-0000-0000-0000-000000000002", "name": "家人", "handle": "family@example.com",
      "permissions": ["query"] }
  ],
  "api": { "enabled": true, "allowsLAN": false, "port": 18798 }
}
JSON
cp examples/scripts/* "$WORK/Scripts/"
chmod 700 "$WORK/Scripts/"*

# 编几条历史和定时任务，不然这两页是空的。
sqlite3 "$WORK/history.sqlite" <<'SQL'
CREATE TABLE entries (id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, kind TEXT NOT NULL, peer TEXT,
  text TEXT NOT NULL, detail TEXT, outcome TEXT NOT NULL, duration REAL);
INSERT INTO entries (date, kind, peer, text, detail, outcome, duration) VALUES
  (strftime('%s','now') - 7200, 'schedule', '我的 iPhone', '执行 #1：/run 磁盘提醒', NULL, 'noted', NULL),
  (strftime('%s','now') - 7199, 'script', '我的 iPhone', '磁盘提醒.sh', '磁盘空间正常，剩余 142 GB。', 'success', 0.4),
  (strftime('%s','now') - 3000, 'received', '我的 iPhone', '/sh uptime', NULL, 'noted', NULL),
  (strftime('%s','now') - 2999, 'command', '我的 iPhone', 'uptime', '10:42  up 12 days,  3:18, 2 users, load averages: 1.92 2.10 2.04', 'success', 0.1),
  (strftime('%s','now') - 2998, 'sent', '我的 iPhone', '10:42  up 12 days,  3:18, 2 users, load averages: 1.92 2.10 2.04', NULL, 'success', NULL),
  (strftime('%s','now') - 1500, 'api', '我的 iPhone', '备份完成', NULL, 'success', NULL),
  (strftime('%s','now') - 600, 'blocked', '+15555550199', '不在白名单里，已忽略', NULL, 'noted', NULL);
SQL
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
NEXT="$(date -u -v+1d +%Y-%m-%dT09:00:00Z)"
cat > "$WORK/schedule.json" <<JSON
{ "nextID": 3, "tasks": [
  { "id": 1, "owner": "+15555550100", "action": "/run 磁盘提醒", "spec": { "cron": { "_0": "0 9 * * *" } },
    "isPaused": false, "createdAt": "$NOW", "nextRun": "$NEXT" },
  { "id": 2, "owner": "+15555550100", "action": "起来活动一下", "spec": { "every": { "seconds": 5400 } },
    "isPaused": true, "createdAt": "$NOW", "nextRun": "$NEXT" }
] }
JSON

open -n --env BUBBLESHELL_HOME="$WORK" "$APP"
for _ in $(seq 1 20); do PID="$(pgrep -n -f "$APP/Contents/MacOS/BubbleShell" || true)"; [ -n "$PID" ] && break; sleep 1; done
trap 'kill "$PID" 2>/dev/null || true' EXIT

for _ in $(seq 1 30); do
  curl -s -m 2 -o /dev/null http://127.0.0.1:18798/v1/health && break
  sleep 1
done

ui() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)" "$@" -e "end tell"; }
page() { ui -e 'set frontmost to true' -e "keystroke \"$1\" using command down"; sleep 3; }
line() { ui -e "keystroke \"$1\"" -e 'delay 0.3' -e 'key code 36'; sleep "${2:-1}"; }
shot() { screencapture -x "$OUT/$1.png"; }

ui -e 'set position of window 1 to {10, 40}' -e 'set size of window 1 to {1000, 690}' || true
page 2
line "/status" 2
line "/sh sw_vers"
line "/scripts"
shot 2-console
page 1; shot 1-overview
page 3
# 选中第一条，右边显示完整内容。
ui -e 'key code 48' -e 'delay 0.3' -e 'key code 125' || true
sleep 1
shot 3-history
page 4; shot 4-scripts
page 5; shot 5-tasks
page 6; shot 6-contacts
page 7; shot 7-llm
page 8; shot 8-api
page 9; shot 9-settings
page n; shot 10-new-task

# 关掉窗口后 app 应该还在，再点程序坞图标（系统发的是同一个事件）窗口应该回来。
ui -e 'key code 53' -e 'delay 1' -e 'keystroke "w" using command down'; sleep 3
kill -0 "$PID" || { echo "失败：关掉窗口后 app 退出了"; exit 1; }
[ "$(ui -e 'count windows')" = 0 ] || { echo "失败：窗口没有关掉"; exit 1; }
open "$APP"; sleep 3
[ "$(ui -e 'count windows')" = 1 ] || { echo "失败：窗口没有重新打开"; exit 1; }
echo "通过：关掉窗口后继续运行，能重新打开"
