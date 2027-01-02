#!/bin/bash
# 启动编译好的 app，走一遍从局域网接口运行脚本：在脚本页打开开关，拷出 curl 例子，照着它真的发请求，再看哪些会被拒绝；
# 然后再建一个客户端，看历史里分不分得出是谁，单独换掉、删除一个令牌。
# 数据都是编的，放在单独的目录里，不会发送消息。需要给终端"辅助功能"和"录屏"权限。用法：scripts/api-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
WORK="$(mktemp -d)"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
PORT=18797
export BUBBLESHELL_HOME="$WORK"
mkdir -p "$OUT" "$WORK/Scripts"
source scripts/ui.sh
# 别的检查可能在这台机器上建过令牌，从头来。
security delete-generic-password -s io.github.feong.BubbleShell.test -a api-token >/dev/null 2>&1 || true

for name in 命令.sh 状态.sh; do cp "$EXAMPLES/$name" "$WORK/Scripts/"; done
# 被叫醒以后自己接着看。
cat > "$WORK/Scripts/电视.py" <<'PY'
#!/usr/bin/env python3
# 电视开着时记下看了多久，快到上限时提醒
# @command tv
# @command tv watch 开始盯着 alias=盯着
# @command tv week 这周每天看了多久 alias=本周
# @setting LIMIT duration 每天最多看多久？ default=90m
import os, subprocess, sys

word = sys.argv[1] if len(sys.argv) > 1 else ""
if word in ("watch", "watch_tick"):
    subprocess.run(["bubble", "next", "1m", "watch_tick"], check=True)
print("正在播放", word, os.environ["BUBBLE_RUN"], os.environ["LIMIT_SECONDS"])
PY
printf '#!/bin/bash\n# 把文稿打包到移动硬盘\necho 半路出错 >&2\necho "$1"\nexit 7\n' > "$WORK/Scripts/备份.sh"
printf '#!/bin/bash\n# 关灯\n# @param 分钟 number 几分钟后？\necho "$1"\n' > "$WORK/Scripts/关灯.sh"
printf '#!/bin/bash\n# 要跑一会儿\nsleep 20\necho 跑完了\n' > "$WORK/Scripts/慢.sh"
chmod 700 "$WORK/Scripts/"*
cat > "$WORK/settings.json" <<JSON
{
  "contacts": [ { "id": "00000000-0000-0000-0000-000000000001", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true } ],
  "scripts": { "备份.sh": { "allowsAPI": true }, "关灯.sh": { "allowsAPI": true }, "慢.sh": { "allowsAPI": true }, "命令.sh": { "isEnabled": false } },
  "api": { "isEnabled": false, "allowsLAN": true, "port": $PORT }
}
JSON

history() { sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" "$1"; }

start_app
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'

# 默认关着。打开以后，接口还没开的要说一声
keys 3; sleep 1
pick 脚本 电视.py
expect - "允许外部接口触发" "脚本页上没有开关"
shot api-1-off
press - script.api
expect - "现在没有打开接口" "接口关着，没有说"
# 接口没开时根本没有程序在听，连不上，不是 401。
CODE="$(curl -s -o /dev/null -m 3 -w '%{http_code}' -X POST "http://127.0.0.1:$PORT/v1/run" || true)"
[ "$CODE" = 000 ] || fail "接口关着，却有回应：$CODE"
shot api-2-closed
press - "去打开"; sleep 1
expect - "打开接口" "没有翻到设置的接口那一页"
press - api.enabled; sleep 2
expect - "/v1/messages" "打开以后没有发消息的例子"
expect - "默认" "没有建好第一个客户端"
[[ "$(dump -)" != *"给谁用"* ]] || fail "只有一个客户端，还要选给谁用"
expect - "、慢.sh" "接口那一页没有列出允许运行的脚本"
"$AX" scroll "$PID" - 0.5; sleep 1
shot api-3-settings
dark true; shot api-3-settings-dark; dark false
keys w; sleep 1

# 例子拷出来直接能用
pick 脚本 电视.py
expect - "/v1/run" "打开以后没有例子"
[[ "$(dump -)" == *"Bearer ••••••"* ]] || fail "例子里没有把令牌遮住"
shot api-4-on
dark true; shot api-4-on-dark; dark false
printf '' | pbcopy
press - script.api.copy
COMMAND="$(LC_ALL=en_US.UTF-8 pbpaste)"
TOKEN="$(sed -n "s/.*Bearer \([^']*\)'.*/\1/p" <<<"$COMMAND")"
URL="$(grep -o 'http://[^ ]*' <<<"$COMMAND")"
[ ${#TOKEN} -ge 40 ] || fail "拷出来的例子里没有令牌"
echo "拷出来的例子：${COMMAND//$TOKEN/令牌}"
[[ "$URL" != *127.0.0.1* ]] || echo "这台机器没有局域网地址，用的是 127.0.0.1"
curl() { command curl -s -m 70 "$@"; }
ANSWER="$(eval "$COMMAND")" || fail "例子没有发出去"
echo "$ANSWER"
field() { python3 -c 'import json, sys; print(json.loads(sys.argv[1]).get(sys.argv[2]))' "$1" "$2"; }
[ "$(field "$ANSWER" status)" = running ] || fail "没有马上返回"

# 参数：内容 要的状态码。回答放在 ANSWER 里
ask() {
  local code
  code="$(curl -o "$WORK/answer" -w '%{http_code}' -X POST "$URL" -H "Authorization: Bearer ${AUTH-$TOKEN}" -H 'Content-Type: application/json' -d "$1")"
  ANSWER="$(cat "$WORK/answer")"
  [ "$code" = "$2" ] || fail "应该是 $2，却是 ${code}：$1 → $ANSWER"
}

# 事件触发，脚本自己约下一次
ask '{"script": "电视.py", "arguments": ["watch"]}' 202
RUN="$(field "$ANSWER" runId)"
for _ in $(seq 1 20); do [ "$(history "SELECT outcome FROM runs WHERE id = $RUN")" = success ] && break; sleep 0.5; done
ROW="$(history "SELECT origin, arguments, output FROM runs WHERE id = $RUN")"
[ "$ROW" = "api|watch|正在播放 watch external 5400" ] || fail "历史不对：$ROW"
[[ "$(history "SELECT person FROM runs WHERE id = $RUN")" == "默认 · "*.*.*.* ]] || fail "历史里没有写是哪个客户端、从哪里来"
grep -q watch_tick "$WORK/bookings.json" || fail "脚本没有约上下一次"
expect - "临时预约" "页面上没有写约好的一次"

# 等结果、按命令找
ask '{"script": "tv", "arguments": ["week"], "async": false}' 200
[ "$(field "$ANSWER" output)" = "正在播放 week external 5400" ] && [ "$(field "$ANSWER" exitCode)" = 0 ] || fail "结果不对：$ANSWER"
ask '{"script": "备份", "arguments": ["文稿"], "async": false}' 200
[ "$(field "$ANSWER" exitCode)|$(field "$ANSWER" ok)|$(field "$ANSWER" errorOutput)" = "7|False|半路出错" ] || fail "失败的结果不对：$ANSWER"

ask '{"script": "慢", "async": false}' 200
[ "$(field "$ANSWER" output)" = 跑完了 ] || fail "等了 20 秒的结果不对：$ANSWER"

# 该拒绝的
ask '{"script": "状态.sh"}' 403
ask '{"script": "命令.sh", "arguments": ["id"]}' 403
ask '{"script": "没有.sh"}' 404
ask '{"script": "../settings.json"}' 404
ask '{"arguments": []}' 400
ask '{"script": "关灯.sh"}' 409
[[ "$ANSWER" == *"缺少参数"* ]] || fail "没有说为什么没能运行：$ANSWER"
AUTH=wrong ask '{"script": "电视.py"}' 401

# 再建一个客户端：名字不能重复，例子换成给它的
keys , "command down" 2
"$AX" scroll "$PID" - 0; sleep 1
press - client.add
fill sheet client.name 默认
press sheet client.save
expect sheet "已经有叫“默认”的了" "名字重复，没有说"
fill sheet client.name "Home Assistant"
press sheet client.save; sleep 1
expect - "client.menu.Home Assistant" "没有加上"
expect - "给谁用" "有两个客户端，不能选例子给谁用"
shot api-6-clients
dark true; shot api-6-clients-dark; dark false
keys w; sleep 1
expect - "“Home Assistant”真的令牌" "脚本页的例子没有换成给新加的"
shot api-7-example
printf '' | pbcopy
press - script.api.copy
OTHER="$(LC_ALL=en_US.UTF-8 pbpaste | sed -n "s/.*Bearer \([^']*\)'.*/\1/p")"
[ ${#OTHER} -ge 40 ] && [ "$OTHER" != "$TOKEN" ] || fail "拷出来的不是新加的那个令牌"
AUTH="$OTHER" ask '{"script": "电视.py", "arguments": ["week"], "async": false}' 200
ask '{"script": "电视.py", "arguments": ["week"], "async": false}' 200

# 历史里标明是从接口来的，是哪个客户端
"$AX" scroll "$PID" - 1; sleep 1
expect - "外部接口 · Home Assistant · " "历史里没有写是哪个客户端"
expect - "外部接口 · 默认 · " "历史里分不出两个客户端"
press - "外部接口 · Home Assistant · "; sleep 1
"$AX" scroll "$PID" - 1; sleep 1
shot api-5-history
dark true; shot api-5-history-dark; dark false
"$AX" scroll "$PID" - 0; sleep 1

# 换掉一个，旧的马上不能用，别的照样能用
keys , "command down" 2
click - "client.menu.默认"
ui -e 'key code 125' -e 'key code 125' -e 'key code 36'; sleep 1
expect sheet "旧的马上不能用" "换令牌前没有先问"
press sheet "换一个"; sleep 1
ask '{"script": "电视.py", "async": false}' 401
AUTH="$OTHER" ask '{"script": "电视.py", "async": false}' 200
# 改名字不影响令牌
click - "client.menu.Home Assistant"
ui -e 'key code 125' -e 'key code 36'; sleep 1
fill sheet client.name "客厅的 HA"
press sheet client.save; sleep 1
expect - "client.menu.客厅的 HA" "没有改名"
AUTH="$OTHER" ask '{"script": "电视.py", "async": false}' 200
# 删掉一个
click - "client.menu.默认"
ui -e 'key code 125' -e 'key code 125' -e 'key code 125' -e 'key code 36'; sleep 1
expect sheet "还在用的设备会收到 401" "删除前没有先问"
press sheet "删除"; sleep 1
[[ "$(dump -)" != *"client.menu.默认"* ]] || fail "没有删掉"
expect - "客厅的 HA · " "最近的调用里没有写是哪个客户端"
"$AX" scroll "$PID" - 1; sleep 1
shot api-8-calls
dark true; shot api-8-calls-dark; dark false
keys w; sleep 1
TOKEN="$OTHER"

# 关上开关，马上不能再运行，也记得住
press - script.api; sleep 1
ask '{"script": "电视.py"}' 403
press - script.api; sleep 1
press - script.enabled; sleep 1
ask '{"script": "电视.py"}' 403
press - script.enabled; sleep 1
keys , "command down" 2
expect - "没有运行 电视.py" "设置里看不到被拒绝的调用"
keys w
stop_app
start_app
ask '{"script": "电视.py", "async": false}' 200

PASSED=yes
echo "通过：脚本页能打开开关，拷出来的例子直接能用，没允许的都被拒绝，历史里写着是哪个客户端，令牌能单独换掉和删除"
