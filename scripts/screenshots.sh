#!/bin/bash
# 启动编译好的 app，走一遍主要的操作并逐页截图：看面板、运行脚本、回答提问、在编辑器里改和试运行、看设置。
# 数据都是编的，放在单独的目录里，不影响正常使用的设置，也不会发送消息。
# 需要给终端"辅助功能"和"录屏"权限。用法：scripts/screenshots.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
TOOL="$APP/Contents/MacOS/BubbleShell"
WORK="$(mktemp -d)"
DB="$WORK/chat.db"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
export BUBBLESHELL_HOME="$WORK"
# 不用真的“文稿”和“桌面”，系统会弹窗问权限。
FILES=/Users/Shared
mkdir -p "$OUT" "$WORK/Scripts" "$FILES/文稿"
source scripts/ui.sh

for name in 状态.sh 进程.sh 提醒.sh 免打扰.sh 恢复.sh 聊天.sh 帮助.sh 命令.sh 磁盘.sh CPU.sh 内存.sh 网站状态.js 组件一览.sh 磁盘提醒.sh 备份文件夹.sh; do
  cp "$EXAMPLES/$name" "$WORK/Scripts/"
done
chmod 700 "$WORK/Scripts/"*
sed -i '' -e '2s/$/|# @command 磁盘/' -e '2y/|/\n/' "$WORK/Scripts/磁盘提醒.sh"
cp "$WORK/Scripts/磁盘提醒.sh" "$WORK/磁盘提醒.sh"
sed -i '' -e "s|default=~/Documents|default=$FILES/文稿|" -e "s|default=~/Desktop|default=$FILES/备份|" "$WORK/Scripts/备份文件夹.sh"
echo "一些内容" > "$FILES/文稿/笔记.txt"
sqlite3 "$DB" <<'SQL'
CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, service TEXT, date INTEGER,
  handle_id INTEGER, is_from_me INTEGER, item_type INTEGER, associated_message_type INTEGER, associated_message_guid TEXT,
  associated_message_emoji TEXT);
CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
INSERT INTO handle VALUES (1, '+15555550100');
INSERT INTO chat VALUES (1, 'any;-;+15555550100', 45);
-- app 从最新一条之后读起，所以编号比它小的不会被当成新消息。
INSERT INTO message (ROWID, guid, text, service, date, is_from_me) VALUES (100000, 'seed', '', 'iMessage', 0, 1);
SQL

ME=00000000-0000-0000-0000-000000000001
FAMILY=00000000-0000-0000-0000-000000000002
command() { echo "\"$1\": { \"isEnabled\": $2, \"message\": { \"allowed\": [$3] } }"; }
cat > "$WORK/settings.json" <<JSON
{
  "messaging": { "isReceiving": true, "opensMessagesAtLaunch": false },
  "contacts": [
    { "id": "$ME", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true },
    { "id": "$FAMILY", "name": "家人", "handle": "family@example.com", "isOwner": false }
  ],
  "scripts": {
    $(command 状态.sh true "\"$ME\", \"$FAMILY\""),
    $(command 进程.sh true "\"$ME\""),
    $(command 提醒.sh true "\"$ME\", \"$FAMILY\""),
    $(command 免打扰.sh true "\"$ME\""),
    $(command 恢复.sh true "\"$ME\""),
    $(command 帮助.sh true "\"$ME\", \"$FAMILY\""),
    $(command 聊天.sh false "\"$ME\""),
    $(command 命令.sh false ''),
    "磁盘提醒.sh": {
      "schedules": [
        { "id": "00000000-0000-0000-0000-000000000011", "spec": { "cron": { "_0": "0 9 * * *" } }, "arguments": [], "isPaused": false }
      ],
      "message": { "allowed": ["$ME"] }
    }
  },
  "panel": [ { "script": "磁盘.sh" }, { "script": "CPU.sh" }, { "script": "内存.sh" }, { "script": "网站状态.js" }, { "script": "组件一览.sh" } ],
  "api": { "isEnabled": true, "allowsLAN": false, "port": 18798 },
  "agent": { "isEnabled": true }
}
JSON

start_app BUBBLESHELL_TEST_DATABASE="$DB"

# 面板
keys 1
for _ in 1 2 3 4 5 6; do "$TOOL" run CPU > /dev/null; sleep 1; done
sleep 8
shot 1-panel-light
expect - "组件一览" "面板上没有卡片"
ui -e 'set size of window 1 to {1200, 760}'; sleep 1; shot 1-panel-wide
ui -e 'set size of window 1 to {1060, 700}'
dark true; shot 2-panel-dark; dark false

