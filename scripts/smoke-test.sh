#!/bin/bash
# 把编译好的 app 像双击那样真正启动一次，确认它不会一打开就崩，接口也能应答。
# 用单独的数据目录，不影响正常使用的设置。不会发送任何消息。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$PWD/dist/BubbleShell.app"
PORT=18799
WORK="$(mktemp -d)"
cat > "$WORK/config.json" <<JSON
{ "opensMessagesAtLaunch": false, "preventsSleep": false, "api": { "enabled": true, "allowsLAN": false, "port": $PORT } }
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
  PID="$(pgrep -n -f "$APP/Contents/MacOS/BubbleShell" || true)"
  [ -n "$PID" ] && break
  sleep 1
done
[ -n "$PID" ] || fail "app 没有启动"
trap 'kill "$PID" 2>/dev/null || true' EXIT

status() { curl -s -o /dev/null -m 5 -w '%{http_code}' "$@" || true; }

for _ in $(seq 1 30); do
  [ "$(status "http://127.0.0.1:$PORT/v1/health")" = 200 ] && break
  kill -0 "$PID" 2>/dev/null || fail "app 启动后退出了"
  sleep 1
done

[ "$(status "http://127.0.0.1:$PORT/v1/health")" = 200 ] || fail "接口没有应答"
[ "$(status -X POST -d '{"text":"x"}' "http://127.0.0.1:$PORT/v1/messages")" = 401 ] || fail "没带令牌的请求没有被拒绝"
[ "$(status -X POST -d x "http://127.0.0.1:$PORT/hook/wrong")" = 401 ] || fail "令牌不对的 webhook 没有被拒绝"
sleep 3
kill -0 "$PID" 2>/dev/null || fail "app 运行中退出了"

[[ "$(sqlite3 "$WORK/history.sqlite" "SELECT text FROM entries")" == *已启动* ]] || fail "启动没有记进历史"
# 普通窗口程序的类型是 Foreground，会出现在程序坞里。
[[ "$(lsappinfo list | grep -A 12 '"BubbleShell"')" == *'type="Foreground"'* ]] || fail "不是普通的窗口程序"

if [ -n "${SCREENSHOT:-}" ]; then screencapture -x "$SCREENSHOT" || echo "没能截图"; fi
if [ -e "$WORK/cursor.json" ]; then echo "这台机器上能读到“信息”的数据库"; else echo "这台机器上读不到“信息”的数据库，没有检查这一项"; fi
echo "通过：app 能启动，接口能应答，没有令牌的请求会被拒绝，历史能写入"
