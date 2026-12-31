#!/bin/bash
# CPU 占用的仪表盘和最近的变化
# @command CPU
# 每次运行把结果记到一个文件里，最近 30 次连成一条线。
file="${TMPDIR:-/tmp}/bubbleshell-cpu.txt"
cores=$(sysctl -n hw.ncpu)
now=$(ps -A -o %cpu= | awk -v cores="$cores" '{sum += $1} END {value = sum / cores; printf "%.0f", (value > 100 ? 100 : value)}')
echo "$now" >> "$file"
tail -30 "$file" > "$file.new" && mv "$file.new" "$file"

points=$(paste -s -d , "$file")
top=$(ps -A -c -r -o %cpu=,comm= | head -3 | awk '{
  cpu = $1; $1 = ""; sub(/^ /, ""); gsub(/["\\]/, "")
  printf "%s[\"%s\", \"%s%%\"]", (NR > 1 ? ", " : ""), $0, cpu
}')
# 忙的时候刷新得快一点。
if [ "$now" -gt 50 ]; then refresh=5 color=orange; else refresh=15 color=green; fi

cat <<JSON
{
  "title": "CPU", "icon": "cpu", "value": "$cores 核", "color": "$color", "refresh": $refresh,
  "items": [
    {"type": "row", "items": [
      {"type": "gauge", "value": $now, "max": 100, "label": "占用", "text": "$now%"},
      {"type": "chart", "style": "line", "values": [$points], "min": 0, "max": 100, "height": 70}
    ]},
    {"type": "table", "rows": [$top]}
  ]
}
JSON
