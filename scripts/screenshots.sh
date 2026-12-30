#!/bin/bash
# 启动编译好的 app，逐页截图。数据都是编的，放在单独的目录里，不影响正常使用的设置，也不会发送消息。
# 需要给终端"辅助功能"和"录屏"权限。用法：scripts/screenshots.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="dist/BubbleShell.app"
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

BUBBLESHELL_HOME="$WORK" "$APP/Contents/MacOS/BubbleShell" > "$WORK/stdout.log" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT

for _ in $(seq 1 30); do
  curl -s -m 2 -o /dev/null http://127.0.0.1:18798/v1/health && break
  sleep 1
done

ui() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)" "$@" -e "end tell"; }
page() { ui -e 'set frontmost to true' -e "keystroke \"$1\" using command down"; sleep 1; }
line() { ui -e "keystroke \"$1\"" -e 'delay 0.3' -e 'key code 36'; sleep "${2:-1}"; }
shot() { screencapture -x "$OUT/$1.png"; }

ui -e 'set position of window 1 to {10, 40}' -e 'set size of window 1 to {1000, 690}' || true
page 2
line "/status" 2
line "/sh sw_vers"
line "/daily 9:00 /status"
line "/every 30m /sh df -h /"
shot 2-console
page 1; shot 1-overview
page 3; shot 3-history
page 4; shot 4-scripts
page 5; shot 5-tasks
page 6; shot 6-contacts
page 7; shot 7-llm
page 8; shot 8-api
page 9; shot 9-settings
page n; shot 10-new-task
kill -0 "$PID"
