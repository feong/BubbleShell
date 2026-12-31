#!/bin/bash
# 在这台 Mac 上执行一条终端命令
# @command 命令
# @command sh
# @param 命令 text 要执行什么？
#
# 能用它的人等于能完全控制这台 Mac，所以默认是关着的，也没有给任何人。
# 要用的话，在这个脚本的页面上打开。
exec "${SHELL:-/bin/zsh}" -lc "$1"
