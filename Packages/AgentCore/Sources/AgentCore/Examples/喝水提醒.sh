#!/bin/bash
# 隔一段时间提醒我喝水
# @setting EVERY duration 隔多久提醒？ default=60m
# @setting TEXT text 提醒说什么？ default=该喝水了
# 多久一次由下面的定时决定，它跟着 EVERY 走，脚本里不用管。
bubble send "$TEXT"
