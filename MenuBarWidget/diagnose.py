# 只读：列出系统状态栏名单里每个 App 的开关，以及图标登记在谁名下
import plistlib, json, os, sys, subprocess
home = os.path.expanduser("~")
live = home + "/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
back = home + "/Library/Application Support/MenuBarWidget/trackedApplications-current.plist"
if len(sys.argv) > 1: live = sys.argv[1]

def show(title, items):
    print("=====", title, "共", len(items) // 2, "项")
    for i in range(0, len(items) - 1, 2):
        print("K", json.dumps(items[i], ensure_ascii=False, default=str))
        print("V", json.dumps(items[i + 1], ensure_ascii=False, default=str))

try:
    d = plistlib.load(open(live, "rb"))
    show("当前名单", plistlib.loads(d["trackedApplications"]))
except Exception as e:
    print("当前名单读不到：", repr(e))
try:
    show("组件保存的最新名单", plistlib.load(open(back, "rb")))
except Exception as e:
    print("备份读不到：", repr(e))
print("===== 相关进程")
try:
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout
    for l in out.splitlines():
        if any(k in l.lower() for k in ("chatgpt", "everyai", "codex", "menubaragent", "controlcenter")): print(l)
except Exception as e:
    print(repr(e))
