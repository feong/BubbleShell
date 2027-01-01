#!/bin/bash
# 往“信息”的数据库里写几条假消息，确认 app 真的能收到、核对身份并执行。
# 会改动这台机器的消息库，所以只在 GitHub 的一次性机器上运行，不要在自己的 Mac 上跑。
set -euo pipefail
cd "$(dirname "$0")/.."

[ "${GITHUB_ACTIONS:-}" = true ] || { echo "只能在 GitHub Actions 里运行"; exit 1; }

DB="$HOME/Library/Messages/chat.db"
APP="${APP:-$PWD/dist/BubbleShell.app}"
WORK="$(mktemp -d)"
[ -e "$DB" ] || { echo "这台机器上没有消息库，跳过"; exit 0; }

mkdir "$WORK/Scripts"
cp Packages/AgentCore/Sources/AgentCore/Examples/{命令,免打扰,恢复}.sh "$WORK/Scripts/"
printf '#!/bin/bash\nbubble send 到点了\n' > "$WORK/Scripts/通知.sh"
printf '#!/bin/bash\n# @command 上传\nbubble confirm 上传吗？ && echo 传好了\n' > "$WORK/Scripts/上传.sh"
chmod 700 "$WORK/Scripts/"*
cat > "$WORK/settings.json" <<'JSON'
{ "messaging": { "isReceiving": true, "opensMessagesAtLaunch": false },
  "contacts": [ { "id": "00000000-0000-0000-0000-000000000001", "name": "测试", "handle": "+15555550100", "isOwner": true } ],
  "scripts": {
    "命令.sh": { "message": { "allowed": ["00000000-0000-0000-0000-000000000001"] } },
    "免打扰.sh": { "message": { "allowed": ["00000000-0000-0000-0000-000000000001"] } },
    "上传.sh": { "message": { "allowed": ["00000000-0000-0000-0000-000000000001"] } },
    "恢复.sh": { "message": { "allowed": ["00000000-0000-0000-0000-000000000001"] } } } }
JSON

open -n --env BUBBLESHELL_HOME="$WORK" "$APP"
for _ in $(seq 1 40); do [ -e "$WORK/cursor.json" ] && break; sleep 1; done
PID="$(pgrep -n -f "$APP/Contents/MacOS/BubbleShell")"
# 系统自带的旧版 bash 在用到没定义的变量时会退出，却返回成功，所以没走到最后一律算失败。
PASSED=""
trap 'kill "$PID" 2>/dev/null || true; [ -n "$PASSED" ] || exit 1' EXIT
[ -e "$WORK/cursor.json" ] || { echo "失败：读不到消息库"; exit 1; }

history() { sqlite3 "$WORK/history.sqlite" "$1"; }

# 新系统的消息正文只存在 attributedBody 里，用系统自己的归档方法生成同样的内容。
cat > "$WORK/archive.swift" <<'SWIFT'
import Foundation
let part = NSAttributedString.Key("__kIMMessagePartAttributeName")
let text = NSMutableAttributedString(string: CommandLine.arguments[1], attributes: [part: 0])
print(NSArchiver.archivedData(withRootObject: text).map { String(format: "%02x", $0) }.joined())
SWIFT
swiftc -suppress-warnings -o "$WORK/archive" "$WORK/archive.swift"

# 参数：编号 地址 服务 会话类型（45 一对一，43 群聊） 正文，是点赞时再加上哪一种、点在哪条上，自选的还有是什么表情
receive() {
  local body
  body="$("$WORK/archive" "$5")"
  sqlite3 -cmd ".timeout 5000" "$DB" <<SQL
DROP TRIGGER IF EXISTS verify_chat_insert;
BEGIN;
INSERT OR IGNORE INTO handle (id, service) VALUES ('$2', '$3');
INSERT INTO chat (guid, style, chat_identifier, service_name) VALUES ('any;-;test-$1', $4, '$2', '$3');
INSERT INTO message (guid, text, attributedBody, handle_id, service, date, is_from_me, is_finished, associated_message_type, associated_message_guid, associated_message_emoji)
  VALUES ('test-$1', NULL, X'$body', (SELECT ROWID FROM handle WHERE id = '$2' AND service = '$3'), '$3',
          (CAST(strftime('%s','now') AS INTEGER) - 978307200) * 1000000000, 0, 1, ${6:-0}, NULLIF('${7:-}', ''), NULLIF('${8:-}', ''));
INSERT INTO chat_message_join (chat_id, message_id, message_date)
  SELECT c.ROWID, m.ROWID, m.date FROM chat AS c, message AS m WHERE c.guid = 'any;-;test-$1' AND m.guid = 'test-$1';
COMMIT;
SQL
}

