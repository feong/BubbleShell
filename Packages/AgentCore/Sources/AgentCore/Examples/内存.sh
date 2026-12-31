#!/bin/bash
# 内存占用的卡片
# @command 内存
total=$(sysctl -n hw.memsize)
vm_stat | awk -v total="$total" '
  /page size of/ {page = $8}
  {gsub(/\./, "", $NF)}
  /Pages active/ {active = $NF}
  /Pages wired down/ {wired = $NF}
  /occupied by compressor/ {compressed = $NF}
  function gb(pages) {return pages * page / 1073741824}
  END {
    all = total / 1073741824; used = gb(active) + gb(wired) + gb(compressed); free = all - used
    printf "{\"title\": \"内存\", \"icon\": \"memorychip\", \"value\": \"%.0f GB\", \"refresh\": 30, \"items\": [", all
    printf "{\"type\": \"chart\", \"style\": \"pie\", \"unit\": \" GB\", "
    printf "\"labels\": [\"程序\", \"系统\", \"压缩\", \"可用\"], \"colors\": [\"blue\", \"purple\", \"orange\", \"gray\"], "
    printf "\"values\": [%.1f, %.1f, %.1f, %.1f]}]}\n", gb(active), gb(wired), gb(compressed), (free > 0 ? free : 0)
  }'
