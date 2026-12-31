#!/bin/bash
# 启动编译好的 app，走一遍脚本声明的 iMessage 命令：从 0.4.0 更新时写进脚本、页面上只有开关和列表、子命令和别名、重复时标明归了谁、先用的关掉以后轮到后来的。
# 消息库和数据都是编的，放在单独的目录里，不碰真的消息库。
# 需要给终端"辅助功能"和"录屏"权限。用法：scripts/command-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
WORK="$(mktemp -d)"
DB="$WORK/chat.db"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
export BUBBLESHELL_HOME="$WORK"
mkdir -p "$OUT" "$WORK/Scripts"
source scripts/ui.sh

# 像 0.4.0 那样，脚本里没有声明，命令填在设置里。
for name in 状态.sh 提醒.sh 聊天.sh 命令.sh; do grep -v '^# @command\|^# @anything' "$EXAMPLES/$name" > "$WORK/Scripts/$name"; done
cat > "$WORK/Scripts/备份.sh" <<'SH'
#!/bin/bash
# 把一个文件夹打包，留最近几份
# @param 文件夹 choice 备份哪个？ 文稿 照片
# @param 天数 number 保留几天？ default=7
echo "$1 $2 $BUBBLE_COMMAND" >> "$BUBBLESHELL_RESULT"
SH
cat > "$WORK/Scripts/照片备份.sh" <<'SH'
#!/bin/bash
# 只备份照片
# @command 备份
# @command 照片
echo "照片备份 $BUBBLE_COMMAND" >> "$BUBBLESHELL_RESULT"
SH
cat > "$WORK/Scripts/tv.sh" <<'SH'
#!/bin/bash
# 今天看了多久
# @command tv
# @command tv pause 先不提醒 alias=暂停,p
# @command tv resume 恢复提醒 alias=恢复,r
# @command tv add <分钟> 今天多看一会儿 alias=加
# @command tv limit <分钟> 改每天的上限 alias=上限
# @command tv week 这周每天看了多久 alias=本周
echo "$BUBBLE_COMMAND $*" >> "$BUBBLESHELL_RESULT"
SH
printf '#!/bin/bash\n# 明天天气怎么样\necho 晴\n' > "$WORK/Scripts/天气.sh"
RESULT="$WORK/结果.txt"
sed -i '' "s|\$BUBBLESHELL_RESULT|$RESULT|" "$WORK/Scripts/备份.sh" "$WORK/Scripts/照片备份.sh" "$WORK/Scripts/tv.sh"
chmod 700 "$WORK/Scripts/"*
cp "$WORK/Scripts/备份.sh" "$WORK/备份-原来.sh"

ME=00000000-0000-0000-0000-000000000001
old() { echo "\"$1\": { \"isEnabled\": $2, \"message\": { \"kind\": \"$3\", \"words\": [$4], \"allowed\": [\"$ME\"] } }"; }
cat > "$WORK/settings.json" <<JSON
{
  "messaging": { "isReceiving": true, "opensMessagesAtLaunch": false },
  "contacts": [ { "id": "$ME", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true } ],
  "scripts": {
    $(old 状态.sh true command '"状态", "status"'),
    $(old 提醒.sh true command '"提醒", "remind"'),
    $(old 聊天.sh true anything ''),
    $(old 备份.sh true command '"备份", "backup"'),
    $(old 天气.sh true keyword '"天气", "下雨"'),
    "tv.sh": { "message": { "allowed": ["$ME"] } },
    "命令.sh": { "isEnabled": false, "message": { "kind": "command", "words": ["命令", "sh"], "allowed": [] } }
  }
}
JSON
sqlite3 "$DB" <<'SQL'
CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, service TEXT, date INTEGER,
  handle_id INTEGER, is_from_me INTEGER, item_type INTEGER, associated_message_type INTEGER, associated_message_guid TEXT);
CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
INSERT INTO handle VALUES (1, '+15555550100');
INSERT INTO chat VALUES (1, 'any;-;+15555550100', 45);
SQL

# 从 iPhone 发来一条。参数：正文
NUMBER=0
receive() {
  NUMBER=$((NUMBER + 1))
  sqlite3 -cmd ".timeout 5000" "$DB" "INSERT INTO message VALUES ($NUMBER, 'test-$NUMBER', '$1', NULL, 'iMessage', (strftime('%s','now') - 978307200) * 1000000000, 1, 0, 0, 0, NULL); INSERT INTO chat_message_join VALUES (1, $NUMBER);"
}
# 等到结果的最后一行是它。参数：应该是什么 不对时怎么说
got() {
  for _ in $(seq 1 20); do [ "$(tail -1 "$RESULT" 2>/dev/null)" = "$1" ] && return; sleep 0.5; done
  fail "$2：$(cat "$RESULT" 2>/dev/null)"
}

