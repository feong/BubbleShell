#!/bin/bash
# 启动编译好的 app，走一遍脚本的“设置”和“共用变量”：没填时先弹出来填、改了马上存、定时跟着走、密钥只交给脚本。
# 数据都是编的，放在单独的目录里，密钥存在单独的钥匙串条目里，做完删掉。
# 需要给终端"辅助功能"和"录屏"权限。用法：scripts/settings-test.sh 输出目录
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:?请给出输出目录}"
APP="${APP:-$PWD/dist/BubbleShell.app}"
TOOL="$APP/Contents/MacOS/BubbleShell"
WORK="$(mktemp -d)"
EXAMPLES="Packages/AgentCore/Sources/AgentCore/Examples"
KEYCHAIN=io.github.feong.BubbleShell.test
export BUBBLESHELL_HOME="$WORK"
FILES=/Users/Shared/设置测试
RESULT="$FILES/结果.txt"
rm -rf "$FILES"
mkdir -p "$OUT" "$WORK/Scripts" "$FILES/备份"
source scripts/ui.sh
security delete-generic-password -s "$KEYCHAIN" -a script-secrets >/dev/null 2>&1 || true

for name in CPU.sh 备份文件夹.sh 磁盘提醒.sh 状态.sh 命令.sh 网站状态.js 喝水提醒.sh; do cp "$EXAMPLES/$name" "$WORK/Scripts/"; done
cat > "$WORK/Scripts/定期备份.sh" <<SH
#!/bin/bash
# 把一个文件夹打包，留最近几份
# @param 文件夹 choice 这次备份哪个？ 文稿 照片 default=文稿
# @setting TARGET folder 放到哪里？
# @setting EVERY duration 隔多久备份一次？ default=3d
# @setting KEEP number 保留几份？ default=7
# @setting PREFIX text 文件名开头写什么？ default=备份
# @setting SIZE choice 压缩得多小？ 快 适中 最小 default=适中
# @setting UPLOAD yesno 同时传到网盘？ default=yes
# @setting DISK_KEY secret 网盘的密钥
echo "\$1|\$TARGET|\$EVERY_SECONDS|\$KEEP|\$PREFIX|\$SIZE|\$UPLOAD|\$DISK_KEY" > "$RESULT"
echo "用 \$DISK_KEY 传到网盘，留最近 \$KEEP 份"
SH
cat > "$WORK/Scripts/照片整理.sh" <<'SH'
#!/bin/bash
# 把新照片按月份放好，再存一份到网盘
# @setting DISK_KEY secret 网盘的密钥
# @setting BACKUP_DIR folder 备份放到哪里？
# @setting CITY text 在哪个城市拍的？
echo "$BACKUP_DIR|$CITY|$DISK_KEY"
SH
cat > "$WORK/Scripts/早安.sh" <<'SH'
#!/bin/bash
# 每天早上说一声
# @setting CITY text 在哪个城市？
# @setting NAME text 叫你什么？
echo "早安，${NAME}。$CITY 今天晴"
SH
chmod 700 "$WORK/Scripts/"*

OWNER=00000000-0000-0000-0000-000000000001
cat > "$WORK/settings.json" <<JSON
{
  "contacts": [ { "id": "$OWNER", "name": "我的 iPhone", "handle": "+15555550100", "isOwner": true } ],
  "scripts": {
    "定期备份.sh": {
      "schedules": [
        { "id": "00000000-0000-0000-0000-000000000021", "spec": { "every": { "seconds": 259200 } }, "arguments": ["文稿"], "isPaused": false, "follows": "EVERY" }
      ]
    },
    "磁盘提醒.sh": {
      "schedules": [ { "id": "00000000-0000-0000-0000-000000000022", "spec": { "cron": { "_0": "0 9 * * *" } }, "arguments": [], "isPaused": false } ]
    },
    "状态.sh": { "message": { "kind": "command", "words": ["状态"], "allowed": ["$OWNER"] } },
    "命令.sh": { "isEnabled": false },
    "照片整理.sh": { "values": { "CITY": "杭州" } }
  },
  "panel": [ { "script": "CPU.sh" }, { "script": "网站状态.js" } ],
  "variables": [
    { "id": "00000000-0000-0000-0000-000000000031", "name": "BACKUP_DIR", "note": "备份放到哪里", "kind": "folder", "value": "$FILES/备份" }
  ]
}
JSON

# 设置文件里某一处的值。写盘会晚一点，最多等 6 秒。参数：取值的式子 应该是什么 不对时怎么说
saved() {
  local now=""
  for _ in $(seq 1 12); do
    now="$(python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$WORK/settings.json" "$1" 2>/dev/null || true)"
    [ "$now" = "$2" ] && return
    sleep 0.5
  done
  fail "$3：现在是“${now}”"
}

start_app
# 屏幕只有 1024 宽，缩小一点才能拍全。
ui -e 'set position of window 1 to {20, 40}' -e 'set size of window 1 to {980, 660}'
keys 3; sleep 1

