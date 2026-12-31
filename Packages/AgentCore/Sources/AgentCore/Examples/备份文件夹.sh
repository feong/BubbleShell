#!/bin/bash
# 把一个文件夹打包到另一个地方，运行前问清楚
# @command 备份
# @param 从哪里 text 备份哪个文件夹？ default=~/Documents
# @param 到哪里 text 放到哪个文件夹？ default=~/Desktop
set -euo pipefail
source="${1/#\~/$HOME}"
target="${2/#\~/$HOME}"
[ -d "$source" ] || { echo "没有这个文件夹：$source" >&2; exit 1; }

size=$(du -sh "$source" | cut -f1 | tr -d ' ')
bubble confirm "要备份 ${source}（${size}）到 $target 吗？" || { echo "没有备份"; exit 0; }

mkdir -p "$target"
file="$target/$(basename "$source")-$(date +%Y%m%d-%H%M).zip"
ditto -c -k --keepParent "$source" "$file"
echo "已备份到 $file"
