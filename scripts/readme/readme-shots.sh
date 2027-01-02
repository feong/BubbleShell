#!/bin/bash
# 给 README 截真实界面，浅色和深色各一张。数据都是编的。用法：readme-shots.sh 输出目录 接好的高清屏程序
set -euo pipefail
cd "${REPO:?}"
OUT="$1"; mkdir -p "$OUT"
APP="${APP:-$PWD/dist/BubbleShell.app}"
TOOL="$APP/Contents/MacOS/BubbleShell"
WORK="$(mktemp -d)"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
export BUBBLESHELL_HOME="$WORK"
mkdir -p "$WORK/Scripts"
"$2" 1440 900 > "$OUT/display.txt" 2>&1 &
SCREEN=$!
sleep 8; cat "$OUT/display.txt"
source scripts/ui.sh
# 只拍 app 的窗口，带阴影，四角透明。
cat > "$WORK/window.swift" <<'SWIFT'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
for w in all where w["kCGWindowOwnerPID"] as? Int == pid && w["kCGWindowLayer"] as? Int == 0 { print(w["kCGWindowNumber"]!); break }
SWIFT
swiftc -O -suppress-warnings -o "$WORK/window" "$WORK/window.swift"
shot() { screencapture -x -l"$("$WORK/window" "$PID")" "$OUT/$1.png"; }

for name in 状态.sh 提醒.sh 免打扰.sh 帮助.sh CPU.sh 内存.sh 网站状态.js 磁盘提醒.sh 喝水提醒.sh; do cp "$EXAMPLES/$name" "$WORK/Scripts/"; done
card() { printf '%s\n' '#!/bin/bash' "# $2" "cat <<'JSON'" "$3" JSON > "$WORK/Scripts/$1.sh"; }
card 磁盘 "磁盘还剩多少" '{
  "title": "磁盘", "icon": "internaldrive",
  "refresh": 60,
  "items": [
    {"type": "row", "items": [
      {"type": "gauge", "value": 0.72},
      {"type": "stat", "label": "剩余",
       "value": "138 GB"}
    ]},
    {"type": "chart", "style": "line",
     "label": "最近 8 天已用", "unit": "%",
     "min": 0, "max": 100,
     "values": [58, 60, 61, 64, 66, 70, 71, 72]},
    {"type": "table", "rows": [
      ["照片", "148 GB"],
      ["下载", "41 GB"]
    ]}
  ]
}'
card 本周提交 "这周每天提交了几次" '{"title": "本周提交", "icon": "arrow.triangle.branch", "value": "55 次", "refresh": 300, "color": "orange", "items": [
  {"type": "chart", "style": "bar", "values": [6, 11, 4, 15, 9, 2, 8], "labels": ["一", "二", "三", "四", "五", "六", "日"], "height": 150}]}'
card 照片备份 "照片备份到哪里了" '{"title": "照片备份", "icon": "photo.stack", "refresh": 10, "items": [
  {"type": "stat", "label": "还剩", "value": "1,920", "unit": "张", "note": "约 12 分钟"},
  {"type": "progress", "value": 0.68, "label": "已备份"}]}'
