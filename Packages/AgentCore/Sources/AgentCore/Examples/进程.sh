#!/bin/bash
# 看哪些程序最占 CPU 和内存
# @command 进程
# @command ps
echo "最占 CPU："
ps -A -c -r -o %cpu=,comm= | head -5 | awk '{cpu = $1; $1 = ""; printf "%s%% %s\n", cpu, $0}'
echo
echo "最占内存："
ps -A -c -m -o rss=,comm= | head -5 | awk '{mb = $1 / 1024; $1 = ""; printf "%.0f MB %s\n", mb, $0}'
