#!/bin/bash
# 磁盘快满时发消息告诉我，适合设成每天运行
# @param 下限 number 剩余少于多少 GB 就提醒？ default=50
free=$(df -k /System/Volumes/Data | awk 'NR == 2 {printf "%d", $4 / 976562.5}')
if [ "$free" -lt "${1%.*}" ]; then
  bubble send "磁盘只剩 $free GB，低于 $1 GB。"
fi
echo "磁盘还有 $free GB"
