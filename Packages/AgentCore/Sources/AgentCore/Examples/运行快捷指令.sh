#!/bin/bash
# 运行系统“快捷指令”里的一个快捷指令
# @command 快捷指令
# @param 名字 text 运行哪个快捷指令？
output=$(mktemp)
trap 'rm -f "$output"' EXIT
shortcuts run "$1" --output-path "$output" && cat "$output"