# 编几条前几天的历史，再从命令行真的运行一次。
sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" <<SQL
INSERT INTO runs (date, script, origin, person, arguments, output, outcome, duration) VALUES
  (strftime('%s','now') - 180000, '磁盘提醒.sh', 'schedule', NULL, '', '磁盘还有 142 GB', 'success', 0.3),
  (strftime('%s','now') - 93600, '磁盘提醒.sh', 'schedule', NULL, '', '失败，退出码 1。' || char(10) || 'df: /System/Volumes/Data: Resource busy', 'failed', 4.2),
  (strftime('%s','now') - 7200, '磁盘提醒.sh', 'message', '我的 iPhone', '', '磁盘还有 142 GB', 'success', 0.4);
INSERT INTO messages (run, date, direction, contact, person, text) SELECT id, date, 'received', '$ME', '我的 iPhone', '磁盘' FROM runs WHERE origin = 'message';
INSERT INTO messages (run, date, direction, contact, person, text) SELECT id, date, 'sent', '$ME', '我的 iPhone', '磁盘只剩 142 GB，低于 200 GB。' FROM runs WHERE origin = 'message';
INSERT INTO runs (id, date, script, origin, person, arguments, output, outcome, duration) VALUES
  (9001, strftime('%s','now') - 5000, '备份文件夹.sh', 'schedule', NULL, '文稿', '正在找移动硬盘…' || char(10) || '没有 /Volumes/Backup，重试 3 次' || char(10) || '备份没有开始', 'failed', 4),
  (9002, strftime('%s','now') - 3000, '备份文件夹.sh', 'message', '我的 iPhone', '文稿', '已备份到 ~/Desktop/文稿.zip', 'success', 14),
  (9003, strftime('%s','now') - 90000, '状态.sh', 'message', '家人', '', 'Mac mini，已开机 3 天', 'success', 0.4);
INSERT INTO messages (run, date, direction, contact, person, text, via, problem) VALUES
  (9003, strftime('%s','now') - 90000, 'received', '$FAMILY', '家人', '状态', NULL, NULL),
  (9003, strftime('%s','now') - 89999, 'sent', '$FAMILY', '家人', 'Mac mini，已开机 3 天', NULL, NULL),
  (9001, strftime('%s','now') - 4996, 'sent', '$ME', '我的 iPhone', '备份没有运行：找不到移动硬盘。', NULL, NULL),
  (9002, strftime('%s','now') - 3000, 'received', '$ME', '我的 iPhone', '备份 文稿', NULL, NULL),
  (9002, strftime('%s','now') - 2999, 'question', '$ME', '我的 iPhone', '“备份文件夹.sh”想问：要备份“文稿”（86 MB）到“桌面”吗？' || char(10) || '给这条消息点 👍 或 👎，也可以回复“是”或“否”。', NULL, NULL),
  (9002, strftime('%s','now') - 2990, 'answer', '$ME', '我的 iPhone', '👍', '点赞', NULL),
  (9002, strftime('%s','now') - 2986, 'sent', '$ME', '我的 iPhone', '已备份到 ~/Desktop/文稿.zip', NULL, NULL);
INSERT INTO events (date, kind, person, text) VALUES (strftime('%s','now') - 600, 'blocked', '+15555550199', '不在白名单里');
SQL
"$TOOL" run 磁盘提醒

# 脚本页：默认只看开着的，没开的写在最下面
keys 3; sleep 2
expect - "还有 2 个没开启" "没有说还有几个没开启"
[[ "$(dump -)" != *"命令.sh"* ]] || fail "没开启的也列出来了"
press - "显示全部"
expect - "命令.sh" "点了显示全部，没有列出没开启的"
shot 3-list-all
press - "仅开启"
fill - scripts.search 令
expect - "没开启的" "搜索时没有找没开启的"
shot 3-list-search
fill - scripts.search ""
pick 脚本 磁盘提醒.sh; shot 3-script
press - script.schedule; sleep 1; shot 4-schedule
ui -e 'key code 53'; sleep 1

# 运行时提问，在 Mac 上回答
pick 脚本 备份文件夹.sh
press - script.run
expect - "运行“备份文件夹.sh”" "点运行以后没有先填参数"
shot 5-arguments
press - arguments.run
sleep 3
shot 5-question
expect 等你回答 "要备份" "没有弹出提问的窗口"
press 等你回答 question.answer
for _ in $(seq 1 20); do ls "$FILES/备份/"文稿-*.zip >/dev/null 2>&1 && break; sleep 1; done
ls "$FILES/备份/"文稿-*.zip || fail "回答以后脚本没有接着运行"

