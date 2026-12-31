#!/bin/bash
# 先不主动发消息给我，例如：免打扰 2小时、免打扰 磁盘提醒 18:30
# @command 免打扰
# @command mute
# @param 内容 text 多久，或者哪个脚本？例如 2小时、18:30、磁盘提醒 optional
case "$1" in
  查看)
    bubble mute --list
    ;;
  *)
    bubble mute -- "$1" && echo "发“恢复”可以随时结束。"
    ;;
esac
