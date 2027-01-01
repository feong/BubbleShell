#!/bin/bash
# 启动编译好的 app，走一遍和触发有关的几处：脚本推迟定时、约自己过一会儿再运行、关掉的收进“没开启”、卡片自己上面板、隐藏和放回来，以及从 0.5.0 更新时改了什么要说一次。
# 数据都是编的，放在单独的目录里。需要给终端"辅助功能"和"录屏"权限。用法：scripts/trigger-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
WORK="$(mktemp -d)"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
export BUBBLESHELL_HOME="$WORK"
mkdir -p "$OUT" "$WORK/Scripts"
source scripts/ui.sh

for name in CPU.sh 内存.sh 磁盘.sh 命令.sh 状态.sh; do cp "$EXAMPLES/$name" "$WORK/Scripts/"; done
# 每分钟看一次，没事就推迟到一小时以后。
cat > "$WORK/Scripts/看门.sh" <<'SH'
#!/bin/bash
# 没人的时候少看几次
echo "看了 $BUBBLE_RUN"
bubble next 1h
SH
cat > "$WORK/Scripts/tv.sh" <<'SH'
#!/bin/bash
# 统计 Apple TV 每天看了多久，快到上限时提醒
# @command tv
# @command tv watch 一直看着，关了告诉我 alias=盯着
# @command tv pause 先不提醒 alias=暂停,p
# @command tv resume 恢复提醒 alias=恢复,r
# @command tv add <分钟> 今天多看一会儿 alias=加
# @command tv limit <分钟> 改每天的上限 alias=上限
# @command tv week 这周每天看了多久 alias=本周
# @setting LIMIT duration 每天最多看多久？ default=90m
# @setting DEVICE text 哪一台 Apple TV？ default=客厅
echo '{"title": "Apple TV", "icon": "appletv", "value": "客厅", "refresh": 60, "items": [{"type": "progress", "label": "今天", "value": 52, "max": 90, "text": "52 / 90 分钟"}, {"type": "chart", "style": "bar", "values": [40, 75, 90, 30, 52], "labels": ["一", "二", "三", "四", "五"]}]}'
SH
printf '#!/bin/bash\n# 报一声平安\necho 好\n' > "$WORK/Scripts/报平安.sh"
# 没有定时，自己约下一次。
cat > "$WORK/Scripts/盯着.sh" <<'SH'
#!/bin/bash
# 盯着下载，下完了告诉我
# @command dl
# @command dl stop 不盯了 alias=停
echo "$BUBBLE_RUN $*"
[ "$1" = stop ] && exec bubble next clear
bubble next 1m monitor "第二个 参数"
SH
chmod 700 "$WORK/Scripts/"*

ME=00000000-0000-0000-0000-000000000001
id() { echo "00000000-0000-0000-0000-0000000000$1"; }
# 0.5.0 存下来的样子：面板上有自己选的刷新间隔，定时的结果选过每次都发。
cat > "$WORK/settings.json" <<JSON
{
  "messaging": { "isReceiving": false },
  "contacts": [ { "id": "$ME", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true } ],
  "scripts": {
    "看门.sh": { "schedules": [ { "id": "$(id 41)", "spec": { "every": { "seconds": 60 } }, "arguments": [], "isPaused": false } ] },
    "tv.sh": {
      "message": { "allowed": ["$ME"] },
      "schedules": [
        { "id": "$(id 42)", "spec": { "cron": { "_0": "* 15-20 * * 1-5" } }, "arguments": [], "isPaused": false },
        { "id": "$(id 43)", "spec": { "cron": { "_0": "0 21 * * 0" } }, "arguments": ["week"], "isPaused": false }
      ]
    },
    "报平安.sh": {
      "report": "always",
      "schedules": [ { "id": "$(id 44)", "spec": { "cron": { "_0": "0 9 * * *" } }, "arguments": [], "isPaused": false } ]
    },
    "状态.sh": { "message": { "allowed": ["$ME"] } },
    "命令.sh": { "isEnabled": false }
  },
  "panel": [ { "script": "CPU.sh" }, { "script": "内存.sh", "interval": 15 }, { "script": "磁盘.sh" } ]
}
JSON
# tv.sh 当作刚推迟过，几点几分是编的，只为截图。
python3 - "$WORK/schedule.json" "$(id 42)" <<'PY'
import datetime, json, sys
now = datetime.datetime.now().astimezone()
# 下一个工作日的三点。
start = now.replace(hour=15, minute=0, second=0, microsecond=0)
while start <= now or start.weekday() > 4: start += datetime.timedelta(days=1)
stamp = lambda minutes: (start + datetime.timedelta(minutes=minutes)).astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
json.dump({sys.argv[2]: {"spec": {"cron": {"_0": "* 15-20 * * 1-5"}}, "next": stamp(5), "original": stamp(0)}}, open(sys.argv[1], "w"))
PY

