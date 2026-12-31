#!/bin/bash
# 磁盘空间的卡片
# @command 磁盘
df -k /System/Volumes/Data | awk 'NR == 2 {
  total = $2 / 976562.5; free = $4 / 976562.5; used = total - free
  color = free < 20 ? "red" : free < 60 ? "orange" : "blue"
  printf "{\"title\": \"磁盘\", \"icon\": \"internaldrive\", \"color\": \"%s\", \"refresh\": 300, \"items\": [", color
  printf "{\"type\": \"stat\", \"label\": \"剩余\", \"value\": \"%.0f GB\", \"note\": \"共 %.0f GB\"},", free, total
  printf "{\"type\": \"progress\", \"value\": %.1f, \"max\": %.1f, \"label\": \"已用\"}]}\n", used, total
}'