# 编辑器：改内容、试运行、保存
pick 脚本 组件一览.sh
press - script.edit
sleep 2
EDITOR=组件一览.sh
ui -e "set position of window \"$EDITOR\" to {60, 70}" -e "set size of window \"$EDITOR\" to {1000, 640}"
sleep 1
ui -e 'set frontmost to true' -e 'key code 125 using {command down}' -e "keystroke \"echo \\\"it's\\\" -- ok >&2\"" -e 'key code 36'
keys r "command down" 4
shot 6-editor
expect "$EDITOR" "it's\" -- ok" "引号或连字符被系统改掉了"
expect "$EDITOR" "有没保存的修改" "没有提醒还没保存"
grep -q "it's" "$WORK/Scripts/组件一览.sh" && fail "试运行动了原来的文件"
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT outcome FROM runs WHERE origin = 'trial'")" = success ] || fail "试运行没有成功，或者没有记进历史"
keys w
expect sheet "要保存对" "没保存就关窗口，没有提醒"
shot 7-unsaved
press sheet 取消
# 多来几次，确认不会偶尔卡住。
for _ in 1 2 3 4 5; do
  keys w
  expect sheet "要保存对" "再次关窗口时没有提醒"
  press sheet 取消
done
keys q
expect sheet "要保存对" "没保存就退出，没有提醒"
press sheet 取消
kill -0 "$PID" || fail "选了取消，app 还是退出了"
keys s; sleep 1
grep -q "it's" "$WORK/Scripts/组件一览.sh" || fail "没有保存"
[ -x "$WORK/Scripts/组件一览.sh" ] || fail "保存后不能执行了"
keys w

# 免打扰：打开以后左下角看得到，点一下就恢复；期间没发的记在历史里
"$TOOL" run 免打扰 2小时
expect - "免打扰" "左下角没有显示免打扰"
press - quiet.end
grep -q '"all"' "$WORK/quiet.json" && fail "点了恢复，还在免打扰"
"$TOOL" run 免打扰 2小时
"$TOOL" run 免打扰 "CPU 18:30"
pick 脚本 磁盘提醒.sh
fill 脚本 setting.MIN_FREE 5000
"$TOOL" run 磁盘提醒
sleep 1; shot 9-quiet
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT COUNT(*) FROM messages WHERE direction = 'muted'")" = 1 ] || fail "没发的没有记进历史"
"$AX" scroll "$PID" - 1; sleep 1
press - "快捷指令或终端"
expect - "免打扰，没有发" "历史里没有标明免打扰"
"$AX" scroll "$PID" - 1; sleep 1
shot 9-quiet-history

# 像 Claude Code 那样通过 MCP 改一个脚本，历史里看得到，还能在编辑器里换回来
python3 - "$TOOL" <<'PY' || fail "通过 MCP 改脚本没有成功"
import json, subprocess, sys
server = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def ask(id, method, params):
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": id, "method": method, "params": params}).encode() + b"\n")
    server.stdin.flush()
    return json.loads(server.stdout.readline())["result"]
def call(id, tool, **arguments):
    result = ask(id, "tools/call", {"name": tool, "arguments": arguments})
    assert not result["isError"], result
    return result["content"][0]["text"]
ask(1, "initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "claude-code", "title": "Claude Code", "version": "1"}})
found = call(2, "read_script", name="磁盘提醒.sh")
version = found.split("版本：")[1].split("\n")[0]
content = found.split("下面是完整内容：\n")[1].replace("磁盘快满时发消息告诉我", "磁盘空间不够时提醒我")
call(3, "try_script", name="磁盘提醒.sh", content=content, settings={"MIN_FREE": "999999"})
call(4, "update_script", name="磁盘提醒.sh", content=content, version=version)
server.stdin.close()
server.wait(5)
PY
sleep 1
expect - "磁盘空间不够时提醒我" "AI 改了脚本，界面没有跟着变"
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT COUNT(*) FROM messages WHERE direction = 'muted'")" = 1 ] || fail "AI 试运行时真的去发了消息"
"$AX" scroll "$PID" - 1; sleep 1
press - "Claude Code 改了内容"; sleep 1
shot 11-agent-history
press - "在编辑器里换回来"; sleep 2
expect 磁盘提醒.sh "有没保存的修改" "没有把改之前的内容放进编辑器"
keys s; sleep 1
cmp "$WORK/磁盘提醒.sh" "$WORK/Scripts/磁盘提醒.sh" || fail "没有换回改之前的内容"
keys w

