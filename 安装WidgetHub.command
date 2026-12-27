#!/bin/zsh
# 双击即可安装 WidgetHub（编译成功后才会替换旧版，不删除文件）
cd "$(dirname "$0")"
LOG="$PWD/WidgetHub/安装结果.txt"
# 同一时间只允许一个安装，避免互相关掉对方刚启动的组件
zmodload zsh/system
LOCK="${TMPDIR:-/tmp}/widgethub-install.lock"; : >> "$LOCK"
if ! zsystem flock -t 0 "$LOCK"; then echo "已经有一个安装在进行，这次跳过。"; exit 0; fi
{
  date
  sw_vers
  if zsh WidgetHub/install.sh; then
    sleep 4
    echo "--- 正在运行"
    for n in WidgetHub StorageWidget ClockWidget AIUsageWidget MenuBarWidget TaskWidget CreaDuckWidget; do
      if pgrep -x $n >/dev/null; then echo "✓ $n"; else echo "✗ $n 没有运行"; fi
    done
    echo "--- 任务监测自检"
    "/Applications/WidgetHub.app/Contents/Helpers/TaskWidget.app/Contents/MacOS/TaskWidget" --diagnose "$PWD/TaskWidget" || true
    echo "结果：安装成功"
    /usr/bin/python3 MenuBarWidget/diagnose.py > MenuBarWidget/诊断结果.txt 2>&1 || true
  else
    echo "结果：安装失败"
  fi
} 2>&1 | tee "$LOG"
echo
echo "可以关闭这个窗口了。"
