#!/bin/zsh
# 会响一次测试闹钟，其余只读：任务监测是否在运行、有没有崩溃记录、闹钟响过没有。不输出任务内容
cd "$(dirname "$0")"
APP="/Applications/WidgetHub.app/Contents/Helpers/TaskWidget.app"
{
  date
  pgrep -lx TaskWidget || echo "TaskWidget 没有运行"
  ps -axo pid,lstart,comm | grep -E "WidgetHub|Widget$" | grep -v grep
  defaults read local.widgethub 2>&1
  echo "--- 崩溃记录"
  for f in "$HOME"/Library/Logs/DiagnosticReports/TaskWidget*(Nom[1,2]); do
    echo "$f"
    /usr/bin/python3 - "$f" <<'PY'
import json,sys
raw=open(sys.argv[1]).read().split("\n",1)[1]
d=json.loads(raw)
print(d.get("captureTime"),d.get("exception"),d.get("termination"),d.get("asi"))
im=d["usedImages"]
for t in d["threads"]:
    if t.get("triggered"):
        for fr in t["frames"][:25]: print(im[fr["imageIndex"]].get("name"),fr.get("symbol"),fr.get("sourceLine",""))
PY
  done
  "$APP/Contents/MacOS/TaskWidget" --ring; sleep 2
  "$APP/Contents/MacOS/TaskWidget" --diagnose
  pgrep -lx TaskWidget || echo "响铃后 TaskWidget 没有运行"
} > 检查结果.txt 2>&1
echo "检查完成，可以关闭这个窗口。"
