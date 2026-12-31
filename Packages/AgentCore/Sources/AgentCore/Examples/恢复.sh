#!/bin/bash
# 结束免打扰，期间没发的汇总成一条，例如：恢复、恢复 磁盘提醒
# @command 恢复
# @command unmute
# @param 脚本 text 只恢复哪个脚本？不填就全部恢复 optional
bubble unmute -- "$1"
