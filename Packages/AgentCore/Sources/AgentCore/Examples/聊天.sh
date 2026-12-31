#!/bin/bash
# 和大模型聊天，发“新对话”重新开始
# @anything
# @param 内容 text 想说什么？
case "$1" in
  新对话) bubble ai --forget ;;
  *) bubble ai --chat -- "$1" ;;
esac
