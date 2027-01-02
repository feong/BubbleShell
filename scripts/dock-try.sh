#!/bin/bash
# 临时：程序坞的“最近使用”什么时候留着关掉窗口的 app
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$1"; mkdir -p "$OUT"
DIST="$PWD/dist/BubbleShell.app"
WORK="$(mktemp -d)"; export BUBBLESHELL_HOME="$WORK"; mkdir -p "$WORK/Scripts"
APP="$DIST"; source scripts/ui.sh
plist() { /usr/libexec/PlistBuddy -c "$1" "$APP/Contents/Info.plist"; }
make() {
  APP="${3:-/Applications}/$1.app"; mkdir -p "$(dirname "$APP")"; NAME="$1"; ID="io.github.feong.dock.$1"
  ditto "$DIST" "$APP"
  plist "Set :CFBundleIdentifier $ID"; plist "Set :CFBundleName $1"; plist "Set :CFBundleDisplayName $1" 2>/dev/null || plist "Add :CFBundleDisplayName string $1"
  [ "$2" = agent ] && { plist "Set :LSUIElement true" 2>/dev/null || plist "Add :LSUIElement bool true"; }
  codesign -f -s - "$APP" 2>/dev/null
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
}
report() {
  sleep 3
  local list now=没有; list="$(osascript -e 'tell application "System Events" to tell process "Dock" to get name of UI elements of list 1')"
  [[ ", $list, " == *", $NAME, "* ]] && now=有
  echo "$NAME ｜ $1 ｜ 图标：$now ｜ 最前面：$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true') ｜ 最近使用：$(defaults read com.apple.dock recent-apps 2>/dev/null | grep bundle-identifier | sed 's/.*= "*\([^";]*\).*/\1/' | tr '\n' ' ')"
}
closewin() { keys w "command down" 1; }
begin() { start_app; }
leave() { osascript -e "tell application id \"$ID\" to quit" || true; for _ in $(seq 1 20); do [ -z "$(running)" ] && break; sleep 0.5; done; PID=""; }
round() {
  begin; report "第一次打开"; closewin; report "关掉窗口 1"
  open "$APP"; sleep 3; leave; report "开着窗口正常退出"
  begin; closewin; report "关掉窗口 2"
  leave; report "没有窗口时退出"
  begin; closewin; report "关掉窗口 3"
  open "$APP"; sleep 3; kill "$PID"; PID=""; sleep 2; report "开着窗口被强行结束"
  begin; closewin; report "关掉窗口 4"; screencapture -x "$OUT/try-$NAME-4.png"
  leave; report "又在没有窗口时退出"
  begin; closewin; report "关掉窗口 5"; leave
}
once() { begin; report "$1，开着窗口"; closewin; report "$1，关掉窗口"; begin_again; }
begin_again() { leave; begin; closewin; report "再来一次，关掉窗口"; leave; }
# 放在哪里有没有关系
make Work normal "$PWD/dist/other"; once "放在工作目录"
make Home normal "$HOME/Applications"; once "放在个人的应用程序"
make Sub normal "/Applications/Some Folder"; once "放在子文件夹"
# 关掉系统的开关
defaults write com.apple.dock show-recents -bool false; killall Dock; sleep 6
make Off normal; once "关了显示最近使用"
screencapture -x "$OUT/try-off.png"
# 开着窗口、又打开一次
begin; closewin; open "$APP"; report "关了显示最近使用，又打开"; closewin; report "关了显示最近使用，又关掉"; leave
PASSED=yes