start_app BUBBLESHELL_TEST_DATABASE="$DB"
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'
keys 3; sleep 1

# 更新：命令写进了脚本，自带的和这一版带的一样，改之前的内容在历史里
for name in 状态.sh 提醒.sh 聊天.sh 命令.sh; do cmp "$EXAMPLES/$name" "$WORK/Scripts/$name" || fail "$name 没有补上声明"; done
[ "$(sed -n 3,4p "$WORK/Scripts/备份.sh")" = "$(printf '# @command 备份\n# @command backup')" ] || fail "自己的脚本没有补上声明"
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT previous FROM edits WHERE script = '备份.sh'")" = "$(cat "$WORK/备份-原来.sh")" ] || fail "没有留下改之前的内容"
grep -q '"words"\|"kind"' "$WORK/settings.json" && fail "设置里还留着命令"

# 界面先走一遍，再发消息：一回复，系统就会弹窗问能不能控制"信息"，会挡住窗口。
# 平常的样子：开关和命令列表。白名单里只有自己，不用选谁能用
pick 脚本 备份.sh
expect - "文件夹 [天数]" "没有列出命令和参数"
[[ "$(dump -)" != *"谁能用"* ]] || fail "只有自己时，还在问谁能用"
shot command-1
dark true; shot command-1-dark; dark false

# 子命令全都列出来，标上别名
pick 脚本 tv.sh
for words in "tv resume" "今天多看一会儿" "上限"; do expect - "$words" "没有列全子命令和别名"; done
shot command-5-subcommands
dark true; shot command-5-subcommands-dark; dark false

# 后来的声明了同一条：标明归了谁
pick 脚本 照片备份.sh
expect - "“备份”归“备份.sh”，它先用了" "没有提示命令重复"
press - script.message; sleep 1
expect - "命令“备份”重复了" "列表里没有标出重复"
shot command-2
dark true; shot command-2-dark; dark false

# 以前靠关键词运行的，说一次，不会悄悄变成命令
pick 脚本 天气.sh
expect - "现在只认命令，不再认关键词" "没有说明关键词不能用了"
expect - "还没有声明命令" "没有说怎么声明命令"
shot command-3-keywords
dark true; shot command-3-keywords-dark; dark false
grep -q "@command" "$WORK/Scripts/天气.sh" && fail "关键词悄悄变成了命令"
press - "知道了"; sleep 1
[[ "$(dump -)" != *"不再认关键词"* ]] || fail "点了知道了，还在说"

# 聊天：声明接没对上命令的所有消息
pick 脚本 聊天.sh
expect - "其他所有消息" "没有列出其他所有消息"
shot command-4-chat
dark true; shot command-4-chat-dark; dark false

# 发消息：一个词，或者空一格写参数
receive '备份 照片 30'; got "照片 30 备份" "没有按命令运行"
receive '备份照片'
receive '/BACKUP 文稿'; got "文稿 7 backup" "换一种写法就不认了"
[ "$(wc -l < "$RESULT" | tr -d ' ')" = 2 ] || fail "没有空格的也当成了命令"
# 重复的归先用的，不重复的那条照常
receive '备份 文稿 1'; got "文稿 1 备份" "重复的命令没有归先用的"
receive '照片'; got "照片备份 照片" "不重复的命令没有响应"
# 别名跟在命令后面，脚本拿到的是声明的写法；没声明过的原样交给它
receive 'tv 暂停'; got "tv pause" "别名没有换成正式的写法"
receive 'TV 加 30'; got "tv add 30" "别名后面的参数不对"
receive 'tv 别的 话'; got "tv 别的 话" "没声明过的子命令没有交给脚本"
# 重新打开，次序不变
stop_app; start_app BUBBLESHELL_TEST_DATABASE="$DB"
receive '备份 文稿 2'; got "文稿 2 备份" "重新打开以后，命令换了主人"

# 先用的关掉以后，自动轮到后来的
keys 3; sleep 1
pick 脚本 备份.sh
press - script.message; sleep 1
receive '备份'; got "照片备份 备份" "先用的关掉以后，没有轮到后来的"
press - script.message; sleep 1
expect - "“备份”归“照片备份.sh”，它先用了" "再打开时，没有排到后面"

PASSED=yes
echo "通过：以前的命令写进了脚本，页面上列得出来，子命令和别名都认，重复的归先用的并标明，关掉以后轮到后来的"
