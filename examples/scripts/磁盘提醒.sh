#!/bin/bash
# 剩余空间低于给定的 GB 数时提醒，例如 /run 磁盘提醒 50
set -euo pipefail
limit="${1:-50}"
free=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [ "$free" -lt "$limit" ]; then
  echo "磁盘只剩 ${free} GB，低于 ${limit} GB"
else
  echo "磁盘还有 ${free} GB"
fi
