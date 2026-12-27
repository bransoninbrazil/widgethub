#!/bin/zsh
# 双击运行：只读取，不改动任何设置
cd "$(dirname "$0")"
/usr/bin/python3 MenuBarWidget/diagnose.py > MenuBarWidget/诊断结果.txt 2>&1
echo "检查完成，可以关闭这个窗口了。"
