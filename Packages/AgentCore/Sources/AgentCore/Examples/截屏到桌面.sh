#!/bin/bash
# 截一张屏幕，存到桌面。系统会要求给 BubbleShell 屏幕录制权限
# @command 截屏
set -euo pipefail
file="$HOME/Desktop/截屏-$(date +%Y%m%d-%H%M%S).png"
screencapture -x "$file"
echo "已保存到 $file"