# 对话页：补一条发送失败的，再点开一次运行看输出
sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" <<SQL
INSERT INTO messages (run, date, direction, contact, person, text, via, problem) VALUES
  (NULL, strftime('%s','now'), 'sent', '$ME', '我的 iPhone', '快递到了，放在门口。', '局域网接口', '“信息”没有响应。');
SQL
keys 2; sleep 1
# 屏幕只有 1024 宽，缩小一点才能拍全。
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'; sleep 1
pick - "我的 iPhone"
expect - "没发出去：“信息”没有响应" "对话里没有标明发送失败"
shot 10-chat
expect - "免打扰，没有发" "对话里没有标明免打扰"
expect - "点赞回答：👍" "对话里看不出是点赞回答的"

# 表情：把历史里的这几条放进“信息”的数据库，再在上面点。app 要自己认出点的是哪一条。
tap() { # 点的是哪种 点在内容是什么的那条上 是不是自己点的 自选的表情
  sqlite3 -cmd ".timeout 5000" "$DB" "INSERT INTO message (guid, text, service, date, handle_id, is_from_me, associated_message_type, associated_message_guid, associated_message_emoji)
    SELECT 'tap-' || hex(randomblob(8)), '', 'iMessage', (strftime('%s','now') - 978307200) * 1000000000, 1, $3, $1, 'p:0/' || guid, NULLIF('${4:-}', '')
    FROM message WHERE text LIKE '$2%' ORDER BY ROWID DESC LIMIT 1;"
}
sqlite3 -cmd ".timeout 5000" "$DB" <<SQL
ATTACH '$WORK/history.sqlite' AS h;
INSERT INTO message (ROWID, guid, text, service, date, handle_id, is_from_me)
  SELECT id, 'chat-' || id, text, 'iMessage', CAST((date - 978307200) * 1000000000 AS INTEGER), 1, direction IN ('sent', 'question')
  FROM h.messages WHERE contact = '$ME' AND direction IN ('received', 'sent', 'question') AND problem IS NULL;
INSERT INTO chat_message_join SELECT 1, ROWID FROM message WHERE guid LIKE 'chat-%';
SQL
tap 2001 '“备份文件夹.sh”想问：要备份' 0
tap 2000 '备份 文稿' 1
tap 2001 '已备份到' 0
tap 2006 '已备份到' 1 🎉
tap 2007 '备份没有运行' 0
expect - "我的 iPhone：👍" "点在提问上的赞没有贴到气泡上"
expect - "这台 Mac：❤️" "自己在“信息”里点的没有贴到气泡上"
expect - "这台 Mac：🎉" "自选的表情没有贴到气泡上"
expect - "我的 iPhone：贴纸" "贴纸没有标出来"
[[ "$(dump -)" != *"点赞回答："* ]] || fail "赞已经贴在提问上了，还写着“点赞回答”"
"$AX" scroll "$PID" - 0.6; sleep 1
shot 10-chat-reactions
dark true; shot 10-chat-reactions-dark; dark false

press - "备份文件夹.sh"
expect - "重试 3 次" "点开运行，没有看到输出"
"$AX" scroll "$PID" - 0; sleep 1
shot 10-chat-open
dark true; shot 10-chat-dark; dark false

# 取消和换一个，都跟着变；回答还是那个回答。
tap 3001 '“备份文件夹.sh”想问：要备份' 0
tap 3006 '已备份到' 1 🎉
tap 2003 '已备份到' 0
expect - "点赞回答：👍" "取消点赞以后，看不出当时是怎么回答的"
expect - "我的 iPhone：😂" "换了一个表情，没有跟着换"
[[ "$(dump -)" != *"：🎉"* ]] || fail "取消了的表情还在"
pick - "家人"
expect - "已开机 3 天" "换一个人，对话没有跟着换"
shot 10-chat-family

# 设置窗口
keys , "command down" 2
for tab in 通用:general 权限:access iMessage:messaging 大模型:llm MCP:agent 接口:api; do
  press - "${tab%%:*}"
  sleep 1; shot "8-settings-${tab#*:}"
done
keys w

# 关掉窗口后 app 应该还在，再点程序坞图标（系统发的是同一个事件）窗口应该回来。
keys w "command down" 2
kill -0 "$PID" || fail "关掉窗口后 app 退出了"
[ "$(ui -e 'count windows')" = 0 ] || fail "窗口没有关掉"
open "$APP"; sleep 3
[ "$(ui -e 'count windows')" = 1 ] || fail "窗口没有重新打开"
PASSED=yes
echo "通过：面板、运行、提问、编辑、试运行、保存都对，关掉窗口后继续运行"