# 必填的没填：看得出来，点运行先弹出来填
pick 脚本 定期备份.sh
expect - "还有 2 项设置没填。填好以前" "没有说还有设置没填"
shot settings-1-missing
dark true; shot settings-1-missing-dark; dark false
press - script.run
expect sheet "保存并运行" "没有弹出来填"
fill sheet setting.DISK_KEY "sk-test-24680"
press sheet setting.TARGET
sleep 2
keys g "command down, shift down" 2
printf '%s' "$FILES/备份" | LC_ALL=en_US.UTF-8 pbcopy
keys a "command down" 0.3; keys v "command down" 1
ui -e 'key code 36'; sleep 2; ui -e 'key code 36'; sleep 2
expect sheet "$FILES/备份" "没有选好文件夹"
shot settings-2-fill
press sheet settings.run
for _ in $(seq 1 20); do [ -s "$RESULT" ] && break; sleep 0.5; done
[ -s "$RESULT" ] || { dump 脚本; fail "填好以后没有接着运行"; }
[ "$(cat "$RESULT")" = "文稿|$FILES/备份|259200|7|备份|适中|yes|sk-test-24680" ] || fail "交给脚本的不对：$(cat "$RESULT")"
expect - "用 •••••• 传到网盘" "输出里的密钥没有遮住"
grep -rq "sk-test-24680" "$WORK" && fail "密钥写进了数据目录里的文件"
"$AX" scroll "$PID" 脚本 0; sleep 1
shot settings-3-filled
dark true; shot settings-3-filled-dark; dark false

# 改了马上存，定时从改的时候重新算
fill 脚本 setting.EVERY 2
fill 脚本 setting.KEEP 30
fill 脚本 setting.PREFIX "我的 备份"
saved 's["scripts"]["定期备份.sh"]["values"]["EVERY"]' 2d "改了时长，没有存"
saved 's["scripts"]["定期备份.sh"]["values"]["KEEP"]' 30 "改了数字，没有存"
saved 's["scripts"]["定期备份.sh"]["values"]["PREFIX"]' "我的 备份" "改了文字，没有存"
saved 's["scripts"]["定期备份.sh"]["schedules"][0]["spec"]["every"]["seconds"]' 172800 "定时没有跟着改"
expect - "每 2 天" "定时的样子没有跟着改"
rm "$RESULT"
"$TOOL" run 定期备份 照片 > "$WORK/output.txt"
[ "$(cat "$RESULT")" = "照片|$FILES/备份|172800|30|我的 备份|适中|yes|sk-test-24680" ] || fail "改过以后交给脚本的不对：$(cat "$RESULT")"
grep -q "sk-test-24680" "$WORK/output.txt" || fail "从终端运行，应该拿到原样的输出"
rm "$WORK/output.txt"
fill 脚本 setting.KEEP 很多
expect - "要一个数字" "不合适的没有说原因"
saved 's["scripts"]["定期备份.sh"]["values"]["KEEP"]' 30 "不合适的也存了"
press - "恢复默认值"
saved '"KEEP" in s["scripts"]["定期备份.sh"]["values"] or "TARGET" not in s["scripts"]["定期备份.sh"]["values"]' False "恢复默认值不对"
expect - "每 3 天" "恢复默认值以后，定时没有跟着改"

# 新加的定时可以跟着设置项
pick 脚本 喝水提醒.sh
press - script.schedule
expect sheet "跟着“隔多久提醒？”（现在 1 小时）" "定时里不能选设置项"
shot settings-4-schedule
press sheet "添加"
expect - "跟着“隔多久提醒？”" "定时没有跟着设置项"
fill 脚本 setting.EVERY 90
expect - "每 90 分钟" "改了时长，定时没有跟着改"
shot settings-5-follow

# 编辑器里试运行，也先让人填
pick 脚本 早安.sh
press - script.edit; sleep 1
press 早安.sh editor.try
expect sheet "保存并运行" "试运行时没有弹出来填"
fill sheet setting.CITY 苏州
fill sheet setting.NAME 小明
press sheet settings.run
expect 早安.sh "早安，小明。苏州 今天晴" "填好以后没有接着试运行"
keys w
pick 脚本 早安.sh

# 共用变量：加一个文字的、一个密钥，脚本里没单独填的就用它
keys , "command down" 2
press - "共用变量"
press - variable.add
fill sheet variable.name CITY
fill sheet setting.CITY 上海
press sheet variable.save
expect - "还没有脚本在用" "没有加上共用变量"
press - variable.add
fill sheet variable.name DISK_KEY
fill sheet variable.note 网盘的密钥
click sheet variable.kind
for _ in 1 2 3 4; do ui -e 'key code 125'; sleep 0.2; done
ui -e 'key code 36'; sleep 1
fill sheet variable.secret "sk-shared-13579"
press sheet variable.save
expect - "照片整理.sh 在用" "没有显示哪些脚本在用"
shot settings-6-variables
dark true; shot settings-6-variables-dark; dark false
keys w
grep -rq "sk-shared-13579" "$WORK" && fail "共用的密钥写进了数据目录里的文件"
pick 脚本 照片整理.sh
expect - "没用共用的“上海”" "没有说单独填了"
shot settings-7-shared
[ "$("$TOOL" run 照片整理)" = "$FILES/备份|杭州|sk-shared-13579" ] || fail "没有用共用的"
press - "改用共用的"
[ "$("$TOOL" run 照片整理)" = "$FILES/备份|上海|sk-shared-13579" ] || fail "没有改用共用的"

# 改名以后，设置和密钥都跟过去；重新打开还在
pick 脚本 定期备份.sh
click 脚本 script.menu
ui -e 'key code 125' -e 'key code 36'; sleep 1
fill sheet script.name 每周备份.sh
press sheet "改名"
expect - "每周备份.sh" "没有改名"
rm -f "$RESULT"
stop_app; start_app
"$TOOL" run 每周备份 > /dev/null || fail "改名以后不能运行"
[ "$(cat "$RESULT")" = "文稿|$FILES/备份|259200|7|备份|适中|yes|sk-test-24680" ] || fail "改名、重新打开以后不对：$(cat "$RESULT")"

security delete-generic-password -s "$KEYCHAIN" -a script-secrets >/dev/null 2>&1 || fail "钥匙串里没有存好的密钥"
rm -rf "$FILES"
PASSED=yes
echo "通过：没填的先填、改了就存、定时跟着走、共用变量、密钥、改名都对"
