#!/bin/bash
# 把一个文件夹打包，留最近几份
# @command 定期备份
# @setting SOURCE folder 备份哪个文件夹？ default=~/Documents
# @setting TARGET folder 放到哪里？
# @setting EVERY duration 隔多久备份一次？ default=3d
# @setting KEEP number 保留几份？ default=7
set -euo pipefail
[ -d "$SOURCE" ] || { echo "没有这个文件夹：$SOURCE" >&2; exit 1; }
case "$TARGET/" in "$SOURCE/"*) echo "不能放在要备份的文件夹里面" >&2; exit 1 ;; esac
keep=${KEEP%.*}
[ "$keep" -ge 1 ] || { echo "至少要保留 1 份" >&2; exit 1; }

mkdir -p "$TARGET"
name=$(basename "$SOURCE")
file="$TARGET/$name-$(date +%Y%m%d-%H%M%S).zip"
ditto -c -k --keepParent "$SOURCE" "$file"
echo "已备份到 ${file}（$(du -h "$file" | cut -f1 | tr -d ' ')）"

# 只清理自己打包出来的，名字后面是日期和时间。
backups=()
for old in "$TARGET/$name-"[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].zip; do backups+=("$old"); done
for ((i = 0; i < ${#backups[@]} - keep; i++)); do
  rm "${backups[i]}"
  echo "删掉旧的 $(basename "${backups[i]}")"
done
