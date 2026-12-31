#!/bin/bash
# 看这台 Mac 的状态
# @command 状态
# @command status
echo "$(scutil --get ComputerName 2>/dev/null || hostname)，macOS $(sw_vers -productVersion)"
uptime | sed -E 's/^.* up +/已开机 /; s/, *[0-9]+ users?.*load averages?: */，负载 /'

cores=$(sysctl -n hw.ncpu)
ps -A -o %cpu= | awk -v cores="$cores" '{sum += $1} END {printf "CPU：%.0f%%（%d 核）\n", sum / cores, cores}'

total=$(sysctl -n hw.memsize)
vm_stat | awk -v total="$total" '
  /page size of/ {page = $8}
  /Pages active|Pages wired down|occupied by compressor/ {gsub(/\./, "", $NF); used += $NF}
  END {printf "内存：用了 %.1f GB，共 %.0f GB\n", used * page / 1073741824, total / 1073741824}'

df -k /System/Volumes/Data 2>/dev/null | awk 'NR == 2 {printf "磁盘：剩 %.0f GB，共 %.0f GB\n", $4 / 976562.5, $2 / 976562.5}'
pmset -g batt | awk -F'\t' '/InternalBattery/ {split($2, part, ";"); print "电池：" part[1]}'
