#!/bin/bash
# 把编译好的 app 像双击那样真正启动一次：不会一打开就崩，接口能应答，能从命令行运行脚本。
# 用单独的数据目录，不影响正常使用的设置。不会发送任何消息。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${APP:-$PWD/dist/BubbleShell.app}"
TOOL="$APP/Contents/MacOS/BubbleShell"
PORT=18799
WORK="$(mktemp -d)"
export BUBBLESHELL_HOME="$WORK"
mkdir "$WORK/Scripts"
cat > "$WORK/settings.json" <<JSON
{ "api": { "isEnabled": true, "allowsLAN": false, "port": $PORT }, "agent": { "isEnabled": true },
  "scripts": { "设置.sh": { "values": { "KEEP": "3" } } }, "variables": [ { "id": "00000000-0000-0000-0000-000000000001", "name": "CITY", "note": "", "kind": "text", "value": "上海" } ] }
JSON

fail() {
  echo "失败：$1"
  cat "$WORK/output.log" 2>/dev/null || true
  exit 1
}

# 签名坏了的话，下载的人会看到"已损坏"，连"仍要打开"都没有。
codesign --verify --strict "$APP" || fail "签名不完整"

open -n --env BUBBLESHELL_HOME="$WORK" --stdout "$WORK/output.log" --stderr "$WORK/output.log" "$APP" || fail "打不开 app"
PID=""
for _ in $(seq 1 20); do
  PID="$(pgrep -n -f "$TOOL" || true)"
  [ -n "$PID" ] && break
  sleep 1
done
[ -n "$PID" ] || fail "app 没有启动"
# 系统自带的旧版 bash 在用到没定义的变量时会退出，却返回成功，所以没走到最后一律算失败。
PASSED=""
trap 'kill "$PID" 2>/dev/null || true; [ -n "$PASSED" ] || exit 1' EXIT

status() { curl -s -o /dev/null -m 5 -w '%{http_code}' "$@" || true; }

for _ in $(seq 1 30); do
  [ "$(status "http://127.0.0.1:$PORT/v1/health")" = 200 ] && break
  kill -0 "$PID" 2>/dev/null || fail "app 启动后退出了"
  sleep 1
done

[ "$(status "http://127.0.0.1:$PORT/v1/health")" = 200 ] || fail "接口没有应答"
[ "$(status -X POST -d '{"text":"x"}' "http://127.0.0.1:$PORT/v1/messages")" = 401 ] || fail "没带令牌的请求没有被拒绝"
[ "$(status -X POST -d '{"script":"回声.sh"}' "http://127.0.0.1:$PORT/v1/run")" = 401 ] || fail "没带令牌也能运行脚本"
[ "$(status -X POST -d x "http://127.0.0.1:$PORT/hook/wrong")" = 401 ] || fail "令牌不对的 webhook 没有被拒绝"

# 从外面运行脚本，拿到输出和退出码。脚本里能用 bubble，外面不能。
cat > "$WORK/Scripts/回声.sh" <<'SH'
echo "[$1][$2] $BUBBLE_RUN"
bubble scripts
echo 警告 >&2
exit 7
SH
CODE=0
OUTPUT="$("$TOOL" run 回声 'a  b' '$(id)' 2>"$WORK/errors")" || CODE=$?
[ "$OUTPUT" = $'[a  b][$(id)] external\n回声.sh' ] || fail "从命令行运行脚本，输出不对：$OUTPUT"
[ "$CODE" = 7 ] && [ "$(cat "$WORK/errors")" = 警告 ] || fail "退出码或错误信息不对：$CODE"

# 设置项：单独填的、共用的、默认的都交给脚本；必须填的没填就不运行。
printf '%s\n' '#!/bin/bash' '# @setting KEEP number 几份？' '# @setting CITY text 哪里？' '# @setting EVERY duration 多久？ default=90m' \
  'echo "$KEEP|$CITY|$EVERY|$EVERY_SECONDS"' > "$WORK/Scripts/设置.sh"
OUTPUT="$("$TOOL" run 设置)"
[ "$OUTPUT" = "3|上海|90m|5400" ] || fail "交给脚本的设置不对：$OUTPUT"
printf '%s\n' '#!/bin/bash' '# @setting TARGET folder 放到哪里？' 'echo 不该运行' > "$WORK/Scripts/没填.sh"
OUTPUT="$("$TOOL" run 没填 2>&1)" && fail "设置没填也运行了"
[[ "$OUTPUT" == *"放到哪里？（TARGET）"* ]] || fail "没说清楚哪项设置没填：$OUTPUT"
rm "$WORK/Scripts/设置.sh" "$WORK/Scripts/没填.sh"
if "$WORK/bin/bubble" send x 2>"$WORK/errors"; then fail "脚本以外的程序也能发消息"; fi
[[ "$(cat "$WORK/errors")" == *"只有 BubbleShell 运行的脚本才能用"* ]] || fail "拒绝的理由不对：$(cat "$WORK/errors")"
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT script || outcome FROM runs WHERE script = '回声.sh'")" = 回声.shfailed ] || fail "没有记进历史"

# 像 AI 工具那样接上 MCP。app 所在的文件夹名字里有空格和中文也要行。
mkdir "$WORK/我的 应用"
ditto "$APP" "$WORK/我的 应用/BubbleShell.app"
python3 - "$WORK/我的 应用/BubbleShell.app/Contents/MacOS/BubbleShell" <<'PY' || fail "MCP 不对"
import json, subprocess, sys

server = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
count = 0

def ask(method, params):
    global count
    count += 1
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": count, "method": method, "params": params}).encode() + b"\n")
    server.stdin.flush()
    answer = json.loads(server.stdout.readline())
    assert answer["id"] == count and "result" in answer, answer
    return answer["result"]

def call(tool, **arguments):
    result = ask("tools/call", {"name": tool, "arguments": arguments})
    assert not result["isError"], result
    return result["content"][0]["text"]

ask("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "smoke-test", "version": "1"}})
guide = call("read_guide")
assert all(word in guide for word in ("bubble send", "bubble next clear", "SF Symbols", "POST /v1/run", "rest_command")), guide[:200]
script = "#!/bin/bash\n# 试试 MCP\necho \"$BUBBLE_RUN $1\"\nbubble send 不会真的发\n"
tried = call("try_script", name="MCP.sh", content=script, arguments=["甲 乙"])
assert "trial 甲 乙" in tried and "没有真的做" in tried, tried
call("create_script", name="MCP.sh", content=script)
assert "MCP.sh：试试 MCP" in call("list_scripts")
server.stdin.close()
assert server.wait(5) == 0
PY
[ "$(sqlite3 "$WORK/history.sqlite" "SELECT author || script FROM edits")" = smoke-testMCP.sh ] || fail "AI 新建的脚本没有记进历史"

sleep 3
kill -0 "$PID" 2>/dev/null || fail "app 运行中退出了"
# 普通窗口程序的类型是 Foreground，会出现在程序坞里。
[[ "$(lsappinfo list | grep -A 12 '"BubbleShell"')" == *'type="Foreground"'* ]] || fail "不是普通的窗口程序"
# 没有打开收 iMessage 时，不应该去读"信息"的消息库。
[ ! -e "$WORK/cursor.json" ] || fail "没有打开收 iMessage，却读了消息库"

if [ -n "${SCREENSHOT:-}" ]; then screencapture -x "$SCREENSHOT" || echo "没能截图"; fi
PASSED=yes
echo "通过：app 能启动，接口能应答并拒绝没有令牌的请求，能从命令行运行脚本，外面的程序不能借它发消息，MCP 能读写和试运行"