# 也当作约好了一次。
python3 - "$WORK/bookings.json" <<'PY'
import datetime, json, sys
later = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=50)
json.dump({"tv.sh": {"date": later.strftime("%Y-%m-%dT%H:%M:%SZ"), "arguments": ["monitor"]}}, open(sys.argv[1], "w"))
PY

runs() { sqlite3 "$WORK/history.sqlite" "SELECT COUNT(*) FROM runs WHERE script = '$1' AND origin = '$2'"; }

start_app
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'

# 面板：原来的都在，自己选过间隔的说一次
keys 1; sleep 6
expect - "以前在这里选过多久刷新一次" "没有说刷新间隔变了"
press - "知道了"
[[ "$(dump -)" != *"以前在这里选过"* ]] || fail "点了知道了，还在说"
[[ "$(dump -)" != *"查看隐藏的面板"* ]] || fail "没有隐藏的，按钮也在"

# 脚本页：全部内容，推迟过的标出来
keys 3; sleep 1
press - "全部"
expect - "命令.sh" "选了全部，没有列出没开启的"
pick 脚本 命令.sh; shot trigger-0-all
press - "仅开启"
pick 脚本 tv.sh
expect - "周一到周五 15:00–21:00，每分钟" "定时没有说成平常的话"
expect - "原来是" "推迟过的没有说原来是什么时候"
expect - "临时预约" "约好的一次没有列出来"
expect - "参数 monitor" "没有说约好的那次带什么参数"
shot trigger-1-tv
dark true; shot trigger-1-tv-dark; dark false
"$AX" scroll "$PID" - 1; sleep 1; shot trigger-1-tv-bottom; "$AX" scroll "$PID" - 0; sleep 1
[[ "$(dump -)" != *"面板上"* ]] || fail "脚本页上还在说面板"

# 自己运行一次，输出的是卡片，就上了面板，排在最后
press - script.run; sleep 3
keys 1; sleep 2
expect - "Apple TV" "输出了卡片，没有上面板"
shot trigger-2-panel
# 试运行的不算
[ "$(python3 -c 'import json, sys; print([i["script"] for i in json.load(open(sys.argv[1]))["panel"]])' "$WORK/settings.json")" = "['CPU.sh', '内存.sh', '磁盘.sh', 'tv.sh']" ] || fail "面板的次序不对：$(cat "$WORK/settings.json")"

# 隐藏中间那张：按钮出现，里面能放回来，还在原来的位置
hover - "内存.sh"
press - "隐藏"
expect - "查看隐藏的面板" "有隐藏的，没有出现按钮"
[[ "$(dump -)" != *"内存.sh"* ]] || fail "隐藏以后还在面板上"
sleep 1; shot trigger-3-hidden
dark true; shot trigger-3-hidden-dark; dark false
press - panel.hidden
expect - "放回来" "点开以后没有列出隐藏的"
shot trigger-4-hidden-open
dark true; shot trigger-4-hidden-open-dark; dark false
press - "放回来"
expect - "内存.sh" "没有放回来"
[[ "$(dump -)" != *"查看隐藏的面板"* ]] || fail "没有隐藏的了，按钮还在"
sleep 1
python3 -c 'import json, sys; assert [i["script"] for i in json.load(open(sys.argv[1]))["panel"]] == ["CPU.sh", "内存.sh", "磁盘.sh", "tv.sh"]' "$WORK/settings.json" || fail "放回来以后换了位置"

# 每次都发的，更新后说一次
keys 3; sleep 1
expect - "定时成功时不再发结果" "列表里没有标出来"
pick 脚本 报平安.sh
expect - "在脚本里写 bubble send" "没有说结果不再每次发"
shot trigger-5-report
press - "知道了"
[[ "$(dump -)" != *"现在只在失败时发"* ]] || fail "点了知道了，还在说"

