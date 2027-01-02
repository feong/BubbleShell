#!/bin/bash
# 临时：正式的 0.9.0 用着一个令牌，换成 0.10.0 以后同一个令牌还能不能用。
set -euo pipefail
cd "$(dirname "$0")/.."
OLD="$1"; NEW="$2"; OUT="$3"; mkdir -p "$OUT"
WORK="$(mktemp -d)"; export BUBBLESHELL_HOME="$WORK"; mkdir -p "$WORK/Scripts"
APP="$OLD"; source scripts/ui.sh
SERVICE=io.github.feong.BubbleShell.test
PORT=18798
printf '#!/bin/bash\n# 开灯\necho "$BUBBLE_RUN $*"\nbubble next 2h 关\n' > "$WORK/Scripts/开灯.sh"
chmod 700 "$WORK/Scripts/"*
cat > "$WORK/settings.json" <<JSON
{
  "messaging": { "isReceiving": false, "opensMessagesAtLaunch": false },
  "contacts": [ { "id": "00000000-0000-0000-0000-000000000001", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true } ],
  "scripts": { "开灯.sh": { "allowsAPI": true } },
  "api": { "isEnabled": true, "allowsLAN": true, "port": $PORT }
}
JSON
TOKEN="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=')"
source scripts/keychain.sh; seed api-token "$TOKEN" "$OLD" "$NEW"
history() { sqlite3 -cmd ".timeout 5000" "$WORK/history.sqlite" "$1"; }
call() { curl -s -m 20 -o "$WORK/answer" -w '%{http_code}' -X POST "http://127.0.0.1:$PORT/v1/run" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d '{"script": "开灯.sh", "arguments": ["开"], "async": false}' || true; }

start_app; "$AX" press "$PID" sheet guide.later || true
[ "$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)" = 0.9.0 ] || fail "旧的不是 0.9.0"
CODE="$(call "$TOKEN")"; shot upgrade-0
[ "$CODE" = 200 ] || fail "0.9.0 不认这个令牌：$CODE $(cat "$WORK/answer")"
# 改一下开关，让 0.9.0 自己把设置存一遍。
keys 3; sleep 1; pick 脚本 开灯.sh; press - script.api; sleep 1; press - script.api; sleep 2
stop_app
cp "$WORK/settings.json" "$WORK/before.json"; cp -R "$WORK/Scripts" "$WORK/before"
BOOKED="$(cat "$WORK/bookings.json")"; LAST="$(history "SELECT id, script, origin, person, output FROM runs ORDER BY id")"
echo "0.9.0 的历史：$LAST"

APP="$NEW"; start_app; "$AX" press "$PID" sheet guide.later || true; sleep 1
echo "现在是 $(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
# Webhook 的是 0.9.0 自己存的，这时系统正在问能不能读，没有人回答。接口不该跟着停住。
CODE="$(call "$TOKEN")"; shot upgrade-1
[ "$CODE" = 200 ] || fail "更新以后令牌不能用了：$CODE $(cat "$WORK/answer")"
echo "系统在问 webhook 的时候，接口照样能用"
stop_app; seed webhook-token "$TOKEN" "$NEW"; start_app
[ "$(call "$TOKEN")" = 200 ] || fail "重新打开以后令牌不能用了"
[ "$(call wrong)" = 401 ] || fail "错的令牌也能用"
ROW="$(history "SELECT person FROM runs ORDER BY id DESC LIMIT 1")"; echo "历史里写的是：$ROW"
[ "$ROW" = "原来的令牌 · 127.0.0.1" ] || fail "历史里没有写是谁"
[[ "$(history "SELECT id, script, origin, person, output FROM runs ORDER BY id")" == "$LAST"* ]] || fail "以前的历史变了"
[ "$(security find-generic-password -s "$SERVICE" -a api-token -w)" = "$TOKEN" ] || fail "还没改就动了钥匙串"
diff -r "$WORK/before" "$WORK/Scripts" || fail "动了脚本"
python3 - "$WORK/before.json" "$WORK/settings.json" <<'PY'
import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:3])
assert a == b, (a, b)
PY
python3 -c 'import json,sys;a=json.loads(sys.argv[1]);b=json.load(open(sys.argv[2]));assert len(a)==len(b)==1,(a,b)' "$BOOKED" "$WORK/bookings.json"
keys , "command down" 2; press - "接口" || true; sleep 1
expect - "原来的令牌" "设置里没有原来的令牌"
shot upgrade-2
press - client.add
fill sheet client.name "群晖"
press sheet client.save; sleep 1
expect - "client.menu.群晖" "没有加上"
[ "$(call "$TOKEN")" = 200 ] || fail "加了客户端以后，原来的令牌不能用了"
# 重新打开，存成新写法以后还认得
stop_app; start_app
CODE="$(call "$TOKEN")"; shot upgrade-3
[ "$CODE" = 200 ] || fail "重新打开以后，原来的令牌不能用了：$CODE"
PASSED=yes; echo "通过：从 0.9.0 更新到 0.10.0，原来的令牌照样能用，数据都在"
