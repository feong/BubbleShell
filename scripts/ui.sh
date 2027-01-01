# 界面检查共用的几个函数，由其他脚本用 source 引入。
# 需要终端有"辅助功能"和"录屏"权限。用之前要设好 APP、WORK 和 OUT。

PID=""
# 系统自带的旧版 bash 在用到没定义的变量时会退出，却返回成功，所以没走到最后一律算失败。
PASSED=""
trap finish EXIT

finish() {
  [ -n "$PASSED" ] || explain
  stop_app
  [ -n "$PASSED" ] || exit 1
}

fail() {
  echo "失败：$1"
  exit 1
}

# 没通过时，留一张截图。app 还在就看主线程停在哪里，不在了就看崩溃报告。
explain() {
  screencapture -x "$OUT/failed.png" || true
  [ -n "$PID" ] || return 0
  if kill -0 "$PID" 2>/dev/null; then
    sample "$PID" 1 -mayDie -file "$OUT/sample.txt" >/dev/null 2>&1 || true
    awk '/^Call graph/ {on = 1; next} /^Total number/ {exit} on' "$OUT/sample.txt" | sed 's/^[ +|!:]*//' | cut -c1-170 | awk 'NR <= 100' || true
    rm -f "$OUT/sample.txt"
    return 0
  fi
  echo "app 已经退出了，崩溃报告："
  sleep 20
  local report
  report="$(ls -t ~/Library/Logs/DiagnosticReports/BubbleShell-*.ips 2>/dev/null | head -1)"
  [ -n "$report" ] || { echo "没有"; return 0; }
  python3 - "$report" <<'PY' || true
import json, sys
body = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
print(body.get("exception"), body.get("termination"), body.get("asi"))
images = body["usedImages"]
for thread in body["threads"]:
    if thread.get("triggered"):
        for frame in thread["frames"][:60]:
            print(" ", images[frame["imageIndex"]].get("name"), frame.get("symbol"), frame.get("sourceFile", ""), frame.get("sourceLine", ""))
PY
}

# app 开着面板时会马上运行脚本，刚分出来的子进程一瞬间也叫这个名字，所以只要系统直接启动的那个。
running() { pgrep -P 1 -n -f "$APP/Contents/MacOS/BubbleShell" || true; }

stop_app() {
  [ -z "$PID" ] || kill "$PID" 2>/dev/null || true
  for _ in $(seq 1 20); do [ -z "$(running)" ] && return; sleep 0.5; done
}

# 用单独的数据目录打开 app。参数是另外要设的环境变量，例如 名字=值。
start_app() {
  local extra=() pair
  for pair in "$@"; do extra+=(--env "$pair"); done
  open -n --env BUBBLESHELL_HOME="$WORK" ${extra[@]+"${extra[@]}"} "$APP"
  for _ in $(seq 1 30); do PID="$(running)"; [ -n "$PID" ] && break; sleep 1; done
  [ -n "$PID" ] || fail "app 没有启动"
  # 机器忙的时候，进程有了，系统却还不认得它，窗口出来了才算打开。
  for _ in $(seq 1 60); do [ "$(ui -e 'count windows' 2>/dev/null || echo 0)" != 0 ] && break; sleep 1; done
  [ "$(ui -e 'count windows' 2>/dev/null || echo 0)" != 0 ] || fail "app 打开后没有出现窗口"
  sleep 5
  ui -e 'set frontmost to true' -e 'set position of window 1 to {10, 40}' -e 'set size of window 1 to {1060, 700}' || true
  sleep 1
}

ui() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)" "$@" -e "end tell"; }

# 按快捷键，第二个参数是修饰键，默认 command。
keys() { ui -e 'set frontmost to true' -e "keystroke \"$1\" using {${2:-command down}}"; sleep "${3:-1}"; }

# 读窗口内容和点按钮用的小工具，第一次用时编译。窗口写标题的一部分，- 是最前面的，sheet 是弹出的那一层。
AX="$(mktemp -d)/ax"
swiftc -O -suppress-warnings -o "$AX" scripts/ax.swift

"$AX" check-icons 2>/dev/null || { echo "失败：这台机器上系统的图标服务没有回应，任何 app 弹提醒都会卡住，换一台再检查"; exit 1; }

dump() { "$AX" dump "$PID" "$1"; }

# 等到某个窗口里出现某段文字。参数：窗口 文字 没等到时怎么说
expect() {
  local seen=""
  for _ in $(seq 1 20); do seen="$(dump "$1" 2>&1 || true)"; [[ "$seen" == *"$2"* ]] && return; sleep 0.7; done
  echo "当时的内容："; echo "$seen"; fail "$3"
}

# 按标题、标识或文字点一个按钮。
press() {
  local result
  result="$("$AX" press "$PID" "$1" "$2")" || { dump "$1" || true; fail "$result"; }
  sleep 1
}

# 在列表里选一行。
pick() {
  local result
  result="$("$AX" pick "$PID" "$1" "$2")" || { dump "$1" || true; fail "$result"; }
  sleep 1
}

# 点一个输入框或下拉菜单。
click() {
  local result
  result="$("$AX" click "$PID" "$1" "$2")" || { dump "$1" || true; fail "$result"; }
  sleep 0.5
}

# 鼠标停在某段文字上。
hover() {
  local result
  result="$("$AX" hover "$PID" "$1" "$2")" || { dump "$1" || true; fail "$result"; }
  sleep 1
}

# 把输入框里的换成新的，内容是空的就清掉。汉字没法用按键打，所以粘贴。参数：窗口 标识 内容
fill() {
  click "$1" "$2"
  keys a "command down" 0.3
  if [ -z "$3" ]; then ui -e 'key code 51'; sleep 1; return; fi
  printf '%s' "$3" | LC_ALL=en_US.UTF-8 pbcopy
  keys v "command down" 1
}

# 换成深色或浅色。
dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"; sleep 2; }

shot() { screencapture -x "$OUT/$1.png"; }