cat > "$WORK/Scripts/定期备份.sh" <<'SH'
#!/bin/bash
# 把一个文件夹打包，留最近几份
# @command 备份
# @setting TARGET folder 放到哪里？
# @setting EVERY duration 隔多久备份一次？ default=3d
# @setting KEEP number 保留几份？ default=7
# @setting UPLOAD yesno 同时传到网盘？
# @setting DISK_KEY secret 网盘的密钥
echo "已备份到 $TARGET，留最近 $KEEP 份"
SH
cp "$WORK/Scripts/定期备份.sh" "$WORK/Scripts/备份文件夹.sh"
cat > "$WORK/Scripts/电视.py" <<'PY'
#!/usr/bin/env python3
# 电视开着时记下看了多久，快到上限时提醒
# @command tv
# @command tv watch 开始盯着 alias=盯着
# @command tv week 这周每天看了多久 alias=本周
# @setting LIMIT duration 每天最多看多久？ default=90m
print("开始播放了，今天已经看了 52 分钟")
PY
chmod 700 "$WORK/Scripts/"*
chmod 700 "$WORK/Scripts/"*
ME=00000000-0000-0000-0000-000000000001
FAMILY=00000000-0000-0000-0000-000000000002
command() { echo "\"$1\": { \"message\": { \"allowed\": [\"$ME\"] } }"; }
FILLED='"values": { "TARGET": "~/Documents/备份", "UPLOAD": "yes" }, "secrets": ["DISK_KEY"]'
cat > "$WORK/settings.json" <<JSON
{
  "messaging": { "isReceiving": true, "opensMessagesAtLaunch": false },
  "contacts": [
    { "id": "$ME", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true },
    { "id": "$FAMILY", "name": "家人", "handle": "family@example.com", "isOwner": false }
  ],
  "scripts": {
    $(command 状态.sh 状态), $(command 提醒.sh 提醒), $(command 免打扰.sh 免打扰), $(command 帮助.sh 帮助),
    "磁盘提醒.sh": { "schedules": [ { "id": "00000000-0000-0000-0000-000000000011", "spec": { "cron": { "_0": "0 9 * * *" } }, "arguments": [], "isPaused": false } ] },
    "喝水提醒.sh": { "schedules": [ { "id": "00000000-0000-0000-0000-000000000012", "spec": { "every": { "seconds": 5400 } }, "arguments": [], "isPaused": false, "follows": "EVERY" } ], "values": { "EVERY": "90m" } },
    "备份文件夹.sh": { $FILLED },
    "定期备份.sh": { $FILLED, "message": { "allowed": ["$ME"] }, "schedules": [ { "id": "00000000-0000-0000-0000-000000000013", "spec": { "every": { "seconds": 259200 } }, "arguments": [], "isPaused": false, "follows": "EVERY" } ] }
  },
  "panel": [ { "script": "磁盘.sh" }, { "script": "CPU.sh" }, { "script": "内存.sh" }, { "script": "本周提交.sh" }, { "script": "照片备份.sh" }, { "script": "网站状态.js" } ],
  "agent": { "isEnabled": true }, "api": { "isEnabled": true, "allowsLAN": true, "port": 8765 }
}
JSON
DB="$WORK/chat.db"
sqlite3 "$DB" <<'SQL'
CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, service TEXT, date INTEGER, handle_id INTEGER, is_from_me INTEGER, item_type INTEGER, associated_message_type INTEGER, associated_message_guid TEXT);
CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
SQL
# 图里不放真的令牌
SERVICE=io.github.feong.BubbleShell.test; source scripts/keychain.sh; seed api-token '[{"id":"original","name":"原来的令牌","token":"example-token-before-the-update-0123456789"},{"id":"ha","name":"Home Assistant","token":"example-token-of-home-assistant-0123456789"},{"id":"nas","name":"群晖","token":"example-token-of-the-synology-0123456789ab"}]' "$APP"
start_app BUBBLESHELL_TEST_DATABASE="$DB"
ui -e 'set position of window 1 to {40, 50}' -e 'set size of window 1 to {1180, 740}'; sleep 1
both() { shot "$1-light"; dark true; shot "$1-dark"; dark false; }
sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" <<SQL
INSERT INTO runs (id, date, script, origin, person, arguments, output, outcome, duration) VALUES
  (9000, strftime('%s','now') - 9000, '磁盘提醒.sh', 'schedule', NULL, '', '磁盘还有 38 GB', 'success', 0.3),
  (9001, strftime('%s','now') - 5000, '定期备份.sh', 'schedule', NULL, '', '没有这个文件夹：~/Documents/备份', 'failed', 0.4),
  (9002, strftime('%s','now') - 3000, '定期备份.sh', 'message', '我的 iPhone', '', '已备份到 ~/Documents/备份，留最近 7 份', 'success', 14),
  (9003, strftime('%s','now') - 90000, '状态.sh', 'message', '家人', '', 'Mac mini，已开机 3 天', 'success', 0.4),
  (9004, strftime('%s','now') - 600, '状态.sh', 'message', '我的 iPhone', '', 'Mac mini，已开机 3 天' || char(10) || 'CPU：12%' || char(10) || '内存：用了 6.1 GB，共 16 GB' || char(10) || '磁盘：剩 138 GB', 'success', 0.4);
