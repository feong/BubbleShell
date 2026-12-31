#!/bin/bash
# 到时候发消息提醒，例如：提醒 18:30 关火
# @command 提醒
# @command remind
# @param 内容 text 什么时候提醒什么？例如 10m 关火、18:30 关火 optional
case "$1" in
  "")
    # 只发“提醒”两个字时，列出还没到的。
    bubble remind --list
    ;;
  取消*|删除*)
    # 例如：提醒 取消 3
    bubble remind --cancel "$(printf '%s' "$1" | tr -cd '0-9')"
    ;;
  *)
    bubble remind -- "$1"
    ;;
esac
