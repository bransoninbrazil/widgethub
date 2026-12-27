#!/bin/zsh
# 用假记录检查 DeepSeek Harness、Grok 命令行、WorkBuddy 能不能认对，不读真实的记录
#   zsh TaskWidget/tests/check.sh <编译好的 TaskWidget 程序>
set -e
BIN="${1:A}"
cd "$(dirname "$0")"
H=$(mktemp -d)
trap 'rm -rf "$H"' EXIT
D="$H/.dsh/sessions/p/s1"; mkdir -p "$D" "$H/.dsh/storages/session_projcache/sessions"
base64 -d < dsh.b64 > "$D/session.v4.jsonl.zstd"
printf '\x28\xb5\x2f' >> "$D/session.v4.jsonl.zstd"      # 正在写、还没写完的一段
print '{"version":1,"record":{"identity":{},"rows":{"title":{"ver":1,"seq":1,"val":"示例任务"},"workingDirectory":{"ver":1,"seq":1,"val":"/Users/x/示例项目"}}}}' > "$H/.dsh/storages/session_projcache/sessions/s1.json"
for s in 1:completed 2:cancelled 3:error; do
  G="$H/.grok/sessions/%2FUsers%2Fx%2Fdemo/g${s%%:*}"; mkdir -p "$G"
  print '{"ts":"2026-12-26T09:00:00Z","type":"turn_started"}\n{"ts":"2026-12-26T09:03:00Z","type":"turn_ended","outcome":"'${s#*:}'"}' > "$G/events.jsonl"
done
mkdir -p "$H/.workbuddy"
NOW=$(($(date +%s) * 1000))
sqlite3 "$H/.workbuddy/workbuddy.db" "PRAGMA journal_mode=WAL; CREATE TABLE sessions(id TEXT PRIMARY KEY,title TEXT,status TEXT,created_at INTEGER,updated_at INTEGER,last_activity_at INTEGER);
INSERT INTO sessions VALUES('a','做完的','completed',$NOW-300000,$NOW,$NOW-60000),('b','在做的','active',$NOW-300000,$NOW,$NOW-5000),('c','旧的','active',1,2,$NOW-90000000);"
R=$(CFFIXED_USER_HOME="$H" "$BIN" --diagnose)
expect() { print -r -- "$R" | grep "^$1：" | grep -q -- "$2" || { print "✗ $1 应该有 $2"; print -r -- "$R" | grep "^$1："; exit 1 } }
expect "DeepSeek Harness" "7 天内任务 1 个（名称：软件里的名称=1"
expect "DeepSeek Harness" "waiting=1"
expect "Grok 命令行" "done=1 failed=1 stopped=1"
expect "WorkBuddy" "done=1 running=1"
print "✓ 三种新的任务记录都认对了"