# 推迟：每分钟一次的，只运行了一次，后面的都没有运行，历史里也没有
for _ in $(seq 1 60); do [ "$(runs 看门.sh schedule)" != 0 ] && break; sleep 1.5; done
[ "$(runs 看门.sh schedule)" = 1 ] || fail "定时没有运行"
pick 脚本 看门.sh
expect - "脚本推迟了" "没有标明推迟了"
shot trigger-6-postponed
sleep 65
[ "$(runs 看门.sh schedule)" = 1 ] || fail "推迟以后还是照样运行了"
# 重新打开也还记得；取消以后又按每分钟来
stop_app; start_app
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'
keys 3; sleep 1
pick 脚本 看门.sh
expect - "脚本推迟了" "重新打开以后忘了推迟"
click - schedule.menu
shot trigger-7-cancel
ui -e 'key code 125' -e 'key code 125' -e 'key code 36'; sleep 1
[[ "$(dump -)" != *"脚本推迟了"* ]] || fail "取消以后还写着推迟"
for _ in $(seq 1 50); do [ "$(runs 看门.sh schedule)" = 2 ] && break; sleep 1.5; done
[ "$(runs 看门.sh schedule)" = 2 ] || fail "取消推迟以后没有按原来的来"

# 约自己过一会儿再运行：没有定时也行，到点带着参数运行，再接着约下一次
pick 脚本 盯着.sh
expect - "只有点“运行”时才运行" "没有定时，却没有说只能自己点"
press - script.run
expect - "临时预约" "约好了没有显示"
expect - "参数 monitor 第二个 参数" "没有显示参数"
[[ "$(dump -)" != *"只有点“运行”时才运行"* ]] || fail "约好了还说只有点运行时才运行"
shot trigger-9-booking
dark true; shot trigger-9-booking-dark; dark false
# 重新打开也还记得
stop_app
grep -q 盯着 "$WORK/bookings.json" || fail "约好的没有存下来：$(cat "$WORK/bookings.json")"
start_app
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'
keys 3; sleep 1
pick 脚本 盯着.sh
for _ in $(seq 1 60); do [ "$(runs 盯着.sh schedule)" != 0 ] && break; sleep 1.5; done
sleep 2
last="$(sqlite3 "$WORK/history.sqlite" "SELECT origin, arguments, output FROM runs WHERE script = '盯着.sh' ORDER BY id DESC LIMIT 1")"
[ "$last" = 'schedule|monitor "第二个 参数"|schedule monitor 第二个 参数' ] || fail "到点运行得不对：$last"
expect - "临时预约" "没有接着约下一次"
shot trigger-10-chain
# 一点就取消，以后不再运行
press - booking.cancel; sleep 1
[[ "$(dump -)" != *"临时预约"* ]] || fail "取消以后还在"
before="$(runs 盯着.sh schedule)"
sleep 65
[ "$(runs 盯着.sh schedule)" = "$before" ] || fail "取消以后还是运行了"
# 关掉脚本也就取消了，再打开不会回来
press - script.run
expect - "临时预约" "再运行一次没有约上"
press - script.enabled; sleep 1
[[ "$(dump -)" != *"临时预约"* ]] || fail "关掉脚本以后还约着"
press - script.enabled; sleep 1
[[ "$(dump -)" != *"临时预约"* ]] || fail "再打开时约好的又回来了"
if grep -q 盯着 "$WORK/bookings.json"; then fail "关掉脚本以后文件里还有：$(cat "$WORK/bookings.json")"; fi
pick 脚本 看门.sh

# 关掉一个：先留在列表里，换到别的脚本再收起来
press - script.enabled
expect - "已关掉" "没有标出已经关掉"
shot trigger-8-off
pick 脚本 tv.sh
[[ "$(dump -)" != *"看门.sh"* ]] || fail "换到别的脚本以后，关掉的还在列表里"
expect - "还有 2 个没开启" "没有说还有几个没开启"

PASSED=yes
echo "通过：推迟、临时预约、筛选、卡片自己上面板、隐藏和放回来、更新后的说明都对"