receive 1 +15555550100 iMessage 45 '/sh echo 中文 $((40 + 2))'
receive 2 +15555550199 iMessage 45 "/sh touch $WORK/stranger"
receive 3 +15555550100 SMS 45 "/sh touch $WORK/sms"
receive 4 +15555550100 iMessage 43 "/sh touch $WORK/group"

for _ in $(seq 1 20); do
  [ "$(history "SELECT COUNT(*) FROM events WHERE kind = 'blocked'")" = 3 ] \
    && [ "$(history "SELECT COUNT(*) FROM runs WHERE outcome = 'success'")" = 1 ] && break
  sleep 1
done

echo "历史："
history "SELECT script, origin, COALESCE(person, ''), arguments, COALESCE(output, ''), outcome FROM runs"
history "SELECT kind, COALESCE(person, ''), text FROM events"
[ "$(history "SELECT output FROM runs WHERE outcome = 'success'")" = "中文 42" ] || { echo "失败：没有执行收到的命令"; exit 1; }
[ "$(history "SELECT COUNT(*) FROM events WHERE kind = 'blocked'")" = 3 ] || { echo "失败：该拦的没有拦"; exit 1; }
for name in stranger sms group; do [ ! -e "$WORK/$name" ] || { echo "失败：执行了不该执行的 $name"; exit 1; }; done

# 免打扰：从 iPhone 打开以后，脚本主动发的先不发，恢复时把条数告诉你。
done_runs() { history "SELECT COUNT(*) FROM runs WHERE script = '$1' AND outcome = 'success'"; }
wait_run() { for _ in $(seq 1 20); do [ "$(done_runs "$1")" = 1 ] && return; sleep 1; done; echo "失败：$1 没有运行"; exit 1; }
receive 5 +15555550100 iMessage 45 '免打扰 2小时'
wait_run 免打扰.sh
BUBBLESHELL_HOME="$WORK" "$APP/Contents/MacOS/BubbleShell" run 通知
[ "$(history "SELECT direction FROM messages WHERE text = '到点了'")" = muted ] || { echo "失败：免打扰时还是发了"; exit 1; }
receive 6 +15555550100 iMessage 45 '恢复'
wait_run 恢复.sh
history "SELECT output FROM runs WHERE script IN ('免打扰.sh', '恢复.sh')"
history "SELECT output FROM runs WHERE script = '恢复.sh'" | grep -q "期间有 1 条没发" || { echo "失败：恢复时没有汇总"; exit 1; }

# 是或否的提问，发一个 👍 就算回答。点在别的消息上的赞不算，也不影响接着收消息。
receive 7 +15555550100 iMessage 45 '上传'
for _ in $(seq 1 20); do [ "$(history "SELECT COUNT(*) FROM messages WHERE direction = 'question'")" = 1 ] && break; sleep 1; done
receive 8 +15555550100 iMessage 45 '赞了“别的一条”' 2001 'p:0/11111111-2222-4333-8444-555555555555'
sleep 5
[ "$(done_runs 上传.sh)" = 0 ] || { echo "失败：点在别处的赞也算成了回答"; exit 1; }
receive 9 +15555550100 iMessage 45 '👍'
wait_run 上传.sh
history "SELECT direction, text FROM messages WHERE run = (SELECT id FROM runs WHERE script = '上传.sh')"
[ "$(history "SELECT output FROM runs WHERE script = '上传.sh'")" = 传好了 ] || { echo "失败：没有当成“是”"; exit 1; }
[ "$(history "SELECT COUNT(*) FROM messages WHERE text LIKE '赞了%'")" = 0 ] || { echo "失败：把点赞当成了普通消息"; exit 1; }

# 表情贴在历史里的那条上，只认白名单里的人，取消了就拿掉。
reactions() { history "SELECT COALESCE(reactions, '') FROM messages WHERE guid = 'test-7'"; }
wait_reactions() { for _ in $(seq 1 15); do [[ "$(reactions)" == $1 ]] && return; sleep 1; done; echo "失败：$2：$(reactions)"; exit 1; }
receive 10 +15555550100 iMessage 45 '用 🎉 回应了“上传”' 2006 'p:0/test-7' 🎉
wait_reactions '*🎉*' "没有记下点的表情"
receive 11 +15555550199 iMessage 45 '喜爱“上传”' 2000 'p:0/test-7'
sleep 4
[[ "$(reactions)" != *❤* ]] || { echo "失败：记下了陌生人点的表情"; exit 1; }
receive 12 +15555550100 iMessage 45 '取消了“上传”的 🎉' 3006 'p:0/test-7' 🎉
wait_reactions '' "取消了的表情还在"
PASSED=yes
echo "通过：白名单里的 iMessage 会执行，陌生人、短信和群聊不会，免打扰能打开和恢复，👍 能回答提问，表情贴在点的那条上"
