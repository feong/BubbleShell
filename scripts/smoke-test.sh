#!/bin/bash
# 把编译好的 app 真正启动一次，确认它不会一打开就崩，接口也能应答。
# 用单独的数据目录，不影响正常使用的设置。不会发送任何消息。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/BubbleShell.app"
PORT=18799
WORK="$(mktemp -d)"
cat > "$WORK/config.json" <<JSON
{ "opensMessagesAtLaunch": false, "preventsSleep": false, "api": { "enabled": true, "allowsLAN": false, "port": $PORT } }
JSON

BUBBLESHELL_HOME="$WORK" "$APP/Contents/MacOS/BubbleShell" > "$WORK/stdout.log" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT

fail() {
  echo "失败：$1"
  cat "$WORK/stdout.log" 2>/dev/null || true
  exit 1
}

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
[ -s "$WORK/history.sqlite" ] || fail "没有写出历史文件"

if [ -n "${SCREENSHOT:-}" ]; then screencapture -x "$SCREENSHOT" || echo "没能截图"; fi
echo "通过：app 能启动，接口能应答，没有令牌的请求会被拒绝"