INSERT INTO messages (run, date, direction, contact, person, text) VALUES
  (9003, strftime('%s','now') - 90000, 'received', '$FAMILY', '家人', '状态'),
  (9003, strftime('%s','now') - 89999, 'sent', '$FAMILY', '家人', 'Mac mini，已开机 3 天'),
  (9000, strftime('%s','now') - 8999, 'sent', '$ME', '我的 iPhone', '磁盘只剩 38 GB，低于 50 GB。'),
  (9001, strftime('%s','now') - 4999, 'sent', '$ME', '我的 iPhone', '“定期备份.sh”' || char(10) || '没有这个文件夹：~/Documents/备份'),
  (9002, strftime('%s','now') - 3000, 'received', '$ME', '我的 iPhone', '备份'),
  (9002, strftime('%s','now') - 2999, 'question', '$ME', '我的 iPhone', '“定期备份.sh”想问：要备份“文稿”（86 MB）吗？' || char(10) || '给这条消息点 👍 或 👎，也可以回复“是”或“否”。'),
  (9002, strftime('%s','now') - 2990, 'answer', '$ME', '我的 iPhone', '👍'),
  (9002, strftime('%s','now') - 2986, 'sent', '$ME', '我的 iPhone', '已备份到 ~/Documents/备份，留最近 7 份'),
  (9004, strftime('%s','now') - 600, 'received', '$ME', '我的 iPhone', '状态'),
  (9004, strftime('%s','now') - 599, 'sent', '$ME', '我的 iPhone', 'Mac mini，已开机 3 天' || char(10) || 'CPU：12%' || char(10) || '内存：用了 6.1 GB，共 16 GB' || char(10) || '磁盘：剩 138 GB');
UPDATE messages SET via = '点赞' WHERE direction = 'answer';
UPDATE messages SET reactions = '[{"emoji":"👍","isMine":false}]' WHERE direction = 'question';
UPDATE messages SET reactions = '[{"emoji":"❤️","isMine":false}]' WHERE run = 9004 AND direction = 'sent';
SQL
rm "$WORK/Scripts/备份文件夹.sh"
"$TOOL" run 磁盘提醒 > /dev/null || true; "$TOOL" run 帮助 > /dev/null || true
keys 3; sleep 1; pick 脚本 定期备份.sh; sleep 1; both script
pick 脚本 电视.py; sleep 1; press - script.api; sleep 2
# 三个客户端各来一次
call() { curl -s -m 20 -o /dev/null -w '%{http_code}\n' -X POST "http://127.0.0.1:8765/v1/$2" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "$3"; }
call example-token-of-the-synology-0123456789ab run '{"script": "电视.py", "arguments": ["week"], "async": false}'
call example-token-before-the-update-0123456789 run '{"script": "电视.py", "arguments": ["week"], "async": false}'
call example-token-of-home-assistant-0123456789 run '{"script": "电视.py", "arguments": ["watch"], "async": false}'
call wrong run '{"script": "电视.py"}'
sleep 2
both client-script
"$AX" scroll "$PID" - 1; sleep 1; press - "外部接口 · Home Assistant"; sleep 1; "$AX" scroll "$PID" - 1; sleep 1; both client-history
keys , "command down" 2; press - "接口" || true; sleep 1
ui -e 'set size of window 1 to {720, 820}' || true; sleep 1
"$AX" scroll "$PID" - 0; sleep 1; both client-settings
"$AX" scroll "$PID" - 1; sleep 1; both client-calls
"$AX" scroll "$PID" - 0; sleep 1; press - client.add; sleep 1; both client-sheet
kill $SCREEN || true
PASSED=yes
echo "通过：README 的截图都拍好了"
